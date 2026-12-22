import Foundation
@testable import NoonPhoneKit
import XCTest

/// PH22: the Terminal screen's logic, with stand-ins for the emulator and the Mac.
@MainActor final class TerminalSessionTests: XCTestCase {
    private final class Channel: TerminalChannel {
        var said: [String] = []
        var live = true
        var sink: ((NoonClient.TerminalEvent) -> Void)?
        func openTerminal(_ id: String, columns: Int, rows: Int, sink: @escaping (NoonClient.TerminalEvent) -> Void) {
            said.append("open \(id) \(columns)×\(rows)"); self.sink = sink
        }
        func resizeTerminal(_ id: String, columns: Int, rows: Int, asked: Bool) {
            said.append("resize \(columns)×\(rows)" + (asked ? " asked" : ""))
        }
        func closeTerminal(_ id: String) { said.append("close \(id)") }
        func sendInput(_ id: String, _ bytes: Data) -> Bool {
            if live { said.append("input " + String(decoding: bytes, as: UTF8.self)) }
            return live
        }
    }

    /// As SwiftTerm's view: it reports each new grid from inside the layout, and answers
    /// a question in the output from inside `feed`.
    private final class Display: TerminalDisplay {
        var own: TerminalCells?
        var foreign: TerminalCells?
        var drawn: [String] = []
        weak var session: TerminalSession?
        var cells: TerminalCells? { foreign ?? own }
        func reset() { drawn.append("reset") }
        func feed(_ bytes: Data) {
            drawn.append(String(decoding: bytes, as: UTF8.self))
            if bytes == Data("\u{1b}[6n".utf8) { _ = session?.send(Data("\u{1b}[1;1R".utf8)) }
        }
        func show(foreign: TerminalCells?) {
            guard self.foreign != foreign else { return }
            self.foreign = foreign
            session?.sizeChanged()
        }
        func turn(_ cells: TerminalCells) { own = cells; if foreign == nil { session?.sizeChanged() } }
    }

    private let channel = Channel(), display = Display()
    private func session() -> TerminalSession {
        let session = TerminalSession(taskID: "t", channel: channel, display: display)
        display.session = session
        return session
    }

    func testItOpensOnceTheViewHasASize() {
        let session = session()
        session.openIfReady()
        XCTAssertEqual(channel.said, [])
        session.close()
        XCTAssertEqual(channel.said, [], "never opened, so nothing to close")
        display.turn(.init(columns: 40, rows: 20))
        session.openIfReady()
        XCTAssertEqual(channel.said, ["open t 40×20"])
        display.turn(.init(columns: 80, rows: 12))
        XCTAssertEqual(channel.said.last, "resize 80×12")
        session.close()
        XCTAssertEqual(channel.said.last, "close t")
    }

    func testTheEmulatorsOwnAnswersStayHere() {
        let session = session()
        display.turn(.init(columns: 40, rows: 20))
        channel.sink?(.output(Data("\u{1b}[6n".utf8)))
        XCTAssertEqual(channel.said, ["open t 40×20"])
        XCTAssertTrue(session.send(Data("y".utf8)))
        XCTAssertEqual(channel.said.last, "input y")
    }

    func testTypingIntoAScreenThatIsntLiveIsRefused() {
        let session = session()
        channel.live = false
        XCTAssertFalse(session.send(Data("y".utf8)))
        XCTAssertTrue(session.send(Data("\u{1b}[<64;3;4M".utf8)), "scrolling isn't worth a buzz")
    }

    /// PH15: the Mac's grid is shown without this phone taking the size, until asked.
    func testAnotherDevicesGridIsntThisPhones() {
        let session = session()
        var told: [Bool] = []
        session.onForeign = { told.append($0) }
        display.turn(.init(columns: 40, rows: 20))
        channel.sink?(.size(columns: 200, rows: 50, yours: false))
        XCTAssertEqual(display.foreign, .init(columns: 200, rows: 50))
        XCTAssertTrue(session.isForeign)
        XCTAssertEqual(channel.said, ["open t 40×20"], "showing it isn't asking for it")
        display.turn(.init(columns: 80, rows: 12))
        session.useThisSize()
        XCTAssertNil(display.foreign)
        XCTAssertEqual(channel.said, ["open t 40×20", "resize 80×12 asked"])
        XCTAssertEqual(told, [true, false])
    }

    /// The Mac gives this phone the size it had, but the phone was turned meanwhile.
    func testGivenItsSizeBackItSaysWhatItIsNow() {
        let session = session()
        display.turn(.init(columns: 40, rows: 20))
        channel.sink?(.size(columns: 200, rows: 50, yours: false))
        display.turn(.init(columns: 80, rows: 12))
        channel.sink?(.size(columns: 40, rows: 20, yours: true))
        XCTAssertFalse(session.isForeign)
        XCTAssertEqual(channel.said, ["open t 40×20", "resize 80×12"])
        channel.sink?(.size(columns: 80, rows: 12, yours: true))
        XCTAssertEqual(channel.said.count, 2)
    }

    func testAForeignGridIsScaledWholeAndNeverEnlarged() throws {
        let wide = try XCTUnwrap(TerminalFit(.init(columns: 200, rows: 50), cellWidth: 6.5, cellHeight: 13, into: 390, by: 600))
        XCTAssertEqual(wide.width, 1300.5)
        XCTAssertLessThanOrEqual(wide.width * wide.scale, 390)
        XCTAssertLessThanOrEqual(wide.height * wide.scale, 600)
        XCTAssertEqual(wide.width * wide.scale, 390, accuracy: 0.001)
        let small = try XCTUnwrap(TerminalFit(.init(columns: 20, rows: 5), cellWidth: 6.5, cellHeight: 13, into: 390, by: 600))
        XCTAssertEqual(small.scale, 1)
        XCTAssertNil(TerminalFit(.init(columns: 20, rows: 5), cellWidth: 6.5, cellHeight: 13, into: 0, by: 600))
    }
}
