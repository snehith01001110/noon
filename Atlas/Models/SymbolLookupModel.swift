import AppKit
import AtlasCore

/// KB4: Go to Definition (F12), its preview (⌥F12), Find References (⇧F12) and the symbol
/// lists (⇧⌘O, ⌘T). A name's definition is looked for in the text as it is, unsaved too:
/// the function's own names, then the file's; then in the project's index, with a task's
/// own changes; last, by how the language writes one, in the project's files.
@MainActor
final class SymbolLookupModel {
    weak var store: AtlasStore?
    let list = SymbolList()
    private var task: Task<Void, Never>?
    private(set) var peek: DefinitionPeek?
    /// A search this long says so in the status bar.
    static var patience: Duration = .milliseconds(400)

    /// A name in the text as it was at the key press.
    private struct Question {
        let key: FilesKey
        let path: String
        let text: String
        let lines: LineStartIndex
        let version: Int
        let language: FileLanguage
        let selection: NSRange
        let name: SourceName
        let line: Int
        func place(_ range: NSRange) -> SymbolPlace {
            SymbolPlace(fileID: key.id, path: path, name: name.name, line: lines.lineNumber(atCharacter: range.location), range: range)
        }
        func isHere(_ place: SymbolPlace) -> Bool {
            place.fileID == key.id && (place.range.map { $0 == name.range } ?? (place.line == line))
        }
    }
    /// `cut`: there are more than these.
    private enum Answer { case places([SymbolPlace], cut: Bool = false), nothing(String) }

    // MARK: The name at the cursor

    func run(_ command: KeyCommand) {
        guard let store, let view = store.activeTextView, let key = store.workspace.workbench.activeFile else { NSSound.beep(); return }
        cancel()
        opensBeside = command == .definitionToSide
        let buffer = view.buffer, selection = view.selectedRange()
        guard let name = view.editorText.name(at: selection) else { store.keys.say(SymbolText.noName); return }
        if command == .showReferences { references(name.name, in: key.root); return }
        let question = Question(key: key, path: Self.path(key), text: String(buffer.string), lines: buffer.lines, version: buffer.editVersion, language: buffer.language,
                                selection: selection, name: name, line: buffer.lines.lineNumber(atCharacter: name.range.location))
        task = Task { [weak self] in
            let slow = Task { try await Task.sleep(for: Self.patience); store.keys.say(SymbolText.looking) }
            let answer = await self?.answer(question)
            slow.cancel(); store.keys.unsay(SymbolText.looking)
            guard let self, let answer, !Task.isCancelled, stillAsked(question) else { return }
            switch answer {
            case .nothing(let why): store.keys.say(why)
            case .places(let places, let cut): show(places, cut: cut, for: question, peek: command == .peekDefinition)
            }
        }
    }
    func cancel() { task?.cancel(); task = nil; peek?.close(); peek = nil; opensBeside = false }
    /// ⌘K F12: what is found opens beside the file it was asked in (KB7).
    private var opensBeside = false

    /// The user typed, moved or went elsewhere meanwhile: they aren't taken away from it.
    private func stillAsked(_ question: Question) -> Bool {
        guard let store, let view = store.activeTextView, store.workspace.workbench.activeFile == question.key, store.panels.panel == nil else { return false }
        return view.buffer.editVersion == question.version && view.selectedRange() == question.selection
    }
    private static func path(_ key: FilesKey) -> String { WorkbenchDocument.file(key.root, fileID: key.id).displayPath ?? "" }
    private func projectID(_ root: FilesRoot) -> String? { root.projectID ?? root.sessionID.flatMap { store?.record($0)?.projectID } }

    private func answer(_ question: Question) async -> Answer {
        guard let store else { return .nothing(SymbolText.notConnected) }
        let connection = store.connection(for: question.key.root)
        let client = connection?.ready == true ? connection?.client : nil
        let finds = client != nil && connection?.symbolsAvailable == true
        var problem = client == nil ? SymbolText.notConnected : finds ? nil : SymbolText.unavailable
        var outline = FileSymbols(symbols: [], isSupported: false)
        if let client, finds {
            do { outline = try await Self.patiently { try await client.fileSymbols(path: question.path, content: question.text) } }
            catch { problem = Self.failure(error) }
        }
        let name = question.name, language = question.language
        // None without a grammar, or in a callback at the top of the file.
        let scopes = outline.scopes(holding: question.line)
        if let own = await Self.read(question, { $0.localDefinition(of: name, language: language, scopes: scopes) }) { return .places([question.place(own)]) }

        let own = outline.symbols.filter { $0.name == name.name }.map { SymbolPlace($0, fileID: question.key.id, path: question.path) }
        var project: [SymbolPlace] = []
        var isMember = false, cut = false
        if case .member = name.access { isMember = true }
        if let client, finds, isMember || own.isEmpty, let id = projectID(question.key.root) {
            do {
                let found = try await Self.patiently {
                    try await client.findSymbols(project: id, query: name.name, exact: true, session: question.key.root.sessionID, near: question.path, limit: 200)
                }
                // This file's as it is now, not as the index last read it.
                project = found.matches.filter { !outline.isSupported || $0.fileID != question.key.id }
                cut = found.truncated
                if found.status == "pending" { problem = SymbolText.pending }
            } catch { problem = Self.failure(error) }
        }
        var places = DefinitionChoice.pick(own: own, project: project, access: name.access)
        if places.count < project.count { cut = false }
        if places.isEmpty, let found = await Self.read(question, { $0.anyDefinition(of: name, language: language) }) { places = [question.place(found)] }
        if places.isEmpty, let client, connection?.fileSearchAvailable == true, !question.key.root.isReadOnly, let patterns = SourcePatterns(language) {
            do { places = try await search(name.name, patterns, in: question.key.root, client) } catch { problem = Self.failure(error) }
        }
        if places.isEmpty {
            return .nothing(problem ?? (outline.isSupported || SourcePatterns(language) != nil ? SymbolText.none(name.name) : SymbolText.unreadable(language.title)))
        }
        return .places(DefinitionChoice.leaving(places, fileID: question.key.id, line: question.line), cut: cut)
    }
    /// Reads the text away from the main thread.
    private static func read(_ question: Question, _ body: @escaping @Sendable (EditorText) -> NSRange?) async -> NSRange? {
        let text = question.text, lines = question.lines
        let reading = Task.detached(priority: .userInitiated) { body(EditorText(text as NSString, lines: lines)) }
        return await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
    }
    /// Lines of the project's files that look like the definition: not committed yet, or in a
    /// language without a grammar.
    private func search(_ name: String, _ patterns: SourcePatterns, in root: FilesRoot, _ client: RuntimeClient) async throws -> [SymbolPlace] {
        let options = FileSearchOptions(text: patterns.definition(of: name), regex: true, caseSensitive: true, include: patterns.files)
        guard options.isSearchable else { return [] }
        for attempt in 0..<3 {
            // One search at a time runs on a computer: the Search tab's goes first.
            for _ in 0..<100 where store?.fileSearch.phase == .searching { try await Task.sleep(for: .milliseconds(100)) }
            do {
                // More than are listed: some of the lines only use the name.
                let found = try await Self.patiently { try await client.searchFiles(root: root, options: options, limit: 400) }
                return Array(found.files.flatMap { file in
                    file.lines.filter { patterns.defines(name, in: $0.preview) }
                        .map { SymbolPlace(fileID: file.id, path: file.path, name: name, line: $0.line, preview: $0.preview.trimmingCharacters(in: .whitespaces)) }
                }.prefix(50))
            } catch let failure as RuntimeFailure where failure.message.hasPrefix("Search stopped") && attempt < 2 { continue }
        }
        return []
    }
    /// The task service has few places for reads, and the app's own take them too.
    static func patiently<Value: Sendable>(_ request: @Sendable () async throws -> Value) async throws -> Value {
        for _ in 0..<50 {
            do { return try await request() }
            catch let failure as RuntimeFailure where failure.code == "busy" || failure.code == "not_sent" { try await Task.sleep(for: .milliseconds(60)) }
        }
        return try await request()
    }
    private static func failure(_ error: any Error) -> String {
        SymbolText.failed((error as? RuntimeFailure)?.message ?? error.localizedDescription)
    }

    private func show(_ places: [SymbolPlace], cut: Bool, for question: Question, peek: Bool) {
        guard let store, let first = places.first else { return }
        if places.count == 1, !opensBeside, question.isHere(first) { store.keys.say(SymbolText.here(question.name.name)); return }
        if peek {
            guard let view = store.activeTextView else { return }
            let shown = DefinitionPeek(places: places, root: question.key.root, lookup: self)
            self.peek = shown
            shown.show(at: question.name.range, in: view)
        } else if places.count == 1 {
            open(first, in: question.key.root)
        } else {
            list.show(places, title: SymbolText.definitions(question.name.name), note: cut ? SymbolText.first(places.count) : nil, in: question.key.root)
            present()
        }
    }
    /// Shows a place in its tab, the name selected.
    func open(_ place: SymbolPlace, in root: FilesRoot) {
        guard let store, let raw = FilesNavigation.rawPath(fileID: place.fileID) else { return }
        let key = FilesKey(root: root, id: place.fileID)
        if opensBeside {
            store.workspace.showFile(root: root, path: raw, line: place.line, name: place.name, beside: true)
        } else if let range = place.range, store.workspace.workbench.activeFile == key, let scroll = store.activeTextView?.enclosingScrollView as? FileTextScrollView {
            scroll.reveal(range)
        } else {
            store.workspace.showFile(root: root, path: raw, line: place.line, name: place.name)
        }
        store.workspace.workbench.focusText()
    }

    // MARK: References

    /// Every place the word stands, in the Search tab; the keyboard stays in the file.
    private func references(_ name: String, in root: FilesRoot) {
        guard let store else { return }
        guard !root.isReadOnly else { store.keys.say(SymbolText.outside); return }
        let isShown = store.workspace.navigatorShown && store.workspace.panes.preferences.navigatorTab == .search
        store.fileSearch.search(word: name, in: root, appearing: !isShown)
        store.workspace.showSearch()
    }

    // MARK: The lists

    /// ⇧⌘O: what the active file defines, as its text is now.
    func listFile() {
        guard let store, let key = store.workspace.workbench.activeFile, let model = store.workspace.workbench.existingDocument(key), let buffer = model.buffer else { return }
        cancel()
        let path = Self.path(key), text = String(buffer.string), line = model.currentLine ?? 1, connection = store.connection(for: key.root)
        list.ask(title: SymbolText.inFile((path as NSString).lastPathComponent), in: key.root) {
            guard let connection, connection.ready, let client = connection.client else { return .init(note: SymbolText.notConnected) }
            guard connection.symbolsAvailable else { return .init(note: SymbolText.unavailable) }
            let outline = try await Self.patiently { try await client.fileSymbols(path: path, content: text) }
            guard outline.isSupported else { return .init(note: SymbolText.unreadable(buffer.language.title)) }
            let places = SymbolPlace.distinct(outline.symbols.map { SymbolPlace($0, fileID: key.id, path: path) })
            let holding = outline.holding(line: line).map { SymbolPlace($0, fileID: key.id, path: path).id }
            return .init(places: places, start: holding, note: places.isEmpty ? SymbolText.noneInFile : nil)
        }
        present()
    }
    /// Where ⌘T looks: the active file's project or task, else where Go to File starts.
    var projectScope: GoToFileScope? {
        guard let store else { return nil }
        let places = store.panels.places()
        let active = store.workspace.workbench.activeFile.map(\.root).flatMap { $0.isReadOnly ? nil : $0 }
        guard let root = active ?? places.preferred ?? places.scope.first?.root else { return nil }
        return places.scope.first { $0.root == root } ?? GoToFileScope(root: root, title: store.recordTitle(root.sessionID ?? "") ?? store.projectName(projectID: projectID(root) ?? ""))
    }
    /// ⌘T: the project's definitions by the letters typed.
    func listProject() {
        guard let store, let scope = projectScope, let project = projectID(scope.root) else { return }
        cancel()
        let connection = store.connection(for: scope.root)
        let near = store.workspace.workbench.activeFile.flatMap { $0.root == scope.root ? Self.path($0) : nil }
        list.search(title: SymbolText.inProject(scope.title), in: scope.root) { typed in
            guard let connection, connection.ready, let client = connection.client else { return .init(note: SymbolText.notConnected) }
            guard connection.symbolsAvailable else { return .init(note: SymbolText.unavailable) }
            let found = try await Self.patiently {
                try await client.findSymbols(project: project, query: typed, exact: false, session: scope.root.sessionID, near: near, limit: 100)
            }
            let note: String? = switch found.status {
            case "none": SymbolText.notRead
            case "pending": SymbolText.pending
            default: found.truncated ? SymbolText.more : nil
            }
            return .init(places: SymbolPlace.distinct(found.matches), note: note)
        }
        present()
    }
    private func present() {
        guard let store else { return }
        list.onChoose = { [weak self, weak store] place, root in store?.panels.close { self?.open(place, in: root) } }
        store.panels.open(.symbols)
    }
}

/// The rows of a symbol list: a file's, those a name means, or found as you type.
@MainActor
final class SymbolList: ObservableObject {
    struct Found: Sendable {
        var places: [SymbolPlace] = []
        /// Selected at first.
        var start: SymbolPlace.ID?
        /// Said below the rows, or in their place.
        var note: String?
    }
    @Published private(set) var title = ""
    @Published private(set) var found = Found()
    @Published private(set) var isSearching = false
    private(set) var root: FilesRoot?
    /// Every row is in the active file: its path isn't said on each.
    private(set) var isOneFile = false
    var onChoose: ((SymbolPlace, FilesRoot) -> Void)?
    static var debounce: Duration = .milliseconds(120)

    private var find: (@MainActor (String) async throws -> Found)?
    private var typed = ""
    private var task: Task<Void, Never>?
    /// Return was pressed before the rows for what is typed came: the first of them.
    private var choosesFirst = false

    private func reset(_ title: String, _ root: FilesRoot) {
        task?.cancel(); task = nil
        self.title = title; self.root = root; isOneFile = false; found = Found(); find = nil; typed = ""; choosesFirst = false; isSearching = false
    }
    func show(_ places: [SymbolPlace], title: String, note: String?, in root: FilesRoot) { reset(title, root); found = Found(places: places, note: note) }
    /// A file's rows, which come once.
    func ask(title: String, in root: FilesRoot, _ request: @escaping @MainActor () async throws -> Found) {
        reset(title, root)
        isOneFile = true
        run(after: .zero, request)
    }
    /// Rows for what is typed.
    func search(title: String, in root: FilesRoot, _ find: @escaping @MainActor (String) async throws -> Found) {
        reset(title, root)
        self.find = find
    }
    func type(_ text: String) {
        choosesFirst = false
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != typed else { return }
        typed = text
        guard let find else { return }
        task?.cancel(); task = nil
        guard !text.isEmpty else { found = Found(); isSearching = false; return }
        run(after: Self.debounce) { try await find(text) }
    }
    private func run(after delay: Duration, _ request: @escaping @MainActor () async throws -> Found) {
        isSearching = true
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let next: Found
            do { next = try await request() } catch { next = Found(note: (error as? RuntimeFailure)?.message ?? error.localizedDescription) }
            guard let self, !Task.isCancelled else { return }
            found = next; isSearching = false
            let rows = rows(for: typed)
            // With nothing typed, the row that would be selected.
            if choosesFirst, let first = rows.first(where: { typed.isEmpty && $0.id == found.start }) ?? rows.first { choose(first) }
            choosesFirst = false
        }
    }
    /// The rows that match: while others are on their way, those of the last ones that do.
    func rows(for query: String) -> [SymbolPlace] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if find != nil { return query.isEmpty ? [] : found.places.filter { GoToFileList.stillMatches(query: query, path: $0.name) } }
        guard !query.isEmpty else { return found.places }
        let words = PickFilter.matches(query, in: found.places) { $0.name }, ids = Set(words.map(\.id))
        return words + found.places.filter { !ids.contains($0.id) && GoToFileList.stillMatches(query: query, path: $0.name) }
    }
    /// What is said without rows.
    func empty(_ query: String) -> String {
        if isSearching { return SymbolText.searching }
        if find != nil, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return SymbolText.type }
        return found.places.isEmpty ? found.note ?? SymbolText.noMatch(query) : SymbolText.noMatch(query)
    }
    func choose(_ place: SymbolPlace) { if let root { onChoose?(place, root) } }
    func chooseFirst() { choosesFirst = isSearching }
}
