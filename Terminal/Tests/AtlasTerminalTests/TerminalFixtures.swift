import AppKit
import Foundation
import AtlasCore
@testable import AtlasTerminal

// The terminal tests' stand-in runtime and off-screen host, shared by their suites.

@MainActor
final class FixtureTransport: TerminalTransport {
    var chunks: [(Int64, Data)] = []
    var inputs: [Data] = []
    var sizes: [(Int, Int)] = []
    var cursors: [Int64] = []
    var inFlightOutput = 0
    var maximumOutput = 0
    var inputDelay: Duration = .milliseconds(1)
    var droppedThrough: Int64 = 0
    var holdNextOutput = false
    var heldOutput: CheckedContinuation<Void, Never>?
    /// SP1: the wait this transport offers (`output_wait_v1`), and whether a waited poll
    /// is held (as the runtime does) or answered at once (its waiters full).
    var wait: Duration?
    var holdsWaits = true
    private var waiting: [(token: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    /// Input as the runtime would receive it (in submission order), and replies outstanding.
    var inputsInFlight = 0
    var maximumInputsInFlight = 0
    var randomInputDelay = false
    /// Input printed back as output, as a terminal's echo.
    var echoesInput = false
    /// SP2: every Nth chunk is refused before it is sent (the client's bound), and isn't received.
    var refuseEvery: Int?
    var inputCalls = 0
    var refusals = 0
    var loseNextOutput = false
    var makeOutputPoll: ((String, Int64?) -> TerminalOutputPoll?)?
    var loseNextInputReply = false
    var tailStart: Int64?
    var tailOmittedPrefix: Int?
    var offersCatchUpPreview = false
    var catchUpReads = 0
    var historyReads = 0
    var holdEarlierOutput = false
    var heldEarlierOutput: CheckedContinuation<Void, Never>?

    func releaseOutput() { let continuation = heldOutput; heldOutput = nil; continuation?.resume() }

    func append(_ text: String) {
        chunks.append(((chunks.last?.0 ?? droppedThrough) + 1, Data(text.utf8)))
        let woken = waiting; waiting = []
        for waiter in woken { waiter.continuation.resume() }
    }
    func outputWait() async -> Duration? { wait }
    func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll? {
        makeOutputPoll?(stream, after)
    }
    func output(sessionID: String, after: Int64, wait: Duration?, pageBytes: Int?) async throws -> TerminalOutputPage {
        cursors.append(after); inFlightOutput += 1; maximumOutput = max(maximumOutput, inFlightOutput)
        defer { inFlightOutput -= 1 }
        try await Task.sleep(for: .milliseconds(2))
        if loseNextOutput {
            loseNextOutput = false
            throw RuntimeFailure("Fixture terminal channel closed.", code: "terminal_lane_lost")
        }
        if let wait, holdsWaits, !chunks.contains(where: { $0.0 > after }) {
            // Held until output is appended or the wait passes, as the runtime holds it.
            let token = UUID()
            await withCheckedContinuation { continuation in
                waiting.append((token, continuation))
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: wait)
                    guard let self, let index = waiting.firstIndex(where: { $0.token == token }) else { return }
                    waiting.remove(at: index).continuation.resume()
                }
            }
        }
        let page = try outputPage(after: after, before: nil)
        if holdNextOutput {
            holdNextOutput = false
            await withCheckedContinuation { heldOutput = $0 }
        }
        return page
    }

    func newestOutput(sessionID: String) async throws -> TerminalOutputPage? {
        try tailStart.map { try outputPage(after: $0 - 1, before: nil, omitted: tailOmittedPrefix) }
    }
    func catchUpOutput(sessionID: String, after: Int64, pageBytes: Int) async throws -> TerminalOutputPage? {
        guard offersCatchUpPreview, let newest = chunks.last, newest.0 > after else { return nil }
        catchUpReads += 1
        return try outputPage(after: newest.0 - 1, before: nil, catchUpPreview: true)
    }
    func earlierOutput(sessionID: String, after: Int64, before: Int64, bytes: Int) async throws -> TerminalOutputPage? {
        historyReads += 1
        if holdEarlierOutput {
            holdEarlierOutput = false
            await withCheckedContinuation { heldEarlierOutput = $0 }
        }
        return try outputPage(after: after, before: before)
    }
    func releaseEarlierOutput() {
        let held = heldEarlierOutput; heldEarlierOutput = nil; held?.resume()
    }
    func outputPage(after: Int64, before: Int64?, omitted: Int? = nil, catchUpPreview: Bool = false) throws -> TerminalOutputPage {
        let selected = chunks.filter { $0.0 > after && $0.0 < (before ?? .max) }
        let page = try JSONValue.object([
            "chunks": .array(selected.prefix(32).map {
                .object(["seq": .number(Double($0.0)), "data": .string($0.1.dropFirst(omitted ?? 0).base64EncodedString())])
            }), "first_available": chunks.first.map { .number(Double($0.0)) } ?? .null,
            "retention_bytes": .number(1_048_576), "truncated": .bool(after < droppedThrough), "more": .bool(selected.count > 32),
            "omitted_prefix_bytes": omitted.map { .number(Double($0)) } ?? .null,
            "catch_up_preview": .bool(catchUpPreview),
        ]).decode(OutputPage.self)
        return try TerminalOutputPage(page)
    }
    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt {
        inputCalls += 1
        if let refuseEvery, inputCalls % refuseEvery == 0 {
            refusals += 1
            return TerminalInputReceipt(sent: { false }) { throw RuntimeFailure("Not sent.", code: "not_sent") }
        }
        inputs.append(bytes)
        if echoesInput { append(String(decoding: bytes, as: UTF8.self)) }
        inputsInFlight += 1; maximumInputsInFlight = max(maximumInputsInFlight, inputsInFlight)
        let delay = randomInputDelay ? .microseconds(Int.random(in: 0...1500)) : inputDelay
        let lost = loseNextInputReply
        loseNextInputReply = false
        return TerminalInputReceipt { @MainActor [weak self] in
            defer { self?.inputsInFlight -= 1 }
            try await Task.sleep(for: delay)
            if lost { throw RuntimeFailure("Fixture terminal channel closed.", code: "terminal_lane_lost") }
        }
    }
    func resize(sessionID: String, columns: Int, rows: Int) async throws { sizes.append((columns, rows)) }
}

@MainActor
func eventually(_ condition: () -> Bool, attempts: Int = 200) async throws {
    for _ in 0..<attempts {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw RuntimeFailure("Timed out waiting for terminal fixture")
}

@MainActor
func visibleHost() -> (NSWindow, TerminalHostView) {
    _ = NSApplication.shared
    // Off screen, so checks never show windows to the user; ordered in, it still draws and counts as visible.
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = TerminalHostView(frame: window.contentView!.bounds)
    window.contentView = host
    window.orderFront(nil)
    return (window, host)
}

@MainActor
func screen(_ value: TerminalPresentation) -> String {
    String(decoding: value.terminalView.getTerminal().getBufferAsData(), as: UTF8.self)
}
