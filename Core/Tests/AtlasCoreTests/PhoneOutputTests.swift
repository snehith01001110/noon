@testable import AtlasCore
import Foundation
import XCTest

/// PH19: how output is kept to what a phone's network takes.
final class PhoneOutputTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .milliseconds(Int(seconds * 1000)) }

    /// A link that passes `rate` bytes a second and always has more to send: what waits
    /// stays under half a second's worth, on a slow link and a fast one.
    func testTheWindowSettlesUnderHalfASecondOfTheLink() {
        for rate in [40_000.0, 125_000, 600_000] {
            var window = PhoneOutputWindow(), now = 0.0, free = 0.0
            var way: [(n: Int, at: Double)] = [], waits: [Double] = []
            while now < 60 {
                while window.hasRoom {
                    let bytes = window.piece
                    free = max(free, now) + Double(bytes) / rate
                    way.append((window.send(bytes, now: at(now)), free + 0.05))
                }
                let first = way.removeFirst()
                now = first.at
                window.got(first.n, now: at(now))
                if now > 20 { waits.append(Double(window.waiting) / rate) }
            }
            XCTAssertLessThan(waits.max() ?? 9, 0.6, "at \(rate) bytes a second")
            XCTAssertGreaterThan(waits.reduce(0, +) / Double(waits.count), 0.1, "the link is kept busy at \(rate)")
        }
    }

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
        let text = String(decoding: skipping.bytes, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("\u{18}\u{1b}[0m"), "a sequence cut short is ended first")
        XCTAssertTrue(text.contains("\u{1b}[?1049h\u{1b}[?25l"), "the alternate screen and the hidden cursor")
        XCTAssertTrue(text.hasSuffix("line 199\r\n"))
        XCTAssertFalse(text.contains("line 100"))
        XCTAssertLessThan(text.utf8.count, 200)
        XCTAssertEqual(PhoneOutput.CatchUp.modes(in: Data("a\u{1b}[?1;2h\u{1b}[31m\u{1b}[?2004l\u{1b}[?25".utf8)), Data("\u{1b}[?1;2h\u{1b}[?2004l".utf8))
    }

    /// A chunk ending inside a mode's sequence doesn't lose the mode.
    func testAModeSplitAcrossChunksIsKept() {
        var skipping = PhoneOutput.CatchUp(keep: 16)
        skipping.add(Data(repeating: 0x61, count: 40) + Data("\u{1b}[?10".utf8))
        skipping.add(Data("49h".utf8) + Data(repeating: 0x62, count: 60) + Data("\nend".utf8))
        XCTAssertTrue(String(decoding: skipping.bytes, as: UTF8.self).contains("\u{1b}[?1049h"))
    }
}
