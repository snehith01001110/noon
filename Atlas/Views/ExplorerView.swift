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
    /// "Project · name" or "Task · its name".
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
    /// A row came on screen or left it (`WorkspaceModel.explorerRowShown`).
    var rowShown: (FilesRoot, String, Bool) -> Void = { _, _, _ in }
    var canRevealInFinder: (FilesRoot) -> Bool = { _ in true }
    var openInTerminal: ((FilesRoot, FileEntry) -> Void)? = nil

    /// What an arrow key or Return does: the arrows only move the cursor and the
    /// selected row (opening nothing); Return opens a file or toggles a folder (as a
    /// click). Returns the new cursor, and the row to scroll to.
    @MainActor
    func perform(_ action: FileTreeKeyboard.Action, toggle: (FilesRoot, FileTreeRow) -> Void) -> (cursor: (root: FilesRoot, id: String)?, scrollTo: String?) {
        switch action {
        case .move(let root, let row):
            select(root, row.id)
            return ((root, row.id), FileTreeView<EmptyView>.rowID(root, row.id))
        case .setExpanded(let root, let id, let expanded):
            setExpanded(root, id, expanded)
            return (nil, nil)
        case .cursor(let root, let id):
            select(root, id)
            return ((root, id), FileTreeView<EmptyView>.rowID(root, id))
        case .activate(let root, let row):
            if row.entry.isDirectory { toggle(root, row); return ((root, row.id), nil) }
            open(root, row.entry)
            return ((root, row.id), nil)
        }
    }
}

/// The Explorer: a filter for loaded files, then the sections in one scroll view, so
/// any number of sections stays inside the sidebar. Each section's header opens and
/// closes it and has its menu (Show Ignored Files, Refresh, Collapse All).
struct ExplorerView: View {
    let sections: [ExplorerSectionItem]
    let showsIgnored: Bool
    /// A Reveal in Explorer not yet scrolled to: a file's row (or, without a file, its
    /// section's header), with a serial so the same target scrolls again; or the file in
    /// front, followed.
    let reveal: WorkspaceModel.ExplorerReveal?
    let actions: ExplorerActions
    /// The reveal was taken (so showing the Explorer again doesn't scroll back to it).
    var revealHandled: (Int) -> Void = { _ in }
    @State private var filter = ""
    @State private var cursor: (root: FilesRoot, id: String)?
    @State private var pendingReveal: WorkspaceModel.ExplorerReveal?
    /// The rows on screen: a followed file among them doesn't move the list to the middle.
    @State private var shownRows = ShownRows()
    private final class ShownRows { var ids: Set<String> = [] }
    @FocusState private var focused: Bool

    /// Every open section's rows, in order: what the arrow keys walk.
    private var keyboardRows: [FileTreeKeyboard.Row] {
        sections.filter { $0.open && $0.state == .tree }.flatMap { section in
            FileTreeView<EmptyView>.rows(section.files, expanded: section.expanded, filter: filter, statuses: section.statuses)
                .map { FileTreeKeyboard.Row(root: section.root, row: $0) }
        }
    }

    /// Where a reveal stands: its row (or header) is listed; it's still coming (the
    /// folders above it aren't listed yet); or it won't come (the section isn't shown,
    /// or the file's folder is listed without it: an ignored file, a listing cut short,
    /// the filter), so nothing waits for it any more.
    enum RevealOutcome: Equatable { case waiting, present(String), missing }
    static func revealOutcome(_ sections: [ExplorerSectionItem], filter: String, root: FilesRoot, fileID: String?) -> RevealOutcome {
        guard let section = sections.first(where: { $0.root == root }) else { return .missing }
        guard let fileID else { return .present(ExplorerSectionItem.headerID(root)) }
        // At launch the task service can still be on its way.
        if section.open, section.state == .unavailable { return .waiting }
        guard section.open, section.state == .tree else { return .missing }
        let rows = FileTreeView<EmptyView>.rows(section.files, expanded: section.expanded, filter: filter, statuses: section.statuses)
        if rows.contains(where: { $0.id == fileID }) { return .present(FileTreeView<EmptyView>.rowID(root, fileID)) }
        let listings = section.files.listings
        let folders = [""] + FilesNavigation.parentDirIDs(of: fileID)
        // Every folder above it listed (or failed): it isn't coming.
        let settled = folders.allSatisfy { listings[$0] != nil || section.files.listingErrors[$0] != nil }
        return settled ? .missing : .waiting
    }
    private var pendingOutcome: RevealOutcome {
        guard let pendingReveal else { return .waiting }
        return Self.revealOutcome(sections, filter: filter, root: pendingReveal.root, fileID: pendingReveal.fileID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            // The tab names the rail; the header row says only that ignored files show.
            if showsIgnored {
                RailHeader {
                    Text("Ignored files shown").font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                }.padding(.bottom, AtlasTheme.Space.s)
            }
            TextField("Filter", text: $filter)
                .textFieldStyle(.roundedBorder).controlSize(.small).font(.system(size: AtlasTheme.TextSize.caption))
                .padding(.horizontal, AtlasTheme.Space.l).padding(.top, showsIgnored ? 0 : AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.s)
                .accessibilityLabel("Filter files by name")
            Rectangle().fill(AtlasTheme.line).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.hairline) {
                        if sections.isEmpty {
                            EmptyState(title: FilesText.explorerNoSections, compact: true)
                        }
                        ForEach(sections) { section in
                            header(section)
                            if section.open { content(section) }
                        }
                    }.padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.s)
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
                    pendingReveal = reveal
                    settleReveal(pendingOutcome, proxy)
                }
                // The revealed row appears once its folders are listed, or never.
                .onChange(of: pendingReveal == nil ? .waiting : pendingOutcome) { _, outcome in settleReveal(outcome, proxy) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    private func settleReveal(_ outcome: RevealOutcome, _ proxy: ScrollViewProxy) {
        switch outcome {
        case .waiting: return
        case .missing: pendingReveal = nil
        case .present(let target):
            // The arrow keys go on from the row shown.
            if let pendingReveal, let id = pendingReveal.fileID { cursor = (pendingReveal.root, id) }
            let inSight = pendingReveal?.follows == true && shownRows.ids.contains(target)
            pendingReveal = nil
            withAnimation(nil) { proxy.scrollTo(target, anchor: inSight ? nil : .center) }
        }
    }

    private func header(_ section: ExplorerSectionItem) -> some View {
        HStack(spacing: AtlasTheme.Space.s) {
            Button { actions.setOpen(section.root, !section.open) } label: {
                HStack(spacing: AtlasTheme.Space.s) {
                    RowChevron(open: section.open)
                    if let color = section.color {
                        Circle().fill(color).frame(width: 8, height: 8).frame(width: AtlasRowHeight.compact.iconWidth)
                    } else {
                        RowIcon(symbol: "folder", height: .compact)
                    }
                    Text(section.title).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold))
                        .foregroundStyle(AtlasTheme.text) // UI3: the dot carries the agent's colour
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.regular.minHeight, alignment: .leading)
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
                .accessibilityLabel("\(section.title) options").help("Options")
        }
        .padding(.leading, AtlasTheme.Space.xs).padding(.trailing, AtlasTheme.Space.s)
        .background(AtlasTheme.raised.opacity(0.35), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
        .padding(.top, AtlasTheme.Space.xs)
        .id(ExplorerSectionItem.headerID(section.root))
    }

    @ViewBuilder private func content(_ section: ExplorerSectionItem) -> some View {
        switch section.state {
        case .tree:
            FileTreeView(root: section.root, files: section.files, expanded: section.expanded, selected: section.selected,
                         statuses: section.statuses, filter: filter,
                         cursor: cursor?.root == section.root && focused ? cursor?.id : nil,
                         onOpen: { entry in cursor = (section.root, entry.id); actions.open(section.root, entry) },
                         onToggle: { row in toggle(section.root, row) },
                         onShown: { id, shown in
                             let row = FileTreeView<EmptyView>.rowID(section.root, id)
                             if shown { shownRows.ids.insert(row) } else { shownRows.ids.remove(row) }
                             actions.rowShown(section.root, id, shown)
                         }) { entry in
                if !entry.isDirectory { Button("Open") { actions.open(section.root, entry) } }
                if actions.canRevealInFinder(section.root) { Button("Reveal in Finder") { actions.revealInFinder(section.root, entry) } }
                if let open = actions.openInTerminal { Button("Open in Terminal") { open(section.root, entry) } }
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
        let result = actions.perform(action, toggle: toggle)
        if let next = result.cursor { cursor = next }
        if let target = result.scrollTo { proxy.scrollTo(target) }
        return true
    }
}

/// The sidebar's tabs: Projects | Agents | Explorer (WB2). Titles with icons when they
/// fit the sidebar, icons alone when they don't (the narrowest sidebar is 200 pt).
struct NavigatorTabPicker: View {
    let tab: WorkspaceNavigatorTab
    /// Running agents, shown on the Agents tab so the count shows from the others too.
    let runningTasks: Int
    let select: @MainActor (WorkspaceNavigatorTab) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker(titles: true)
            picker(titles: false)
        }
    }

    private func picker(titles: Bool) -> some View {
        AtlasTabBar(tabs: [
            .init(value: WorkspaceNavigatorTab.projects, title: "Projects", symbol: "folder"),
            .init(value: .agents, title: runningTasks > 0 ? "Agents \(runningTasks)" : "Agents", symbol: "terminal"),
            .init(value: .explorer, title: "Explorer", symbol: "doc.on.doc"),
            .init(value: .search, title: "Search", symbol: "magnifyingglass"),
        ], selection: Binding(get: { tab }, set: select), label: "Sidebar", showsTitles: titles)
        .fixedSize()
    }
}

/// UI6: the one header the three sidebar rails share (Agents, Projects, Explorer): its
/// title, then trailing controls, at the same size, inset and height under the tab picker.
struct RailHeader<Trailing: View>: View {
    /// Empty: no title (the rail's tab already names it), the buttons kept at the right.
    var title: String = ""
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            if !title.isEmpty {
                Text(title).font(.system(size: AtlasTheme.TextSize.small, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 4)
            trailing()
        }.frame(minHeight: 28).padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.xxs)
    }
}
