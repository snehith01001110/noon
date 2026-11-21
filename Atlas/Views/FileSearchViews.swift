import AppKit
import AtlasCore
import SwiftUI

// FF1: the sidebar's Search tab (Find in Files, ⇧⌘F), as VS Code's: a field with Match
// Case, Match Whole Word and Use Regular Expression, optional files to include and
// exclude, the project or task searched, then the results by file. A result opens
// its file in a tab with the match selected. ContentView fills in the scopes and
// what opening does; the rail observes only its model.

/// What a result row does: open a file at a match, show it in the Explorer, copy its path.
struct FileSearchActions {
    var open: (FilesRoot, FileSearchResult.File, FileSearchResult.Line?) -> Void
    var reveal: (FilesRoot, FileSearchResult.File) -> Void
    var copyPath: (FilesRoot, FileSearchResult.File) -> Void
}

struct FileSearchRail: View {
    @ObservedObject var model: FileSearchModel
    /// Where search can look: the projects, then tasks' workspaces (Go to File's list).
    let scopes: [GoToFileScope]
    /// The root's computer runs a task service that searches (`files_search_v1`).
    let available: Bool
    let actions: FileSearchActions
    @FocusState private var fieldFocused: Bool
    /// The result row last opened, by its row id.
    @State private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            RailHeader { headerButtons }
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                field
                if model.showsFilters {
                    filterField(FileSearchText.includePlaceholder, text: model.options.include, set: model.setInclude)
                    filterField(FileSearchText.excludePlaceholder, text: model.options.exclude, set: model.setExclude)
                }
                scopeMenu
                status
            }.padding(.horizontal, AtlasTheme.Space.l)
            results
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: model.focusRequest, initial: true) { _, _ in fieldFocused = true }
    }

    @ViewBuilder private var headerButtons: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            railButton("line.3.horizontal.decrease", model.showsFilters ? "Hide files to include and exclude" : "Files to include and exclude",
                       on: model.showsFilters) { model.showsFilters.toggle() }
            railButton("arrow.clockwise", "Search again") { model.refresh() }
                .disabled(!model.options.isSearchable || model.root == nil)
            let allCollapsed = !(model.result?.files.isEmpty ?? true) && model.collapsed.count == model.result?.files.count
            railButton(allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
                       allCollapsed ? "Expand all" : "Collapse all") { allCollapsed ? model.expandAll() : model.collapseAll() }
                .disabled(model.result?.files.isEmpty ?? true)
            railButton("xmark.circle", "Clear the search") { model.clear(); fieldFocused = true }
                .disabled(model.options.text.isEmpty)
        }
    }

    private func railButton(_ symbol: String, _ help: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: AtlasTheme.TextSize.small))
                .foregroundStyle(on ? AtlasTheme.accent : AtlasTheme.muted)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private var field: some View {
        HStack(spacing: AtlasTheme.Space.xs) {
            TextField(FileSearchText.placeholder, text: Binding(get: { model.options.text }, set: model.setText))
                .textFieldStyle(.plain).font(.system(size: AtlasTheme.TextSize.body))
                .focused($fieldFocused)
                .onSubmit { model.refresh() }
                .accessibilityLabel("Search in files")
            SearchSwitch(label: "Aa", help: "Match Case", on: model.options.caseSensitive) { model.setCaseSensitive(!model.options.caseSensitive) }
            SearchSwitch(label: "ab", help: "Match Whole Word", on: model.options.wholeWord, underline: true) { model.setWholeWord(!model.options.wholeWord) }
            SearchSwitch(label: ".*", help: "Use Regular Expression", on: model.options.regex) { model.setRegex(!model.options.regex) }
        }
        .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xs)
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.control)
            .strokeBorder(fieldFocused ? AtlasTheme.accent : AtlasTheme.line, lineWidth: 1))
    }

    private func filterField(_ placeholder: String, text: String, set: @escaping (String) -> Void) -> some View {
        TextField(placeholder, text: Binding(get: { text }, set: set))
            .textFieldStyle(.plain).font(.system(size: AtlasTheme.TextSize.small))
            .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xs)
            .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            .accessibilityLabel(placeholder)
    }

    private var scopeTitle: String {
        model.root.flatMap { root in scopes.first { $0.root == root }?.title } ?? "Choose where to search"
    }

    private var scopeMenu: some View {
        Menu {
            ForEach(scopes, id: \.root) { scope in
                Button { model.setRoot(scope.root) } label: {
                    if scope.root == model.root { Label(scope.title, systemImage: "checkmark") } else { Text(scope.title) }
                }
            }
        } label: {
            Text(scopeTitle).font(.system(size: AtlasTheme.TextSize.caption)).lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(AtlasTheme.muted)
        .disabled(scopes.isEmpty)
        .help("Where to search").accessibilityLabel("Where to search").accessibilityValue(scopeTitle)
    }

    @ViewBuilder private var status: some View {
        if !available {
            note(model.root == nil && scopes.isEmpty ? FileSearchText.noRoot : FileSearchText.unavailable)
        } else if model.root == nil {
            note(FileSearchText.noRoot)
        } else {
            switch model.phase {
            case .idle:
                note(FileSearchText.hint)
            case .searching:
                HStack(spacing: AtlasTheme.Space.s) {
                    ProgressView().controlSize(.mini)
                    Text("Searching…").font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                }
            case .failed(let message):
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                    Text(message).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.failure)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("Retry") { model.refresh() }.font(.system(size: AtlasTheme.TextSize.caption)).buttonStyle(.plain)
                        .foregroundStyle(AtlasTheme.link)
                }
            case .done:
                if let result = model.result {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                        Text(FileSearchText.summary(result)).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                        if let stopped = FileSearchText.stopped(result) { note(stopped, color: AtlasTheme.amber) }
                        if let skipped = FileSearchText.skipped(result) { note(skipped) }
                    }
                }
            }
        }
    }

    private func note(_ text: String, color: Color = AtlasTheme.muted) -> some View {
        Text(text).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var results: some View {
        if let result = model.result, let root = model.resultRoot, !result.files.isEmpty {
            ScrollView {
                // One flat list of rows, each with its own id: lines of different files
                // share numbers, so nested lists would collide.
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
                    ForEach(SearchRow.rows(result, collapsed: model.collapsed)) { row in
                        switch row.kind {
                        case .file(let file, let open): fileRow(file, root: root, open: open)
                        case .line(let file, let line): lineRow(line, file: file, root: root)
                        case .more(let count):
                            Text(count == 1 ? "1 more match in this file" : "\(count.formatted()) more matches in this file")
                                .font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted)
                                .padding(.leading, AtlasTheme.Space.xxl + AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xxs)
                        }
                    }
                }
                .padding(.horizontal, AtlasTheme.Space.s).padding(.bottom, AtlasTheme.Space.m)
            }
            // Results being replaced read as such until the new ones come.
            .opacity(model.phase == .searching ? 0.55 : 1)
        } else {
            Spacer(minLength: 0)
        }
    }

    private func fileRow(_ file: FileSearchResult.File, root: FilesRoot, open: Bool) -> some View {
        let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
        let name = parts.last.map(String.init) ?? file.path
        let folder = parts.dropLast().joined(separator: "/")
        return Button { model.toggle(fileID: file.id) } label: {
            HStack(spacing: AtlasTheme.Space.s) {
                RowChevron(open: open)
                RowIcon(symbol: "doc.text", height: .compact)
                Text(name).font(.system(size: AtlasTheme.TextSize.small, weight: .medium)).foregroundStyle(AtlasTheme.text).lineLimit(1)
                if !folder.isEmpty {
                    Text(folder).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                        .lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: AtlasTheme.Space.xs)
                RowCount(count: file.lineCount)
            }
            .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.compact.minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(file.path)
        .accessibilityLabel("\(file.path), \(file.lineCount) matching lines")
        .accessibilityValue(open ? "expanded" : "collapsed")
        .contextMenu { fileMenu(file, root: root) }
    }

    @ViewBuilder private func fileMenu(_ file: FileSearchResult.File, root: FilesRoot) -> some View {
        Button("Open") { actions.open(root, file, nil) }
        Button("Reveal in Explorer") { actions.reveal(root, file) }
        Button("Copy Path") { actions.copyPath(root, file) }
    }

    private func lineRow(_ line: FileSearchResult.Line, file: FileSearchResult.File, root: FilesRoot) -> some View {
        let id = "\(file.id)|\(line.line)"
        return Button {
            selected = id
            actions.open(root, file, line)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                Text("\(line.line)").font(.system(size: AtlasTheme.TextSize.footnote, design: .monospaced))
                    .foregroundStyle(AtlasTheme.muted).frame(minWidth: 28, alignment: .trailing)
                Text(Self.preview(line)).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.leading, AtlasTheme.Space.l)
            .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.compact.minHeight, alignment: .leading)
            .background(selected == id ? AtlasTheme.selection : Color.clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(file.path):\(line.line)")
        .accessibilityLabel("Line \(line.line): \(line.preview)")
        .contextMenu { fileMenu(file, root: root) }
    }

    /// A line's preview with its matches marked (amber behind, as the editor's find).
    static func preview(_ line: FileSearchResult.Line) -> AttributedString {
        var text = AttributedString(line.preview)
        text.foregroundColor = AtlasTheme.text
        let utf16 = line.preview.utf16
        for range in line.previewMatches {
            guard let lower = utf16.index(utf16.startIndex, offsetBy: range.location, limitedBy: utf16.endIndex),
                  let upper = utf16.index(lower, offsetBy: range.length, limitedBy: utf16.endIndex),
                  let start = AttributedString.Index(lower, within: text), let end = AttributedString.Index(upper, within: text),
                  start < end else { continue }
            text[start..<end].backgroundColor = AtlasTheme.amber.opacity(0.35)
            text[start..<end].foregroundColor = AtlasTheme.text
        }
        return text
    }
}

/// A row of the results: a file, one of its lines, or how many more it has.
struct SearchRow: Identifiable {
    enum Kind {
        case file(FileSearchResult.File, open: Bool)
        case line(FileSearchResult.File, FileSearchResult.Line)
        case more(Int)
    }
    let id: String
    let kind: Kind
    static func rows(_ result: FileSearchResult, collapsed: Set<String>) -> [SearchRow] {
        var rows: [SearchRow] = []
        rows.reserveCapacity(result.files.count + result.shownLines)
        for file in result.files {
            let open = !collapsed.contains(file.id)
            rows.append(SearchRow(id: "f|\(file.id)", kind: .file(file, open: open)))
            guard open else { continue }
            for line in file.lines { rows.append(SearchRow(id: "l|\(file.id)|\(line.line)", kind: .line(file, line))) }
            if file.lineCount > file.lines.count {
                rows.append(SearchRow(id: "m|\(file.id)", kind: .more(file.lineCount - file.lines.count)))
            }
        }
        return rows
    }
}

/// One of the field's switches (Aa, ab, .*): lit while on.
private struct SearchSwitch: View {
    let label: String
    let help: String
    let on: Bool
    var underline = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold, design: .monospaced)).underline(underline)
                .foregroundStyle(on ? AtlasTheme.onAccent : AtlasTheme.muted)
                .frame(minWidth: 20, minHeight: 18)
                .background(on ? AtlasTheme.accent : Color.clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(help).accessibilityValue(on ? "on" : "off").accessibilityAddTraits(on ? .isSelected : [])
    }
}
