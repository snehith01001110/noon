import AppKit
import AtlasCore
import SwiftUI

// WB2: the sidebar's Explorer. Files and Git status without starting a task: a section
// per project checkout and per running (or selected) task's workspace, each a folder
// tree. Nothing here reads the store: ContentView's `explorerRail` fills it in.

/// One section as the Explorer draws it.
struct ExplorerSectionItem: Identifiable {
    enum State: Equatable {
        /// Its tree.
        case tree
        /// The task's workspace is still being set up.
        case preparing
        /// Open, but past the six sections read at once.
        case notRead
        /// The task service can't list files.
        case unavailable
    }
    let root: FilesRoot
    /// "Project · name" or "Task · Agent 2".
    let title: String
    /// The task's agent color; nil for a project.
    let color: Color?
    /// The project's folder or the task's first line.
    let help: String
    let open: Bool
    let state: State
    let files: FilesSnapshot
    let expanded: Set<String>
    let selected: String?
    let statuses: FileStatuses
    var id: FilesRoot { root }
    /// The section header's scroll identity.
    static func headerID(_ root: FilesRoot) -> String { "section|\(root.description)" }
}

/// What the Explorer's controls do.
struct ExplorerActions {
    var setOpen: (FilesRoot, Bool) -> Void
    var setExpanded: (FilesRoot, String, Bool) -> Void
    /// Marks a row selected (the arrow keys, a folder above).
    var select: (FilesRoot, String) -> Void
    /// Opens a file in a document tab (and selects it).
    var open: (FilesRoot, FileEntry) -> Void
    var refresh: (FilesRoot) -> Void
    var collapseAll: (FilesRoot) -> Void
    var setShowsIgnored: @MainActor (Bool) -> Void
    var revealInFinder: (FilesRoot, FileEntry) -> Void
    var copyPath: (FilesRoot, FileEntry) -> Void
}

/// The Explorer: a filter for loaded files, then the sections in one scroll view, so
/// any number of sections stays inside the sidebar. Each section's header opens and
/// closes it and has its menu (Show Ignored Files, Refresh, Collapse All).
struct ExplorerView: View {
    let sections: [ExplorerSectionItem]
    let showsIgnored: Bool
    /// A Reveal in Explorer not yet scrolled to: a row's or a header's identity, with a
    /// serial so the same target scrolls again.
    let reveal: (serial: Int, target: String)?
    let actions: ExplorerActions
    /// The reveal was taken (so showing the Explorer again doesn't scroll back to it).
    var revealHandled: (Int) -> Void = { _ in }
    @State private var filter = ""
    @State private var cursor: (root: FilesRoot, id: String)?
    @State private var pendingScroll: String?
    @FocusState private var focused: Bool

    /// Every open section's rows, in order: what the arrow keys walk.
    private var keyboardRows: [FileTreeKeyboard.Row] {
        sections.filter { $0.open && $0.state == .tree }.flatMap { section in
            FileTreeView<EmptyView>.rows(section.files, expanded: section.expanded, filter: filter, statuses: section.statuses)
                .map { FileTreeKeyboard.Row(root: section.root, row: $0) }
        }
    }
    private var scrollTargets: Set<String> {
        var ids = Set(sections.map { ExplorerSectionItem.headerID($0.root) })
        for item in keyboardRows { ids.insert(FileTreeView<EmptyView>.rowID(item.root, item.row.id)) }
        return ids
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Explorer").font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                if showsIgnored {
                    Text("Ignored shown").font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                }
            }.padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 6)
            TextField("Filter loaded files", text: $filter)
                .textFieldStyle(.roundedBorder).controlSize(.small).font(.system(size: 11))
                .padding(.horizontal, 12).padding(.bottom, 6)
                .accessibilityLabel("Filter loaded files by name")
            Rectangle().fill(AtlasTheme.line).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if sections.isEmpty {
                            FileTreeNote(text: FilesText.explorerNoSections, color: AtlasTheme.muted, symbol: nil).padding(.top, 8)
                        }
                        ForEach(sections) { section in
                            header(section)
                            if section.open { content(section) }
                        }
                    }.padding(.horizontal, 6).padding(.vertical, 6)
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { press in
                    handleKey(press.key, proxy: proxy) ? .handled : .ignored
                }
                .onChange(of: reveal?.serial, initial: true) { _, _ in
                    guard let reveal else { return }
                    revealHandled(reveal.serial)
                    pendingScroll = reveal.target
                    scrollIfPresent(proxy)
                }
                // The revealed row appears once its folders are listed.
                .onChange(of: pendingScroll.map { scrollTargets.contains($0) } ?? false) { _, present in
                    if present { scrollIfPresent(proxy) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    private func scrollIfPresent(_ proxy: ScrollViewProxy) {
        guard let target = pendingScroll, scrollTargets.contains(target) else { return }
        pendingScroll = nil
        withAnimation(nil) { proxy.scrollTo(target, anchor: .center) }
    }

    private func header(_ section: ExplorerSectionItem) -> some View {
        HStack(spacing: 6) {
            Button { actions.setOpen(section.root, !section.open) } label: {
                HStack(spacing: 6) {
                    Image(systemName: section.open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(AtlasTheme.muted).frame(width: 10)
                    if let color = section.color {
                        Circle().fill(color).frame(width: 8, height: 8)
                    } else {
                        Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).frame(width: 12)
                    }
                    Text(section.title).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(section.color ?? AtlasTheme.text)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(section.help)
            .accessibilityLabel(section.title)
            .accessibilityValue(section.open ? "expanded" : "collapsed")
            Menu {
                Toggle("Show Ignored Files", isOn: Binding(get: { showsIgnored }, set: actions.setShowsIgnored))
                Divider()
                Button("Refresh") { actions.refresh(section.root) }.disabled(!section.open || section.state != .tree)
                Button("Collapse All") { actions.collapseAll(section.root) }.disabled(section.expanded.isEmpty)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(AtlasTheme.muted)
                .accessibilityLabel("\(section.title) options").help("Show ignored files, refresh, collapse all")
        }
        .padding(.leading, 4).padding(.trailing, 6)
        .background(AtlasTheme.raised.opacity(0.35), in: RoundedRectangle(cornerRadius: 5))
        .padding(.top, 4)
        .id(ExplorerSectionItem.headerID(section.root))
    }

    @ViewBuilder private func content(_ section: ExplorerSectionItem) -> some View {
        switch section.state {
        case .tree:
            FileTreeView(root: section.root, files: section.files, expanded: section.expanded, selected: section.selected,
                         statuses: section.statuses, filter: filter,
                         cursor: cursor?.root == section.root && focused ? cursor?.id : nil,
                         onOpen: { entry in cursor = (section.root, entry.id); actions.open(section.root, entry) },
                         onToggle: { row in toggle(section.root, row) }) { entry in
                if !entry.isDirectory { Button("Open") { actions.open(section.root, entry) } }
                Button("Reveal in Finder") { actions.revealInFinder(section.root, entry) }
                Button("Copy Path") { actions.copyPath(section.root, entry) }
            }
        case .preparing:
            FileTreeNote(text: FilesText.explorerPreparing, color: AtlasTheme.muted, symbol: nil)
        case .notRead:
            FileTreeNote(text: FilesText.explorerReadLimit, color: AtlasTheme.muted, symbol: "info.circle")
        case .unavailable:
            FileTreeNote(text: FilesText.unavailable, color: AtlasTheme.muted, symbol: nil)
        }
    }

    private func toggle(_ root: FilesRoot, _ row: FileTreeRow) {
        cursor = (root, row.id)
        if row.showsPath {
            // A filtered folder: show it in the tree.
            filter = ""
            for parent in FilesNavigation.parentDirIDs(of: row.id) { actions.setExpanded(root, parent, true) }
            actions.setExpanded(root, row.id, true)
        } else {
            actions.setExpanded(root, row.id, !row.expanded)
        }
    }

    private func handleKey(_ key: KeyEquivalent, proxy: ScrollViewProxy) -> Bool {
        let rows = keyboardRows
        guard let action = FileTreeKeyboard.action(for: key, rows: rows, cursor: cursor) else { return false }
        switch action {
        case .move(let root, let row):
            cursor = (root, row.id)
            if row.entry.isDirectory { actions.select(root, row.id) } else { actions.open(root, row.entry) }
            proxy.scrollTo(FileTreeView<EmptyView>.rowID(root, row.id))
        case .setExpanded(let root, let id, let expanded):
            actions.setExpanded(root, id, expanded)
        case .cursor(let root, let id):
            cursor = (root, id); actions.select(root, id)
            proxy.scrollTo(FileTreeView<EmptyView>.rowID(root, id))
        case .activate(let root, let row):
            if row.entry.isDirectory { toggle(root, row) } else { cursor = (root, row.id); actions.open(root, row.entry) }
        }
        return true
    }
}

/// The sidebar's tabs: Projects | Tasks | Explorer (WB2). Titles with icons when they
/// fit the sidebar, icons alone when they don't (the narrowest sidebar is 200 pt).
struct NavigatorTabPicker: View {
    let tab: WorkspaceNavigatorTab
    /// Running tasks, shown on the Tasks tab so the count shows from the others too.
    let runningTasks: Int
    let select: @MainActor (WorkspaceNavigatorTab) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker(titles: true)
            picker(titles: false)
        }
        .accessibilityValue(runningTasks > 0 ? "\(runningTasks) running" : "")
    }

    private func picker(titles: Bool) -> some View {
        Picker("Sidebar", selection: Binding(get: { tab }, set: select)) {
            item("Projects", symbol: "folder", titles: titles).tag(WorkspaceNavigatorTab.projects)
            item(runningTasks > 0 ? "Tasks \(runningTasks)" : "Tasks", symbol: "terminal", titles: titles).tag(WorkspaceNavigatorTab.agents)
            item("Explorer", symbol: "doc.on.doc", titles: titles).tag(WorkspaceNavigatorTab.explorer)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    @ViewBuilder private func item(_ title: String, symbol: String, titles: Bool) -> some View {
        if titles { Text(title) } else { Image(systemName: symbol).help(title).accessibilityLabel(title) }
    }
}
