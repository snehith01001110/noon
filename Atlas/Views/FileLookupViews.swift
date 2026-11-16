import AtlasCore
import SwiftUI

// WB3: the map inspector's "Files (N)" and the Go to File panel (⌘P). Both read only
// their own models and act through closures, so neither observes the store.

/// What a file row does: open it in a document tab, reveal it in the Explorer, open
/// it in the user's editor, copy its full path.
struct FileLookupActions {
    let open: (FilesRoot, String) -> Void
    let reveal: (FilesRoot, String) -> Void
    /// "Open in <editor>"'s name.
    let editorName: String
    let openInEditor: (FilesRoot, String) -> Void
    let copyPath: (FilesRoot, String) -> Void
    var canOpenInEditor = true
    var openInTerminal: ((FilesRoot, String) -> Void)? = nil

    /// Open and Reveal through the workspace (a document tab, the Explorer); the editor
    /// and the path through the caller (they need the file's place on disk).
    @MainActor
    static func workspace(_ workspace: WorkspaceModel, editorName: String, openInEditor: @escaping (FilesRoot, String) -> Void,
                          copyPath: @escaping (FilesRoot, String) -> Void, canOpenInEditor: Bool = true,
                          openInTerminal: ((FilesRoot, String) -> Void)? = nil) -> FileLookupActions {
        FileLookupActions(
            open: { [weak workspace] root, fileID in
                if let raw = FilesNavigation.rawPath(fileID: fileID) { workspace?.showFile(root: root, path: raw) }
            },
            reveal: { [weak workspace] root, fileID in workspace?.revealInExplorer(root: root, fileID: fileID) },
            editorName: editorName, openInEditor: openInEditor, copyPath: copyPath, canOpenInEditor: canOpenInEditor, openInTerminal: openInTerminal)
    }
}

/// One file's row: its icon, its name, and its folder dimmed (the folder truncates
/// first, both in the middle), never wider than its column.
struct FileLookupRow: View {
    let name: String
    let folder: String
    var kind: FileEntry.Kind = .file
    var boldName = false
    var detail: String? = nil
    var selected = false

    var body: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            Image(systemName: FileIcon.symbol(name: name, kind: kind)).font(.system(size: AtlasTheme.TextSize.caption))
                .foregroundStyle(AtlasTheme.muted).frame(width: 14)
            Text(name).font(.system(size: AtlasTheme.TextSize.small, weight: boldName ? .semibold : .regular))
                .lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if !folder.isEmpty {
                Text(folder).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let detail {
                Text(detail).font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 140, alignment: .trailing)
            }
        }
        .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xxs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? AtlasTheme.selection : .clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
        .contentShape(Rectangle())
    }
}

/// "Files (N)" in a map system's inspector: its files a page (200) at a time from a
/// fresh listing, Load More for the next page. Shown while the inspector shows the
/// system (`show` when it appears, `hide` when it goes); never read again by itself.
struct EntityFilesSection: View {
    @ObservedObject var model: EntityFilesModel
    let projectID: String
    let publicationID: String
    let entityID: String
    /// The map's count, when it has one (source groups).
    let fileCount: UInt64?
    /// A sentence under the title (a source group of a full map).
    let note: String?
    let actions: FileLookupActions
    let show: () -> Void
    let hide: () -> Void

    private struct Key: Hashable { let projectID: String, publicationID: String, entityID: String }
    private var root: FilesRoot { .project(projectID) }
    private var listing: EntityFilesListing? {
        model.listing.flatMap { $0.matches(projectID: projectID, publicationID: publicationID, entityID: entityID) ? $0 : nil }
    }

    var body: some View {
        let listing = listing
        let count = listing?.count(fileCount: fileCount) ?? fileCount.map { Int(clamping: $0) }
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            Text(count.map { "Files (\($0))" } ?? "Files").font(.headline)
            if let note { Text(note).font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true) }
            if let listing {
                if !listing.files.isEmpty {
                    LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
                        ForEach(listing.files) { file in row(file) }
                    }
                }
                footer(listing, total: count)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: Key(projectID: projectID, publicationID: publicationID, entityID: entityID)) {
            show()
            // Held until the inspector leaves this system (or closes).
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            hide()
        }
    }

    private func row(_ file: ArchitectureEntityFile) -> some View {
        let parts = Self.split(file.path)
        return Button { actions.open(root, file.id) } label: {
            FileLookupRow(name: parts.name, folder: parts.folder, kind: file.kind)
        }
        .buttonStyle(.plain)
        .help(file.path)
        .contextMenu {
            Button("Open") { actions.open(root, file.id) }
            Button("Reveal in Explorer") { actions.reveal(root, file.id) }
            if actions.canOpenInEditor { Button("Open in \(actions.editorName)") { actions.openInEditor(root, file.id) } }
            if let open = actions.openInTerminal { Button("Open in Terminal") { open(root, file.id) } }
            Button("Copy Path") { actions.copyPath(root, file.id) }
        }
        .accessibilityLabel(parts.folder.isEmpty ? parts.name : "\(parts.name), in \(parts.folder)")
    }

    @ViewBuilder private func footer(_ listing: EntityFilesListing, total: Int?) -> some View {
        if let error = listing.error {
            Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.failure)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { model.retry() }.controlSize(.small)
        } else if listing.isLoading {
            HStack(spacing: AtlasTheme.Space.s) {
                ProgressView().controlSize(.small)
                Text(EntityFilesText.loading).font(.caption).foregroundStyle(AtlasTheme.muted)
            }
        } else if listing.isComplete, listing.files.isEmpty {
            Text(EntityFilesText.empty).font(.caption).foregroundStyle(AtlasTheme.muted)
        } else {
            HStack(spacing: AtlasTheme.Space.m) {
                Text(EntityFilesText.shown(listing.files.count, of: total)).font(.caption).foregroundStyle(AtlasTheme.muted)
                if listing.canLoadMore { Button("Load More") { model.loadMore() }.controlSize(.small) }
            }
            if listing.reachedLimit {
                Text(EntityFilesText.limit(listing.files.count)).font(.caption).foregroundStyle(AtlasTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func split(_ path: String) -> (name: String, folder: String) {
        guard let slash = path.lastIndex(of: "/") else { return (path, "") }
        return (String(path[path.index(after: slash)...]), String(path[..<slash]))
    }
}

/// A place Go to File searches: a project's checkout or a task's workspace.
struct GoToFileScope: Identifiable, Equatable {
    let root: FilesRoot
    let title: String
    var id: String { root.description }
}

/// Go to File (⌘P): a search field over the scope's files, best matches first (up to
/// 20), or the recently opened documents while it's empty. ↑/↓ move, Return opens a
/// tab, ⌘Return or ⌥Return reveals in the Explorer, Escape closes.
struct GoToFilePanel: View {
    @ObservedObject var model: GoToFileModel
    let scopes: [GoToFileScope]
    /// Opens (false) or reveals (true) the row; the caller closes the panel.
    let choose: (GoToFileList.Row, Bool) -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    private func title(_ root: FilesRoot?) -> String {
        guard let root else { return "No project" }
        return scopes.first { $0.root == root }?.title ?? "Unavailable"
    }

    var body: some View {
        let rows = model.rows
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            HStack(spacing: AtlasTheme.Space.m) {
                Text("Go to File").font(.headline)
                Spacer(minLength: 8)
                Menu {
                    Picker("Search in", selection: Binding(get: { model.root }, set: { if let root = $0 { model.setRoot(root) } })) {
                        ForEach(scopes) { scope in Text(scope.title).tag(Optional(scope.root)) }
                    }.pickerStyle(.inline)
                } label: { Text(title(model.root)).lineLimit(1).truncationMode(.middle) }
                    .menuStyle(.button).controlSize(.small).frame(maxWidth: 240)
                    .help("Where Go to File searches").accessibilityLabel("Search in").accessibilityValue(title(model.root))
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            TextField(GoToFileText.placeholder, text: Binding(get: { model.query }, set: { model.setQuery($0) }))
                .textFieldStyle(.roundedBorder).focused($focused)
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    model.choose(reveal: press.modifiers.contains(.command) || press.modifiers.contains(.option))
                    return .handled
                }
                .onSubmit { model.choose(reveal: false) }
                .disabled(model.root == nil && scopes.isEmpty)
            status(rows: rows)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                        ForEach(rows) { row in
                            Button { choose(row, false) } label: {
                                FileLookupRow(name: row.name, folder: row.folder, boldName: true,
                                              detail: row.root == model.root ? nil : title(row.root), selected: row.id == model.selectedID)
                                    .padding(.vertical, AtlasTheme.Space.xxs)
                                    // An older query's rows, narrowed to the new query, until its reply.
                                    .opacity(model.rowsAreStale ? 0.55 : 1)
                            }
                            .buttonStyle(.plain).id(row.id).help(row.path)
                            .accessibilityLabel(row.folder.isEmpty ? row.name : "\(row.name), in \(row.folder)")
                            .accessibilityAddTraits(row.id == model.selectedID ? .isSelected : [])
                        }
                    }
                }
                .onChange(of: model.selectedID) { _, value in if let value { proxy.scrollTo(value) } }
            }
            HStack(spacing: AtlasTheme.Space.m) {
                Text(GoToFileText.hint).font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                // ⌘Return as a key equivalent too, so it works whatever the field does with Return.
                Button("Reveal in Explorer") { model.choose(reveal: true) }
                    .keyboardShortcut(.return, modifiers: .command).controlSize(.small).disabled(rows.isEmpty)
            }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 580, height: 460).background(AtlasTheme.background)
        .onAppear { focused = true; model.onChoose = choose }
    }

    @ViewBuilder private func status(rows: [GoToFileList.Row]) -> some View {
        let query = model.query.trimmingCharacters(in: .whitespaces)
        Group {
            if let error = model.error, !query.isEmpty, !model.isSearching {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure)
            } else if query.isEmpty {
                Text(rows.isEmpty ? GoToFileText.noRecents : GoToFileText.recent).foregroundStyle(AtlasTheme.muted)
            } else if model.pendingChoice != nil {
                Text(GoToFileText.choosing).foregroundStyle(AtlasTheme.muted)
            } else if model.isSearching {
                Text(GoToFileText.searching).foregroundStyle(AtlasTheme.muted)
            } else if let result = model.result {
                Text(rows.isEmpty ? GoToFileText.noMatch(query)
                     : GoToFileText.summary(shown: rows.count, matched: result.matched, truncated: result.truncated, scanned: result.scanned))
                    .foregroundStyle(AtlasTheme.muted)
            } else {
                Text(" ")
            }
        }
        .font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }
}
