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
        /// Each time the picture was kept, and shown again with what was drawn by then.
        var holds: [String] = []
        func hold(_ held: Bool) { holds.append(held ? "held" : "shown " + drawn.joined()) }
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
    /// Waits that no test is about are short, or longer than any test.
    private func session(open: Int = 1, resize: Int = 1, quiet: Int = 60_000, busy: Int = 60_000, most: Int = 60_000) -> TerminalSession {
        var timing = TerminalTiming()
        timing.open = .milliseconds(open); timing.resize = .milliseconds(resize)
        timing.quiet = .milliseconds(quiet); timing.busy = .milliseconds(busy); timing.most = .milliseconds(most)
        let session = TerminalSession(taskID: "t", channel: channel, display: display, timing: timing)
        display.session = session
        return session
    }
    private func eventually(_ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "\(channel.said) \(display.holds)", line: line)
    }
    /// Long enough for the short waits.
    private func pause() async { try? await Task.sleep(for: .milliseconds(100)) }
    private func opened(_ columns: Int = 40, _ rows: Int = 20) async {
        display.turn(.init(columns: columns, rows: rows))
        await eventually { self.channel.sink != nil }
    }

    func testItOpensOnceTheViewHasASize() async {
        let session = session()
        session.sizeChanged()
        await pause()
        XCTAssertEqual(channel.said, [])
        session.close()
        XCTAssertEqual(channel.said, [], "never opened, so nothing to close")
        await opened()
        XCTAssertEqual(channel.said, ["open t 40×20"])
        display.turn(.init(columns: 80, rows: 12))
        await eventually { self.channel.said.last == "resize 80×12" }
        session.close()
        XCTAssertEqual(channel.said.last, "close t")
    }

    /// PH26: the sizes a screen goes through as it opens, or as a bar or the keyboard comes,
    /// are told as one: the agent draws everything again for each.
    func testOnlyASizeThatHoldsStillIsTold() async {
        let session = session(open: 200, resize: 200)
        for rows in [30, 28, 26] { display.turn(.init(columns: 40, rows: rows)) }
        // Laid out again as it was.
        session.sizeChanged()
        XCTAssertEqual(channel.said, [])
        await eventually { !self.channel.said.isEmpty }
        for rows in [24, 12, 13] { display.turn(.init(columns: 40, rows: rows)) }
        await eventually { self.channel.said.count == 2 }
        // Asked for, then the bar with the button goes.
        channel.sink?(.size(columns: 200, rows: 50, yours: false))
        session.useThisSize()
        display.turn(.init(columns: 40, rows: 15))
        await eventually { self.channel.said.count == 3 }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(channel.said, ["open t 40×26", "resize 40×13", "resize 40×15 asked"])
    }

    func testClosedWhileItSettlesItSaysNothing() async {
        let session = session(open: 50, resize: 50)
        display.turn(.init(columns: 40, rows: 20))
        session.close()
        await pause()
        XCTAssertEqual(channel.said, [])
        session.sizeChanged()
        await eventually { self.channel.sink != nil }
        display.turn(.init(columns: 40, rows: 10))
        session.close()
        await pause()
        XCTAssertEqual(channel.said, ["open t 40×20", "close t"])
        XCTAssertEqual(display.holds, ["held"], "and shows nothing any more")
    }

    /// PH26: the history isn't seen going by: shown once it's through and the agent has
    /// drawn for this size. The same when it's opened again, over the last picture.
    func testTheHistoryIsShownOnceItIsThrough() async {
        let session = session(quiet: 150)
        await opened()
        XCTAssertEqual(display.holds, ["held"])
        for _ in 0..<2 {
            display.drawn = []; display.holds = []
            channel.sink?(.opening)
            channel.sink?(.size(columns: 40, rows: 20, yours: true))
            channel.sink?(.output(Data("old ".utf8)))
            try? await Task.sleep(for: .milliseconds(300))
            XCTAssertFalse(display.holds.contains { $0.hasPrefix("shown") }, "not through")
            channel.sink?(.output(Data("history ".utf8)))
            channel.sink?(.caughtUp)
            try? await Task.sleep(for: .milliseconds(50))
            channel.sink?(.output(Data("redraw".utf8)))
            await eventually { self.display.holds.last == "shown old history redraw" }
            channel.sink?(.output(Data(" live".utf8)))
            await pause()
        }
        XCTAssertEqual(display.holds, ["held", "shown old history redraw"], "once, and live since")
        withExtendedLifetime(session) {}
    }

    /// An agent that never stops printing, and a network too slow for its history.
    func testTheScreenIsNeverKeptBackForLong() async {
        for through in [true, false] {
            let session = through ? session(quiet: 200, busy: 400) : session(most: 400)
            channel.sink = nil; display.own = nil; display.holds = []
            await opened()
            if through { channel.sink?(.caughtUp) }
            let start = ContinuousClock.now
            while display.holds.isEmpty, start.duration(to: .now) < .seconds(5) {
                channel.sink?(.output(Data("x".utf8)))
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(display.holds.count, 1)
            XCTAssertGreaterThan(start.duration(to: .now), .milliseconds(350))
            withExtendedLifetime(session) {}
        }
    }

    func testWhatIsTypedShows() async {
        let session = session()
        await opened()
        XCTAssertTrue(session.send(Data("\u{1b}[<64;3;4M".utf8)))
        XCTAssertEqual(display.holds, ["held"], "scrolling isn't typing")
        XCTAssertTrue(session.send(Data("y".utf8)))
        XCTAssertEqual(display.holds, ["held", "shown "])
        // An arrow key moves an agent's choice: unseen, Return would take the wrong one.
        channel.sink?(.opening)
        XCTAssertTrue(session.send(Data("\u{1b}[B".utf8)))
        XCTAssertEqual(display.holds, ["held", "shown ", "held", "shown "])
    }

    /// Nothing is printed: a silent task on Noon 0.6.0, a task's computer that's away, a link
    /// lost again. The cover goes all the same, on the first opening and on a later one.
    func testNothingPrintedKeepsNothingCovered() async {
        let session = session(most: 150)
        await opened()
        await eventually { self.display.holds == ["held", "shown "] }
        channel.sink?(.opening)
        channel.sink?(.size(columns: 40, rows: 20, yours: true))
        await eventually { self.display.holds == ["held", "shown ", "held", "shown "] }
        withExtendedLifetime(session) {}
    }

    func testTheEmulatorsOwnAnswersStayHere() async {
        let session = session()
        await opened()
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
    func testAnotherDevicesGridIsntThisPhones() async {
        let session = session()
        var told: [Bool] = []
        session.onForeign = { told.append($0) }
        await opened()
        channel.sink?(.size(columns: 200, rows: 50, yours: false))
        XCTAssertEqual(display.foreign, .init(columns: 200, rows: 50))
        XCTAssertTrue(session.isForeign)
        display.turn(.init(columns: 80, rows: 12))
        await pause()
        XCTAssertEqual(channel.said, ["open t 40×20"], "showing it isn't asking for it")
        session.useThisSize()
        XCTAssertNil(display.foreign)
        await eventually { self.channel.said == ["open t 40×20", "resize 80×12 asked"] }
        XCTAssertEqual(told, [true, false])
    }

    /// The Mac gives this phone the size it had, but the phone was turned meanwhile.
    func testGivenItsSizeBackItSaysWhatItIsNow() async {
        let session = session()
        await opened()
        channel.sink?(.size(columns: 200, rows: 50, yours: false))
        display.turn(.init(columns: 80, rows: 12))
        channel.sink?(.size(columns: 40, rows: 20, yours: true))
        XCTAssertFalse(session.isForeign)
        await eventually { self.channel.said == ["open t 40×20", "resize 80×12"] }
        channel.sink?(.size(columns: 80, rows: 12, yours: true))
        await pause()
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
