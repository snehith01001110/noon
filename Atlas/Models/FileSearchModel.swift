import AtlasCore
import Foundation

/// FF1: the Search sidebar (Find in Files, ⇧⌘F): what to search, where, and the last
/// answer. A search starts a moment after the last keystroke; a newer one replaces
/// it (the runtime stops the older), and clearing the text stops it. Results stay
/// until the next search answers, so typing doesn't flash an empty list.
@MainActor
final class FileSearchModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case searching
        case done
        case failed(String)
    }
    @Published private(set) var options = FileSearchOptions()
    @Published private(set) var root: FilesRoot?
    @Published private(set) var result: FileSearchResult?
    /// The root `result` came from (opening a result opens it there).
    @Published private(set) var resultRoot: FilesRoot?
    @Published private(set) var phase: Phase = .idle
    /// Files whose lines are folded, by id (Collapse All folds every one).
    @Published private(set) var collapsed: Set<String> = []
    @Published var showsFilters = false
    /// One of the tab's fields has the keyboard (KB2: the key router asks).
    var hasFocus = false
    /// Bumped to put the keyboard in the search field (⇧⌘F).
    @Published private(set) var focusRequest = 0

    /// The ready runtime client of a root's computer, or nil.
    var client: (FilesRoot) -> RuntimeClient? = { _ in nil }
    /// Why a root can't be searched now (no client).
    var unavailable: (FilesRoot) -> String = { _ in FileSearchText.notConnected }
    /// Lines a search returns at most (the runtime's default).
    static let limit = 2_000
    static var debounce: Duration = .milliseconds(250)
    /// How long a search waits for an older one to stop, in tries 100 ms apart.
    static let busyRetries = 20

    private var pending: Task<Void, Never>?
    private var generation = 0
    /// Where a search was sent and hasn't answered: what Clear stops.
    private var searching: (root: FilesRoot, client: RuntimeClient)?

    func setText(_ text: String) { update { $0.text = text } }
    func setRegex(_ on: Bool) { update { $0.regex = on } }
    func setCaseSensitive(_ on: Bool) { update { $0.caseSensitive = on } }
    func setWholeWord(_ on: Bool) { update { $0.wholeWord = on } }
    func setInclude(_ text: String) { update { $0.include = text } }
    func setExclude(_ text: String) { update { $0.exclude = text } }

    private func update(_ change: (inout FileSearchOptions) -> Void) {
        var next = options
        change(&next)
        guard next != options else { return }
        options = next
        schedule(after: Self.debounce)
    }

    /// Searches `root` from now on; a new root searches again at once.
    func setRoot(_ root: FilesRoot) {
        guard root != self.root else { return }
        self.root = root
        collapsed = []
        schedule(after: .zero)
    }

    /// Opens on `preferred` when no root is chosen yet (or the chosen one is gone), and
    /// puts the keyboard in the field.
    func open(preferred: FilesRoot?) {
        if root == nil, let preferred { setRoot(preferred) }
        if !keepsKeyboard { focusRequest += 1 }
    }
    /// The tab is about to appear for a search made elsewhere.
    private(set) var keepsKeyboard = false
    /// KB4, Find References: a whole word, in every file of `root`. `appearing`: the tab
    /// isn't shown yet; it leaves the keyboard where it is.
    func search(word: String, in root: FilesRoot, appearing: Bool) {
        keepsKeyboard = appearing
        if appearing { Task { try? await Task.sleep(for: .seconds(1)); keepsKeyboard = false } }
        options = FileSearchOptions(text: word, caseSensitive: true, wholeWord: true)
        self.root = root
        collapsed = []
        schedule(after: .zero)
    }

    /// Drops a root whose task or project is gone (the next open picks another).
    func retain(_ isKnown: (FilesRoot) -> Bool) {
        guard let root, !isKnown(root) else { return }
        self.root = nil
        generation += 1
        stop()
        result = nil; resultRoot = nil; phase = .idle
    }

    /// Searches again now (Refresh; files changed since).
    func refresh() { schedule(after: .zero) }

    /// Clears the text and the results, and stops a running search.
    func clear() {
        options.text = ""
        schedule(after: .zero)
    }

    func toggle(fileID: String) {
        if collapsed.contains(fileID) { collapsed.remove(fileID) } else { collapsed.insert(fileID) }
    }
    func collapseAll() { collapsed = Set(result?.files.map(\.id) ?? []) }
    func expandAll() { collapsed = [] }

    private func schedule(after delay: Duration) {
        generation += 1
        let current = generation
        pending?.cancel()
        guard let root, options.isSearchable else {
            stop()
            result = nil; resultRoot = nil; phase = .idle
            return
        }
        // A search on another computer isn't replaced by this one: stop it there.
        if let searching, client(root) !== searching.client { stop() }
        phase = .searching
        let options = options
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.run(root: root, options: options, generation: current)
        }
    }

    /// Asks the runtime to stop what it searches (nothing waits for its answer).
    private func stop() {
        pending?.cancel(); pending = nil
        guard let client = searching?.client else { return }
        searching = nil
        Task { try? await client.cancelFileSearches() }
    }

    private func run(root: FilesRoot, options: FileSearchOptions, generation: Int) async {
        guard let client = client(root) else {
            if generation == self.generation { phase = .failed(unavailable(root)) }
            return
        }
        for attempt in 0... {
            do {
                searching = (root, client)
                defer { if generation == self.generation { searching = nil } }
                let found = try await client.searchFiles(root: root, options: options, limit: Self.limit)
                guard generation == self.generation else { return }
                if resultRoot != root { collapsed = [] }
                result = found; resultRoot = root; phase = .done
                return
            } catch let failure as RuntimeFailure where failure.code == "busy" && attempt < Self.busyRetries {
                try? await Task.sleep(for: .milliseconds(100))
                guard generation == self.generation, !Task.isCancelled else { return }
            } catch {
                // An older search stopped by this one fails too: only the newest answers.
                guard generation == self.generation else { return }
                phase = .failed(FileSearchText.failure(error))
                return
            }
        }
    }
}

/// What the Search sidebar says.
enum FileSearchText {
    static let notConnected = "Noon isn’t connected to this project’s computer yet."
    static let unavailable = "Search needs a newer Noon on this computer. Update Noon there, then try again."
    static let placeholder = "Search"
    static let includePlaceholder = "Files to include (*.ts, src)"
    static let excludePlaceholder = "Files to exclude"
    static let noRoot = "Open a project to search its files."
    static let hint = "Searches every file Git doesn’t ignore. Results update when you search again."

    static func failure(_ error: any Error) -> String {
        let message = (error as? RuntimeFailure)?.message ?? error.localizedDescription
        if message.hasPrefix("Invalid regular expression") || message.hasPrefix("Invalid file pattern") { return message }
        if message.hasPrefix("Search stopped") { return "The search stopped. Search again to see results." }
        return "Couldn’t search: \(message)"
    }

    /// "12 results in 3 files", or that there are none.
    static func summary(_ result: FileSearchResult) -> String {
        if result.lineCount == 0 { return "No results" }
        return "\(Plural.count(result.lineCount, "result")) in \(Plural.count(result.fileCount, "file"))"
    }

    /// Why the list may be incomplete, or nil when it is whole.
    static func stopped(_ result: FileSearchResult) -> String? {
        switch result.stopped {
        case nil: nil
        case .limit: "Showing the first \(result.shownLines.formatted()) results. Narrow the search to see the rest."
        case .size: "Showing the first \(result.shownLines.formatted()) results, as many as fit. Narrow the search to see the rest."
        case .time: "The search stopped after 15 seconds, \(Plural.count(result.searched, "file")) in. Narrow it with Files to include."
        case .files: "Only the first 250,000 files were searched. Narrow the search with Files to include."
        case .other: "Some files weren’t searched."
        }
    }

    /// Files left out: binaries, files over 8 MB, unreadable ones.
    static func skipped(_ result: FileSearchResult) -> String? {
        let parts = [(result.skipped.binary, "binary"), (result.skipped.tooLarge, "over 8 MB"), (result.skipped.unreadable, "unreadable")]
            .filter { $0.0 > 0 }.map { "\($0.0.formatted()) \($0.1)" }
        return parts.isEmpty ? nil : "Not searched: " + parts.joined(separator: ", ") + "."
    }
}
