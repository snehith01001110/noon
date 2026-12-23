import Foundation

// KB0: Noon's key bindings, in one table. The menus, the key router, the command
// palette and the Keyboard Shortcuts page read it, and tests hold it: no two commands
// share a key where both could apply. The keys follow VS Code's on macOS
// (KeyBindingsSheet.swift lists its sheet row by row) unless Noon's own meaning stays.

/// One key with its modifiers, written as the menus write it: "⇧⌘K", "⌥↓", "F12".
public struct KeyStroke: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
        /// In the order macOS writes them.
        static let symbols: [(Modifiers, Character)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    }
    public enum Key: Hashable, Sendable {
        /// The character the key types without modifiers, lowercase.
        case character(Character)
        case up, down, left, right, enter, tab, escape, space, home, end, pageUp, pageDown, delete, forwardDelete
        case function(Int)

        static let names: [(Key, String)] = [
            (.up, "↑"), (.down, "↓"), (.left, "←"), (.right, "→"), (.enter, "Return"), (.tab, "Tab"), (.escape, "Esc"),
            (.space, "Space"), (.home, "Home"), (.end, "End"), (.pageUp, "PageUp"), (.pageDown, "PageDown"),
            (.delete, "Delete"), (.forwardDelete, "Forward Delete"),
        ]
        var name: String {
            switch self {
            case .character(let character): character.uppercased()
            case .function(let number): "F\(number)"
            default: Self.names.first { $0.0 == self }?.1 ?? ""
            }
        }
    }
    public let key: Key
    public let modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = []) { self.key = key; self.modifiers = modifiers }

    /// Reads what `description` writes; nil for anything else.
    public init?(_ text: String) {
        var modifiers: Modifiers = []
        var rest = Substring(text)
        while rest.count > 1, let match = Modifiers.symbols.first(where: { $0.1 == rest.first }) {
            guard !modifiers.contains(match.0) else { return nil }
            modifiers.insert(match.0)
            rest = rest.dropFirst()
        }
        let name = String(rest)
        if let named = Key.names.first(where: { $0.1 == name }) {
            self.init(named.0, modifiers)
        } else if name.count > 1, name.first == "F", let number = Int(name.dropFirst()), (1...20).contains(number) {
            self.init(.function(number), modifiers)
        } else if name.count == 1, let character = name.lowercased().first {
            self.init(.character(character), modifiers)
        } else { return nil }
    }

    public var description: String {
        String(Modifiers.symbols.filter { modifiers.contains($0.0) }.map(\.1)) + key.name
    }
}

/// The keys of one shortcut, pressed one after another: "⌘S", or "⌘K ⌘C".
public struct KeyChord: Hashable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let presses: [KeyStroke]
    public init(_ presses: [KeyStroke]) { self.presses = presses }
    public init?(_ text: String) {
        let parts = text.split(separator: " ").map { KeyStroke(String($0)) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        presses = parts.compactMap { $0 }
    }
    /// The tables' own keys: a misspelled one is a programming error.
    public init(stringLiteral text: String) {
        guard let chord = KeyChord(text) else { preconditionFailure("Not a shortcut: \(text)") }
        self = chord
    }
    public var isSequence: Bool { presses.count > 1 }
    public var description: String { presses.map(\.description).joined(separator: " ") }
}

/// Where a shortcut applies.
public enum KeyContext: String, CaseIterable, Sendable {
    /// Anywhere in Noon's window. In a terminal, only keys a shell can't use (`KeyBindings.leavesTerminal`).
    case window
    /// While an open file's text has the keyboard.
    case file
    /// In a file's find bar.
    case find
    /// In the sidebar's Search tab.
    case search
    /// In a terminal.
    case terminal
}

/// What has the keyboard.
public enum KeyFocus: Equatable, Sendable {
    case file, find, search, terminal
    /// Another text field (the task box, a filter).
    case text
    /// The map, a list, a button.
    case other

    /// The contexts that apply, the most particular first.
    var contexts: [KeyContext] {
        switch self {
        case .file: [.file, .window]
        case .find: [.find, .window]
        case .search: [.search, .window]
        case .terminal: [.terminal, .window]
        case .text, .other: [.window]
        }
    }
}

/// Everything a shortcut can do.
public enum KeyCommand: String, CaseIterable, Sendable {
    // Projects and tasks.
    case addProject, newTask, nextTask, previousTask, taskTerminal, taskChanges, revealTask, attention, allAgents, projectRepository
    // Files.
    case goToFile, save, saveAll, closeTab, closeWindows, nextTab, previousTab, findInWorkspace, findInFiles, findInFile
    case replaceInFile, findNext, findPrevious, useSelectionForFind, selectAllMatches, replaceOne, replaceAll
    case findCase, findWord, findRegex, toggleSearchDetails, undoReplace, redoReplace
    case newFile, saveAs, reopenClosedTab, closeAllTabs, goBack, goForward, copyPath, revealInFinder, showExplorer, showSourceControl
    case goToLine, changeLanguage, goToSymbol, showSymbols, togglePreview, previewToSide
    // Groups of tabs.
    case splitEditor, previousGroup, nextGroup, moveTabLeft, moveTabRight, tabToPreviousGroup, tabToNextGroup, moveGroupLeft, moveGroupRight, toggleGroupLayout
    // A file's text.
    case copyLineDown, copyLineUp, moveLineDown, moveLineUp, deleteLine, insertLineBelow, insertLineAbove, indentLine, outdentLine
    case toggleLineComment, addLineComment, removeLineComment, toggleBlockComment, trimWhitespace
    case goToDefinition, peekDefinition, showReferences, definitionToSide
    case addCursorAbove, addCursorBelow, addCursorsAtLineEnds, undoCursorMove, addNextOccurrence, moveToNextOccurrence, selectOccurrences
    case boxUp, boxDown, boxLeft, boxRight, boxPageUp, boxPageDown
    case fold, unfold, toggleFold, foldWithin, unfoldWithin, foldAll, unfoldAll
    case foldLevel1, foldLevel2, foldLevel3, foldLevel4, foldLevel5, foldLevel6, foldLevel7
    case jumpToBracket, selectLine, expandSelection, shrinkSelection, lineStart, lineEnd, selectToLineStart, selectToLineEnd
    case scrollLineUp, scrollLineDown, scrollPageUp, scrollPageDown, toggleWrap, toggleTabFocus
    // The window.
    case toggleSidebar, toggleDetails, focusDetails, mapBack, biggerText, smallerText, toggleTerminal, newTerminal, settings, help
    case commandPalette, keyboardShortcuts, zenMode
    case focusMap, restoreWorkspace, resetLayout, fitMap, mapCoverage, openSystem, defaultTextSize, projectFiles
    // A terminal.
    case terminalLineUp, terminalLineDown, terminalTop, terminalBottom, clearTerminal
}

/// A view that runs shortcuts of its own while it has the keyboard (a file's text).
@MainActor
public protocol KeyCommandTarget: AnyObject {
    /// False when it doesn't do this command now: the event goes on as if unbound.
    func perform(_ command: KeyCommand) -> Bool
}

public struct KeyBinding: Equatable, Sendable {
    public let command: KeyCommand
    /// The command's name, as its menu item and the palette write it.
    public let title: String
    /// Where it applies.
    public let contexts: [KeyContext]
    /// The first is the one shown; the others do the same.
    public let chords: [KeyChord]
    /// A menu item holds the first key: the menu runs it (and says when it can't).
    public let inMenu: Bool

    init(_ command: KeyCommand, _ title: String, _ chords: [KeyChord], in contexts: KeyContext..., menu: Bool = false) {
        self.command = command; self.title = title; self.chords = chords; inMenu = menu
        self.contexts = contexts.isEmpty ? [.window] : contexts
    }
    public var shown: KeyChord? { chords.first }
    /// The menu item takes the shown key itself. Not a shifted sign: what ⇧ makes of it
    /// ("}" for ⇧⌘]) isn't what the item holds, and items missed it (WB1); the router runs those.
    public var menuTakesKey: Bool {
        guard inMenu, let press = shown?.presses.first else { return false }
        if case .character(let character) = press.key, press.modifiers.contains(.shift), !character.isLetter { return false }
        return true
    }
}

/// What a key press means.
public enum KeyMatch: Equatable, Sendable {
    case command(KeyBinding, KeyChord)
    /// The first key of a longer shortcut (⌘K).
    case prefix(KeyStroke)
    case none
}

public enum KeyBindings {
    public static let all: [KeyBinding] = [
        KeyBinding(.addProject, "Add Project…", ["⌘O"], menu: true),
        KeyBinding(.newTask, "New Task…", ["⌘N"], menu: true),
        KeyBinding(.nextTask, "Next Task", ["⌥⌘↓"], menu: true),
        KeyBinding(.previousTask, "Previous Task", ["⌥⌘↑"], menu: true),
        KeyBinding(.taskTerminal, "Task Terminal", ["⌘1"], menu: true),
        KeyBinding(.taskChanges, "Task Changes", ["⌘2"], menu: true),
        KeyBinding(.revealTask, "Reveal Task in Explorer", ["⌘3"], menu: true),
        KeyBinding(.attention, "Attention Inbox", ["⇧⌘I"], menu: true),
        KeyBinding(.allAgents, "All Agents…", ["⇧⌘A"], menu: true),
        KeyBinding(.projectRepository, "Project Repository", ["⇧⌘R"], menu: true),

        KeyBinding(.goToFile, "Go to File…", ["⌘P"], menu: true),
        KeyBinding(.save, "Save", ["⌘S"], menu: true),
        KeyBinding(.saveAll, "Save All", ["⌥⌘S"], menu: true),
        KeyBinding(.closeTab, "Close Tab", ["⌘W"], menu: true),
        KeyBinding(.closeWindows, "Close All", ["⌥⌘W"], menu: true),
        KeyBinding(.nextTab, "Show Next Tab", ["⇧⌘]", "⌃Tab"], menu: true),
        KeyBinding(.previousTab, "Show Previous Tab", ["⇧⌘[", "⌃⇧Tab"], menu: true),
        KeyBinding(.newFile, "New File…", [], menu: true),
        KeyBinding(.saveAs, "Save As…", ["⇧⌘S"], menu: true),
        KeyBinding(.reopenClosedTab, "Reopen Closed Tab", ["⇧⌘T"], menu: true),
        KeyBinding(.closeAllTabs, "Close All Tabs", ["⌘K ⌘W"]),
        // Not a menu's key: menus come before the terminal, whose ⌃- is the shell's.
        KeyBinding(.goBack, "Go Back", ["⌃-"]),
        KeyBinding(.goForward, "Go Forward", ["⌃⇧-"]),
        KeyBinding(.copyPath, "Copy Path of This File", ["⌘K P"]),
        KeyBinding(.revealInFinder, "Reveal This File in Finder", ["⌘K R"]),
        KeyBinding(.showExplorer, "Show Explorer", ["⇧⌘E"], menu: true),
        KeyBinding(.showSourceControl, "Show Changes or Repository", ["⌃⇧G"]),
        KeyBinding(.goToLine, "Go to Line…", ["⌃G"]),
        KeyBinding(.changeLanguage, "Change Language…", ["⌘K M"]),
        KeyBinding(.goToSymbol, "Go to Symbol in File…", ["⇧⌘O"], menu: true),
        KeyBinding(.showSymbols, "Go to Symbol in Project…", ["⌘T"], menu: true),
        // A Markdown or SVG file's page (PV1).
        KeyBinding(.togglePreview, "Preview or Source", ["⇧⌘V"]),
        KeyBinding(.previewToSide, "Preview to the Side", ["⌘K V"]),
        // The split editor (KB7).
        KeyBinding(.splitEditor, "Split Editor", ["⌘\\"], menu: true),
        KeyBinding(.toggleGroupLayout, "Editors Side by Side or Stacked", ["⌥⌘0"], menu: true),
        KeyBinding(.previousGroup, "Go to Previous Editor", ["⌘K ⌘←"]),
        KeyBinding(.nextGroup, "Go to Next Editor", ["⌘K ⌘→"]),
        KeyBinding(.moveTabLeft, "Move Tab Left", ["⌘K ⇧⌘←"]),
        KeyBinding(.moveTabRight, "Move Tab Right", ["⌘K ⇧⌘→"]),
        KeyBinding(.tabToPreviousGroup, "Move Tab to Previous Editor", ["⌃⌘←"]),
        KeyBinding(.tabToNextGroup, "Move Tab to Next Editor", ["⌃⌘→"]),
        KeyBinding(.moveGroupLeft, "Move Editor Left", ["⌘K ←"]),
        KeyBinding(.moveGroupRight, "Move Editor Right", ["⌘K →"]),
        KeyBinding(.findInWorkspace, "Find in Workspace…", ["⌘F"], menu: true),
        KeyBinding(.findInFiles, "Find in Files…", ["⇧⌘F"], menu: true),
        KeyBinding(.findInFile, "Find", ["⌘F"], in: .file, .find),
        KeyBinding(.replaceInFile, "Replace", ["⌥⌘F"], in: .file, .find),
        KeyBinding(.findNext, "Find Next", ["⌘G", "F3"], in: .file, .find),
        KeyBinding(.findPrevious, "Find Previous", ["⇧⌘G", "⇧F3"], in: .file, .find),
        KeyBinding(.useSelectionForFind, "Find with Selection", ["⌘E"], in: .file),
        KeyBinding(.selectAllMatches, "Select All Matches", ["⌥Return"], in: .file, .find),
        KeyBinding(.replaceOne, "Replace", ["⇧⌘1"], in: .file, .find),
        KeyBinding(.replaceAll, "Replace All", ["⌘Return"], in: .find),
        // In the bar right after replacing: the file's undo, not the field's.
        KeyBinding(.undoReplace, "Undo Replace", ["⌘Z"], in: .find),
        KeyBinding(.redoReplace, "Redo Replace", ["⇧⌘Z"], in: .find),
        KeyBinding(.findCase, "Match Case", ["⌥⌘C"], in: .file, .find, .search),
        KeyBinding(.findWord, "Match Whole Word", ["⌥⌘W"], in: .file, .find, .search),
        KeyBinding(.findRegex, "Use Regular Expression", ["⌥⌘R"], in: .file, .find, .search),
        KeyBinding(.toggleSearchDetails, "Files to Include and Exclude", ["⇧⌘J"], in: .search),
        // A file's text (KB1).
        KeyBinding(.moveLineDown, "Move Line Down", ["⌥↓"], in: .file),
        KeyBinding(.moveLineUp, "Move Line Up", ["⌥↑"], in: .file),
        KeyBinding(.copyLineDown, "Copy Line Down", ["⌥⇧↓"], in: .file),
        KeyBinding(.copyLineUp, "Copy Line Up", ["⌥⇧↑"], in: .file),
        KeyBinding(.deleteLine, "Delete Line", ["⇧⌘K"], in: .file),
        KeyBinding(.insertLineBelow, "Insert Line Below", ["⌘Return"], in: .file),
        KeyBinding(.insertLineAbove, "Insert Line Above", ["⇧⌘Return"], in: .file),
        KeyBinding(.indentLine, "Indent Line", ["⌘]"], in: .file),
        KeyBinding(.outdentLine, "Outdent Line", ["⌘["], in: .file),
        KeyBinding(.toggleLineComment, "Toggle Line Comment", ["⌘/"], in: .file),
        KeyBinding(.addLineComment, "Add Line Comment", ["⌘K ⌘C"], in: .file),
        KeyBinding(.removeLineComment, "Remove Line Comment", ["⌘K ⌘U"], in: .file),
        KeyBinding(.toggleBlockComment, "Toggle Block Comment", ["⌥⇧A"], in: .file),
        KeyBinding(.trimWhitespace, "Trim Trailing Whitespace", ["⌘K ⌘X"], in: .file),
        KeyBinding(.goToDefinition, "Go to Definition", ["F12"], in: .file),
        KeyBinding(.peekDefinition, "Peek Definition", ["⌥F12"], in: .file),
        KeyBinding(.showReferences, "Find References", ["⇧F12"], in: .file),
        KeyBinding(.definitionToSide, "Open Definition to the Side", ["⌘K F12"], in: .file),
        KeyBinding(.jumpToBracket, "Go to Matching Bracket", ["⇧⌘\\"], in: .file),
        KeyBinding(.selectLine, "Select Line", ["⌘L"], in: .file),
        KeyBinding(.expandSelection, "Expand Selection", ["⌃⇧⌘→"], in: .file),
        KeyBinding(.shrinkSelection, "Shrink Selection", ["⌃⇧⌘←"], in: .file),
        // Several cursors (KB5). ⌥⌘↑ and ⌥⌘↓ go to other tasks everywhere else.
        KeyBinding(.addCursorAbove, "Add Cursor Above", ["⌥⌘↑"], in: .file),
        KeyBinding(.addCursorBelow, "Add Cursor Below", ["⌥⌘↓"], in: .file),
        KeyBinding(.addCursorsAtLineEnds, "Add Cursors to Line Ends", ["⌥⇧I"], in: .file),
        KeyBinding(.undoCursorMove, "Undo Cursor Move", ["⌘U"], in: .file),
        KeyBinding(.addNextOccurrence, "Select Next Occurrence", ["⌘D"], in: .file, .find),
        KeyBinding(.moveToNextOccurrence, "Move Last Selection to Next Occurrence", ["⌘K ⌘D"], in: .file, .find),
        KeyBinding(.selectOccurrences, "Select All Occurrences", ["⇧⌘L", "⌘F2"], in: .file, .find),
        KeyBinding(.boxUp, "Box Selection Up", ["⌥⇧⌘↑"], in: .file),
        KeyBinding(.boxDown, "Box Selection Down", ["⌥⇧⌘↓"], in: .file),
        KeyBinding(.boxLeft, "Box Selection Left", ["⌥⇧⌘←"], in: .file),
        KeyBinding(.boxRight, "Box Selection Right", ["⌥⇧⌘→"], in: .file),
        KeyBinding(.boxPageUp, "Box Selection Page Up", ["⌥⇧⌘PageUp"], in: .file),
        KeyBinding(.boxPageDown, "Box Selection Page Down", ["⌥⇧⌘PageDown"], in: .file),
        KeyBinding(.fold, "Fold", ["⌥⌘["], in: .file),
        KeyBinding(.unfold, "Unfold", ["⌥⌘]"], in: .file),
        KeyBinding(.toggleFold, "Fold or Unfold", ["⌘K ⌘L"], in: .file),
        KeyBinding(.foldWithin, "Fold with Everything Inside", ["⌘K ⌘["], in: .file),
        KeyBinding(.unfoldWithin, "Unfold with Everything Inside", ["⌘K ⌘]"], in: .file),
        KeyBinding(.foldAll, "Fold All", ["⌘K ⌘0"], in: .file),
        KeyBinding(.unfoldAll, "Unfold All", ["⌘K ⌘J"], in: .file),
        KeyBinding(.foldLevel1, "Fold Level 1", ["⌘K ⌘1"], in: .file),
        KeyBinding(.foldLevel2, "Fold Level 2", ["⌘K ⌘2"], in: .file),
        KeyBinding(.foldLevel3, "Fold Level 3", ["⌘K ⌘3"], in: .file),
        KeyBinding(.foldLevel4, "Fold Level 4", ["⌘K ⌘4"], in: .file),
        KeyBinding(.foldLevel5, "Fold Level 5", ["⌘K ⌘5"], in: .file),
        KeyBinding(.foldLevel6, "Fold Level 6", ["⌘K ⌘6"], in: .file),
        KeyBinding(.foldLevel7, "Fold Level 7", ["⌘K ⌘7"], in: .file),
        KeyBinding(.lineStart, "Go to Start of Line", ["Home"], in: .file),
        KeyBinding(.lineEnd, "Go to End of Line", ["End"], in: .file),
        KeyBinding(.selectToLineStart, "Select to Start of Line", ["⇧Home"], in: .file),
        KeyBinding(.selectToLineEnd, "Select to End of Line", ["⇧End"], in: .file),
        KeyBinding(.scrollLineUp, "Scroll Line Up", ["⌃PageUp"], in: .file),
        KeyBinding(.scrollLineDown, "Scroll Line Down", ["⌃PageDown"], in: .file),
        KeyBinding(.scrollPageUp, "Scroll Page Up", ["⌘PageUp"], in: .file),
        KeyBinding(.scrollPageDown, "Scroll Page Down", ["⌘PageDown"], in: .file),
        KeyBinding(.toggleWrap, "Wrap Long Lines", ["⌥Z"], in: .file),
        KeyBinding(.toggleTabFocus, "Tab Moves Focus", ["⌃⇧M"], in: .file),

        KeyBinding(.toggleSidebar, "Show or Hide Project Navigator", ["⌘B", "⌘0"], menu: true),
        KeyBinding(.toggleDetails, "Show or Hide Details", ["⇧⌘W"], menu: true),
        KeyBinding(.focusDetails, "Focus Details", ["⇧⌘Return"], menu: true),
        KeyBinding(.mapBack, "Back on the Map", ["⌘["], menu: true),
        // ⌘+ as typed: ⇧⌘= on many keyboards, a key of its own or the keypad's on others.
        KeyBinding(.biggerText, "Bigger Text", ["⌘=", "⌘+", "⇧⌘="], menu: true),
        KeyBinding(.smallerText, "Smaller Text", ["⌘-"], menu: true),
        KeyBinding(.toggleTerminal, "Terminal", ["⌃`"], menu: true),
        KeyBinding(.newTerminal, "New Terminal", ["⌃⇧`"], menu: true),
        KeyBinding(.settings, "Settings…", ["⌘,"], menu: true),
        KeyBinding(.help, "Noon Help", ["⌘?"], menu: true),
        KeyBinding(.commandPalette, "Command Palette…", ["⇧⌘P", "F1"], menu: true),
        KeyBinding(.keyboardShortcuts, "Keyboard Shortcuts", ["⌘K ⌘S"]),
        KeyBinding(.zenMode, "Zen Mode", ["⌘K Z"]),
        KeyBinding(.focusMap, "Focus Map", [], menu: true),
        KeyBinding(.restoreWorkspace, "Restore Workspace", [], menu: true),
        KeyBinding(.resetLayout, "Reset Layout", [], menu: true),
        KeyBinding(.fitMap, "Fit Map", [], menu: true),
        KeyBinding(.mapCoverage, "Map Coverage", [], menu: true),
        KeyBinding(.openSystem, "Open Selected System", [], menu: true),
        KeyBinding(.defaultTextSize, "Default Text Size", [], menu: true),
        KeyBinding(.projectFiles, "Browse Project Files", [], menu: true),

        // A terminal's own. ⌘ keys: no shell reads them.
        KeyBinding(.terminalLineUp, "Scroll Terminal Up", ["⌘↑"], in: .terminal),
        KeyBinding(.terminalLineDown, "Scroll Terminal Down", ["⌘↓"], in: .terminal),
        KeyBinding(.terminalTop, "Scroll Terminal to Top", ["⌘Home"], in: .terminal),
        KeyBinding(.terminalBottom, "Scroll Terminal to Bottom", ["⌘End"], in: .terminal),
        KeyBinding(.clearTerminal, "Clear Terminal", ["⌘K"], in: .terminal),
    ]

    private static let byCommand = Dictionary(uniqueKeysWithValues: all.map { ($0.command, $0) })
    public static func binding(_ command: KeyCommand) -> KeyBinding { byCommand[command]! }

    /// The commands the palette lists: the window's and a file's, without cursor movements
    /// and the open find bar's own.
    public static let palette: [KeyBinding] = {
        let left: Set<KeyCommand> = [
            .commandPalette, .lineStart, .lineEnd, .selectToLineStart, .selectToLineEnd, .scrollLineUp, .scrollLineDown, .scrollPageUp, .scrollPageDown,
            .boxUp, .boxDown, .boxLeft, .boxRight, .boxPageUp, .boxPageDown, .selectAllMatches, .replaceOne, .replaceAll, .findCase, .findWord, .findRegex,
        ]
        return all.filter { !left.contains($0.command) && !Set($0.contexts).isDisjoint(with: [.window, .file]) }
    }()
    /// A file's commands the app runs, not its text view: they look in other files too.
    public static let lookups: Set<KeyCommand> = [.goToDefinition, .peekDefinition, .showReferences, .definitionToSide]
    /// A command's shown keys, for a tooltip: "⌘S".
    public static func keys(_ command: KeyCommand) -> String { binding(command).shown?.description ?? "" }

    private static let byChord: [KeyContext: [KeyChord: KeyBinding]] = {
        var table: [KeyContext: [KeyChord: KeyBinding]] = [:]
        for binding in all { for context in binding.contexts { for chord in binding.chords { table[context, default: [:]][chord] = binding } } }
        return table
    }()
    /// The first keys of the longer shortcuts, by where they apply.
    private static let prefixes: [KeyContext: Set<KeyStroke>] = {
        var table: [KeyContext: Set<KeyStroke>] = [:]
        for binding in all { for context in binding.contexts { for chord in binding.chords where chord.isSequence { table[context, default: []].insert(chord.presses[0]) } } }
        return table
    }()

    /// A window shortcut that works in a terminal too: one with ⌘, which no shell can
    /// read, and the few ⌃ keys the window keeps. Every other ⌃, ⌥ and function key, and
    /// the first key of a sequence, is the shell's or the agent's.
    public static func leavesTerminal(_ chord: KeyChord) -> Bool {
        guard !chord.isSequence, let press = chord.presses.first else { return false }
        return press.modifiers.contains(.command) || terminalKeys.contains(press)
    }
    private static let terminalKeys: Set<KeyStroke> = [
        KeyStroke(.character("`"), .control), KeyStroke(.character("`"), [.control, .shift]), KeyStroke(.tab, .control), KeyStroke(.tab, [.control, .shift]),
    ]

    /// What a key press means with this focus. `candidates` are the ways to read the key
    /// on this keyboard, the most exact first; `after` is a sequence's first key, already
    /// pressed.
    public static func match(_ candidates: [KeyStroke], after prefix: KeyStroke? = nil, focus: KeyFocus) -> KeyMatch {
        // A less exact reading never comes before a more exact one, wherever each applies.
        for press in candidates {
            for context in focus.contexts {
                let chord = KeyChord((prefix.map { [$0] } ?? []) + [press])
                if let binding = byChord[context]?[chord], focus != .terminal || context == .terminal || leavesTerminal(chord) {
                    return .command(binding, chord)
                }
                if prefix == nil, prefixes[context]?.contains(press) == true, focus != .terminal { return .prefix(press) }
            }
        }
        return .none
    }
}
