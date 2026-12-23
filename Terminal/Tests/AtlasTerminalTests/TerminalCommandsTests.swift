import AppKit
import AtlasCore
@testable import SwiftTerm
import Testing
@testable import AtlasTerminal

/// KB3: a terminal's own shortcuts: ⌘↑ ⌘↓ a line, ⌘Home ⌘End to its ends, ⌘K clears one of
/// the user's own terminals. Nothing is ever sent to the program.
@MainActor @Suite struct TerminalCommandsTests {
    private func open(own: Bool) -> (TerminalRegistry, AccessibleTerminalView, FixtureTransport) {
        let transport = FixtureTransport(), registry = TerminalRegistry()
        let view = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running).terminalView as! AccessibleTerminalView
        view.clears = own
        return (registry, view, transport)
    }
    private func text(_ view: AccessibleTerminalView) -> [String] {
        let terminal = view.getTerminal()
        return (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString(trimRight: true) }
    }

    @Test func scrolling() {
        let (registry, view, transport) = open(own: false); defer { registry.dispose() }
        let terminal = view.getTerminal()
        view.feed(text: (1...300).map { "line \($0)\r\n" }.joined())
        let bottom = terminal.buffer.yDisp
        #expect(bottom > 100)
        #expect(view.perform(.terminalLineUp) && terminal.buffer.yDisp == bottom - 1)
        #expect(view.perform(.terminalLineDown) && terminal.buffer.yDisp == bottom)
        #expect(view.perform(.terminalTop) && terminal.buffer.yDisp == 0)
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == "line 1")
        #expect(view.perform(.terminalBottom) && terminal.buffer.yDisp == bottom)
        // An agent's terminal isn't cleared; nor is a full-screen program scrolled.
        #expect(!view.perform(.clearTerminal) && terminal.buffer.yDisp == bottom)
        view.feed(text: "\u{1b}[?1049h")
        for command in [KeyCommand.terminalLineUp, .terminalTop, .terminalBottom, .clearTerminal] { #expect(!view.perform(command)) }
        #expect(transport.inputs.isEmpty)
    }

    @Test(arguments: [3, 300]) func clearing(lines: Int) {
        let (registry, view, transport) = open(own: true); defer { registry.dispose() }
        let terminal = view.getTerminal()
        view.feed(text: (1...lines).map { "line \($0)\r\n" }.joined() + "me % half a com")
        // Scrolled back, and something left under the prompt.
        view.feed(text: "\r\nmenu\u{1b}[A\u{1b}[16G")
        _ = view.perform(.terminalTop)
        #expect(view.perform(.clearTerminal))
        #expect(text(view).first == "me % half a com" && text(view).dropFirst().allSatisfy(\.isEmpty), "\(text(view))")
        #expect(terminal.getCursorLocation().x == 15 && terminal.getCursorLocation().y == 0)
        #expect(terminal.buffer.yDisp == 0 && terminal.buffer.yBase == 0)
        // What comes next goes on from there.
        view.feed(text: "mand\r\nout")
        #expect(text(view).prefix(2) == ["me % half a command", "out"])
        #expect(transport.inputs.isEmpty)
    }
}
