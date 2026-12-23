import AtlasCore
import Foundation
import SwiftUI

// WB3: what the map inspector's "Files (N)" and Go to File (⌘P) show. Each is its own
// observable object (the coordinator owns both, like `FilesModel`), so a page or a
// search result redraws only its view, never the whole window. Requests go through
// the coordinator's inspection queue (`InspectionCoordinator.scheduleLookups`): on
// demand only, one in flight each, never into the queue's last places.

/// The selected map system's files: shown while its inspector shows (`show`/`hide`),
/// paged by Load More. Nothing is read again by itself.
@MainActor
final class EntityFilesModel: ObservableObject {
    @Published private(set) var listing: EntityFilesListing?
    /// The coordinator sends what `listing.requested` names.
    var onWant: (() -> Void)?

    /// The inspector shows this entity: keeps its list when it is the one shown,
    /// otherwise starts a new one at its first page.
    func show(projectID: String, publicationID: String, entityID: String) {
        if let listing, listing.matches(projectID: projectID, publicationID: publicationID, entityID: entityID) { return }
        listing = EntityFilesListing(projectID: projectID, publicationID: publicationID, entityID: entityID)
        onWant?()
    }
    /// The inspector left this entity: its list goes (a late reply is dropped).
    func hide(projectID: String, publicationID: String, entityID: String) {
        guard let listing, listing.matches(projectID: projectID, publicationID: publicationID, entityID: entityID) else { return }
        self.listing = nil
    }
    func loadMore() { if listing?.loadMore() == true { onWant?() } }
    func retry() { if listing?.retry() == true { onWant?() } }
    /// Drops a list whose project is gone.
    func retain(projectIDs: Set<String>) {
        if let listing, !projectIDs.contains(listing.projectID) { self.listing = nil }
    }

    @discardableResult
    func apply(_ page: ArchitectureEntityFiles, for request: EntityFilesRequest) -> Bool {
        guard var next = listing, next.apply(page, for: request) else { return false }
        listing = next
        return true
    }
    @discardableResult
    func fail(_ error: any Error, for request: EntityFilesRequest) -> Bool {
        let failure = error as? RuntimeFailure
        guard var next = listing, next.fail(code: failure?.code, detail: failure?.message ?? error.localizedDescription, for: request) else { return false }
        listing = next
        return true
    }
}

/// Go to File's panel: its scope, query, the search sent for it (150 ms after the last
/// keystroke, one at a time: a newer query waits for the reply in flight, whose rows
/// are then dropped), the reply, and the row the arrow keys are on.
@MainActor
final class GoToFileModel: ObservableObject {
    static let debounce: Duration = .milliseconds(150)

    @Published private(set) var isOpen = false
    @Published private(set) var root: FilesRoot?
    @Published private(set) var query = ""
    /// The reply for `answered` (kept while a newer query is on its way).
    @Published private(set) var result: FileFindResult?
    @Published private(set) var error: String?
    @Published var selectedID: String?
    /// The search waiting to be sent or answered; nil once answered.
    @Published private(set) var wanted: FileFindRequest?
    /// The search `result` answers.
    private(set) var answered: FileFindRequest?
    private var serial: UInt64 = 0
    private var debounceTask: Task<Void, Never>?
    /// The recently opened documents (the workbench's, most recent first).
    var recents: () -> [WorkbenchDocument] = { [] }
    /// The coordinator sends `wanted`.
    var onWant: (() -> Void)?
    /// Opens (false) or reveals (true) a row: the panel's action, for a Return pressed
    /// before the search for the query typed was answered.
    var onChoose: ((GoToFileList.Row, Bool) -> Void)?
    /// Return (false) or ⌘/⌥Return (true) pressed while the search for the query typed
    /// was still on its way: its first row is chosen when it arrives. A keystroke, a
    /// scope change, a failure or closing cancels it.
    @Published private(set) var pendingChoice: Bool?

    var isSearching: Bool { wanted != nil || debounceTask != nil }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
    /// The rows answer the query typed (or show recents, for no query).
    var isCurrent: Bool { trimmedQuery.isEmpty || (answered?.root == root && answered?.query == trimmedQuery) }
    /// The rows come from an older query's reply (shown dimmed until the new one arrives).
    var rowsAreStale: Bool { !isCurrent }
    /// The rows shown: the reply's matches for the query typed, or recent documents.
    /// While a newer query is on its way, the older reply's rows that still match it.
    var rows: [GoToFileList.Row] {
        let trimmed = trimmedQuery
        var matches = trimmed.isEmpty || answered?.root != root ? [] : result?.matches ?? []
        if !isCurrent { matches = matches.filter { GoToFileList.stillMatches(query: trimmed, path: $0.path) } }
        return GoToFileList.rows(query: trimmed, root: root, matches: matches, recents: recents())
    }

    func open(root: FilesRoot?) {
        isOpen = true; self.root = root; query = ""; result = nil; answered = nil; error = nil; wanted = nil; pendingChoice = nil
        selectedID = rows.first?.id
    }
    /// The panel closed: nothing more is sent, a reply in flight is dropped.
    func close() {
        isOpen = false; debounceTask?.cancel(); debounceTask = nil; wanted = nil; pendingChoice = nil
        onWant?()
    }
    func setRoot(_ root: FilesRoot) {
        guard root != self.root else { return }
        self.root = root; result = nil; answered = nil; error = nil; pendingChoice = nil
        search(after: .zero)
    }
    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text; pendingChoice = nil
        search(after: Self.debounce)
    }
    /// Removed roots: the panel's scope goes with its task or project.
    func retain(_ isKnown: (FilesRoot) -> Bool) {
        if let root, !isKnown(root) {
            self.root = nil; result = nil; answered = nil; wanted = nil; debounceTask?.cancel(); debounceTask = nil; pendingChoice = nil
            onWant?()
        }
    }

    private func search(after delay: Duration) {
        debounceTask?.cancel(); debounceTask = nil
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard isOpen, let root, !trimmed.isEmpty else {
            wanted = nil; error = nil; result = nil; answered = nil
            selectedID = rows.first?.id
            onWant?()
            return
        }
        debounceTask = Task { [weak self] in
            if delay > .zero { do { try await Task.sleep(for: delay) } catch { return } }
            guard let self, !Task.isCancelled else { return }
            self.debounceTask = nil
            self.serial &+= 1
            self.wanted = FileFindRequest(root: root, query: trimmed, serial: self.serial)
            self.onWant?()
        }
    }

    /// A reply: shown when it answers the search wanted; an older one is dropped.
    @discardableResult
    func publish(_ value: FileFindResult, for request: FileFindRequest) -> Bool {
        guard request == wanted else { return false }
        wanted = nil; answered = request; result = value; error = nil
        if !rows.contains(where: { $0.id == selectedID }) { selectedID = rows.first?.id }
        if let reveal = pendingChoice, isCurrent {
            pendingChoice = nil
            if let row = rows.first { selectedID = row.id; onChoose?(row, reveal) }
        }
        return true
    }
    @discardableResult
    func fail(_ failure: any Error, for request: FileFindRequest) -> Bool {
        guard request == wanted else { return false }
        wanted = nil; answered = request; result = nil; pendingChoice = nil
        error = GoToFileText.failed((failure as? RuntimeFailure)?.message ?? failure.localizedDescription)
        selectedID = rows.first?.id
        return true
    }

    func move(_ offset: Int) { selectedID = GoToFileList.move(selectedID, by: offset, in: rows) }
    /// The row Return acts on: the selected one, else the first.
    var chosen: GoToFileList.Row? { let rows = rows; return rows.first { $0.id == selectedID } ?? rows.first }
    /// Return (⌘/⌥Return reveals): the chosen row when the rows answer the query typed;
    /// otherwise the first row of the reply on its way, when it arrives (never a row
    /// of an older query's reply).
    func choose(reveal: Bool) {
        if isCurrent {
            if let row = chosen { onChoose?(row, reveal) }
        } else if root != nil {
            pendingChoice = reveal
        }
    }

    /// Opens a row in a document tab (Return, a click) or reveals it in the Explorer
    /// (⌘Return, ⌥Return).
    static func perform(_ row: GoToFileList.Row, reveal: Bool, workspace: WorkspaceModel) {
        if reveal { workspace.revealInExplorer(root: row.root, fileID: row.fileID) }
        else if let raw = FilesNavigation.rawPath(fileID: row.fileID) { workspace.showFile(root: row.root, path: raw); workspace.workbench.focusText() }
    }
}
