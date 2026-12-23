import AppKit
import AtlasCore
@testable import SwiftTerm
import Testing
@testable import AtlasTerminal

/// Settings → Appearance → Theme, in the terminals. Nothing here waits, so no other test
/// sees the theme it sets.
@MainActor @Suite struct TerminalThemeTests {
    @Test func openTerminalsTakeAnotherThemeInPlace() throws {
        defer { ThemePalette.current = .noonlight }
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let open = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        let view = open.terminalView, terminal = view.getTerminal()
        view.feed(text: "plain \u{1b}[31mred\u{1b}[0m")
        view.selectAll(nil)
        let before = (text: terminal.getLine(row: 0)?.translateToString(trimRight: true), columns: terminal.cols, rows: terminal.rows,
                      cursor: terminal.getCursorLocation().x, frame: view.frame, selected: view.getSelection())
        #expect(before.text == "plain red")

        var theme = ThemePalette.noonlight
        theme.name = "Deep"; theme.background = 0x101020; theme.terminalText = 0xc0c0ff; theme.caret = 0x00aaff
        theme.terminalSelection = 0x303060; theme.text = 0xe0e0ff; theme.ansi[1] = 0xff0044
        ThemePalette.current = theme
        registry.themeChanged()

        // One opened afterwards draws the same.
        let later = registry.presentation(identity: transport, transport: transport, sessionID: "b", state: .running)
        for shown in [view, later.terminalView] {
            #expect(shown.nativeBackgroundColor == ThemePalette.color(0x101020))
            #expect(shown.nativeForegroundColor == ThemePalette.color(0xc0c0ff))
            #expect(shown.caretColor == ThemePalette.color(0x00aaff))
            #expect(shown.caretTextColor == ThemePalette.color(0x101020))
            #expect(shown.selectedTextBackgroundColor == ThemePalette.color(0x303060))
            #expect(shown.selectedTextForegroundColor == ThemePalette.color(0xe0e0ff))
            let red = try #require(shown.getTerminal().ansiColors.dropFirst().first)
            #expect(red == SwiftTerm.Color(red8: 0xff, green8: 0, blue8: 0x44))
        }
        // The text, its selection and the size stay, and the agent is sent nothing.
        #expect(open.terminalView === view)
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == before.text)
        #expect(terminal.cols == before.columns && terminal.rows == before.rows && view.frame == before.frame)
        #expect(terminal.getCursorLocation().x == before.cursor && view.getSelection() == before.selected)
        #expect(!open.isResizing && open.sentGrid == nil)
        #expect(transport.inputs.isEmpty)
    }
}
