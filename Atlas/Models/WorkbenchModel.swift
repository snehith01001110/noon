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
    /// The active file, if a file is active (not one whose task or project is gone: it
    /// has nothing to read).
    var activeFile: FilesKey? {
        guard case .file(let root, let id) = state.active else { return nil }
        let key = FilesKey(root: root, id: id)
        return models[key]?.detached == true ? nil : key
    }

    // MARK: Editing (ED1)

    /// Each open file's editing state. Not published: each model publishes its own
    /// changes, so typing redraws only its document.
    private var models: [FilesKey: DocumentModel] = [:]
    /// The documents with unsaved text (the tab bar's dots, Save All, the quit question).
    @Published private(set) var dirtyDocuments: Set<FilesKey> = []
    /// A dirty document whose close waits for Save / Don't Save / Cancel.
    @Published private(set) var pendingClose: FilesKey?
    /// The runtime saves files (`files_write_v1`).
    @Published private(set) var writesAvailable = false
    var canWriteRoot: ((FilesRoot) -> Bool)?
    private var io: (any DocumentFileIO)?
    /// After a save landed (the app refreshes the task's Changes).
    var onSaved: ((FilesKey) -> Void)?

    func connectFiles(io: any DocumentFileIO, writable: Bool) {
        self.io = io
        if writesAvailable != writable { writesAvailable = writable }
        for model in models.values { model.setWritesAvailable(writable) }
    }
    func refreshWriteAvailability() {
        for (key, model) in models { model.setWritesAvailable(canWriteRoot?(key.root) ?? writesAvailable) }
    }
    func disconnectFiles() {
        io = nil
        if writesAvailable { writesAvailable = false }
        for model in models.values { model.setWritesAvailable(false) }
    }

    /// PV1: one read of a file a previewed page names (a picture), outside the polls.
    func read(_ key: FilesKey) async throws -> FileContent {
        guard let io else { throw RuntimeFailure("Noon isn’t connected.", code: "not_sent") }
        return try await io.readFile(root: key.root, fileID: key.id)
    }
    /// PV2, PV3: an open PDF's or large picture's whole bytes.
    func fileBytes(_ key: FilesKey, progress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes {
        guard let io else { throw RuntimeFailure("Noon isn’t connected.", code: "not_sent") }
        return try await io.fileBytes(root: key.root, fileID: key.id, progress: progress)
    }

    /// The open file's model, made on first use.
    func document(_ key: FilesKey) -> DocumentModel {
        if let model = models[key] { return model }
        let model = DocumentModel(key: key)
        model.setWritesAvailable(canWriteRoot?(key.root) ?? writesAvailable)
        model.onDirtyChange = { [weak self, weak model] in
            guard let self, let model else { return }
            if model.isDirty { dirtyDocuments.insert(key) } else { dirtyDocuments.remove(key) }
        }
        model.onSaved = { [weak self] in self?.onSaved?(key) }
        model.onWantsHighlight = { [weak self] in self?.onHighlightWanted?() }
        models[key] = model
        return model
    }
    func existingDocument(_ key: FilesKey) -> DocumentModel? { models[key] }
    /// A read of an open file (the coordinator's polls); `highlighted`: it asked for
    /// syntax spans (HL1).
    func receive(_ read: FileContent, for key: FilesKey, highlighted: Bool = false) {
        guard state.contains(.file(key.root, fileID: key.id)) else { return }
        document(key).receive(read, highlighted: highlighted)
    }
    /// A document's typing pause ended: its buffer can be highlighted (HL1).
    var onHighlightWanted: (() -> Void)?
    /// Clean documents past the most recent few drop their text (read again when shown).
    func retainDocumentBuffers(_ keys: [FilesKey]) {
        let kept = Set(keys)
        for (key, model) in models where !kept.contains(key) { model.release() }
    }

    var activeDocumentModel: DocumentModel? { activeFile.flatMap { models[$0] } }
    /// ⌘S: the active document has unsaved text the runtime can save.
    var canSaveActive: Bool { activeDocumentModel?.canSave == true }
    /// ⌥⌘S: some document has.
    var canSaveAll: Bool { dirtyDocuments.contains { models[$0]?.canSave == true } }

    @discardableResult
    func save(_ key: FilesKey) async -> Bool {
        guard let model = models[key] else { return false }
        return await model.save(using: io)
    }
    func saveActive() { if let key = activeFile { Task { await save(key) } } }
    /// Saves every unsaved document, in tab order. True when all of them are saved.
    @discardableResult
    func saveAll() async -> Bool {
        var saved = true
        for document in state.files {
            guard case .file(let root, let id) = document else { continue }
            let key = FilesKey(root: root, id: id)
            guard dirtyDocuments.contains(key) else { continue }
            if !(await save(key)) { saved = false }
        }
        return saved && dirtyDocuments.isEmpty
    }
    func overwrite(_ key: FilesKey) async { await models[key]?.save(using: io, overwrite: true) }
    func reload(_ key: FilesKey) async { await models[key]?.reload(using: io) }
    func verifySave(_ key: FilesKey) async { await models[key]?.verify(using: io) }

    enum CloseChoice { case save, discard, cancel }
    /// The close question's answer (the alert's buttons): taken at once, so the alert
    /// going away can't answer it again; a save then runs on its own.
    func answerClose(_ choice: CloseChoice) {
        guard let key = pendingClose else { return }
        pendingClose = nil
        Task { await finishClose(key, choice) }
    }
    /// The same, waiting for the save (fixtures).
    func resolveClose(_ choice: CloseChoice) async {
        guard let key = pendingClose else { return }
        pendingClose = nil
        await finishClose(key, choice)
    }
    private func finishClose(_ key: FilesKey, _ choice: CloseChoice) async {
        let document = WorkbenchDocument.file(key.root, fileID: key.id)
        switch choice {
        case .cancel: return
        case .discard: closeNow(document)
        case .save:
            await save(key)
            // Closed only when nothing is left unsaved: text typed while it saved
            // asks again; a refused save stays open with its reason.
            guard let model = models[key] else { return }
            if !model.isDirty { closeNow(document) }
            else if model.saveState == .idle, state.contains(document) { activate(document); pendingClose = key }
        }
    }
    /// Closes without asking (Don't Save, or a clean document); the text is dropped.
    func closeNow(_ document: WorkbenchDocument) {
        apply { $0.close(document) }
        if case .file(let root, let id) = document { dropModel(FilesKey(root: root, id: id)) }
    }
    private func dropModel(_ key: FilesKey) {
        models[key] = nil
        if dirtyDocuments.contains(key) { dirtyDocuments.remove(key) }
        if pendingClose == key { pendingClose = nil }
    }
    /// The file documents whose content is kept: the most recently activated, active first.
    var retainedFiles: [FilesKey] {
        state.recentFiles.prefix(Self.retainedContents).compactMap { document in
            guard case .file(let root, let id) = document else { return nil }
            return FilesKey(root: root, id: id)
        }
    }

    /// Loads the saved tabs (at connect, beside the presentation file).
    /// `loaded`: the file already read off the main thread (SP6); nil reads it here.
    func configure(dataDirectory: URL, loaded: Result<WorkbenchState, any Error>? = nil) {
        let storage = WorkbenchStorage(dataDirectory: dataDirectory)
        self.storage = storage
        writesBlocked = false; storageError = nil
        var next: WorkbenchState
        do {
            next = try (loaded ?? Result { try storage.load() }).get()
            saved = next
        } catch {
            // The unreadable file stays until Reset Layout allows replacing it.
            writesBlocked = true
            storageError = error.localizedDescription
            next = WorkbenchState()
        }
        // A reconnect never closes a document with unsaved text (ED1).
        for key in dirtyDocuments.sorted(by: { $0.id < $1.id }) { next.open(.file(key.root, fileID: key.id), activate: false) }
        if state != next { state = next }
        for key in models.keys where !state.contains(.file(key.root, fileID: key.id)) { dropModel(key) }
        onChange?()
    }

    func open(_ document: WorkbenchDocument, activate: Bool = true) {
        // At the limit, a document with unsaved text is never the one closed.
        let dirty = dirtyDocuments
        var opened = true
        apply { opened = $0.open(document, activate: activate, isDirty: { document in
            guard case .file(let root, let id) = document else { return false }
            return dirty.contains(FilesKey(root: root, id: id))
        }) }
        if !opened { onNotice?(FileWriteText.tabLimit) }
    }
    /// A sentence for the user (the app shows it as an error alert).
    var onNotice: ((String) -> Void)?
    /// GH1: the subjects of commits opened as tabs, for their titles (not saved).
    @Published private(set) var commitSubjects: [String: String] = [:]
    func noteCommitSubject(_ subject: String, sha: String) {
        if commitSubjects[sha] != subject { commitSubjects[sha] = subject }
    }

    /// The names of a root's files with unsaved changes.
    func unsavedFileNames(_ root: FilesRoot) -> [String] {
        dirtyDocuments.filter { $0.root == root }.compactMap { key in
            WorkbenchDocument.file(key.root, fileID: key.id).displayPath.map { $0.split(separator: "/").last.map(String.init) ?? $0 }
        }.sorted()
    }
    /// Why Workspace Cleanup must keep a task's workspace: Noon holds unsaved text
    /// for files in it (deleting the folder would leave nothing to save to).
    func cleanupRefusal(sessionID: String) -> String? {
        let names = unsavedFileNames(.session(sessionID))
        return names.isEmpty ? nil : FileWriteText.cleanupUnsaved(names)
    }
    /// Why Remove All Noon Data must wait: its quit doesn't ask about unsaved files.
    var eraseRefusal: String? { dirtyDocuments.isEmpty ? nil : FileWriteText.eraseUnsaved(dirtyDocuments.count) }
    func activate(_ document: WorkbenchDocument) { apply { $0.activate(document) } }
    /// Closes a tab; one with unsaved text asks first (`pendingClose`).
    func close(_ document: WorkbenchDocument) {
        if case .file(let root, let id) = document, dirtyDocuments.contains(FilesKey(root: root, id: id)) {
            activate(document)
            pendingClose = FilesKey(root: root, id: id)
            return
        }
        closeNow(document)
    }
    /// ⌘W: closes the active file (the map doesn't close).
    func closeActive() { close(state.active) }
    /// Closes every file but this one; files with unsaved text stay open.
    func closeOthers(_ document: WorkbenchDocument) {
        let dirty = dirtyDocuments
        apply { state in
            for other in state.files where other != document {
                if case .file(let root, let id) = other, dirty.contains(FilesKey(root: root, id: id)) { continue }
                state.close(other)
            }
        }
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
            case .computer: true
            }
        }
        if revealedExpanded.keys.contains(where: { !kept($0) }) { revealedExpanded = revealedExpanded.filter { kept($0.key) } }
        // Unsaved text is never dropped: its tab stays, shown as deleted and read-only.
        let keeping = Set(dirtyDocuments.map { WorkbenchDocument.file($0.root, fileID: $0.id) })
        var detachedChanged = false
        for (key, model) in models {
            let detached = !kept(key.root)
            if model.detached != detached { model.setDetached(detached); detachedChanged = true }
        }
        // The tab bar shows such a tab as deleted.
        if detachedChanged { objectWillChange.send() }
        let before = state
        apply { $0.reconcile(projectIDs: projectIDs, sessionIDs: sessionIDs, keeping: keeping) }
        // `apply` already told the coordinator when the tabs changed.
        if detachedChanged, state == before { onChange?() }
    }

    /// TL2: a removed computer's files outside every project close with it (they are
    /// read-only, so none holds unsaved text).
    func closeFiles(of root: FilesRoot) {
        apply { state in for document in state.files where document.owner == root { state.close(document) } }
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
        // A document no longer open drops its model (only clean ones ever close this way).
        for key in models.keys where !state.contains(.file(key.root, fileID: key.id)) { dropModel(key) }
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
