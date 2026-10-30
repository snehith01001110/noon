import AtlasCore
import Foundation
import SwiftUI

/// The document area's tabs (WB1): the map and the open files, which is active, the
/// Explorer's expanded folders (WB2), and their saved copy (`workbench-v1.json`). Owned by `WorkspaceModel`, which loads it
/// with the presentation file and reconciles it with the snapshot's tasks and
/// projects. Saves run off the main thread through the workspace's writer, and only
/// when something changed; a file that couldn't be read is kept (with a banner) until
/// Reset Layout allows replacing it.
@MainActor
final class WorkbenchModel: ObservableObject {
    @Published private(set) var state = WorkbenchState()
    /// Set when the saved file couldn't be read (defaults are in use) or saved.
    @Published private(set) var storageError: String?
    /// After every change of the documents or the active one (reads follow the active file).
    var onChange: (() -> Void)?
    /// How many file documents keep their content while inactive (reloaded on activation).
    static let retainedContents = 8
    private let saves: CoalescingWriter
    private var storage: WorkbenchStorage?
    private var writesBlocked = false
    private var saved: WorkbenchState?

    init(saves: CoalescingWriter) { self.saves = saves }

    var active: WorkbenchDocument { state.active }
    /// The active file, if a file is active.
    var activeFile: FilesKey? {
        guard case .file(let root, let id) = state.active else { return nil }
        return FilesKey(root: root, id: id)
    }
    /// The file documents whose content is kept: the most recently activated, active first.
    var retainedFiles: [FilesKey] {
        state.recentFiles.prefix(Self.retainedContents).compactMap { document in
            guard case .file(let root, let id) = document else { return nil }
            return FilesKey(root: root, id: id)
        }
    }

    /// Loads the saved tabs (at connect, beside the presentation file).
    func configure(dataDirectory: URL) {
        let storage = WorkbenchStorage(dataDirectory: dataDirectory)
        self.storage = storage
        writesBlocked = false; storageError = nil
        do {
            let loaded = try storage.load()
            saved = loaded
            if state != loaded { state = loaded }
        } catch {
            // The unreadable file stays until Reset Layout allows replacing it.
            writesBlocked = true
            storageError = error.localizedDescription
            if state != WorkbenchState() { state = WorkbenchState() }
        }
        onChange?()
    }

    func open(_ document: WorkbenchDocument, activate: Bool = true) {
        apply { $0.open(document, activate: activate) }
    }
    func activate(_ document: WorkbenchDocument) { apply { $0.activate(document) } }
    func close(_ document: WorkbenchDocument) { apply { $0.close(document) } }
    /// ⌘W: closes the active file (the map doesn't close).
    func closeActive() { close(state.active) }
    /// Closes every file but this one.
    func closeOthers(_ document: WorkbenchDocument) {
        apply { state in for other in state.files where other != document { state.close(other) } }
    }
    func activateNext() { apply { $0.activateNext() } }
    func activatePrevious() { apply { $0.activatePrevious() } }
    func move(_ document: WorkbenchDocument, to index: Int) { apply { $0.move(document, to: index) } }
    // The Explorer's expanded folders (WB2): the ones the user opened, saved per root
    // with the tabs, and the ones a Reveal in Explorer opened above its file, kept only
    // in memory (so revealing files doesn't grow the saved state); shown together.
    @Published private(set) var revealedExpanded: [FilesRoot: Set<String>] = [:]
    func expandedDirs(_ root: FilesRoot) -> Set<String> { state.expandedDirs(root).union(revealedExpanded[root] ?? []) }
    /// The user expands (saved) or collapses (both kinds, with what's inside) a folder.
    func setExpanded(_ dirID: String, expanded: Bool, root: FilesRoot) {
        if !expanded, let revealed = revealedExpanded[root] {
            let left = WorkbenchState.collapsing(dirID, in: revealed)
            if left != revealed { revealedExpanded[root] = left.isEmpty ? nil : left; onChange?() }
        }
        apply { $0.setExpanded(dirID, expanded: expanded, root: root) }
    }
    /// Reveal in Explorer: the folders above a file, unsaved.
    func expandParents(of fileID: String, root: FilesRoot) {
        let shown = expandedDirs(root)
        let missing = FilesNavigation.parentDirIDs(of: fileID).filter { !shown.contains($0) }
        guard !missing.isEmpty else { return }
        var revealed = revealedExpanded[root] ?? []
        for dir in missing where revealed.count < WorkbenchState.maximumExpandedPerRoot { revealed.insert(dir) }
        revealedExpanded[root] = revealed
        onChange?()
    }
    func collapseAll(_ root: FilesRoot) {
        if revealedExpanded[root] != nil { revealedExpanded[root] = nil; onChange?() }
        apply { $0.collapseAll(root) }
    }
    /// Drops the documents of tasks and projects that are gone.
    func reconcile(projectIDs: Set<String>, sessionIDs: Set<String>) {
        let kept: (FilesRoot) -> Bool = {
            switch $0 {
            case .session(let id): sessionIDs.contains(id)
            case .project(let id): projectIDs.contains(id)
            }
        }
        if revealedExpanded.keys.contains(where: { !kept($0) }) { revealedExpanded = revealedExpanded.filter { kept($0.key) } }
        apply { $0.reconcile(projectIDs: projectIDs, sessionIDs: sessionIDs) }
    }

    /// Reset Layout: the current tabs may replace an unreadable saved file.
    func allowReplacingSaved() {
        guard writesBlocked else { return }
        writesBlocked = false; saved = nil
        persist()
    }

    private func apply(_ change: (inout WorkbenchState) -> Void) {
        var next = state
        change(&next)
        guard next != state else { return }
        state = next
        persist()
        onChange?()
    }

    private func persist() {
        guard let storage, !writesBlocked, state != saved else { return }
        let value = state
        saved = value
        if storageError != nil { storageError = nil }
        saves.enqueue("workbench", { try storage.save(value) }, onError: { [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor [weak self] in self?.saved = nil; self?.storageError = message }
        })
    }
}
