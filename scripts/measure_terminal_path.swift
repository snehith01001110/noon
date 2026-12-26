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
//   SP1: the stand-in hands back pages already decoded, as the runtime transport's
//   detached decode task does, so the measured time is the main actor's: `feed`
//   per chunk and the once-per-page updates.
// - send: per keystroke, `send` itself (main actor) and the encode the runtime
//   transport does (SP1: on `TerminalTransportActor`, off the main actor).
// - wake: from output becoming available to the loop taking it, with a transport
//   that answers at once. With `output_wait_v1` (SP1) a poll is held as the runtime
//   holds it (`Runtime/src/server/output.rs`) and released when output appears;
//   without it the loop sleeps 100 ms on an empty page (reported, not a bar).
//   Bar (SP1): ≤ 1 ms with the wait.
//
// Prints a JSON report. Exit 1 past a bar only with `--enforce` (`verify.sh app`).

@MainActor
private final class StandInTransport: TerminalTransport {
    enum Mode { case pages(OutputPage), waking }
    var mode: Mode = .waking
    var cursor: Int64 = 0
    /// `.pages`: the main thread's processor time when each page was handed back, and what it
    /// used until the next ask: what else a busy Mac runs meanwhile doesn't count.
    var returnedAt: UInt64?
    var pageCosts: [Double] = []
    /// `.waking`: output made available at this moment, not yet taken.
    var available: (since: ContinuousClock.Instant, data: String)?
    var wakes: [Double] = []
    let encoder = StandInEncoder()
    var encodes: Int { encoder.count }
    /// Whether this stand-in offers `output_wait_v1`; a held poll waits here.
    var offersWait = true
    private var held: CheckedContinuation<Void, Never>?
    func makeAvailable(_ data: String) {
        available = (.now, data)
        let waiter = held; held = nil; waiter?.resume()
    }

    func outputWait() async -> Duration? { offersWait ? .seconds(2) : nil }

    func output(sessionID: String, after: Int64, wait: Duration?, pageBytes: Int?) async throws -> TerminalOutputPage {
        let now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        switch mode {
        case .pages(let page):
            if let returnedAt { pageCosts.append(Double(now - returnedAt) / 1e6) }
            cursor = after
            // Decoded here, outside the measured window, as the runtime transport decodes off the main actor.
            let next = try TerminalOutputPage(renumbered(page, after: after))
            returnedAt = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            return next
        case .waking:
            returnedAt = nil
            if available == nil, wait != nil {
                // Held as the runtime holds a waited poll; the harness never lets the wait pass.
                await withCheckedContinuation { held = $0 }
            }
            guard let available else { return try TerminalOutputPage(page([], more: false)) }
            self.available = nil
            wakes.append(milliseconds(available.since.duration(to: .now)))
            return try TerminalOutputPage(page([(after + 1, available.data)], more: false))
        }
    }

    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt {
        await encoder.encode(sessionID: sessionID, bytes: bytes)
        return TerminalInputReceipt {}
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

/// What `TerminalTransportActor` and `RuntimeClient.submit` encode, off the main actor.
private actor StandInEncoder {
    private(set) nonisolated(unsafe) var count = 0
    var costs: [Double] = []
    func encode(sessionID: String, bytes: Data) {
        let start = ContinuousClock.now
        let params = JSONValue.object(["id": .string(sessionID), "data": .string(bytes.base64EncodedString())])
        var frame = try! JSONEncoder().encode(RPCRequest(id: UUID().uuidString, method: "session.input", params: params))
        frame.append(10)
        costs.append(milliseconds(start.duration(to: .now)))
        precondition(frame.count > 0)
        count += 1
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
private func waitUntil(_ label: String = "unknown stage", _ condition: () -> Bool, seconds: Double = 30) async throws {
    let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while !condition() {
        guard ContinuousClock.now < deadline else { throw RuntimeFailure("The terminal harness timed out: \(label)") }
        try await Task.sleep(for: .milliseconds(1))
    }
}

@main
@MainActor
struct MeasureTerminalPath {
    static func main() async throws {
        let enforce = CommandLine.arguments.contains("--enforce") || ProcessInfo.processInfo.environment["ATLAS_ENFORCE_SPEED_BARS"] == "1"
        NSApplication.shared.setActivationPolicy(.prohibited)
        // Off screen, so checks never show windows to the user; ordered in, it still draws and counts as visible.
        // Borderless: AppKit puts a titled window on a screen as it is made.
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = TerminalHostView(frame: window.contentView!.bounds)
        window.contentView = host
        window.orderFront(nil)

        var report: [String: Any] = [:]
        // Feed: one presentation per size, the loop running free over identical pages.
        var feed: [String: Any] = [:]
        let feedBar = 2.0, wakeBar = 1.0
        for (name, chunkBytes, chunks) in [("1KiB", 1024, 1), ("64KiB", 65_536, 1), ("1MiB", 65_536, 16)] {
            // Over the bar, measured again, three times at most: beside other work a page costs
            // the processor itself more now and then, a slower feed costs it every time.
            for attempt in 1...3 {
                let transport = StandInTransport()
                let data = agentOutput(bytes: chunkBytes).base64EncodedString()
                transport.mode = .pages(try transport.page((1...chunks).map { (Int64($0), data) }, more: true))
                let presentation = TerminalPresentation(sessionID: "feed-\(name)-\(attempt)", state: .running, transport: transport, onError: { _ in }, onIdle: {})
                host.bind(presentation); host.layoutSubtreeIfNeeded()
                try await waitUntil("feed-\(name)") { transport.pageCosts.count >= 45 }
                presentation.dispose()
                let costs = Array(transport.pageCosts.dropFirst(5))
                var entry = stats(costs)
                entry["per_chunk_p50"] = ((entry["p50"] ?? 0) / Double(chunks) * 1000).rounded() / 1000
                entry["attempts"] = Double(attempt)
                feed[name] = entry
                if name != "64KiB" || (entry["p50"] ?? .infinity) <= feedBar { break }
            }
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
            try await waitUntil("typing-\(index)") { typing.encodes > index }
        }
        report["send_call_ms"] = stats(sends)
        report["send_encode_off_main_actor_ms"] = stats(await typing.encoder.costs)

        // Wake: output appears at a random moment; how long until the loop takes it,
        // with the runtime's wait (the bar) and without it (an older runtime).
        let echo = Data("a".utf8).base64EncodedString()
        for (key, offersWait) in [("wake_to_feed_ms", true), ("wake_to_feed_without_wait_ms", false)] {
            let waking = StandInTransport(); waking.offersWait = offersWait
            let woken = TerminalPresentation(sessionID: "waking", state: .running, transport: waking, onError: { _ in }, onIdle: {})
            host.bind(woken); host.layoutSubtreeIfNeeded()
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(Int.random(in: 5...150)))
                waking.makeAvailable(echo)
                try await waitUntil(key) { waking.available == nil }
            }
            report[key] = stats(waking.wakes)
            woken.dispose()
        }
        typed.dispose()
        window.close()

        let feed64 = (feed["64KiB"] as? [String: Double])?["p50"] ?? .infinity
        let wake = (report["wake_to_feed_ms"] as? [String: Double])?["p50"] ?? .infinity
        let pass = feed64 <= feedBar && wake <= wakeBar
        report["bars"] = ["feed_64KiB_page_p50_ms": "≤ \(feedBar) (SP1)", "wake_to_feed_p50_ms": "≤ \(wakeBar) (SP1)"]
        report["pass"] = pass
        report["enforced"] = enforce
        let json = try JSONSerialization.data(withJSONObject: printable(report), options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: json, as: UTF8.self))
        let line = String(format: "terminal path: 64 KiB page p50 %.2f ms (bar ≤ %.0f), wake-to-feed p50 %.1f ms (bar ≤ %.0f): %@\n",
                          feed64, feedBar, wake, wakeBar, pass ? "pass" : enforce ? "FAIL" : "over a bar (not enforced)")
        FileHandle.standardError.write(Data(line.utf8))
        exit(enforce && !pass ? 1 : 0)
    }
}
