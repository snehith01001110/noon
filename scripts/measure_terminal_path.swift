import AppKit
@testable import AtlasCore
import Foundation
import SwiftTerm

// SP0 (the SP1 bars): the terminal path's main-actor costs, measured offline with a
// stand-in transport and built -O, as a Release app is. Compiled into the
// AtlasTerminal module itself (`measure_terminal_path.sh`), so it drives the real
// `TerminalPresentation` and its output loop:
//
// - feed: a page's main-actor time in the output loop (base64, `feed`, the three
//   per-chunk calls), from the transport's return to the loop's next request, for
//   1 KiB (one chunk), 64 KiB (one runtime batch) and 1 MiB (16 batches) pages of
//   coloured agent output. Bar (SP1): ≤ 2 ms per 64 KiB page.
// - send: per keystroke, `send` itself and the encode the runtime transport does on
//   the main actor (the input's JSON and base64, the request's JSON).
// - wake: from output becoming available to the loop taking it, with a transport
//   that answers at once (today the loop sleeps 100 ms on an empty page).
//   Bar (SP1): ≤ 1 ms.
//
// Prints a JSON report. Exit 1 past a bar only with `--enforce` (SP1 turns it on in
// verify.sh): today's poll sleep is known to miss the wake bar.

@MainActor
private final class StandInTransport: TerminalTransport {
    enum Mode { case pages(OutputPage), waking }
    var mode: Mode = .waking
    var cursor: Int64 = 0
    /// `.pages`: when each page was handed back, and the main-actor time until the next ask.
    var returnedAt: ContinuousClock.Instant?
    var pageCosts: [Double] = []
    /// `.waking`: output made available at this moment, not yet taken.
    var available: (since: ContinuousClock.Instant, data: String)?
    var wakes: [Double] = []
    var encodes: [Double] = []

    func output(sessionID: String, after: Int64) async throws -> OutputPage {
        let now = ContinuousClock.now
        switch mode {
        case .pages(let page):
            if let returnedAt { pageCosts.append(milliseconds(returnedAt.duration(to: now))) }
            cursor = after
            let next = try renumbered(page, after: after)
            returnedAt = .now
            return next
        case .waking:
            returnedAt = nil
            guard let available else { return try page([], more: false) }
            self.available = nil
            wakes.append(milliseconds(available.since.duration(to: .now)))
            return try page([(after + 1, available.data)], more: false)
        }
    }

    func input(sessionID: String, bytes: Data) async throws {
        // What `RuntimeTerminalTransport.input` and `RuntimeClient.request` encode on the main actor.
        let start = ContinuousClock.now
        let params = JSONValue.object(["id": .string(sessionID), "data": .string(bytes.base64EncodedString())])
        var frame = try JSONEncoder().encode(RPCRequest(id: UUID().uuidString, method: "session.input", params: params))
        frame.append(10)
        encodes.append(milliseconds(start.duration(to: .now)))
        precondition(frame.count > 0)
    }

    func resize(sessionID: String, columns: Int, rows: Int) async throws {}

    private func renumbered(_ page: OutputPage, after: Int64) throws -> OutputPage {
        try self.page(page.chunks.enumerated().map { (after + 1 + Int64($0.offset), $0.element.data) }, more: true)
    }

    func page(_ chunks: [(Int64, String)], more: Bool) throws -> OutputPage {
        try JSONValue.object([
            "chunks": .array(chunks.map { .object(["seq": .number(Double($0.0)), "data": .string($0.1)]) }),
            "first_available": .number(1), "retention_bytes": .number(16_777_216), "truncated": .bool(false), "more": .bool(more),
        ]).decode(OutputPage.self)
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

private func stats(_ values: [Double]) -> [String: Double] {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return [:] }
    let pick = { (q: Double) in (sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] * 1000).rounded() / 1000 }
    return ["n": Double(sorted.count), "p50": pick(0.5), "p95": pick(0.95), "max": pick(1)]
}

/// Numbers as JSON prints them exactly (3 decimals), not as binary doubles.
private func printable(_ value: Any) -> Any {
    switch value {
    case let number as Double: NSDecimalNumber(string: String(format: "%.3f", number))
    case let dictionary as [String: Any]: dictionary.mapValues(printable)
    case let array as [Any]: array.map(printable)
    default: value
    }
}

/// Agent-like output: coloured status lines, about `bytes` long.
private func agentOutput(bytes: Int) -> Data {
    var text = ""
    var line = 0
    while text.utf8.count < bytes {
        text += "\u{1b}[32m✓\u{1b}[0m compiled \u{1b}[1mmodule-\(line % 97)\u{1b}[0m in 0.\(line % 10)4s — \(String(repeating: "x", count: line % 40))\r\n"
        line += 1
    }
    return Data(text.utf8.prefix(bytes))
}

@MainActor
private func waitUntil(_ condition: () -> Bool, seconds: Double = 30) async throws {
    let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while !condition() {
        guard ContinuousClock.now < deadline else { throw RuntimeFailure("The terminal harness timed out") }
        try await Task.sleep(for: .milliseconds(1))
    }
}

@main
@MainActor
struct MeasureTerminalPath {
    static func main() async throws {
        let enforce = CommandLine.arguments.contains("--enforce") || ProcessInfo.processInfo.environment["ATLAS_ENFORCE_SPEED_BARS"] == "1"
        _ = NSApplication.shared
        // Off screen, so checks never show windows to the user; ordered in, it still draws and counts as visible.
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1000, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = TerminalHostView(frame: window.contentView!.bounds)
        window.contentView = host
        window.orderFront(nil)

        var report: [String: Any] = [:]
        // Feed: one presentation per size, the loop running free over identical pages.
        var feed: [String: Any] = [:]
        for (name, chunkBytes, chunks) in [("1KiB", 1024, 1), ("64KiB", 65_536, 1), ("1MiB", 65_536, 16)] {
            let transport = StandInTransport()
            let data = agentOutput(bytes: chunkBytes).base64EncodedString()
            transport.mode = .pages(try transport.page((1...chunks).map { (Int64($0), data) }, more: true))
            let presentation = TerminalPresentation(sessionID: "feed-\(name)", state: .running, transport: transport, onError: { _ in }, onIdle: {})
            host.bind(presentation); host.layoutSubtreeIfNeeded()
            try await waitUntil { transport.pageCosts.count >= 45 }
            presentation.dispose()
            let costs = Array(transport.pageCosts.dropFirst(5))
            var entry = stats(costs)
            entry["per_chunk_p50"] = ((entry["p50"] ?? 0) / Double(chunks) * 1000).rounded() / 1000
            feed[name] = entry
        }
        report["feed_page_main_actor_ms"] = feed

        // Send: 2,000 keystrokes into a running terminal, one at a time.
        let typing = StandInTransport()
        let typed = TerminalPresentation(sessionID: "typing", state: .running, transport: typing, onError: { _ in }, onIdle: {})
        host.bind(typed); host.layoutSubtreeIfNeeded()
        var sends: [Double] = []
        for index in 0..<2000 {
            let start = ContinuousClock.now
            typed.send(source: typed.terminalView, data: [UInt8(97 + index % 26)][...])
            sends.append(milliseconds(start.duration(to: .now)))
            try await waitUntil { typing.encodes.count > index }
        }
        report["send_call_ms"] = stats(sends)
        report["send_encode_ms"] = stats(typing.encodes)

        // Wake: output appears at a random moment; how long until the loop takes it.
        let waking = StandInTransport()
        let woken = TerminalPresentation(sessionID: "waking", state: .running, transport: waking, onError: { _ in }, onIdle: {})
        host.bind(woken); host.layoutSubtreeIfNeeded()
        let echo = Data("a".utf8).base64EncodedString()
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(Int.random(in: 5...150)))
            waking.available = (ContinuousClock.now, echo)
            try await waitUntil { waking.available == nil }
        }
        report["wake_to_feed_ms"] = stats(waking.wakes)
        typed.dispose(); woken.dispose()
        window.close()

        let feedBar = 2.0, wakeBar = 1.0
        let feed64 = (feed["64KiB"] as? [String: Double])?["p50"] ?? .infinity
        let wake = (report["wake_to_feed_ms"] as? [String: Double])?["p50"] ?? .infinity
        let pass = feed64 <= feedBar && wake <= wakeBar
        report["bars"] = ["feed_64KiB_page_p50_ms": "≤ \(feedBar) (SP1)", "wake_to_feed_p50_ms": "≤ \(wakeBar) (SP1)"]
        report["pass"] = pass
        report["enforced"] = enforce
        let json = try JSONSerialization.data(withJSONObject: printable(report), options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: json, as: UTF8.self))
        let line = String(format: "terminal path: 64 KiB page p50 %.2f ms (bar ≤ %.0f), wake-to-feed p50 %.1f ms (bar ≤ %.0f): %@\n",
                          feed64, feedBar, wake, wakeBar, pass ? "pass" : enforce ? "FAIL" : "over a bar (not enforced until SP1)")
        FileHandle.standardError.write(Data(line.utf8))
        exit(enforce && !pass ? 1 : 0)
    }
}
