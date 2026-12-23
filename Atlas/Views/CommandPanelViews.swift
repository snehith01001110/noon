import AppKit
import AtlasCore
import SwiftUI

// KB3: the panels the shortcuts open: the command palette (⇧⌘P, F1), Go to Line (⌃G),
// Change Language (⌘K M), New File… and Save As… (⇧⌘S). Sheets, as Go to File is.

/// Presents them over the window, and does what else KB3 needs of it (one line in ContentView).
struct CommandPanelPresenter: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let store: AtlasStore
    @ObservedObject var panels: CommandPanels
    let zen: Bool
    let places: () -> (scope: [GoToFileScope], preferred: FilesRoot?)

    func body(content: Content) -> some View {
        content
            .sheet(item: $panels.panel, onDismiss: panels.closed) { panel in
                view(panel).atlasSheet()
            }
            // Zen Mode puts the terminal panel away, and brings it back.
            .onChange(of: zen) { _, zen in store.terminalPanel.setAside(zen) }
            .onAppear {
                panels.places = places
                panels.openShortcuts = { [openWindow] in openWindow(id: KeyboardShortcutsView.windowID) }
                panels.openSettings = { [openSettings] in openSettings() }
                panels.openHelp = { [openWindow] in HelpModel.shared.show(document: "NOON_HELP"); openWindow(id: HelpModel.windowID) }
            }
    }

    private static func name(_ key: FilesKey) -> String {
        ((WorkbenchDocument.file(key.root, fileID: key.id).displayPath ?? "") as NSString).lastPathComponent
    }

    /// Its file's tab closed under it (the task or project was removed): the panel goes too.
    private var gone: some View { Color.clear.frame(width: 1, height: 1).onAppear { panels.close() } }

    @ViewBuilder private func view(_ panel: CommandPanels.Panel) -> some View {
        switch panel {
        case .palette:
            CommandPalette(commands: store.paletteCommands(), choose: { binding in panels.close { store.runFromPalette(binding) } },
                           close: { panels.close() })
        case .symbols:
            SymbolListPanel(list: store.symbols.list, close: { panels.close() })
        case .goToLine(let key):
            if let model = store.workspace.workbench.existingDocument(key), let buffer = model.buffer {
                GoToLinePanel(name: Self.name(key), lineCount: buffer.lines.lineCount, current: model.currentLine ?? 1,
                              choose: { place in panels.close { store.go(to: place, in: key) } }, close: { panels.close() })
            } else { gone }
        case .language(let key):
            if let model = store.workspace.workbench.existingDocument(key) {
                LanguagePanel(name: Self.name(key), chosen: model.chosenLanguage, current: model.buffer?.language ?? .plainText,
                              choose: { language in panels.close { model.choose(language); store.focusActiveText() } }, close: { panels.close() })
            } else { gone }
        case .newFile(let new):
            NewFilePanel(new: new, scopes: places().scope, make: { path, root in await store.make(new, at: path, in: root) },
                         close: { panels.close() })
        }
    }
}

/// A search field over a list: ↑ and ↓ move, Return chooses, Esc closes.
struct PickPanel<Row: Identifiable, Label: View>: View {
    let title: String
    let placeholder: String
    let none: (String) -> String
    let matches: (String) -> [Row]
    let choose: (Row) -> Void
    let close: () -> Void
    /// Selected at first, when it is in the list (which may come later).
    var initial: Row.ID? = nil
    /// Rows found as you type: told each change.
    var typed: (String) -> Void = { _ in }
    /// Rows for what is typed are on their way; Return then takes the first of them.
    var isWaiting = false
    var chooseWhenFound: () -> Void = {}
    /// Said below the rows.
    var footer: String? = nil
    @ViewBuilder let label: (Row) -> Label
    @State private var query = ""
    @State private var selected: Row.ID?
    @FocusState private var focused: Bool

    var body: some View {
        let rows = matches(query)
        let current = rows.first { $0.id == selected } ?? rows.first
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            HStack(spacing: AtlasTheme.Space.m) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            TextField(placeholder, text: $query)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onKeyPress(.downArrow) { move(1, rows, current); return .handled }
                .onKeyPress(.upArrow) { move(-1, rows, current); return .handled }
                .onSubmit { if isWaiting, selected == nil { chooseWhenFound() } else if let current { choose(current) } }
                .onChange(of: query) { _, text in selected = nil; typed(text) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                        ForEach(rows) { row in
                            Button { choose(row) } label: {
                                label(row).font(.system(size: AtlasTheme.TextSize.small))
                                    .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xs)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(row.id == current?.id ? AtlasTheme.selection : .clear,
                                                in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(row.id)
                            .accessibilityAddTraits(row.id == current?.id ? .isSelected : [])
                        }
                        if rows.isEmpty { Text(none(query)).font(.caption).foregroundStyle(AtlasTheme.muted) }
                    }
                }
                .onChange(of: selected) { _, value in if let value { proxy.scrollTo(value) } }
                .onChange(of: initial, initial: true) { _, initial in
                    if let initial, query.isEmpty { selected = initial; proxy.scrollTo(initial, anchor: .center) }
                }
            }
            if let footer { Text(footer).font(.caption).foregroundStyle(AtlasTheme.muted) }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 560, height: 420).background(AtlasTheme.background)
        .onAppear { focused = true }
    }
    private func move(_ step: Int, _ rows: [Row], _ current: Row?) {
        guard let current, let index = rows.firstIndex(where: { $0.id == current.id }) else { return }
        selected = rows[min(max(0, index + step), rows.count - 1)].id
    }
}

/// ⇧⌘P: every command that can run now, the last used first, with its keys.
struct CommandPalette: View {
    struct Command: Identifiable {
        let binding: KeyBinding
        var id: String { binding.command.rawValue }
    }
    let commands: [KeyBinding]
    let choose: (KeyBinding) -> Void
    let close: () -> Void

    var body: some View {
        let all = commands.map { Command(binding: $0) }
        PickPanel(title: "Command Palette", placeholder: "Search commands", none: { "No command matches “\($0)”." },
                  matches: { PickFilter.matches($0, in: all) { $0.binding.title } }, choose: { choose($0.binding) }, close: close) { row in
            HStack(spacing: AtlasTheme.Space.m) {
                Text(row.binding.title).lineLimit(1)
                Spacer(minLength: AtlasTheme.Space.m)
                if let shown = row.binding.shown { KeyCaps(text: shown.description) }
            }
        }
    }
}

/// A shortcut's keys, dimmed.
struct KeyCaps: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1).fixedSize()
    }
}

/// ⌘K M: how a file's text is coloured and commented, until its tab closes.
struct LanguagePanel: View {
    struct Choice: Identifiable {
        /// Nil: by the file's name.
        let language: FileLanguage?
        var id: String { language?.rawValue ?? "" }
        var title: String { language?.title ?? "By the File’s Name" }
    }
    let name: String
    let chosen: FileLanguage?
    let current: FileLanguage
    let choose: (FileLanguage?) -> Void
    let close: () -> Void
    static let choices = [Choice(language: nil)] + FileLanguage.allCases.filter { $0 != .image }.sorted { $0.title < $1.title }.map { Choice(language: $0) }

    var body: some View {
        PickPanel(title: "Language of \(name)", placeholder: "Search languages", none: { "No language matches “\($0)”." },
                  matches: { PickFilter.matches($0, in: Self.choices) { $0.title } }, choose: { choose($0.language) }, close: close,
                  initial: current.rawValue) { choice in
            HStack(spacing: AtlasTheme.Space.m) {
                Text(choice.title).lineLimit(1)
                Spacer(minLength: AtlasTheme.Space.m)
                if choice.language == current { Text("Current").font(.caption).foregroundStyle(AtlasTheme.muted) }
                else if choice.language?.highlightName == nil, choice.language != nil, choice.language != .plainText {
                    Text("No colours").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
    }
}

/// ⌃G: "12", or "12:5" for a column.
struct GoToLinePanel: View {
    let name: String
    let lineCount: Int
    let current: Int
    let choose: (LineAndColumn) -> Void
    let close: () -> Void
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        let place = LineAndColumn(typed, lineCount: lineCount)
        AtlasSheetLayout("Go to Line", subtitle: name) {
            TextField("Line, or line:column", text: $typed).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let place { choose(place) } }
            Text(typed.isEmpty || place != nil ? "Line \(current) of \(lineCount) now." : "Type a line’s number, such as 12 or 12:5.")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
        } buttons: {
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button("Go") { if let place { choose(place) } }.keyboardShortcut(.defaultAction).buttonStyle(.atlasProminent).disabled(place == nil)
        }
        .frame(width: 360).onAppear { focused = true }
    }
}

/// New File… and Save As…: a path in a project or a task's workspace.
struct NewFilePanel: View {
    let new: CommandPanels.NewFile
    let scopes: [GoToFileScope]
    /// Nil when the file was made.
    let make: (String, FilesRoot) async -> String?
    let close: () -> Void
    @State private var path = ""
    @State private var root: FilesRoot?
    @State private var problem: String?
    @State private var working = false
    @FocusState private var focused: Bool

    private var place: FilesRoot { root ?? new.root }
    private var isCopy: Bool { new.source != nil }
    var body: some View {
        AtlasSheetLayout(isCopy ? NewFileText.saveAsTitle : NewFileText.newTitle) {
            Picker("In", selection: Binding(get: { place }, set: { root = $0; problem = nil })) {
                ForEach(scopes) { Text($0.title).tag($0.root) }
                if !scopes.contains(where: { $0.root == place }) { Text("This file’s folder").tag(place) }
            }
            .disabled(working)
            TextField(NewFileText.placeholder, text: $path).textFieldStyle(.roundedBorder).focused($focused).disabled(working)
                .accessibilityLabel("Path").onSubmit(submit).onChange(of: path) { _, _ in problem = nil }
            Group {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure)
                } else {
                    Text(isCopy ? NewFileText.saveAsHint : NewFileText.hint).foregroundStyle(AtlasTheme.muted)
                }
            }
            .font(.caption).fixedSize(horizontal: false, vertical: true)
        } leading: {
            if working { ProgressView().controlSize(.small) }
        } buttons: {
            // The file being made can't be called back.
            Button("Cancel", action: close).keyboardShortcut(.cancelAction).disabled(working)
            Button(isCopy ? "Save" : "Create", action: submit).keyboardShortcut(.defaultAction).buttonStyle(.atlasProminent)
                .disabled(working || path.isEmpty)
        }
        .frame(width: 460)
        .onAppear { path = new.path; focused = true; DispatchQueue.main.async { selectName() } }
        .interactiveDismissDisabled(working)
    }
    /// The folder is kept and the name typed over, its extension too only when it's typed:
    /// a field that gets the keyboard selects everything.
    private func selectName() {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor, editor.string == path else { return }
        let text = path as NSString, name = text.lastPathComponent as NSString
        let start = path.hasSuffix("/") ? text.length : text.length - name.length
        editor.setSelectedRange(NSRange(location: start, length: path.hasSuffix("/") ? 0 : (name.deletingPathExtension as NSString).length))
    }
    private func submit() {
        guard !working else { return }
        if case .failure(let wrong) = NewFilePath.fileID(path) { problem = NewFilePath.text(wrong); return }
        working = true
        Task {
            let failed = await make(path, place)
            working = false
            if let failed { problem = failed; focused = true } else { close() }
        }
    }
}
