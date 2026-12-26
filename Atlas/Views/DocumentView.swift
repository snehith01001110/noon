import AppKit
import AtlasCore
import SwiftUI

/// The window's center (WB1): the document tabs over the map and the active file, in up to
/// three groups (KB7). Focus Details still removes it (ContentView); Focus Map shows it.
struct WorkbenchDocumentArea: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedFiles: FilesModel
    @ObservedObject var workbench: WorkbenchModel
    @Binding var collapsed: Set<String>

    var body: some View {
        let state = workbench.state, tabs = tabs
        DocumentGroups(groups: state.groups.map { .init(id: $0.id, share: $0.share) }, stacked: state.isStacked,
                       setShares: workbench.setShares, evenShares: workbench.evenShares) { id in
            if let group = state.group(id) { self.group(group, tabs: tabs, of: state) }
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

    private func group(_ group: WorkbenchGroup, tabs: [WorkbenchDocument: DocumentTabItem], of state: WorkbenchState) -> some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            DocumentTabBar(hasMap: group.hasMap, isInUse: !state.isSplit || group.id == state.focusedID,
                           tabs: group.tabs.compactMap { tabs[$0] }, active: group.active, activate: { workbench.activate($0, in: group.id) },
                           close: { workbench.close($0, in: group.id) }, closeOthers: { workbench.closeOthers($0, in: group.id) }, reveal: store.inspections.filesAvailable ? { document in
                               if case .file(let root, let fileID) = document, !root.isReadOnly { store.workspace.revealInExplorer(root: root, fileID: fileID) }
                           } : nil, copyPath: { document in tabURL(document).map { root, url in { FileActions.copyPath(url, root: root, store: store) } } },
                           revealInFinder: { document in
                               tabURL(document).flatMap { root, url in
                                   store.isLocalRoot(root) ? { FileActions.reveal(url, root: root, store: store) } : nil
                               }
                           }, split: state.groups.count < WorkbenchState.maximumGroups
                               ? (state.isStacked ? "Split Down" : "Split Right", { workbench.split($0, from: group.id) }) : nil,
                           move: { workbench.moveTab($0, toPlace: $1, in: group.id) })
            DocumentDeck(active: group.active, hasMap: group.hasMap) { hidden in
                // SP3: the map holds its size, camera and scene while the panes resize.
                WorkspaceCanvasView(collapsed: $collapsed, hidden: hidden).modifier(PaneResizeHold())
                    .modifier(MapAgentLinesEnvironment())
            } document: { root, fileID in
                DocumentView(root: root, fileID: fileID, group: group.id, files: store.files(for: root))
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
            // Not over its tabs: a tab's × leaves the keyboard where it is.
            .background(GroupClicks(isOn: state.isSplit) { workbench.enter(group: group.id) })
        }
    }

    /// A file tab's place on its computer.
    private func tabURL(_ document: WorkbenchDocument) -> (FilesRoot, URL)? {
        guard case .file(let root, let fileID) = document, let path = store.files(for: root).snapshot(root).rootPath ?? store.rootPath(root),
              let url = FilesNavigation.url(rootPath: path, fileID: fileID) else { return nil }
        return (root, url)
    }

    private var closingDetached: Bool { workbench.pendingClose.flatMap { workbench.existingDocument($0)?.detached } == true }
    private var closeTitle: String {
        let name = workbench.pendingClose.map { WorkbenchDocument.file($0.root, fileID: $0.id).displayPath ?? "" }
            .map { $0.split(separator: "/").last.map(String.init) ?? $0 } ?? ""
        return closingDetached ? FileWriteText.closeDetachedTitle(name) : FileWriteText.closeTitle(name)
    }

    /// Every open tab's: two files of one name in different groups are told apart too.
    private var tabs: [WorkbenchDocument: DocumentTabItem] {
        let files = workbench.state.files
        let titles = WorkbenchTabTitles.titles(files, rootLabel: rootLabel)
        return Dictionary(uniqueKeysWithValues: files.map { document in (document, item(document, titled: titles[document])) })
    }
    private func item(_ document: WorkbenchDocument, titled wanted: WorkbenchTabTitle?) -> DocumentTabItem {
        if let tab = otherTab(document) { return tab }
        var title = wanted ?? WorkbenchTabTitle(name: document.displayPath ?? "File")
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

/// One open file: its path and actions over its text (ED3), Reveal in Finder, Copy
/// Path, Wrap and, when the task changed it, Show Changes. Read every 3 s while
/// active (`InspectionCoordinator`).
struct DocumentView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    let root: FilesRoot
    let fileID: String
    let group: Int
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
                           error: record.error, files: files, document: document, group: group,
                           isFront: store.workspace.workbench.state.focusedID == group)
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
    /// The group of the split editor it is in, and whether that is the one in use (KB7).
    var group = 0
    var isFront = true
    @AppStorage("atlas.fileViewerWraps") private var wraps = false
    @AppStorage(EditorExtras.minimapKey) private var minimap = true
    @AppStorage(EditorExtras.stickyKey) private var sticky = true
    /// What the file's panes get: a narrow one has no room for side by side (PV1).
    @State private var width: CGFloat = 0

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
        VStack(spacing: AtlasTheme.Space.zero) {
            if let fileID {
                EditorHeader(path: shownPath, fileID: fileID,
                             reveal: root.isReadOnly ? nil : { store.workspace.revealInExplorer(root: root, fileID: $0) }) { actions }
                if let document {
                    let key = FilesKey(root: root, id: document.key.id)
                    DocumentEditorBody(document: document, error: error, fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                       position: files.scrollPlace(for: key, in: group), onPlace: { files.setScrollPlace($0, for: key, in: group) },
                                       place: place, group: group)
                        .id(key)
                } else if let content {
                    let key = FilesKey(root: root, id: content.id)
                    FileContentView(content: content, fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                    position: files.scrollPosition(for: key), onScroll: { files.setScrollPosition($0, for: key) },
                                    place: place)
                        .id(key)
                } else if let error {
                    EditorNotice(text: FilesText.error(error), icon: "exclamationmark.triangle", tone: AtlasTheme.failure)
                    Spacer(minLength: AtlasTheme.Space.zero)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                EmptyState(icon: "doc.text.magnifyingglass", title: "No file open", detail: FilesText.noFile)
            }
        }
        .background(AtlasTheme.background)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; document?.paneWidths[group] = $0 }
    }

    private var shown: FileContent? { document?.content ?? content }

    /// What a file that isn't text needs: its place on this Mac, Reveal in Finder, Copy Path.
    private var place: FilePlace {
        guard let url else { return FilePlace() }
        let local = store.isLocalRoot(root)
        return FilePlace(url: local ? url : nil, reveal: local ? { FileActions.reveal(url, root: root, store: store) } : nil,
                         copyPath: { FileActions.copyPath(url, root: root, store: store) })
    }

    /// The header's right end: a previewed file's panes, Show Changes for a changed file,
    /// Save while there is unsaved text, and everything else in one menu.
    @ViewBuilder private var actions: some View {
        if let document, let shown, case .split = FileViewerKind(shown) {
            PreviewSwitch(document: document, width: width, group: group, isFront: isFront).padding(.trailing, AtlasTheme.Space.s)
        }
        if let sessionID, let changesFileID {
            EditorHeaderButton(title: "Show Changes", symbol: "plusminus", help: "Show this file’s diff") {
                // The task's Changes at this file, in the details pane (a copy's: its task's, XP9).
                let task = store.taskCopies.task(of: sessionID)
                store.workspace.setSelectedFile(changesFileID, sessionID: sessionID)
                store.workspace.showChanges(task: task, record: sessionID)
                store.workspace.setDetailTab(.changes, sessionID: task)
                if store.workspace.state.selection != .session(task) { store.workspace.select(.session(task)) }
                else if !store.workspace.detailsVisible { store.workspace.toggleDetails() }
            }
        }
        if let document { DocumentSaveButton(document: document) }
        Menu {
            Button("Copy Path") { if let url { FileActions.copyPath(url, root: root, store: store) } }.disabled(url == nil)
            if !root.isReadOnly {
                Button("Copy Relative Path") { FileActions.copy(content?.path ?? shownPath) }
            }
            Divider()
            if store.isLocalRoot(root) {
                Button("Reveal in Finder") { if let url { FileActions.reveal(url, root: root, store: store) } }.disabled(url == nil)
            } else {
                Button("Open in Terminal") {
                    if let url { store.openTerminal(root: root, path: url.deletingLastPathComponent().path) }
                }.disabled(url == nil)
            }
            if !root.isReadOnly {
                Button("Reveal in Explorer") { if let fileID { store.workspace.revealInExplorer(root: root, fileID: fileID) } }
            }
            Divider()
            Group {
                Toggle("Wrap Long Lines", isOn: $wraps)
                Toggle("Minimap", isOn: $minimap)
                Toggle("Sticky Scroll", isOn: $sticky)
            }.disabled(shown.map(FileViewerKind.showsText) != true)
        } label: {
            EditorHeaderIcon(symbol: "ellipsis")
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("More actions").accessibilityLabel("More actions")
    }
}

/// A thin bar over the code: what the user must know or decide about the file.
struct EditorNotice<Actions: View>: View {
    let text: String
    let icon: String
    var tone: Color = AtlasTheme.amber
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
            Label(text, systemImage: icon).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(tone)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: AtlasTheme.Space.s) { actions() }.controlSize(.small).fixedSize()
        }
        .padding(.horizontal, AtlasTheme.Space.xl).padding(.vertical, AtlasTheme.Space.s)
        .background(AtlasTheme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
    }
}
extension EditorNotice where Actions == EmptyView {
    init(text: String, icon: String, tone: Color = AtlasTheme.amber) { self.init(text: text, icon: icon, tone: tone) { EmptyView() } }
}

/// The header's Save (⌘S): shown while the document has unsaved text.
private struct DocumentSaveButton: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @ObservedObject var document: DocumentModel

    var body: some View {
        if document.isDirty, !document.detached {
            EditorHeaderButton(title: "Save", symbol: "square.and.arrow.down",
                               help: document.writesAvailable ? "Save (⌘S)" : FileWriteText.unavailable) {
                Task { await store.workspace.workbench.save(document.key) }
            }
            .disabled(!document.canSave)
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
    let position: ScrollPlace
    let onPlace: (ScrollPlace) -> Void
    let place: FilePlace
    let group: Int
    @State private var confirmReload = false

    private var workbench: WorkbenchModel { store.workspace.workbench }
    private var isFront: Bool { workbench.state.focusedID == group }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            notices
            if let content = document.content {
                let viewer = FileViewerKind(content)
                if let viewer, viewer == .pdf || viewer == .picture {
                    DocumentWholeFileView(document: document, content: content, kind: viewer, place: place, group: group)
                } else if content.kind == .text, let buffer = document.buffer {
                    if case .split(let kind) = viewer {
                        DocumentSplitView(document: document, kind: kind, fontSize: fontSize, group: group, isFront: isFront) { moved in
                            editor(buffer) { onPlace($0); moved() }
                        }
                    } else { editor(buffer, onPlace: onPlace) }
                } else {
                    FileContentView(content: content, fontSize: fontSize, wraps: wraps, position: position.point, onScroll: { onPlace(ScrollPlace(point: $0)) },
                                    place: place)
                }
            } else if let error {
                EditorNotice(text: FilesText.error(error), icon: "exclamationmark.triangle", tone: AtlasTheme.failure)
                Spacer(minLength: AtlasTheme.Space.zero)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert(FileWriteText.reloadTitle, isPresented: $confirmReload) {
            Button("Discard and Reload", role: .destructive) { Task { await workbench.reload(document.key) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(FileWriteText.reloadDetail) }
    }

    private func editor(_ buffer: TextBuffer, onPlace: @escaping (ScrollPlace) -> Void) -> some View {
        FileTextEditor(document: document, buffer: buffer, generation: document.generation, editable: document.canEdit,
                       fontSize: fontSize, wraps: wraps, place: position, onPlace: onPlace, reveal: document.pendingReveal,
                       group: group, isFront: isFront, onFocus: { workbench.focus(group: group) })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var notices: some View {
        if document.detached {
            notice(FileWriteText.detached, icon: "trash", tone: AtlasTheme.muted)
        }
        if document.key.root.isReadOnly {
            notice(FileWriteText.outsideProjects, icon: "lock", tone: AtlasTheme.muted)
        }
        if let content = document.content, FileViewerKind.showsText(content) {
            if content.truncated {
                notice("\(FilesText.tooLargeText) \(FileWriteText.readOnlyTruncated)", icon: "lock")
            } else if content.lossy {
                notice("\(FilesText.lossy) \(FileWriteText.readOnlyLossy)", icon: "lock")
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
            notice(FileWriteText.saving, icon: "arrow.down.doc", tone: AtlasTheme.muted)
        case .checking:
            notice(FileWriteText.checking, icon: "magnifyingglass", tone: AtlasTheme.muted)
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
                                       @ViewBuilder actions: @escaping () -> Actions) -> some View {
        EditorNotice(text: text, icon: icon, tone: tone, actions: actions)
    }
}
