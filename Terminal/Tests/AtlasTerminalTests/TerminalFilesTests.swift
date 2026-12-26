import AppKit
import AtlasCore
import Foundation
import Testing
@testable import AtlasTerminal

// AT4: which drops and pastes a terminal hands to the app, and which stay its own.
@MainActor struct TerminalFilesTests {
    private func board(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
        let board = NSPasteboard(name: .init("noon-test-\(UUID().uuidString)"))
        board.clearContents(); fill(board)
        return board
    }

    @Test func dropsAndPicturesGoToTheAppOnlyWhileTheProgramRuns() throws {
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let transport = FixtureTransport()
        let early = registry.presentation(identity: transport, transport: transport, sessionID: "early", state: .running)
        var taken: [String] = [], told: [Bool] = []
        registry.files = TerminalFileHandler(types: [.fileURL, .png], drops: { $0.availableType(from: [.fileURL, .png]) != nil },
                                             pastes: { $0.availableType(from: [.png]) != nil }, take: { taken.append($0.terminalID); told.append($0.say("ok")) })
        let late = registry.presentation(identity: transport, transport: transport, sessionID: "late", state: .running)
        let file = board { $0.writeObjects([URL(fileURLWithPath: "/tmp/a file.txt") as NSURL]) }
        let picture = board { _ = $0.setData(Data([1]), forType: .png) }
        let text = board { _ = $0.setString("words", forType: .string) }
        defer { for board in [file, picture, text] { board.releaseGlobally() } }
        for value in [early, late] {
            let view = try #require(value.terminalView as? AccessibleTerminalView)
            #expect(view.registeredDraggedTypes.contains(.fileURL) && view.registeredDraggedTypes.contains(.png))
            #expect(view.canDrop(file) && view.canDrop(picture) && !view.canDrop(text))
            #expect(view.drop(file) && !view.drop(text))
            view.paste(self, from: picture)
        }
        #expect(taken == ["early", "early", "late", "late"])
        // Neither is on screen, so what was said wasn't seen, and the app is told so.
        #expect(told == [false, false, false, false])
        #expect(transport.inputs.isEmpty)
        // Nothing reads them once the program has ended.
        late.update(state: .exited)
        let ended = try #require(late.terminalView as? AccessibleTerminalView)
        #expect(!ended.canDrop(file) && !ended.drop(file))
        #expect(taken.count == 4)
        registry.files = nil
        #expect((early.terminalView as? AccessibleTerminalView)?.registeredDraggedTypes.contains(.fileURL) == false)
    }

    @Test func aPathAndTheSpaceAfterItArePastesOfTheirOwn() async throws {
        let transport = FixtureTransport()
        transport.append("\u{1b}[?2004h> ")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "agent", state: .running)
        host.bind(terminal); host.layoutSubtreeIfNeeded()
        try await eventually { terminal.outputCursor == 1 }
        #expect(terminal.paste("/a/1-x.png", requireMarks: true) == nil)
        #expect(terminal.paste(" ", requireMarks: true) != nil)
        #expect(terminal.paste(" ", requireMarks: true, asIs: true) == nil)
        let expected = "\u{1b}[200~/a/1-x.png\u{1b}[201~\u{1b}[200~ \u{1b}[201~"
        try await eventually { transport.inputs.reduce(0) { $0 + $1.count } == expected.utf8.count }
        #expect(String(decoding: transport.inputs.reduce(Data(), +), as: UTF8.self) == expected)
    }
}
