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
        VStack(spacing: 0) {
            DocumentTabBar(tabs: tabs, active: workbench.active, activate: workbench.activate, close: workbench.close,
                           closeOthers: workbench.closeOthers, reveal: store.inspections.filesAvailable ? { document in
                               if case .file(let root, let fileID) = document { store.workspace.revealInExplorer(root: root, fileID: fileID) }
                           } : nil)
            DocumentDeck(active: workbench.active) { hidden in
                // SP3: the map holds its size, camera and scene while the panes resize.
                WorkspaceCanvasView(collapsed: $collapsed, hidden: hidden).modifier(PaneResizeHold())
            } document: { root, fileID in
                DocumentView(root: root, fileID: fileID, files: store.files(for: root))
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
    /// A task by its agent's name, a project by its name.
    private func rootLabel(_ root: FilesRoot) -> String {
        switch root {
        case .session(let id): store.agent(id)?.displayName ?? "Task"
        case .project(let id): store.projects.first { $0.id.uuidString.lowercased() == id }?.name ?? "Project"
        }
    }
    private func tooltip(_ document: WorkbenchDocument) -> String {
        guard let root = document.root else { return "" }
        let path = document.displayPath ?? ""
        switch root {
        case .session(let id):
            let session = store.liveSessions.first { $0.id == id }
            let task = [store.agent(id)?.displayName, session?.headline].compactMap { $0 }.joined(separator: " · ")
            return "\(path)\nTask: \(task.isEmpty ? "a task" : task)"
        case .project:
            return "\(path)\nProject: \(rootLabel(root))"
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

    private var session: SessionRecord? { root.sessionID.flatMap { id in store.liveSessions.first { $0.id == id } } }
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
        switch root {
        case .session(let id): return store.liveSessions.first { $0.id == id }?.workspace
        case .project(let id): return store.projects.first { $0.id.uuidString.lowercased() == id }?.path
        }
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
        VStack(alignment: .leading, spacing: 8) {
            if let fileID {
                Text(content?.path ?? entryPath ?? FilesNavigation.rawPath(fileID: fileID).map { String(decoding: $0, as: UTF8.self) } ?? "")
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
                                       openTitle: "Open in \(primaryEditor.name)", open: { open(with: primaryEditor) })
                        .id(key)
                } else if let content {
                    let key = FilesKey(root: root, id: content.id)
                    FileContentView(content: content, fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                    position: files.scrollPosition(for: key), onScroll: { files.setScrollPosition($0, for: key) },
                                    openTitle: "Open in \(primaryEditor.name)", open: { open(with: primaryEditor) })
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
        .padding(12).background(AtlasTheme.background)
        .onAppear { editors = FileActions.launcher.candidates() }
    }

    private var primaryEditor: EditorOption { editors.first ?? EditorLauncher.defaultApp }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(editors) { option in
                    Button(option.name) { open(with: option) }
                }
            } label: {
                Label("Open in \(primaryEditor.name)", systemImage: "arrow.up.forward.app")
            } primaryAction: { open(with: primaryEditor) }
                .menuStyle(.button).controlSize(.small).fixedSize()
                .help("Open this file in \(primaryEditor.name); the arrow chooses another app")
            Button { if let url { FileActions.reveal(url) } } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }.controlSize(.small).help("Show this file in the Finder")
            Button { if let url { FileActions.copyPath(url) } } label: { Label("Copy Path", systemImage: "doc.on.doc") }
                .controlSize(.small).help("Copy this file’s full path")
            Button { if let fileID { store.workspace.revealInExplorer(root: root, fileID: fileID) } } label: {
                Label("Reveal in Explorer", systemImage: "sidebar.left")
            }.controlSize(.small).help("Show this file in the sidebar’s Explorer")
            Toggle(isOn: $wraps) { Label("Wrap", systemImage: "text.word.spacing") }
                .toggleStyle(.button).controlSize(.small).help(wraps ? "Don’t wrap long lines" : "Wrap long lines")
                .disabled((document?.content ?? content)?.kind != .text)
            if let document { DocumentSaveButton(document: document) }
            Spacer(minLength: 0)
            if let sessionID, let changesFileID {
                Button("Show Changes") {
                    // The task's Changes at this file, in the details pane.
                    store.workspace.setSelectedFile(changesFileID, sessionID: sessionID)
                    store.workspace.setDetailTab(.changes, sessionID: sessionID)
                    if store.workspace.state.selection != .session(sessionID) { store.workspace.select(.session(sessionID)) }
                    else if !store.workspace.detailsVisible { store.workspace.toggleDetails() }
                }.controlSize(.small).help("Show this file’s diff in Changes")
            }
        }
        .disabled(url == nil)
    }

    private func open(with option: EditorOption) {
        guard let url else { return }
        // At the editor's current line (ED1), where the editor can be told one.
        FileActions.open(url, with: option, store: store, line: document?.currentLine)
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
            .help(document.writesAvailable ? "Save this file (⌘S)" : FileWriteText.unavailable)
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
        VStack(alignment: .leading, spacing: 6) {
            notices
            if let content = document.content {
                if content.kind == .text, let buffer = document.buffer {
                    FileTextEditor(document: document, buffer: buffer, generation: document.generation, editable: document.canEdit,
                                   fontSize: fontSize, wraps: wraps, position: position, onScroll: onScroll)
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
                    Button("Keep Mine") { document.keepMine() }.help("Keep your text; saving it then asks whether to overwrite")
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
        VStack(alignment: .leading, spacing: 4) {
            Label(text, systemImage: icon).font(.caption).foregroundStyle(tone)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .lineLimit(4)
            HStack(spacing: 6) { actions() }.controlSize(.small)
        }
    }
}

/// What every "this file" control does (FV2's toolbar, FV3's Changes rows and File
/// mode): open it in an editor, remembering the choice, reveal it, copy its path.
@MainActor
enum FileActions {
    static var launcher: EditorLauncher { EditorLauncher { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } }
    /// The remembered editor, or the first one installed.
    static var primaryEditor: EditorOption { launcher.primary }

    /// Opens a file in an editor; at `line` (1-based) through the editor's own
    /// command-line tool where it has one (ED1, `EditorLauncher.invocation`), else plainly.
    static func open(_ url: URL, with option: EditorOption, store: AtlasStore, line: Int? = nil) {
        launcher.remember(option)
        if case .command(let tool, let arguments) = EditorLauncher.invocation(for: option, path: url.path, line: line) {
            let process = Process()
            process.executableURL = tool
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            // The tool failing opens the file plainly instead.
            process.terminationHandler = { finished in
                guard finished.terminationStatus != 0 else { return }
                Task { @MainActor in openPlainly(url, with: option, store: store) }
            }
            do { try process.run(); return } catch {}
        }
        openPlainly(url, with: option, store: store)
    }
    private static func openPlainly(_ url: URL, with option: EditorOption, store: AtlasStore) {
        if let application = option.applicationURL {
            NSWorkspace.shared.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                let message = "Couldn’t open \(url.lastPathComponent) in \(option.name): \(error.localizedDescription)"
                Task { @MainActor in store.runtimeError = message }
            }
        } else if !NSWorkspace.shared.open(url) {
            store.runtimeError = "No app is set to open \(url.lastPathComponent). Choose an app from Open in."
        }
    }
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    static func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.path, forType: .string)
    }
}
