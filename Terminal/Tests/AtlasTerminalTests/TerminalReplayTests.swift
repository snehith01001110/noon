import AppKit
import Testing
@testable import SwiftTerm

/// A program, or a file someone prints, can ask the terminal a question whose
/// answer arrives as if it were typed. The answer never holds text the output
/// chose, or it could type a command (GHSA-jq43-q8mx-r7mq). The review of that
/// advisory in scripts/dependencies.json rests on this test.
@Suite(.serialized)
@MainActor
struct TerminalReplayTests {
    private final class Sent: NSObject, TerminalViewDelegate {
        var bytes: [UInt8] = []
        func send(source: TerminalView, data: ArraySlice<UInt8>) { bytes += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
    }

    /// What the terminal answers to `output`.
    private func answer(to output: String) -> String {
        let view = offscreenTerminal(), sent = Sent()
        view.terminalDelegate = sent
        view.feed(text: output)
        return String(decoding: sent.bytes, as: UTF8.self)
    }

    private nonisolated static let st = "\u{1b}\\"

    /// Titles set together or apart, and ones restored from the title stack.
    @Test(arguments: ["\u{1b}]0;id\u{7}", "\u{1b}]1;id\u{7}\u{1b}]2;id\u{7}",
                      "\u{1b}]0;id\u{7}\u{1b}[22;0t\u{1b}]0;other\u{7}\u{1b}[23;0t"])
    func aTitleIsNeverSentBack(_ titles: String) {
        #expect(answer(to: titles + "\u{1b}[20t") == "\u{1b}]L" + Self.st)
        #expect(answer(to: titles + "\u{1b}[21t") == "\u{1b}]l" + Self.st)
    }

    /// As short as a valid status request, and longer than any.
    @Test(arguments: ["id", "id; echo replayed"]) func anUnknownStatusRequestIsNeverSentBack(_ request: String) {
        #expect(answer(to: "\u{1b}P$q" + request + Self.st) == "\u{1b}P0$r" + Self.st)
    }
}
