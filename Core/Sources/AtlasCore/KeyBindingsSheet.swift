import Foundation

// KB0: VS Code's "Keyboard shortcuts for macOS" sheet
// (code.visualstudio.com/shortcuts/keyboard-shortcuts-macos.pdf, read December 23,
// 2026), every row, and what Noon does with each. The Keyboard Shortcuts page lists it.

/// One row of VS Code's sheet.
public struct VSCodeShortcut: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Noon does the same with the same keys.
        case works([KeyCommand])
        /// The Edit menu's own item, which a file's text answers so.
        case editMenu
        /// macOS does it, as in every app; Noon binds nothing.
        case system
        /// The keys do something of Noon's own.
        case noon([KeyCommand])
        /// Noon has nothing it could do.
        case unavailable(Reason)
    }
    public enum Reason: String, CaseIterable, Sendable {
        case languageServer, debugger, extensions, output, problems, oneWindow, closeFolder, previewTabs, replaceInFiles, markdown

        public var text: String {
            switch self {
            case .languageServer: "Needs a language server, which Noon doesn’t run."
            case .debugger: "Noon has no debugger."
            case .extensions: "Noon has no extensions."
            case .output: "Noon has no Output panel."
            case .problems: "Noon has no Problems panel."
            case .oneWindow: "Noon has one window."
            case .closeFolder: "Remove a project from its menu in the sidebar."
            case .previewTabs: "Tabs always stay open."
            case .replaceInFiles: "Noon can’t replace across files yet."
            case .markdown: "Noon doesn’t preview Markdown yet."
            }
        }
    }
    public let title: String
    public let chords: [KeyChord]
    /// A row done with the mouse: "⌥-click".
    public let mouse: String?
    public let outcome: Outcome

    init(_ title: String, _ chords: [KeyChord], _ outcome: Outcome) {
        self.title = title; self.chords = chords; mouse = nil; self.outcome = outcome
    }
    init(_ title: String, mouse: String, _ outcome: Outcome) {
        self.title = title; chords = []; self.mouse = mouse; self.outcome = outcome
    }
    /// The keys as the sheet writes them: "⌥↓ / ⌥↑".
    public var keys: String { mouse ?? chords.map(\.description).joined(separator: " / ") }
}

public enum VSCodeSheet {
    private typealias Row = VSCodeShortcut
    public static let sections: [(title: String, rows: [VSCodeShortcut])] = [
        ("General", [
            Row("Show Command Palette", ["⇧⌘P", "F1"], .works([.commandPalette])),
            Row("Quick Open, Go to File…", ["⌘P"], .works([.goToFile])),
            Row("New window", ["⇧⌘N"], .unavailable(.oneWindow)),
            Row("Close window", ["⌘W"], .works([.closeTab])),
            Row("User Settings", ["⌘,"], .works([.settings])),
            Row("Keyboard Shortcuts", ["⌘K ⌘S"], .works([.keyboardShortcuts])),
        ]),
        ("Basic editing", [
            Row("Cut line (empty selection)", ["⌘X"], .editMenu),
            Row("Copy line (empty selection)", ["⌘C"], .editMenu),
            Row("Move line down/up", ["⌥↓", "⌥↑"], .works([.moveLineDown, .moveLineUp])),
            Row("Copy line down/up", ["⌥⇧↓", "⌥⇧↑"], .works([.copyLineDown, .copyLineUp])),
            Row("Delete line", ["⇧⌘K"], .works([.deleteLine])),
            Row("Insert line below/above", ["⌘Return", "⇧⌘Return"], .works([.insertLineBelow, .insertLineAbove])),
            Row("Jump to matching bracket", ["⇧⌘\\"], .works([.jumpToBracket])),
            Row("Indent/outdent line", ["⌘]", "⌘["], .works([.indentLine, .outdentLine])),
            Row("Go to beginning/end of line", ["Home", "End"], .works([.lineStart, .lineEnd])),
            Row("Go to beginning/end of file", ["⌘↑", "⌘↓"], .system),
            Row("Scroll line up/down", ["⌃PageUp", "⌃PageDown"], .works([.scrollLineUp, .scrollLineDown])),
            Row("Scroll page up/down", ["⌘PageUp", "⌘PageDown"], .works([.scrollPageUp, .scrollPageDown])),
            Row("Fold/unfold region", ["⌥⌘[", "⌥⌘]"], .works([.fold, .unfold])),
            Row("Fold/unfold all subregions", ["⌘K ⌘[", "⌘K ⌘]"], .works([.foldWithin, .unfoldWithin])),
            Row("Fold/unfold all regions", ["⌘K ⌘0", "⌘K ⌘J"], .works([.foldAll, .unfoldAll])),
            Row("Add line comment", ["⌘K ⌘C"], .works([.addLineComment])),
            Row("Remove line comment", ["⌘K ⌘U"], .works([.removeLineComment])),
            Row("Toggle line comment", ["⌘/"], .works([.toggleLineComment])),
            Row("Toggle block comment", ["⌥⇧A"], .works([.toggleBlockComment])),
            Row("Toggle word wrap", ["⌥Z"], .works([.toggleWrap])),
        ]),
        ("Multi-cursor and selection", [
            Row("Insert cursor", mouse: "⌥-click", .works([.addCursorBelow])),
            Row("Insert cursor above", ["⌥⌘↑"], .works([.addCursorAbove])),
            Row("Insert cursor below", ["⌥⌘↓"], .works([.addCursorBelow])),
            Row("Undo last cursor operation", ["⌘U"], .works([.undoCursorMove])),
            Row("Insert cursor at end of each line selected", ["⌥⇧I"], .works([.addCursorsAtLineEnds])),
            Row("Select current line", ["⌘L"], .works([.selectLine])),
            Row("Select all occurrences of current selection", ["⇧⌘L"], .works([.selectOccurrences])),
            Row("Select all occurrences of current word", ["⌘F2"], .works([.selectOccurrences])),
            Row("Expand/shrink selection", ["⌃⇧⌘→", "⌃⇧⌘←"], .works([.expandSelection, .shrinkSelection])),
            Row("Column (box) selection", mouse: "⌥⇧-drag", .works([.boxDown])),
            Row("Column (box) selection up/down", ["⌥⇧⌘↑", "⌥⇧⌘↓"], .works([.boxUp, .boxDown])),
            Row("Column (box) selection left/right", ["⌥⇧⌘←", "⌥⇧⌘→"], .works([.boxLeft, .boxRight])),
            Row("Column (box) selection page up", ["⌥⇧⌘PageUp"], .works([.boxPageUp])),
            Row("Column (box) selection page down", ["⌥⇧⌘PageDown"], .works([.boxPageDown])),
        ]),
        ("Search and replace", [
            Row("Find", ["⌘F"], .works([.findInFile])),
            Row("Replace", ["⌥⌘F"], .works([.replaceInFile])),
            Row("Find next/previous", ["⌘G", "⇧⌘G"], .works([.findNext, .findPrevious])),
            Row("Select all occurrences of Find match", ["⌥Return"], .works([.selectAllMatches])),
            Row("Add selection to next Find match", ["⌘D"], .works([.addNextOccurrence])),
            Row("Move last selection to next Find match", ["⌘K ⌘D"], .works([.moveToNextOccurrence])),
        ]),
        ("Rich languages editing", [
            Row("Trigger suggestion", ["⌃Space", "⌘I"], .unavailable(.languageServer)),
            Row("Trigger parameter hints", ["⇧⌘Space"], .unavailable(.languageServer)),
            Row("Format document", ["⌥⇧F"], .unavailable(.languageServer)),
            Row("Format selection", ["⌘K ⌘F"], .unavailable(.languageServer)),
            Row("Go to Definition", ["F12"], .works([.goToDefinition])),
            Row("Peek Definition", ["⌥F12"], .works([.peekDefinition])),
            Row("Open Definition to the side", ["⌘K F12"], .works([.definitionToSide])),
            Row("Quick Fix", ["⌘."], .unavailable(.languageServer)),
            Row("Show References", ["⇧F12"], .works([.showReferences])),
            Row("Rename Symbol", ["F2"], .unavailable(.languageServer)),
            Row("Trim trailing whitespace", ["⌘K ⌘X"], .works([.trimWhitespace])),
            Row("Change file language", ["⌘K M"], .works([.changeLanguage])),
        ]),
        ("Navigation", [
            Row("Show all Symbols", ["⌘T"], .works([.showSymbols])),
            Row("Go to Line…", ["⌃G"], .works([.goToLine])),
            Row("Go to File…", ["⌘P"], .works([.goToFile])),
            Row("Go to Symbol…", ["⇧⌘O"], .works([.goToSymbol])),
            Row("Show Problems panel", ["⇧⌘M"], .unavailable(.problems)),
            Row("Go to next/previous error or warning", ["F8", "⇧F8"], .unavailable(.problems)),
            Row("Navigate editor group history", ["⌃⇧Tab"], .works([.previousTab])),
            Row("Go back/forward", ["⌃-", "⌃⇧-"], .works([.goBack, .goForward])),
            Row("Toggle Tab moves focus", ["⌃⇧M"], .works([.toggleTabFocus])),
        ]),
        ("Editor management", [
            Row("Close editor", ["⌘W"], .works([.closeTab])),
            Row("Close folder", ["⌘K F"], .unavailable(.closeFolder)),
            Row("Split editor", ["⌘\\"], .works([.splitEditor])),
            Row("Focus into 1st, 2nd, 3rd editor group", ["⌘1", "⌘2", "⌘3"], .noon([.taskTerminal, .taskChanges, .revealTask])),
            Row("Focus into previous/next editor group", ["⌘K ⌘←", "⌘K ⌘→"], .works([.previousGroup, .nextGroup])),
            Row("Move editor left/right", ["⌘K ⇧⌘←", "⌘K ⇧⌘→"], .works([.moveTabLeft, .moveTabRight])),
            Row("Move active editor group", ["⌘K ←", "⌘K →"], .works([.moveGroupLeft, .moveGroupRight])),
        ]),
        ("File management", [
            Row("New File", ["⌘N"], .noon([.newTask])),
            Row("Open File…", ["⌘O"], .noon([.addProject])),
            Row("Save", ["⌘S"], .works([.save])),
            Row("Save As…", ["⇧⌘S"], .works([.saveAs])),
            Row("Save All", ["⌥⌘S"], .works([.saveAll])),
            Row("Close", ["⌘W"], .works([.closeTab])),
            Row("Close All", ["⌘K ⌘W"], .works([.closeAllTabs])),
            Row("Reopen closed editor", ["⇧⌘T"], .works([.reopenClosedTab])),
            Row("Keep preview mode editor open", ["⌘K Return"], .unavailable(.previewTabs)),
            Row("Open next/previous", ["⌃Tab", "⌃⇧Tab"], .works([.nextTab, .previousTab])),
            Row("Copy path of active file", ["⌘K P"], .works([.copyPath])),
            Row("Reveal active file in Finder", ["⌘K R"], .works([.revealInFinder])),
            Row("Show active file in new window", ["⌘K O"], .unavailable(.oneWindow)),
        ]),
        ("Display", [
            Row("Toggle full screen", ["⌃⌘F"], .system),
            Row("Toggle editor layout (horizontal/vertical)", ["⌥⌘0"], .works([.toggleGroupLayout])),
            Row("Zoom in/out", ["⌘=", "⌘-"], .works([.biggerText, .smallerText])),
            Row("Toggle Sidebar visibility", ["⌘B"], .works([.toggleSidebar])),
            Row("Show Explorer / Toggle focus", ["⇧⌘E"], .works([.showExplorer])),
            Row("Show Search", ["⇧⌘F"], .works([.findInFiles])),
            Row("Show Source Control", ["⌃⇧G"], .works([.showSourceControl])),
            Row("Show Debug", ["⇧⌘D"], .unavailable(.debugger)),
            Row("Show Extensions", ["⇧⌘X"], .unavailable(.extensions)),
            Row("Replace in files", ["⇧⌘H"], .unavailable(.replaceInFiles)),
            Row("Toggle Search details", ["⇧⌘J"], .works([.toggleSearchDetails])),
            Row("Show Output panel", ["⇧⌘U"], .unavailable(.output)),
            Row("Open Markdown preview", ["⇧⌘V"], .unavailable(.markdown)),
            Row("Open Markdown preview to the side", ["⌘K V"], .unavailable(.markdown)),
            Row("Zen Mode (Esc Esc to exit)", ["⌘K Z"], .works([.zenMode])),
        ]),
        ("Debug", [
            Row("Toggle breakpoint", ["F9"], .unavailable(.debugger)),
            Row("Start/Continue", ["F5"], .unavailable(.debugger)),
            Row("Step into/out", ["F11", "⇧F11"], .unavailable(.debugger)),
            Row("Step over", ["F10"], .unavailable(.debugger)),
            Row("Stop", ["⇧F5"], .unavailable(.debugger)),
            Row("Show hover", ["⌘K ⌘I"], .unavailable(.languageServer)),
        ]),
        ("Integrated terminal", [
            Row("Show integrated terminal", ["⌃`"], .works([.toggleTerminal])),
            Row("Create new terminal", ["⌃⇧`"], .works([.newTerminal])),
            Row("Copy selection", ["⌘C"], .system),
            Row("Scroll up/down", ["⌘↑", "⌘↓"], .works([.terminalLineUp, .terminalLineDown])),
            Row("Scroll page up/down", ["PageUp", "PageDown"], .system),
            Row("Scroll to top/bottom", ["⌘Home", "⌘End"], .works([.terminalTop, .terminalBottom])),
        ]),
    ]
}
