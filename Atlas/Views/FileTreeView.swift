import AppKit
import AtlasCore
import SwiftUI

/// One root's folder tree (split from FV2's Files tab; WB2's Explorer sections): a
/// task's workspace or a project's checkout. Folders load when expanded (the
/// coordinator lists them); a file opens in a document tab. Its body is the rows and
/// notes only, so a lazy stack around it builds only the rows on screen; the Explorer
/// supplies the scroll view and the keyboard (`FileTreeKeyboard`). Reads no store.
struct FileTreeView<RowMenu: View>: View {
    let root: FilesRoot
    /// The root's listings (`FilesModel.snapshot(root)`).
    let files: FilesSnapshot
    let expanded: Set<String>
    /// The selected row (the Explorer's, per root).
    let selected: String?
    /// Status letters from the task's Changes; empty for a project's checkout.
    var statuses: FileStatuses = .empty
    var filter: String = ""
    /// The row the arrow keys move, when the tree has the keyboard.
    var cursor: String? = nil
    /// A file's row was clicked (or Return pressed): open it in a document tab.
    let onOpen: (FileEntry) -> Void
    /// A folder's row was clicked: expand or collapse it.
    let onToggle: (FileTreeRow) -> Void
    /// A row came on screen (true) or left it (false): which folders get read again.
    var onShown: (String, Bool) -> Void = { _, _ in }
    /// A row's context menu (Open, Reveal in Finder, Copy Path).
    @ViewBuilder let menu: (FileEntry) -> RowMenu

    /// The rows to draw, as `FileTree.rows` builds them.
    static func rows(_ files: FilesSnapshot, expanded: Set<String>, filter: String, statuses: FileStatuses) -> [FileTreeRow] {
        FileTree.rows(listings: files.loadedListings, expanded: expanded, filter: filter, statuses: statuses)
    }
    /// A row's scroll identity, unique across roots.
    static func rowID(_ root: FilesRoot, _ entryID: String) -> String { "\(root.description)|\(entryID)" }

    var body: some View {
        let rows = Self.rows(files, expanded: expanded, filter: filter, statuses: statuses)
        ForEach(rows) { row in self.row(row) }
        notes(rowCount: rows.count)
    }

    private func row(_ row: FileTreeRow) -> some View {
        let entry = row.entry
        let isSelected = entry.id == selected
        return Button { if entry.isDirectory { onToggle(row) } else { onOpen(entry) } } label: {
            HStack(spacing: AtlasTheme.Space.xs) {
                // Deep folders indent at most 12 levels, so names keep room in a narrow sidebar.
                if row.depth > 0 { Color.clear.frame(width: CGFloat(min(row.depth, 12)) * 10, height: 1) }
                if entry.isDirectory { RowChevron(open: row.expanded) } else { Color.clear.frame(width: AtlasTheme.chevronWidth, height: 1) }
                FileTypeIcon(name: entry.name, kind: entry.kind)
                Text(row.showsPath ? entry.path : entry.name).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let status = row.status {
                    Text(status).font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AtlasTheme.statusColor(status)).fixedSize()
                }
            }
            .opacity(entry.ignored ? 0.5 : 1)
            .padding(.horizontal, AtlasTheme.Space.s)
            .frame(minHeight: AtlasRowHeight.compact.minHeight)
            .atlasRow(selected: isSelected, cursor: cursor == entry.id)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).id(Self.rowID(root, entry.id))
        .onAppear { onShown(entry.id, true) }
        .onDisappear { onShown(entry.id, false) }
        .help(entry.path)
        .contextMenu { menu(entry) }
        .accessibilityLabel(Self.accessibilityLabel(row))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func accessibilityLabel(_ row: FileTreeRow) -> String {
        var parts = [row.showsPath ? row.entry.path : row.entry.name]
        if row.entry.isDirectory { parts.append(row.expanded ? "folder, expanded" : "folder") }
        if let status = row.status { parts.append("status \(status)") }
        if row.entry.ignored { parts.append("ignored") }
        return parts.joined(separator: ", ")
    }

    /// The empty folder, an unread folder's error, a cut-off listing.
    @ViewBuilder private func notes(rowCount: Int) -> some View {
        let listings = files.listings
        if let error = files.listingErrors[""], listings[""] == nil {
            FileTreeNote(text: FilesText.error(error), color: AtlasTheme.failure, symbol: "exclamationmark.triangle")
        } else if listings[""] == nil {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, AtlasTheme.Space.m)
        } else if rowCount == 0 {
            let query = filter.trimmingCharacters(in: .whitespaces)
            EmptyState(title: query.isEmpty ? FilesText.emptyFolder : FilesText.explorerNoMatch(query), compact: true)
        }
        ForEach(files.listingErrors.keys.filter { !$0.isEmpty }.sorted(), id: \.self) { dir in
            FileTreeNote(text: "\(FileTree.entry(dir, in: files.loadedListings)?.path ?? "A folder"): \(FilesText.error(files.listingErrors[dir] ?? ""))",
                         color: AtlasTheme.amber, symbol: "exclamationmark.triangle")
        }
        ForEach(listings.keys.filter { listings[$0]?.listing.truncated == true }.sorted(), id: \.self) { dir in
            let count = listings[dir]?.listing.entries.count ?? 0
            let name = dir.isEmpty ? nil : FileTree.entry(dir, in: files.loadedListings)?.path
            FileTreeNote(text: (name.map { "\($0): " } ?? "") + FilesText.truncatedListing(count), color: AtlasTheme.muted, symbol: "info.circle")
        }
    }
}

/// A row's icon for a file or folder (the Explorer, Go to File, Search): a file's coloured
/// mark (ED5), else its kind's symbol.
struct FileTypeIcon: View {
    let name: String
    var kind: FileEntry.Kind = .file
    var height: AtlasRowHeight = .compact

    var body: some View {
        if kind == .file {
            FileMarkView(name: name, size: height.iconSize, width: height.iconWidth)
        } else {
            RowIcon(symbol: FileIcon.symbol(name: name, kind: kind), height: height, color: kind == .dir ? AtlasTheme.link : AtlasTheme.muted)
        }
    }
}

/// A file's plain symbol by its kind and name (the map and its cards; an inspector).
enum FileIcon {
    static func symbol(name: String, kind: FileEntry.Kind) -> String {
        switch kind {
        case .dir: "folder"
        case .symlink: "arrow.up.right.square"
        case .other: "questionmark.square.dashed"
        case .file:
            ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico"].contains((name as NSString).pathExtension.lowercased())
                ? "photo" : "doc.text"
        }
    }
}

/// A sentence under a tree: wraps, never wider than the sidebar.
struct FileTreeNote: View {
    let text: String
    let color: Color
    let symbol: String?
    var body: some View {
        Group {
            if let symbol { Label(text, systemImage: symbol) } else { Text(text) }
        }
        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
    }
}

/// The tree's keyboard (FV2's, now across the Explorer's open sections): up and down
/// move between rows (opening a file), right expands a folder, left collapses it or
/// moves to its folder, Return opens or toggles. Pure: it says what to do.
enum FileTreeKeyboard {
    struct Row: Equatable {
        let root: FilesRoot
        let row: FileTreeRow
    }
    enum Action: Equatable {
        /// Move the cursor here (opening it when it's a file).
        case move(FilesRoot, FileTreeRow)
        case setExpanded(FilesRoot, String, Bool)
        /// Move the cursor to a folder above (opening nothing).
        case cursor(FilesRoot, String)
        case activate(FilesRoot, FileTreeRow)
    }
    static func action(for key: KeyEquivalent, rows: [Row], cursor: (root: FilesRoot, id: String)?) -> Action? {
        guard !rows.isEmpty else { return nil }
        let index = cursor.flatMap { cursor in rows.firstIndex { $0.root == cursor.root && $0.row.id == cursor.id } }
        func at(_ next: Int) -> Action {
            let item = rows[max(0, min(rows.count - 1, next))]
            return .move(item.root, item.row)
        }
        switch key {
        case .downArrow: return at(index.map { $0 + 1 } ?? 0)
        case .upArrow: return at(index.map { $0 - 1 } ?? 0)
        case .rightArrow:
            guard let index, rows[index].row.entry.isDirectory, !rows[index].row.expanded else { return nil }
            return .setExpanded(rows[index].root, rows[index].row.id, true)
        case .leftArrow:
            guard let index else { return nil }
            let item = rows[index]
            if item.row.entry.isDirectory, item.row.expanded { return .setExpanded(item.root, item.row.id, false) }
            if let parent = FilesNavigation.parentDirIDs(of: item.row.id).last,
               rows.contains(where: { $0.root == item.root && $0.row.id == parent }) { return .cursor(item.root, parent) }
            return nil
        case .return:
            guard let index else { return nil }
            return .activate(rows[index].root, rows[index].row)
        default: return nil
        }
    }
}
