@testable import AtlasCore
import Testing

// KB0: the one table of shortcuts, and VS Code's sheet beside it.

@Test func keyPressesReadAsTheyAreWritten() {
    for text in ["⌘S", "⇧⌘K", "⌃⌥⇧⌘→", "⌥↓", "F12", "⇧F12", "⌃`", "⌘\\", "PageUp", "⌘Home", "⌥Return", "⌘,", "Esc", "F1", "F20", "⌘?"] {
        #expect(KeyStroke(text)?.description == text)
    }
    #expect(KeyStroke("⌘K") == KeyStroke(.character("k"), .command))
    #expect(KeyStroke("⇧⌥A") == KeyStroke(.character("a"), [.shift, .option]))
    #expect(KeyStroke("F") == KeyStroke(.character("f")))
    for text in ["", "⌘⌘S", "F21", "F0", "Nope", "⌘Nope"] { #expect(KeyStroke(text) == nil, "\(text) was read") }
    #expect(KeyChord("⌘K ⌘C").presses.count == 2)
    #expect(KeyChord("⌘K ⌘C").description == "⌘K ⌘C")
    #expect(KeyChord("" as String) == nil)
}

@Test func everyCommandHasOneBinding() {
    #expect(KeyBindings.all.count == KeyCommand.allCases.count)
    #expect(Set(KeyBindings.all.map(\.command)) == Set(KeyCommand.allCases))
    for binding in KeyBindings.all {
        #expect(!binding.title.isEmpty)
        #expect(Set(binding.chords).count == binding.chords.count, "\(binding.command) lists a key twice")
        // A menu item holds one key press, and applies in the whole window.
        // Menus come before a terminal: what a shell reads is no menu's key.
        if binding.inMenu, let shown = binding.shown { #expect(KeyBindings.leavesTerminal(shown), "\(binding.command)") }
        if binding.inMenu { #expect(binding.contexts == [.window] && binding.shown?.isSequence != true) }
    }
}

/// The router runs a shifted sign itself; every other menu key is the menu's.
@Test func theMenuTakesItsOwnKeys() {
    #expect(KeyBindings.binding(.save).menuTakesKey && KeyBindings.binding(.findInFiles).menuTakesKey && KeyBindings.binding(.focusDetails).menuTakesKey)
    for command in [KeyCommand.nextTab, .previousTab, .newTerminal, .findInFile] { #expect(!KeyBindings.binding(command).menuTakesKey) }
}

/// Two commands may share a key only when one is more particular about where it applies
/// (⌘F in a file, and everywhere else).
@Test func noTwoCommandsShareAKeyInOnePlace() {
    var seen: [KeyContext: [KeyChord: KeyCommand]] = [:]
    for binding in KeyBindings.all {
        for chord in binding.chords {
            for context in binding.contexts {
                if let other = seen[context, default: [:]][chord] { Issue.record("\(chord) is both \(other) and \(binding.command)") }
                seen[context, default: [:]][chord] = binding.command
            }
        }
    }
    // A sequence's first key is no shortcut of its own where the sequence applies: it would never run.
    for binding in KeyBindings.all {
        for chord in binding.chords where chord.isSequence {
            let first = KeyChord([chord.presses[0]])
            for context in Set(binding.contexts + [.window]) {
                #expect(seen[context]?[first] == nil, "\(first) starts \(chord) and is \(String(describing: seen[context]?[first]))")
            }
        }
    }
}

@Test func theSheetIsWhole() {
    let counts = VSCodeSheet.sections.map { ($0.title, $0.rows.count) }
    #expect(counts.map(\.1) == [6, 20, 14, 6, 12, 9, 7, 13, 15, 6, 6])
    #expect(counts.map(\.1).reduce(0, +) == 114)
    for section in VSCodeSheet.sections {
        #expect(Set(section.rows.map(\.title)).count == section.rows.count, "\(section.title) lists a row twice")
        for row in section.rows { #expect(row.chords.isEmpty == (row.mouse != nil), "\(row.title) has no keys") }
    }
}

/// A row said to work is bound to those very keys; a row whose keys are Noon's is bound
/// to the command it names; an unavailable or planned row's keys do nothing by accident.
@Test func theSheetSaysWhatTheTableDoes() {
    for section in VSCodeSheet.sections {
        for row in section.rows {
            switch row.outcome {
            case .works(let commands), .noon(let commands):
                #expect(!commands.isEmpty)
                let bound = Set(commands.flatMap { KeyBindings.binding($0).chords })
                for chord in row.chords { #expect(bound.contains(chord), "\(row.title): \(chord) isn’t bound to \(commands)") }
            case .unavailable, .planned:
                for chord in row.chords {
                    for binding in KeyBindings.all where binding.chords.contains(chord) {
                        // Noon's own key, taken by the file's meaning once that is built.
                        #expect(row.noonElsewhere.contains(binding.command), "\(row.title) isn’t built, but \(chord) is \(binding.command)")
                    }
                }
            case .system, .editMenu:
                for chord in row.chords { #expect(!KeyBindings.all.contains { $0.chords.contains(chord) && $0.contexts != [.terminal] }) }
            }
        }
    }
}

private extension VSCodeShortcut {
    /// Keys whose window meaning is Noon's while a file's will be VS Code's.
    var noonElsewhere: Set<KeyCommand> {
        switch keys {
        case "⌥⌘↑": [.previousTask]
        case "⌥⌘↓": [.nextTask]
        default: []
        }
    }
}

@Test func aKeyMeansWhatTheFocusSays() {
    func command(_ text: String, after: String? = nil, _ focus: KeyFocus) -> KeyCommand? {
        guard case .command(let binding, _) = KeyBindings.match([KeyStroke(text)!], after: after.flatMap { KeyStroke($0) }, focus: focus) else { return nil }
        return binding.command
    }
    #expect(command("⌘F", .file) == .findInFile)
    #expect(command("⌘F", .find) == .findInFile)
    #expect(command("⌘F", .other) == .findInWorkspace)
    #expect(command("⌘F", .terminal) == .findInWorkspace)
    #expect(command("⌘S", .file) == .save)
    #expect(command("⌘0", .text) == .toggleSidebar)
    // A shell keeps its ⌃, ⌥ and function keys, but the window's few.
    #expect(command("⌃`", .terminal) == .toggleTerminal)
    #expect(command("⌃Tab", .terminal) == .nextTab)
    for text in ["⌃-", "⌃G", "⌥Z", "F1", "F12", "⌃C", "⌃K"] { #expect(command(text, .terminal) == nil, "\(text) was taken from a terminal") }
    #expect(KeyBindings.match([KeyStroke("⌘Q")!], focus: .file) == .none)
    // The exact reading first, though it is the window's and the other the file's.
    guard case .command(let exact, _) = KeyBindings.match([KeyStroke("⌥⌘S")!, KeyStroke("⌘[")!], focus: .file) else {
        Issue.record("⌥⌘S wasn’t read"); return
    }
    #expect(exact.command == .saveAll)
    // The second way to read a key counts when the first means nothing.
    guard case .command(let binding, let chord) = KeyBindings.match([KeyStroke("⇧⌘1")!, KeyStroke("⌘+")!], focus: .other) else {
        Issue.record("⌘+ wasn’t read"); return
    }
    #expect(binding.command == .biggerText && chord == "⌘+")
}
