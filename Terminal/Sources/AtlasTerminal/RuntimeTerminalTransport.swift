import AtlasCore
import Foundation

@MainActor
protocol TerminalTransport: AnyObject {
    /// How long a poll may wait at the runtime for output (`output_wait_v1`); nil when
    /// the runtime can't, and the loop sleeps between polls instead.
    func outputWait() async -> Duration?
    /// A page of output after `after`, its chunks already decoded off the main actor.
    func output(sessionID: String, after: Int64, wait: Duration?, pageBytes: Int?) async throws -> TerminalOutputPage
    func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll?
    func newestOutput(sessionID: String) async throws -> TerminalOutputPage?
    func catchUpOutput(sessionID: String, after: Int64, pageBytes: Int) async throws -> TerminalOutputPage?
    func earlierOutput(sessionID: String, after: Int64, before: Int64, bytes: Int) async throws -> TerminalOutputPage?
    /// Sends one input chunk off the main actor and returns once it is on its way:
    /// chunks sent one after another reach the runtime in that order. Await the receipt
    /// for the runtime's answer.
    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt
    func resize(sessionID: String, columns: Int, rows: Int) async throws
}

extension TerminalTransport {
    func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll? { nil }
    func newestOutput(sessionID: String) async throws -> TerminalOutputPage? { nil }
    func catchUpOutput(sessionID: String, after: Int64, pageBytes: Int) async throws -> TerminalOutputPage? { nil }
    func earlierOutput(sessionID: String, after: Int64, before: Int64, bytes: Int) async throws -> TerminalOutputPage? { nil }
}

struct TerminalOutputPoll: Sendable {
    let value: @Sendable () async throws -> TerminalOutputPage
}

/// An input chunk handed to the transport; `sent` says whether it is on its way (false:
/// refused before sending, and `reply` throws why); `reply` waits for the runtime's answer.
struct TerminalInputReceipt: Sendable {
    let sent: @Sendable () async -> Bool
    let reply: @Sendable () async throws -> Void
    init(sent: @escaping @Sendable () async -> Bool = { true }, reply: @escaping @Sendable () async throws -> Void) {
        self.sent = sent; self.reply = reply
    }
}

/// A page of terminal output with each chunk's base64 decoded (SP1: off the main actor).
struct TerminalOutputPage: Sendable {
    struct Chunk: Sendable { let seq: Int64; let bytes: Data }
    let chunks: [Chunk]; let firstAvailable: Int64?; let truncated: Bool; let hasMore: Bool
    let omittedPrefixBytes: Int?
    let catchUpPreview: Bool
    init(_ page: OutputPage) throws {
        chunks = try page.chunks.map {
            guard let bytes = Data(base64Encoded: $0.data) else { throw RuntimeFailure("Invalid terminal output encoding") }
            return Chunk(seq: $0.seq, bytes: bytes)
        }
        if let omitted = page.omittedPrefixBytes {
            guard omitted > 0, chunks.count == 1, let first = chunks.first, first.seq < Int64.max else {
                throw RuntimeFailure("Invalid terminal preview boundary")
            }
        }
        omittedPrefixBytes = page.omittedPrefixBytes
        catchUpPreview = page.catchUpPreview == true
        firstAvailable = page.firstAvailable; truncated = page.truncated; hasMore = page.hasMore
    }
}

/// Encodes and sends a terminal's input off the main actor, one chunk at a time, so
/// chunks are submitted to the client in the order they were handed over (SP1).
actor TerminalTransportActor {
    let client: RuntimeClient
    let instance: Int64?
    init(_ client: RuntimeClient, instance: Int64?) { self.client = client; self.instance = instance }
    func submit(_ method: String, sessionID: String, bytes: Data) -> RuntimeReply {
        client.submit(method, params: client.terminalControlParams(["id": .string(sessionID), "data": .string(bytes.base64EncodedString())], instance: instance))
    }
}

/// An authoritative runtime snapshot, never an inference from a failed write.
struct TerminalControlEnded: Error {
    let state: SessionState
}

@MainActor
final class RuntimeTerminalTransport: TerminalTransport {
    /// Whose terminal: a task's (`session.*`) or one of the user's own (`terminal.*`, T1),
    /// which take the same requests and answer the same pages.
    enum Kind: String, Sendable { case session, terminal }
    let client: RuntimeClient
    let kind: Kind
    let instance: Int64?
    private let sender: TerminalTransportActor
    private var waits: Bool?
    init(_ client: RuntimeClient, kind: Kind = .session, instance: Int64? = nil) {
        self.client = client; self.kind = kind; self.instance = instance
        sender = TerminalTransportActor(client, instance: instance)
    }
    /// The runtime holds a waited poll up to 5 s; 2 s keeps a hidden terminal's idle polls rare.
    static let outputWait: Duration = .seconds(2)
    func outputWait() async -> Duration? {
        // A runtime with terminals always holds their polls.
        if kind == .terminal { return Self.outputWait }
        if waits == nil { waits = await client.supportsOutputWait() }
        return waits == true ? Self.outputWait : nil
    }
    /// TP5: off the main actor from request to decoded chunks, so a page reaches the
    /// output loop with one hop to the main actor, not two.
    nonisolated func output(sessionID: String, after: Int64, wait: Duration?, pageBytes: Int?) async throws -> TerminalOutputPage {
        var params: [String: JSONValue] = ["id": .string(sessionID), "after": .number(Double(after))]
        if let pageBytes { params["page_bytes"] = .number(Double(pageBytes)) }
        if let wait { params["wait_ms"] = .number(Double(wait.components.seconds * 1000)) }
        // A held reply is never late: the client's timeout runs from the request, past the wait.
        // SP2: the page is decoded straight into its type on the client's decoding queue.
        let page: OutputPage
        do {
            page = try await client.request("\(kind.rawValue).output", params: .object(params), timeout: 15 + Double(wait?.components.seconds ?? 0),
                                            as: OutputPage.self)
        } catch where kind == .terminal && Self.gone(error) { throw TerminalControlEnded(state: .exited) }
        // The chunks' base64 too: a full page of busy output is about 1 ms per read.
        return try TerminalOutputPage(page)
    }
    nonisolated func newestOutput(sessionID: String) async throws -> TerminalOutputPage? {
        guard kind == .session, client.supportsOutputTail else { return nil }
        return try await sessionOutput(["id": .string(sessionID), "tail_bytes": .number(Double(SSHHistoryPageSize.previewBytes)),
                                        "compact_tail": .bool(true)])
    }
    nonisolated func catchUpOutput(sessionID: String, after: Int64, pageBytes: Int) async throws -> TerminalOutputPage? {
        guard kind == .session, client.isSSHHost, client.supportsOutputTail else { return nil }
        return try await sessionOutput(["id": .string(sessionID), "after": .number(Double(after)),
                                        "page_bytes": .number(Double(pageBytes)),
                                        "preview_if_behind": .number(Double(SSHHistoryPageSize.previewBytes))])
    }
    nonisolated func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll? {
        guard kind == .session, let reply = client.submitOutputPoll(sessionID: sessionID, stream: stream, after: after, wait: wait) else { return nil }
        return TerminalOutputPoll(value: { try await TerminalOutputPage(reply.value()) })
    }
    nonisolated func earlierOutput(sessionID: String, after: Int64, before: Int64, bytes: Int) async throws -> TerminalOutputPage? {
        guard kind == .session, client.supportsOutputTail else { return nil }
        return try await sessionOutput(["id": .string(sessionID), "after": .number(Double(after)),
                                        "before": .number(Double(before)), "page_bytes": .number(Double(bytes))])
    }
    private nonisolated func sessionOutput(_ fields: [String: JSONValue]) async throws -> TerminalOutputPage {
        let page = try await client.request("session.output", params: .object(fields), as: OutputPage.self)
        return try TerminalOutputPage(page)
    }
    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt {
        let reply = await sender.submit("\(kind.rawValue).input", sessionID: sessionID, bytes: bytes)
        let (client, kind) = (client, kind)
        return TerminalInputReceipt(sent: { await reply.sent() }) {
            try await Self.control(client, kind: kind, sessionID: sessionID) { try await reply.value() }
        }
    }
    func resize(sessionID: String, columns: Int, rows: Int) async throws {
        let params = client.terminalControlParams(["id": .string(sessionID), "cols": .number(Double(columns)), "rows": .number(Double(rows))], instance: instance)
        try await Self.control(client, kind: kind, sessionID: sessionID) { [client, kind] in
            try await client.request("\(kind.rawValue).resize", params: params)
        }
    }
    private nonisolated static func control(_ client: RuntimeClient, kind: Kind, sessionID: String,
                                            _ request: @Sendable () async throws -> JSONValue) async throws {
        do { _ = try await request() }
        catch {
            // A user's terminal says itself that it ended (`terminal.list`); one the
            // runtime no longer has (closed, its service restarted) has ended.
            guard kind == .session else { throw gone(error) ? TerminalControlEnded(state: .exited) : error }
            // A single read after a rejected control closes the exit/poll race.
            // Do not retry input or hide transport failures, unknown sessions,
            // or errors while the authoritative process is still active.
            if !Task.isCancelled, let failure = error as? RuntimeFailure, failure.code == "operation_failed",
               let snapshot = try? await client.snapshot(),
               let session = snapshot.sessions.first(where: { $0.id == sessionID }), !session.state.isActive {
                throw TerminalControlEnded(state: session.state)
            }
            throw error
        }
    }
    /// T1: the runtime's answer for a user's terminal it no longer has.
    private nonisolated static func gone(_ error: any Error) -> Bool {
        (error as? RuntimeFailure)?.message.hasPrefix("No such terminal") == true
    }
}
