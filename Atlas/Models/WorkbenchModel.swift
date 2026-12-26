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

    init(saves: CoalescingWriter) { self.saves = saves; trail.arrive(at: .map) }

    /// KB3: where the user has been, and the tabs they closed.
    /// Published when what the menus say changes, not for each line noted: a view that
    /// shows a search result notes it while it updates.
    private(set) var trail = WorkbenchTrail() {
        willSet {
            if newValue.canGoBack != trail.canGoBack || newValue.canGoForward != trail.canGoForward || newValue.closed != trail.closed { objectWillChange.send() }
        }
    }
    /// The active file's text should have the keyboard: the user went to it (not a file
    /// opened by a click elsewhere, such as in the Explorer). No other file's keeps it, also
    /// when this one has none (the map, a picture) or isn't read yet.
    var onFocusText: (() -> Void)?

    var active: WorkbenchDocument { state.active }
    /// The active file, if a file is active (not one whose task or project is gone: it
    /// has nothing to read).
    var activeFile: FilesKey? { readable(state.active) }
    /// KB7: the files in sight, the active one first.
    var shownFiles: [FilesKey] { state.shown.compactMap(readable) }
    private func readable(_ document: WorkbenchDocument) -> FilesKey? {
        guard case .file(let root, let id) = document else { return nil }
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
        model.onJump = { [weak self] from, to in
            self?.follow { $0.jump(in: .file(key.root, fileID: key.id), from: from, to: to) }
        }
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
            else if model.saveState == .idle, state.contains(document) { apply { $0.activate(document) }; pendingClose = key }
        }
    }
    /// Closes without asking (Don't Save, or a clean document); the text is dropped.
    /// `remembering`: Reopen Closed Tab brings it back.
    /// `group`: only there (KB7); the text goes with the last tab that shows it.
    func closeNow(_ document: WorkbenchDocument, in group: Int? = nil, remembering: Bool = true) {
        handingOn { apply(remembering: remembering) { $0.close(document, in: group) } }
        if case .file(let root, let id) = document, !state.contains(document) { dropModel(FilesKey(root: root, id: id)) }
    }
    /// What is in use once a tab closed gets the keyboard only from a text, or from nowhere:
    /// someone typing to an agent goes on typing there.
    private func handingOn(_ close: () -> Void) {
        let typing = textHasKeyboard(), group = state.focusedID, document = state.active
        close()
        if typing, state.focusedID != group || state.active != document { focusText() }
    }
    private func dropModel(_ key: FilesKey) {
        models[key] = nil
        if dirtyDocuments.contains(key) { dirtyDocuments.remove(key) }
        if pendingClose == key { pendingClose = nil }
    }
    /// The file documents whose content is kept: the most recently activated, active first.
    /// Those in sight are among them.
    var retainedFiles: [FilesKey] {
        let shown = state.shown.filter(\.isFile), recent = state.recentFiles.filter { !shown.contains($0) }
        return (shown + recent).prefix(Self.retainedContents).compactMap { document in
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
        trail = WorkbenchTrail(); trail.arrive(at: next.active)
        for key in models.keys where !state.contains(.file(key.root, fileID: key.id)) { dropModel(key) }
        onChange?()
    }

    /// `line`: the one it is about to show, for Go Back. `beside`: next to the group in use.
    func open(_ document: WorkbenchDocument, activate: Bool = true, line: Int? = nil, beside: Bool = false) {
        if let line, state.active == document { follow { $0.show(line: line, in: document, from: self.line(of: document)) } }
        // At the limit, a document with unsaved text is never the one closed.
        let dirty = dirtyDocuments
        let isDirty = { (document: WorkbenchDocument) -> Bool in
            guard case .file(let root, let id) = document else { return false }
            return dirty.contains(FilesKey(root: root, id: id))
        }
        var opened = true
        apply(line: line) { opened = beside ? $0.openBeside(document, isDirty: isDirty) : $0.open(document, activate: activate, isDirty: isDirty) }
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
    func activate(_ document: WorkbenchDocument) { activate(document, in: nil) }
    func activate(_ document: WorkbenchDocument, in group: Int?) { apply { $0.activate(document, in: group) }; focusText() }
    func focusText() { onFocusText?() }
    /// Whether the keyboard is in the file's text or its find bar, or nowhere.
    var textHasKeyboard: () -> Bool = { true }
    /// Closes a tab, in one group or wherever it is; the last one of a file with unsaved
    /// text asks first (`pendingClose`).
    func close(_ document: WorkbenchDocument) { close(document, in: nil) }
    func close(_ document: WorkbenchDocument, in group: Int?) {
        let staysOpen = group != nil && state.groups.contains { $0.id != group && $0.contains(document) }
        if !staysOpen, case .file(let root, let id) = document, dirtyDocuments.contains(FilesKey(root: root, id: id)) {
            handingOn { apply { $0.activate(document, in: group) } }
            pendingClose = FilesKey(root: root, id: id)
            return
        }
        closeNow(document, in: group)
    }
    /// ⌘W: closes the active file (the map doesn't close).
    func closeActive() { close(state.active, in: state.focusedID) }
    /// Closes every tab of its group (or of all) but this one; files with unsaved text
    /// stay open.
    func closeOthers(_ document: WorkbenchDocument) { closeOthers(document, in: nil) }
    func closeOthers(_ document: WorkbenchDocument, in group: Int?) {
        let dirty = dirtyDocuments
        handingOn {
            apply { state in
                for other in group.flatMap({ state.group($0)?.tabs }) ?? state.files where other != document {
                    if case .file(let root, let id) = other, dirty.contains(FilesKey(root: root, id: id)) { continue }
                    state.close(other, in: group)
                }
            }
        }
    }
    /// ⌘K ⌘W: every tab but those with unsaved text.
    func closeAll() { closeOthers(.map) }
    func activateNext() { apply { $0.activateNext() }; focusText() }
    func activatePrevious() { apply { $0.activatePrevious() }; focusText() }

    // MARK: Groups (KB7)

    /// ⌘\: the tab in front in a new group beside this one. False when there is no room.
    @discardableResult
    func split(_ document: WorkbenchDocument? = nil, from group: Int? = nil) -> Bool {
        var split = false
        apply { split = $0.split(document, from: group) }
        if split { focusText() }
        return split
    }
    /// The keyboard is in a group's text.
    func focus(group: Int) { if group != state.focusedID { apply { $0.focus(group) } } }
    /// The user clicked in a group: it has the keyboard too.
    func enter(group: Int) {
        guard group != state.focusedID else { return }
        focus(group: group)
        if state.focusedID == group { focusText() }
    }
    func focusGroup(by offset: Int) { apply { $0.focusGroup(by: offset) }; focusText() }
    func moveTab(by offset: Int) { apply { $0.moveTab(by: offset) } }
    /// A tab was dragged along its group's bar.
    func moveTab(_ document: WorkbenchDocument, toPlace place: Int, in group: Int) { apply { $0.moveTab(document, toPlace: place, in: group) } }
    func moveToGroup(by offset: Int) { apply { $0.moveToGroup(by: offset) }; focusText() }
    func moveGroup(by offset: Int) { rearrange { $0.moveGroup(by: offset) } }
    func toggleStacked() { rearrange { $0.toggleStacked() } }
    /// The text keeps the keyboard while its view changes places.
    private func rearrange(_ change: (inout WorkbenchState) -> Void) {
        let typing = textHasKeyboard()
        apply(change)
        if typing { focusText() }
    }
    func setShares(_ shares: [Double]) { apply { $0.setShares(shares) } }
    func evenShares() { apply { $0.evenShares() } }

    // MARK: Going back (KB3)

    func goBack() { travel { $0.back(leaving: $1) } }
    func goForward() { travel { $0.forward(leaving: $1) } }
    private func travel(_ step: (inout WorkbenchTrail, Int?) -> WorkbenchPlace?) {
        var next = trail
        guard let place = step(&next, line(of: state.active)) else { return }
        trail = next
        show(place)
    }
    /// A place's tab (opened again if it was closed), at its line.
    private func show(_ place: WorkbenchPlace, arriving: Bool = false) {
        // In the group that shows it still.
        if state.contains(place.document) { apply { $0.activate(place.document) } }
        else { open(place.document, line: arriving ? place.line : nil) }
        guard state.active == place.document else { return }
        if let line = place.line, case .file(let root, let id) = place.document {
            document(FilesKey(root: root, id: id)).show(line: line, bytes: 0..<0)
        }
        focusText()
    }
    var canReopen: Bool { trail.canReopen(open: state.documents) }
    /// ⇧⌘T: the last tab closed, where it was.
    func reopenClosed() {
        var next = trail
        guard let closed = next.reopen(open: state.documents) else { return }
        trail = next
        show(closed.place, arriving: true)
        move(closed.place.document, to: closed.index)
    }
    private func line(of document: WorkbenchDocument) -> Int? {
        guard case .file(let root, let id) = document else { return nil }
        return models[FilesKey(root: root, id: id)]?.currentLine
    }
    private func follow(_ change: (inout WorkbenchTrail) -> Void) {
        var next = trail
        change(&next)
        if next != trail { trail = next }
    }

    // MARK: New files (KB3)

    /// Creates a file that must not exist. Nil when it is there with this text; otherwise
    /// a sentence saying why not. `edits`: the text is this file's own, open and deleted on
    /// disk meanwhile, as it was after so many edits; it is then saved.
    func create(_ key: FilesKey, data: Data, executable: Bool = false, edits: Int? = nil) async -> String? {
        guard let io, canWriteRoot?(key.root) ?? writesAvailable else { return NewFileText.unavailable }
        guard edits != nil || !dirtyDocuments.contains(key) else { return NewFileText.openUnsaved }
        guard data.count <= FileWriteLimits.contentBytes else { return FileWriteText.tooLarge }
        let digest = TextFileFormat.digest(data)
        do {
            let result = try await io.writeFile(root: key.root, fileID: key.id, data: data, expectedDigest: nil, mode: executable ? 0o755 : 0o644,
                                                timeout: FileWriteLimits.timeout)
            switch result.outcome {
            case .written where result.digest == digest:
                if let edits { models[key]?.madeAgain(digest: digest, stamp: result.stamp, size: result.size, observedAt: result.observedAt, edits: edits) }
                else { onSaved?(key) }
                return nil
            case .refused: return NewFileText.refusal(result)
            default: break
            }
        } catch let failure as RuntimeFailure where failure.code == "not_sent" || failure.code == RuntimeFailure.requestTooLarge {
            return failure.message
        } catch let failure as RuntimeFailure where failure.code == "busy" {
            return FileWriteText.busy
        } catch {}
        // The reply was lost: the file itself says whether it was made.
        guard let read = try? await io.readFile(root: key.root, fileID: key.id), read.digest == digest else { return NewFileText.uncertain }
        if let edits { models[key]?.madeAgain(digest: digest, stamp: read.stamp, size: read.size, observedAt: read.observedAt, edits: edits) }
        else { onSaved?(key) }
        return nil
    }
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
        apply(remembering: false) { $0.reconcile(projectIDs: projectIDs, sessionIDs: sessionIDs, keeping: keeping) }
        follow { $0.forget { $0.owner.map(kept) == false } }
        // `apply` already told the coordinator when the tabs changed.
        if detachedChanged, state == before { onChange?() }
    }

    /// TL2: a removed computer's files outside every project close with it (they are
    /// read-only, so none holds unsaved text).
    func closeFiles(of root: FilesRoot) {
        apply(remembering: false) { state in for document in state.files where document.owner == root { state.close(document) } }
        follow { $0.forget { $0.owner == root } }
    }

    /// Reset Layout: the current tabs may replace an unreadable saved file.
    func allowReplacingSaved() {
        guard writesBlocked else { return }
        writesBlocked = false; saved = nil
        persist()
    }

    /// KB7: a tab that comes to a group from another one goes on where it was there.
    private func carryPlace(from before: WorkbenchState, to next: WorkbenchState) {
        guard case .file(let root, let id) = next.active, before.group(next.focusedID)?.contains(next.active) != true,
              let from = ([before.focusedID] + before.groups.map(\.id)).first(where: { before.group($0)?.contains(next.active) == true }) else { return }
        models[FilesKey(root: root, id: id)]?.carry(from: from, to: next.focusedID)
    }
    /// `remembering`: a tab that closes can be opened again (⇧⌘T).
    private func apply(remembering: Bool = true, line: Int? = nil, _ change: (inout WorkbenchState) -> Void) {
        var next = state
        change(&next)
        guard next != state else { return }
        let before = state, leaving = self.line(of: before.active)
        carryPlace(from: before, to: next)
        follow { trail in
            if remembering {
                for group in before.groups {
                    for (index, document) in group.documents.enumerated() where !next.contains(document) {
                        trail.close(document, line: self.line(of: document), index: index)
                    }
                }
            }
            if next.active != before.active { trail.arrive(at: next.active, line: line, leaving: leaving) }
        }
        state = next
        // A document no longer open drops its model (only clean ones ever close this way).
        for key in models.keys where !state.contains(.file(key.root, fileID: key.id)) { dropModel(key) }
        persist()
        onChange?()
        // KB7: the group left still shows its text, which would go on taking the keys.
        if state.focusedID != before.focusedID, activeFile == nil { focusText() }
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
