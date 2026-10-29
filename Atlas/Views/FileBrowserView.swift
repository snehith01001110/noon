import AppKit
import AtlasCore
import SwiftUI

/// A Files tab (FV2; a project's, FV3): the folders of a task's workspace or a project's
/// checkout on the left, the open file on the right, read-only, with "Open in" an
/// editor. Folders load when expanded; shown folders and the open file refresh by
/// themselves, so an agent's edits appear.
struct FileBrowserView: View {
    @EnvironmentObject private var store: AtlasStore
    let root: FilesRoot
    @ObservedObject var files: FilesModel
    @State private var filter = ""
    /// The row the arrow keys move; clicking a row moves it too.
    @State private var cursor: String?
    @FocusState private var treeFocused: Bool
    @AppStorage("atlas.fileViewerWraps") private var wraps = false
    @State private var editors: [EditorOption] = []

    private var snapshot: FilesSnapshot { files.snapshot(root) }
    private var sessionID: String? { root.sessionID }
    private var session: SessionRecord? { sessionID.flatMap { id in store.liveSessions.first { $0.id == id } } }
    /// The folder on disk before the first listing names it.
    private var fallbackRootPath: String? {
        switch root {
        case .session: session?.workspace
        case .project(let id): store.projects.first { $0.id.uuidString.lowercased() == id }?.path
        }
    }
    private var expanded: Set<String> { store.workspace.state.expandedDirs(root) }
    private var selectedID: String? { store.workspace.state.selectedPath(root) }
    /// Status letters from the task's Changes (polled every 3 s for the selected task);
    /// a project's checkout has none.
    private var statuses: FileStatuses { sessionID.map { store.sessionReviews.snapshot(sessionID: $0).fileStatuses } ?? .empty }
    private var rows: [FileTreeRow] {
        FileTree.rows(listings: snapshot.loadedListings, expanded: expanded, filter: filter, statuses: statuses)
    }
    private var content: FileContent? {
        guard let content = snapshot.content, content.id == selectedID, snapshot.requestedFileID == selectedID else { return nil }
        return content
    }
    private var selectedEntry: FileEntry? { selectedID.flatMap { FileTree.entry($0, in: snapshot.loadedListings) } }
    private var selectedURL: URL? {
        guard let selectedID, let rootPath = snapshot.rootPath ?? fallbackRootPath else { return nil }
        return FilesNavigation.url(rootPath: rootPath, fileID: selectedID)
    }
    private var changesFileID: String? {
        guard let sessionID, let selectedID else { return nil }
        return FilesNavigation.changesFileID(for: selectedID, in: store.sessionReviews.snapshot(sessionID: sessionID).changes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if session?.state == .preparing {
                ProgressView("Setting up the workspace…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ViewThatFits(in: .horizontal) {
                    HSplitView {
                        tree.frame(minWidth: 210, idealWidth: 260, maxWidth: 340)
                        viewer.frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                    }.frame(minWidth: 660)
                    // Narrow: the tree above the file, like Changes.
                    VStack(alignment: .leading, spacing: 0) {
                        tree.frame(maxWidth: .infinity, minHeight: 60, idealHeight: 180, maxHeight: 200)
                            .fixedSize(horizontal: false, vertical: true)
                        Divider()
                        viewer.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .onAppear { editors = FileActions.launcher.candidates() }
    }

    // MARK: The tree

    private var tree: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Filter loaded files", text: $filter)
                .textFieldStyle(.roundedBorder).controlSize(.small).font(.system(size: 11))
                .padding(.horizontal, 8).padding(.vertical, 6)
                .accessibilityLabel("Filter files by name")
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        let rows = self.rows
                        ForEach(rows) { row in self.row(row) }
                        treeNotes(rowCount: rows.count)
                    }.padding(.horizontal, 4).padding(.bottom, 6)
                }
                .focusable()
                .focusEffectDisabled()
                .focused($treeFocused)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { press in
                    handleKey(press.key, proxy: proxy) ? .handled : .ignored
                }
            }
            Rectangle().fill(AtlasTheme.line).frame(height: 1)
            footer
        }
        .background(AtlasTheme.sidebar)
    }

    private func row(_ row: FileTreeRow) -> some View {
        let entry = row.entry
        let selected = entry.id == selectedID
        return Button { activate(row) } label: {
            HStack(spacing: 5) {
                if row.depth > 0 { Color.clear.frame(width: CGFloat(row.depth) * 12, height: 1) }
                Group {
                    if entry.isDirectory {
                        Image(systemName: row.expanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                    } else { Color.clear }
                }.frame(width: 9).foregroundStyle(AtlasTheme.muted)
                Image(systemName: icon(entry)).font(.system(size: 11))
                    .foregroundStyle(entry.isDirectory ? AtlasTheme.accent : AtlasTheme.muted).frame(width: 14)
                Text(row.showsPath ? entry.path : entry.name).font(.system(size: 11, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let status = row.status {
                    Text(status).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AtlasTheme.statusColor(status))
                }
            }
            .opacity(entry.ignored ? 0.5 : 1)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(selected ? AtlasTheme.raised : (cursor == entry.id && treeFocused ? AtlasTheme.raised.opacity(0.5) : .clear),
                        in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).id(entry.id)
        .help(entry.path)
        .accessibilityLabel(accessibilityLabel(row))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func icon(_ entry: FileEntry) -> String {
        switch entry.kind {
        case .dir: "folder"
        case .symlink: "arrow.up.right.square"
        case .other: "questionmark.square.dashed"
        case .file:
            ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico"].contains((entry.name as NSString).pathExtension.lowercased())
                ? "photo" : "doc.text"
        }
    }

    private func accessibilityLabel(_ row: FileTreeRow) -> String {
        var parts = [row.showsPath ? row.entry.path : row.entry.name]
        if row.entry.isDirectory { parts.append(row.expanded ? "folder, expanded" : "folder") }
        if let status = row.status { parts.append("status \(status)") }
        if row.entry.ignored { parts.append("ignored") }
        return parts.joined(separator: ", ")
    }

    /// The empty folder, an unread folder's error, a cut-off listing.
    @ViewBuilder private func treeNotes(rowCount: Int) -> some View {
        let listings = snapshot.listings
        if let error = snapshot.listingErrors[""], listings[""] == nil {
            note(FilesText.error(error), color: AtlasTheme.amber, symbol: "exclamationmark.triangle")
        } else if listings[""] == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 20)
        } else if rowCount == 0 {
            note(filter.trimmingCharacters(in: .whitespaces).isEmpty ? FilesText.emptyFolder : "No loaded file matches “\(filter)”.",
                 color: AtlasTheme.muted, symbol: nil)
        }
        ForEach(snapshot.listingErrors.keys.filter { !$0.isEmpty }.sorted(), id: \.self) { dir in
            note("\(FileTree.entry(dir, in: snapshot.loadedListings)?.path ?? "A folder"): \(FilesText.error(snapshot.listingErrors[dir] ?? ""))",
                 color: AtlasTheme.amber, symbol: "exclamationmark.triangle")
        }
        ForEach(listings.keys.filter { listings[$0]?.listing.truncated == true }.sorted(), id: \.self) { dir in
            let count = listings[dir]?.listing.entries.count ?? 0
            let name = dir.isEmpty ? nil : FileTree.entry(dir, in: snapshot.loadedListings)?.path
            note((name.map { "\($0): " } ?? "") + FilesText.truncatedListing(count), color: AtlasTheme.muted, symbol: "info.circle")
        }
    }

    private func note(_ text: String, color: Color, symbol: String?) -> some View {
        Group {
            if let symbol { Label(text, systemImage: symbol) } else { Text(text) }
        }
        .font(.system(size: 11)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Menu {
                Toggle("Show Ignored Files", isOn: Binding(get: { files.showsIgnored }, set: { store.setShowsIgnoredFiles($0) }))
                Divider()
                Button("Refresh") { store.inspections.refreshFiles(root: root) }
                Button("Collapse All") { for dir in expanded { store.workspace.setDirectoryExpanded(dir, expanded: false, root: root) } }
                    .disabled(expanded.isEmpty)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("File list options").help("Show ignored files, refresh")
            if files.showsIgnored {
                Text("Ignored files shown").font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(AtlasTheme.muted)
        .padding(.horizontal, 8).frame(height: 26)
    }

    private func activate(_ row: FileTreeRow) {
        cursor = row.id
        if row.entry.isDirectory {
            if row.showsPath {
                // A filtered folder: show it in the tree.
                filter = ""
                for parent in FilesNavigation.parentDirIDs(of: row.id) { store.workspace.setDirectoryExpanded(parent, expanded: true, root: root) }
                store.workspace.setDirectoryExpanded(row.id, expanded: true, root: root)
            } else {
                store.workspace.setDirectoryExpanded(row.id, expanded: !row.expanded, root: root)
            }
        } else {
            store.workspace.setSelectedPath(row.id, root: root)
        }
    }

    /// Up and down move between rows (opening a file), right expands a folder, left
    /// collapses it or moves to its folder, Return opens or toggles.
    private func handleKey(_ key: KeyEquivalent, proxy: ScrollViewProxy) -> Bool {
        let rows = self.rows
        guard !rows.isEmpty else { return false }
        let index = rows.firstIndex { $0.id == (cursor ?? selectedID) }
        func move(to next: Int) {
            let row = rows[max(0, min(rows.count - 1, next))]
            cursor = row.id
            if !row.entry.isDirectory { store.workspace.setSelectedPath(row.id, root: root) }
            proxy.scrollTo(row.id)
        }
        switch key {
        case .downArrow: move(to: index.map { $0 + 1 } ?? 0)
        case .upArrow: move(to: index.map { $0 - 1 } ?? 0)
        case .rightArrow:
            guard let index, rows[index].entry.isDirectory, !rows[index].expanded else { return index != nil }
            store.workspace.setDirectoryExpanded(rows[index].id, expanded: true, root: root)
        case .leftArrow:
            guard let index else { return false }
            if rows[index].entry.isDirectory, rows[index].expanded {
                store.workspace.setDirectoryExpanded(rows[index].id, expanded: false, root: root)
            } else if let parent = FilesNavigation.parentDirIDs(of: rows[index].id).last, rows.contains(where: { $0.id == parent }) {
                cursor = parent; proxy.scrollTo(parent)
            }
        case .return:
            guard let index else { return false }
            activate(rows[index])
        default: return false
        }
        return true
    }

    // MARK: The viewer

    private var viewer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let selectedID {
                Text(content?.path ?? selectedEntry?.path ?? FilesNavigation.rawPath(fileID: selectedID).map { String(decoding: $0, as: UTF8.self) } ?? "")
                    .font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                toolbar
                if let content {
                    let key = FilesKey(root: root, id: content.id)
                    FileContentView(content: content, fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                    position: files.scrollPosition(for: key), onScroll: { files.setScrollPosition($0, for: key) },
                                    openTitle: "Open in \(primaryEditor.name)", open: { open(with: primaryEditor) })
                        .id(key)
                } else if let error = snapshot.contentError, snapshot.requestedFileID == selectedID {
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
            Button { if let selectedURL { FileActions.reveal(selectedURL) } } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }.controlSize(.small).help("Show this file in the Finder")
            Button { if let selectedURL { FileActions.copyPath(selectedURL) } } label: { Label("Copy Path", systemImage: "doc.on.doc") }
                .controlSize(.small).help("Copy this file’s full path")
            Toggle(isOn: $wraps) { Label("Wrap", systemImage: "text.word.spacing") }
                .toggleStyle(.button).controlSize(.small).help(wraps ? "Don’t wrap long lines" : "Wrap long lines")
                .disabled(content?.kind != .text)
            Spacer(minLength: 0)
            if let sessionID, let changesFileID {
                Button("Show Changes") {
                    store.workspace.setSelectedFile(changesFileID, sessionID: sessionID)
                    store.workspace.setDetailTab(.changes, sessionID: sessionID)
                }.controlSize(.small).help("Show this file’s diff in Changes")
            }
        }
        .labelStyle(.titleAndIcon)
        .disabled(selectedURL == nil)
    }

    private func open(with option: EditorOption) {
        guard let url = selectedURL else { return }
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
