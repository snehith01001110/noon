import AppKit
import AtlasCore
import SwiftUI

/// The window's center (WB1): the document tabs over the map and the active file.
/// Focus Details still removes it (ContentView); Focus Map shows it.
struct WorkbenchDocumentArea: View {
    @EnvironmentObject private var store: AtlasStore
    @ObservedObject var workbench: WorkbenchModel
    @Binding var collapsed: Set<String>

    var body: some View {
        VStack(spacing: 0) {
            DocumentTabBar(tabs: tabs, active: workbench.active, activate: workbench.activate, close: workbench.close,
                           closeOthers: workbench.closeOthers, reveal: store.inspections.filesAvailable ? { document in
                               if case .file(let root, let fileID) = document { store.workspace.revealInExplorer(root: root, fileID: fileID) }
                           } : nil)
            DocumentDeck(active: workbench.active) { hidden in
                WorkspaceCanvasView(collapsed: $collapsed, hidden: hidden)
            } document: { root, fileID in
                DocumentView(root: root, fileID: fileID, files: store.workspaceFiles)
            }
        }
    }

    private var tabs: [DocumentTabItem] {
        let files = workbench.state.files
        let titles = WorkbenchTabTitles.titles(files, rootLabel: rootLabel)
        return files.map { document in
            DocumentTabItem(document: document, title: titles[document] ?? WorkbenchTabTitle(name: document.displayPath ?? "File"),
                            tooltip: tooltip(document))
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
    let root: FilesRoot
    let fileID: String
    @ObservedObject var files: FilesModel

    private var session: SessionRecord? { root.sessionID.flatMap { id in store.liveSessions.first { $0.id == id } } }
    private var record: DocumentContent { files.document(FilesKey(root: root, id: fileID)) }

    var body: some View {
        if session?.state == .preparing {
            ProgressView("Setting up the workspace…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            FileViewerPane(root: root, fileID: fileID, content: record.content?.id == fileID ? record.content : nil,
                           error: record.error, files: files)
        }
    }
}

/// A document's viewer (FV2's, now the document area's, WB1): the path line, the
/// toolbar and the file (or why it can't show).
struct FileViewerPane: View {
    @EnvironmentObject private var store: AtlasStore
    let root: FilesRoot
    let fileID: String?
    /// The file once read; nil while it loads.
    let content: FileContent?
    let error: String?
    /// The listed entry's path, while the content isn't read yet.
    var entryPath: String? = nil
    @ObservedObject var files: FilesModel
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
        return FilesNavigation.changesFileID(for: fileID, in: store.sessionReviews.snapshot(sessionID: sessionID).changes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let fileID {
                Text(content?.path ?? entryPath ?? FilesNavigation.rawPath(fileID: fileID).map { String(decoding: $0, as: UTF8.self) } ?? "")
                    .font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                // Icons only when the titles don't fit (a narrow center).
                ViewThatFits(in: .horizontal) {
                    toolbar.labelStyle(.titleAndIcon)
                    toolbar.labelStyle(.iconOnly)
                }
                if let content {
                    let key = FilesKey(root: root, id: content.id)
                    FileContentView(content: content, fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                    position: files.scrollPosition(for: key), onScroll: { files.setScrollPosition($0, for: key) },
                                    openTitle: "Open in \(primaryEditor.name)", open: { open(with: primaryEditor) })
                        .id(key)
                } else if let error {
                    Label(FilesText.error(error), systemImage: "exclamationmark.triangle").font(.caption)
                        .foregroundStyle(AtlasTheme.amber).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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
                .disabled(content?.kind != .text)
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
        FileActions.open(url, with: option, store: store)
        editors = FileActions.launcher.candidates()
    }
}

/// What every "this file" control does (FV2's toolbar, FV3's Changes rows and File
/// mode): open it in an editor, remembering the choice, reveal it, copy its path.
@MainActor
enum FileActions {
    static var launcher: EditorLauncher { EditorLauncher { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } }
    /// The remembered editor, or the first one installed.
    static var primaryEditor: EditorOption { launcher.primary }

    static func open(_ url: URL, with option: EditorOption, store: AtlasStore) {
        launcher.remember(option)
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
