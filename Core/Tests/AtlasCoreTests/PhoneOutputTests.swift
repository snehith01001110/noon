@testable import AtlasCore
import Foundation
import XCTest

/// PH19: how output is kept to what a phone's network takes.
final class PhoneOutputTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .milliseconds(Int(seconds * 1000)) }

    /// A link that passes `rate` bytes a second and always has more to send: what waits
    /// stays under 0.4 s of it, on a slow link and a fast one, however long the
    /// way there and back (a satellite's is 600 ms), also when it becomes longer.
    func testTheWindowSettlesHoweverLongTheWay() {
        for rate in [40_000.0, 125_000, 600_000] {
            for (before, after) in [(0.05, 0.05), (0.3, 0.3), (0.65, 0.65), (0.05, 0.65), (0.65, 0.05)] {
                var window = PhoneOutputWindow(), now = 0.0, free = 0.0, passed = 0
                var way: [(n: Int, at: Double)] = [], queues: [Double] = []
                while now < 120 {
                    while window.hasRoom {
                        let bytes = window.next
                        free = max(free, now) + Double(bytes) / rate
                        way.append((window.send(bytes, now: at(now)), free + (now < 30 ? before : after)))
                        if now > 60 { passed += bytes; queues.append(free - now) }
                    }
                    let first = way.removeFirst()
                    now = max(now, first.at)
                    window.got(first.n, now: at(now))
                }
                let name = "at \(rate) bytes a second, \(before) then \(after) s there and back"
                queues.sort()
                XCTAssertLessThan(queues[queues.count / 2], 0.4, name)
                // Longest just after the way was measured again and everything goes at once.
                XCTAssertLessThan(queues[queues.count * 95 / 100], 0.7, name)
                XCTAssertLessThan(queues.last ?? 9, 0.9, name)
                // 512 KB at most on the way.
                XCTAssertGreaterThan(Double(passed) / 60, min(rate, Double(PhoneOutputWindow.most) / (after + 0.1)) * 0.6, "kept busy \(name)")
            }
        }
    }

    private func all(_ skipping: PhoneOutput.CatchUp) -> Data { skipping.start + skipping.end }

    func testAPhoneThatConfirmsNothingGetsNoMore() {
        var window = PhoneOutputWindow()
        while window.hasRoom { _ = window.send(window.piece) }
        XCTAssertLessThanOrEqual(window.waiting, window.limit + window.piece)
        // A number never sent, or said twice, changes nothing.
        let waiting = window.waiting
        window.got(0); window.got(-4)
        XCTAssertEqual(window.waiting, waiting)
        window.got(1000)
        XCTAssertEqual(window.waiting, 0)
        window.got(1000)
        XCTAssertEqual(window.waiting, 0)
    }

    func testPiecesSayWhereTheyEndAndGoOnFromThere() {
        let chunks = [PhoneOutputPage.Chunk(seq: 7, bytes: Data("abcde".utf8)), .init(seq: 9, bytes: Data("fg".utf8))]
        let pieces = PhoneOutput.pieces(chunks, after: .init(seq: 3), size: 3)
        XCTAssertEqual(pieces.map { String(decoding: $0.bytes, as: UTF8.self) }, ["abc", "def", "g"])
        // `plus`: that many bytes of the chunk after `seq`.
        XCTAssertEqual(pieces.map(\.end), [.init(seq: 3, plus: 3), .init(seq: 7, plus: 1), .init(seq: 9)])
        // From the end of any of them, the rest and nothing twice.
        for (i, piece) in pieces.enumerated() {
            let rest = PhoneOutput.pieces(chunks.filter { $0.seq > piece.end.seq }, after: piece.end, size: 100)
            XCTAssertEqual(rest.map { String(decoding: $0.bytes, as: UTF8.self) }.joined(), String("abcdefg".dropFirst((i + 1) * 3)))
        }
    }

    func testSkippingKeepsTheEndFromALineAndTheModes() {
        var skipping = PhoneOutput.CatchUp(keep: 32)
        skipping.add(Data("\u{1b}[?1049h\u{1b}[?25l".utf8))
        for line in 0..<200 { skipping.add(Data("line \(line)\r\n".utf8)) }
        let text = String(decoding: all(skipping), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("\u{18}\u{1b}[0m"), "a sequence cut short is ended first")
        XCTAssertTrue(text.contains("\u{1b}[?1049h\u{1b}[?25l"), "the alternate screen and the hidden cursor")
        XCTAssertTrue(text.hasSuffix("line 199\r\n"))
        XCTAssertFalse(text.contains("line 100"))
        XCTAssertLessThan(text.utf8.count, 200)
        XCTAssertEqual(PhoneOutput.CatchUp.modes(in: Data("a\u{1b}[?1;2h\u{1b}[31m\u{1b}[?;99999999999999999999h\u{1b}[?2004l\u{1b}[?1l\u{1b}[?25".utf8))
            .map { "\($0) \($1)" }, ["2 true", "2004 false", "1 false"])
    }

    /// Each mode once, as it was last, in the order of those last times.
    func testSkippedFramesLeaveEachModeOnce() {
        var skipping = PhoneOutput.CatchUp(keep: 64)
        skipping.add(Data("\u{1b}[?1049h\u{1b}[?1000h".utf8))
        for n in 0..<20_000 { skipping.add(Data(FloodLink.frame(n).utf8)) }
        skipping.add(Data("\u{1b}[?1000l".utf8) + Data(repeating: 0x61, count: 200) + Data("\nend".utf8))
        let text = String(decoding: all(skipping), as: UTF8.self)
        XCTAssertEqual(text, String(decoding: PhoneOutput.CatchUp.settle, as: UTF8.self) + "\u{1b}[?1049h\u{1b}[?25h\u{1b}[?2026l\u{1b}[?1000l\nend")
        // Endless new ones don't add up.
        for n in 0..<50_000 { skipping.add(Data("\u{1b}[?\(n)h".utf8)) }
        XCTAssertLessThan(all(skipping).count, 1500)
    }

    /// Nothing left out: just what was printed. And a long string (a clipboard's) cut in
    /// two doesn't print its rest as text, nor is a letter cut in two.
    func testWhatIsLeftOutIsNeverHalfShown() {
        var skipping = PhoneOutput.CatchUp(keep: 100)
        skipping.add(Data("short\r\n".utf8))
        XCTAssertFalse(skipping.skipped)
        XCTAssertEqual(all(skipping), Data("short\r\n".utf8))
        skipping.add(Data(("\u{1b}]52;c;" + String(repeating: "QUJD", count: 100)).utf8))
        XCTAssertTrue(skipping.skipped)
        // Sent on before its end came: the rest goes into a string of its own.
        XCTAssertEqual(all(skipping), PhoneOutput.CatchUp.settle + Data("\u{1b}]99999;".utf8))
        skipping.add(Data(String(repeating: "QUJD", count: 100).utf8))
        skipping.add(Data("\u{07}after".utf8))
        XCTAssertEqual(all(skipping), PhoneOutput.CatchUp.settle + Data("after".utf8))

        skipping = PhoneOutput.CatchUp(keep: 100)
        skipping.add(Data(String(repeating: "é", count: 150).utf8 + [0x61]))
        XCTAssertEqual(String(decoding: all(skipping).dropFirst(PhoneOutput.CatchUp.settle.count), as: UTF8.self), String(repeating: "é", count: 49) + "a")
    }

    /// A chunk ending inside a mode's sequence doesn't lose the mode.
    func testAModeSplitAcrossChunksIsKept() {
        var skipping = PhoneOutput.CatchUp(keep: 16)
        skipping.add(Data(repeating: 0x61, count: 40) + Data("\u{1b}[?10".utf8))
        skipping.add(Data("49h".utf8) + Data(repeating: 0x62, count: 60) + Data("\nend".utf8))
        XCTAssertTrue(String(decoding: all(skipping), as: UTF8.self).contains("\u{1b}[?1049h"))
    }
}
