import AppKit
import Foundation
import Testing
@testable import SwiftTerm

/// Whatever a program prints, the terminal stays up: a trap or an endless loop here
/// would take the whole app with it, and every task's terminal.
///
/// Rounds are made from their number alone, so a failure repeats. The round being fed is
/// kept in `noon-terminal-fuzz-round.txt` in the temporary folder, for when the process dies.
/// `NOON_FUZZ_SECONDS` runs it for longer, `NOON_FUZZ_FROM` starts at a round.
@Suite(.serialized)
@MainActor
struct TerminalOutputFuzzTests {
    @Test func randomOutputNeverStopsTheTerminal() async throws {
        let environment = ProcessInfo.processInfo.environment
        let seconds = environment["NOON_FUZZ_SECONDS"].flatMap(Double.init) ?? 3
        var round = environment["NOON_FUZZ_FROM"].flatMap(UInt64.init) ?? 0
        let record = FileManager.default.temporaryDirectory.appendingPathComponent("noon-terminal-fuzz-round.txt")
        let first = round, end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            try Data("\(round)\n".utf8).write(to: record)
            autoreleasepool { stopIfStuck("round \(round)") { feedRound(round) } }
            round += 1
            // What the view queued on the main queue holds it until it has run.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        #expect(round > first)
    }

    private func feedRound(_ round: UInt64) {
        var random = OutputRandom(seed: round)
        let view = offscreenTerminal()
        for _ in 0..<40 {
            let bytes = random.output()
            // Output arrives in pieces that end anywhere, also inside a sequence.
            let cut = Int.random(in: 0...bytes.count, using: &random)
            view.feed(byteArray: bytes[..<cut])
            if Int.random(in: 0..<12, using: &random) == 0 {
                view.getTerminal().resize(cols: .random(in: 2...140, using: &random),
                                          rows: .random(in: 1...60, using: &random))
            }
            view.feed(byteArray: bytes[cut...])
        }
        draw(view)
        // The parser is out of whatever sequence came last, and text shows again.
        view.feed(text: "\u{18}\u{1b}\\")
        view.getTerminal().resize(cols: 80, rows: 24)
        // A reset in the full-screen view leaves the cursor where it was, hence CSI H.
        view.feed(text: "\u{1b}c\u{1b}[Hstill here")
        #expect(rows(view)[0].hasPrefix("still here"), "round \(round)")
    }
}

@MainActor
func offscreenTerminal() -> TerminalView {
    _ = NSApplication.shared
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400),
                            font: .monospacedSystemFont(ofSize: 12, weight: .regular))
    view.getTerminal().silentLog = true
    return view
}

@MainActor
func draw(_ view: TerminalView) {
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
}

@MainActor
func rows(_ view: TerminalView) -> [String] {
    let terminal = view.getTerminal()
    return (0..<terminal.rows).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
}

/// An endless loop on the main thread never reaches a test's time limit, so this ends the
/// process and says which case it was.
func stopIfStuck(_ name: String, after seconds: Double = 60, _ body: () throws -> Void) rethrows {
    let watch = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
    watch.schedule(deadline: .now() + seconds)
    watch.setEventHandler { fatalError("the terminal was still busy after \(seconds) s: \(name)") }
    watch.resume()
    defer { watch.cancel() }
    try body()
}

/// SplitMix64: the same output for the same round, on every computer.
struct OutputRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9e37_79b9_7f4a_7c15 &+ 0x1234_5678 }
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    private mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &self)] }

    private mutating func number() -> String {
        pick(["", "0", "1", "2", "4", "5", "8", "14", "25", "47", "80", "200", "1049", "-1", "255", "256", "65535",
              "2147483648", "4294967296", "9223372036854775807", "99999999999999999999",
              String(UInt16.random(in: 0...3000, using: &self))])
    }
    private mutating func numbers(_ most: Int, by separator: String = ";") -> String {
        (0..<Int.random(in: 0...most, using: &self)).map { _ in number() }.joined(separator: separator)
    }
    private mutating func junk(_ most: Int) -> [UInt8] {
        (0..<Int.random(in: 0...most, using: &self)).map { _ in UInt8.random(in: 0...255, using: &self) }
    }

    /// One piece of output: plain text, or a sequence of each family with edge-case numbers.
    mutating func output() -> [UInt8] {
        let end = pick(["\u{1b}\\", "\u{7}", ""])
        var bytes: [UInt8]
        switch Int.random(in: 0..<9, using: &self) {
        case 0:
            bytes = Array(pick(["plain", "日本語テキスト", "e\u{301}\u{302}", "👨‍👩‍👧‍👦🇫🇷", "مرحبا", "█▀─│\u{e0b0}", "\t\t", "\r\n", "\n\n\n",
                                "~/a/b.swift:12:3 https://example.invalid/x"]).utf8)
        case 1, 2:
            let final = UInt8.random(in: 0x40...0x7e, using: &self)
            bytes = Array("\u{1b}[\(pick(["", "", "?", ">", "=", "<"]))\(numbers(6))\(pick(["", "", "$", " ", "!", "\"", "'"]))".utf8) + [final]
        case 3:
            bytes = Array("\u{1b}[\(numbers(8, by: pick([";", ":"])))m".utf8)
        case 4:
            let code = pick(["0", "4", "7", "8", "9", "10", "11", "12", "52", "104", "110", "133", "777", "1337"])
            bytes = Array("\u{1b}]\(code);\(numbers(4));".utf8) + junk(24) + Array(end.utf8)
        case 5:
            // Sixel and the other device-control strings.
            let body = (0..<Int.random(in: 0...12, using: &self)).map { _ in
                pick(["#", "!", "\"", "$", "-", "~", "?", "@"]) + numbers(3)
            }.joined()
            bytes = Array("\u{1b}P\(numbers(3))\(pick(["q", "$q", "+q", " q", "|", "p"]))\(body)".utf8) + junk(4) + Array(end.utf8)
        case 6:
            // Kitty graphics.
            let keys = (0..<Int.random(in: 1...8, using: &self)).map { _ in
                "\(pick("afiIpqstvSOomxywhXYcrzCUPQHVd".map(String.init)))=\(Bool.random(using: &self) ? number() : pick(["T", "p", "d", "t", "q", "z", "r", "a", "f"]))"
            }.joined(separator: ",")
            bytes = Array("\u{1b}_G\(keys);\(pick(["", "AAAA", "AAD//w==", "////"]))\(end)".utf8)
        case 7:
            bytes = Array("\u{1b}\(pick(["7", "8", "D", "E", "H", "M", "c", "=", ">", "#8", "(0", ")B", "N", "O", "Z", "%G"]))".utf8)
        default:
            bytes = junk(40)
        }
        if !bytes.isEmpty, Int.random(in: 0..<6, using: &self) == 0 {
            bytes[Int.random(in: 0..<bytes.count, using: &self)] = UInt8.random(in: 0...255, using: &self)
        }
        return bytes
    }
}
