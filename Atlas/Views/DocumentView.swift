import AppKit
import AtlasCore
import SwiftUI

/// The window's center (WB1): the document tabs over the map and the active file.
/// Focus Details still removes it (ContentView); Focus Map shows it.
struct WorkbenchDocumentArea: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedFiles: FilesModel
    @ObservedObject var workbench: WorkbenchModel
    @Binding var collapsed: Set<String>

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            DocumentTabBar(tabs: tabs, active: workbench.active, activate: workbench.activate, close: workbench.close,
                           closeOthers: workbench.closeOthers, reveal: store.inspections.filesAvailable ? { document in
                               if case .file(let root, let fileID) = document, !root.isReadOnly { store.workspace.revealInExplorer(root: root, fileID: fileID) }
                           } : nil)
            DocumentDeck(active: workbench.active) { hidden in
                // SP3: the map holds its size, camera and scene while the panes resize.
                WorkspaceCanvasView(collapsed: $collapsed, hidden: hidden).modifier(PaneResizeHold())
                    .modifier(MapAgentLinesEnvironment())
            } document: { root, fileID in
                DocumentView(root: root, fileID: fileID, files: store.files(for: root))
            } other: { document in
                switch document {
                case .changes(let sessionID, let fileID):
                    ChangesDiffTab(sessionID: sessionID, fileID: fileID)
                case .commit(let projectID, let sha):
                    CommitDocumentView(projectID: projectID, sha: sha, client: {
                        store.connection(forProject: projectID)?.repositoryHistoryAvailable == true ? store.client(forProject: projectID) : nil
                    }, openCommit: { workbench.open(.commit(projectID: projectID, sha: $0)) },
                       noteSubject: { workbench.noteCommitSubject($0, sha: sha) })
                default: EmptyView()
                }
            }
        }
        // ED1: closing a tab with unsaved text (its × , ⌘W, Close Others never does).
        // Every button answers (Escape is Cancel); dismissing answers nothing more.
        .alert(closeTitle, isPresented: Binding(get: { workbench.pendingClose != nil }, set: { _ in })) {
            if !closingDetached {
                Button("Save") { workbench.answerClose(.save) }.disabled(!workbench.writesAvailable)
            }
            Button("Don’t Save", role: .destructive) { workbench.answerClose(.discard) }
            Button("Cancel", role: .cancel) { workbench.answerClose(.cancel) }
        } message: {
            Text(closingDetached ? FileWriteText.detached : FileWriteText.closeDetail)
        }
    }

    private var closingDetached: Bool { workbench.pendingClose.flatMap { workbench.existingDocument($0)?.detached } == true }
    private var closeTitle: String {
        let name = workbench.pendingClose.map { WorkbenchDocument.file($0.root, fileID: $0.id).displayPath ?? "" }
            .map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? ""
        return closingDetached ? FileWriteText.closeDetachedTitle(name) : FileWriteText.closeTitle(name)
    }

    private var tabs: [DocumentTabItem] {
        let files = workbench.state.files
        let titles = WorkbenchTabTitles.titles(files, rootLabel: rootLabel)
        return files.map { document in
            if let tab = otherTab(document) { return tab }
            var title = titles[document] ?? WorkbenchTabTitle(name: document.displayPath ?? "File")
            var dirty = false
            if case .file(let root, let id) = document {
                let key = FilesKey(root: root, id: id)
                dirty = workbench.dirtyDocuments.contains(key)
                if workbench.existingDocument(key)?.detached == true {
                    title = WorkbenchTabTitle(name: title.name, qualifier: [title.qualifier, FileWriteText.deletedTab].compactMap { $0 }.joined(separator: " "))
                }
            }
            return DocumentTabItem(document: document, title: title, tooltip: tooltip(document), dirty: dirty)
        }
    }
    /// GH1/GH2: a diff tab reads its file's name, then "diff"; a commit tab its subject.
    private func otherTab(_ document: WorkbenchDocument) -> DocumentTabItem? {
        switch document {
        case .changes(let sessionID, _):
            let path = document.displayPath ?? "File"
            let task = store.agentName(sessionID).map { TaskInstructions.shortened($0, to: 24) } ?? "a task"
            return DocumentTabItem(document: document, title: WorkbenchTabTitle(name: path.split(separator: "/").last.map(String.init) ?? path, qualifier: "diff"),
                                   tooltip: "\(path)\nChanges in \(task)", symbol: "plusminus")
        case .commit(let projectID, let sha):
            let subject = workbench.commitSubjects[sha]
                ?? store.inspections(forProject: projectID).repository.status(projectID)?.commits.first { $0.sha == sha }?.subject
            // The subject, as a commit is known; its short ID until the subject is read.
            return DocumentTabItem(document: document, title: WorkbenchTabTitle(name: subject.map { TaskInstructions.shortened($0, to: 32) } ?? String(sha.prefix(7))),
                                   tooltip: "Commit \(sha.prefix(10))\(subject.map { "\n\($0)" } ?? "")\nProject: \(rootLabel(.project(projectID)))",
                                   symbol: "smallcircle.filled.circle")
        default: return nil
        }
    }
    /// A task by its name (cut short), a project by its name.
    private func rootLabel(_ root: FilesRoot) -> String {
        switch root {
        case .session(let id): store.agentName(id).map { TaskInstructions.shortened($0, to: 24) } ?? "Task"
        case .project(let id): store.projects.first { $0.id.uuidString.lowercased() == id }?.name ?? "Project"
        case .computer(let id): store.computerName(id)
        }
    }
    private func tooltip(_ document: WorkbenchDocument) -> String {
        guard let root = document.root else { return "" }
        let path = document.displayPath ?? ""
        switch root {
        case .session(let id):
            return "\(path)\nTask: \(store.agentName(id) ?? "a task")"
        case .project:
            return "\(path)\nProject: \(rootLabel(root))"
        case .computer:
            return "\(path)\nOutside your projects, on \(rootLabel(root))"
        }
    }
}

/// GH1: a commit tab, filled in from the store: its model is made once per tab.
struct CommitDocumentView: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    let sha: String
    @StateObject private var model: CommitDetailModel

    let openCommit: (String) -> Void
    let noteSubject: (String) -> Void

    init(projectID: String, sha: String, client: @escaping CommitDetailModel.Reader,
         openCommit: @escaping (String) -> Void, noteSubject: @escaping (String) -> Void) {
        self.projectID = projectID; self.sha = sha; self.openCommit = openCommit; self.noteSubject = noteSubject
        _model = StateObject(wrappedValue: CommitDetailModel(projectID: projectID, sha: sha, client: client))
    }

    var body: some View {
        CommitPage(model: model, fontSize: CGFloat(store.terminalFontSize - 1), openCommit: openCommit)
            .task {
                await model.load()
                if let subject = model.detail?.subject { noteSubject(subject) }
            }
    }
}

/// One open file, read-only (today's viewer, WB1): its path, Open in, Reveal in Finder,
/// Copy Path, Wrap and, when the task changed it, Show Changes. Read every 3 s while
/// active (`InspectionCoordinator`).
struct DocumentView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    let root: FilesRoot
    let fileID: String
    @ObservedObject var files: FilesModel

    private var session: SessionRecord? { root.sessionID.flatMap { id in store.record(id) } }
    private var record: DocumentContent { files.document(FilesKey(root: root, id: fileID)) }

    var body: some View {
        // The editing state (ED1); made once per open file and kept by the workbench.
        let document = store.workspace.workbench.document(FilesKey(root: root, id: fileID))
        if session?.state == .preparing, document.content == nil {
            ProgressView("Setting up the workspace…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            FileViewerPane(root: root, fileID: fileID, content: record.content?.id == fileID ? record.content : nil,
                           error: record.error, files: files, document: document)
        }
    }
}

/// A document's viewer (FV2's, now the document area's, WB1): the path line, the
/// toolbar and the file (or why it can't show).
struct FileViewerPane: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedReviews: SessionReviewModel
    let root: FilesRoot
    let fileID: String?
    /// The file once read; nil while it loads.
    let content: FileContent?
    let error: String?
    /// The listed entry's path, while the content isn't read yet.
    var entryPath: String? = nil
    @ObservedObject var files: FilesModel
    /// The document being edited (ED1): its text comes from it, not from `content`.
    var document: DocumentModel? = nil
    @AppStorage("atlas.fileViewerWraps") private var wraps = false
    @State private var editors: [EditorOption] = []

    private var sessionID: String? { root.sessionID }
    /// The folder on disk: the listing's, else the task's workspace or the project's checkout.
    private var rootPath: String? {
        if let path = files.snapshot(root).rootPath { return path }
        return store.rootPath(root)
    }
    /// The path line: the file's in its root; outside every project its absolute path.
    private var shownPath: String {
        store.shortPath(content?.path ?? entryPath ?? fileID.flatMap { WorkbenchDocument.file(root, fileID: $0).displayPath } ?? "", root: root)
    }
    private var url: URL? {
        guard let fileID, let rootPath else { return nil }
        return FilesNavigation.url(rootPath: rootPath, fileID: fileID)
    }
    private var changesFileID: String? {
        guard let sessionID, let fileID else { return nil }
        return FilesNavigation.changesFileID(for: fileID, in: store.reviews(forSession: sessionID).snapshot(sessionID: sessionID).changes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            if fileID != nil {
                Text(shownPath)
                    .font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .help(content?.path ?? entryPath ?? "") // UI5: the whole path
                // Icons only when the titles don't fit (a narrow center).
                ViewThatFits(in: .horizontal) {
                    toolbar.labelStyle(.titleAndIcon)
                    toolbar.labelStyle(.iconOnly)
                }
                if let document {
                    let key = FilesKey(root: root, id: document.key.id)
                    DocumentEditorBody(document: document, error: error, fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                       position: files.scrollPosition(for: key), onScroll: { files.setScrollPosition($0, for: key) },
                                       openTitle: store.isLocalRoot(root) ? "Open in \(primaryEditor.name)" : "Open in Terminal", open: { open(with: primaryEditor) })
                        .id(key)
                } else if let content {
                    let key = FilesKey(root: root, id: content.id)
                    FileContentView(content: content, fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                    position: files.scrollPosition(for: key), onScroll: { files.setScrollPosition($0, for: key) },
                                    openTitle: store.isLocalRoot(root) ? "Open in \(primaryEditor.name)" : "Open in Terminal", open: { open(with: primaryEditor) })
                        .id(key)
                } else if let error {
                    Label(FilesText.error(error), systemImage: "exclamationmark.triangle").font(.caption)
                        .foregroundStyle(AtlasTheme.failure).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                EmptyState(icon: "doc.text.magnifyingglass", title: "No file open", detail: FilesText.noFile)
            }
        }
        .padding(AtlasTheme.Space.l).background(AtlasTheme.background)
        .onAppear { editors = FileActions.launcher.candidates() }
    }

    private var primaryEditor: EditorOption { editors.first ?? EditorLauncher.defaultApp }

    private var toolbar: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            if store.isLocalRoot(root) {
            Menu {
                ForEach(editors) { option in
                    Button(option.name) { open(with: option) }
                }
            } label: {
                Label("Open in \(primaryEditor.name)", systemImage: "arrow.up.forward.app")
            } primaryAction: { open(with: primaryEditor) }
                .menuStyle(.button).controlSize(.small).fixedSize()
                .help("Open in \(primaryEditor.name)")
            Button { if let url { FileActions.reveal(url, root: root, store: store) } } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }.controlSize(.small).help("Reveal in Finder")
            } else {
                Button("Open in Terminal", systemImage: "terminal") { open(with: primaryEditor) }.controlSize(.small)
            }
            Button { if let url { FileActions.copyPath(url, root: root, store: store) } } label: { Label("Copy Path", systemImage: "doc.on.doc") }
                .controlSize(.small).help("Copy the full path")
            if !root.isReadOnly {
                Button { if let fileID { store.workspace.revealInExplorer(root: root, fileID: fileID) } } label: {
                    Label("Reveal in Explorer", systemImage: "sidebar.left")
                }.controlSize(.small).help("Reveal in Explorer")
            }
            Toggle(isOn: $wraps) { Label("Wrap", systemImage: "text.word.spacing") }
                .toggleStyle(.button).controlSize(.small).help(wraps ? "Don’t wrap long lines" : "Wrap long lines")
                .disabled((document?.content ?? content)?.kind != .text)
            if let document { DocumentSaveButton(document: document) }
            Spacer(minLength: 0)
            if let sessionID, let changesFileID {
                Button("Show Changes") {
                    // The task's Changes at this file, in the details pane (a copy's: its task's, XP9).
                    let task = store.taskCopies.task(of: sessionID)
                    store.workspace.setSelectedFile(changesFileID, sessionID: sessionID)
                    store.workspace.showChanges(task: task, record: sessionID)
                    store.workspace.setDetailTab(.changes, sessionID: task)
                    if store.workspace.state.selection != .session(task) { store.workspace.select(.session(task)) }
                    else if !store.workspace.detailsVisible { store.workspace.toggleDetails() }
                }.controlSize(.small).help("Show this file’s diff")
            }
        }
        .disabled(url == nil)
    }

    private func open(with option: EditorOption) {
        guard let url else { return }
        // At the editor's current line (ED1), where the editor can be told one.
        FileActions.open(url, with: option, store: store, root: root, line: document?.currentLine)
        editors = FileActions.launcher.candidates()
    }
}

/// The toolbar's Save (⌘S): shown while the document has unsaved text.
private struct DocumentSaveButton: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @ObservedObject var document: DocumentModel

    var body: some View {
        if document.isDirty, !document.detached {
            Button { Task { await store.workspace.workbench.save(document.key) } } label: {
                Label("Save", systemImage: "square.and.arrow.down")
            }
            .controlSize(.small).disabled(!document.canSave)
            .help(document.writesAvailable ? "Save (⌘S)" : FileWriteText.unavailable)
        }
    }
}

/// An open document's content (ED1): its text in an editor (read-only when it can't be
/// saved), or what today's viewer shows for other kinds; above it, what the user must
/// know or decide: changed on disk, a refused or uncertain save, a read-only reason.
struct DocumentEditorBody: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @ObservedObject var document: DocumentModel
    /// The latest read's failure (the file was deleted, …).
    let error: String?
    let fontSize: CGFloat
    let wraps: Bool
    let position: CGPoint
    let onScroll: (CGPoint) -> Void
    let openTitle: String
    let open: () -> Void
    @State private var confirmReload = false

    private var workbench: WorkbenchModel { store.workspace.workbench }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            notices
            if let content = document.content {
                if content.kind == .text, let buffer = document.buffer {
                    FileTextEditor(document: document, buffer: buffer, generation: document.generation, editable: document.canEdit,
                                   fontSize: fontSize, wraps: wraps, position: position, onScroll: onScroll,
                                   reveal: document.pendingReveal)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    FileContentView(content: content, fontSize: fontSize, wraps: wraps, position: position, onScroll: onScroll,
                                    openTitle: openTitle, open: open)
                }
            } else if let error {
                Label(FilesText.error(error), systemImage: "exclamationmark.triangle").font(.caption)
                    .foregroundStyle(AtlasTheme.failure).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer()
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert(FileWriteText.reloadTitle, isPresented: $confirmReload) {
            Button("Discard and Reload", role: .destructive) { Task { await workbench.reload(document.key) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(FileWriteText.reloadDetail) }
    }

    @ViewBuilder private var notices: some View {
        if document.detached {
            notice(FileWriteText.detached, icon: "trash", tone: AtlasTheme.muted)
        }
        if document.key.root.isReadOnly {
            notice(FileWriteText.outsideProjects, icon: "lock", tone: AtlasTheme.muted)
        }
        if let content = document.content, content.kind == .text {
            if content.truncated {
                notice("\(FilesText.tooLargeText) \(FileWriteText.readOnlyTruncated)", icon: "lock") { Button(openTitle, action: open) }
            } else if content.lossy {
                notice("\(FilesText.lossy) \(FileWriteText.readOnlyLossy)", icon: "lock") { Button(openTitle, action: open) }
            }
        }
        if document.content != nil, let error {
            notice(FilesText.error(error), icon: "exclamationmark.triangle")
        }
        if let conflict = document.conflict, !document.conflictHidden {
            let text = conflict.fromSave ? (conflict.digest == nil ? FileWriteText.deletedOnDisk : FileWriteText.changedOnDiskSave)
                : FileWriteText.changedOnDisk
            notice("\(FileWriteText.changedOnDiskTitle). \(text)", icon: "exclamationmark.arrow.triangle.2.circlepath") {
                Button("Reload…") { if document.isDirty { confirmReload = true } else { Task { await workbench.reload(document.key) } } }
                    .disabled(document.isBusy)
                if conflict.fromSave {
                    Button("Overwrite") { Task { await workbench.overwrite(document.key) } }
                        .disabled(document.isBusy || !document.writesAvailable)
                        .help("Replace the file on disk with your text")
                } else {
                    Button("Keep Mine") { document.keepMine() }.help("Keep your text")
                }
            }
        }
        if let message = document.notice {
            notice(message, icon: "doc.on.doc") { Button("Dismiss") { document.dismissNotice() } }
        }
        switch document.saveState {
        case .idle: EmptyView()
        case .saving:
            Label(FileWriteText.saving, systemImage: "arrow.down.doc").font(.caption).foregroundStyle(AtlasTheme.muted)
        case .checking:
            Label(FileWriteText.checking, systemImage: "magnifyingglass").font(.caption).foregroundStyle(AtlasTheme.muted)
        case .failed(let reason):
            notice(reason, icon: "exclamationmark.triangle") {
                Button("Dismiss") { document.dismissFailure() }
            }
        case .uncertain:
            notice(FileWriteText.uncertain, icon: "questionmark.circle") {
                Button("Check Again") { Task { await workbench.verifySave(document.key) } }
            }
        }
    }

    private func notice(_ text: String, icon: String, tone: Color = AtlasTheme.amber) -> some View {
        notice(text, icon: icon, tone: tone) { EmptyView() }
    }
    private func notice<Actions: View>(_ text: String, icon: String, tone: Color = AtlasTheme.amber,
                                       @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            Label(text, systemImage: icon).font(.caption).foregroundStyle(tone)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .lineLimit(4)
            HStack(spacing: AtlasTheme.Space.s) { actions() }.controlSize(.small)
        }
    }
}
