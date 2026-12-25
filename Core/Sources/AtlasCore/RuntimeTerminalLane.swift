import Foundation

/// Selects a terminal relay without sharing its I/O queues with the primary.
final class RuntimeTerminalLane: @unchecked Sendable {
    static let lost = RuntimeFailure("The terminal channel disconnected. Some input may not have arrived.", code: "terminal_lane_lost")
    private static let controls: Set<String> = [
        "session.input", "session.resize", "session.interrupt", "terminal.input", "terminal.resize",
    ]
    private let lock = NSLock()
    private var relay: RuntimeClient?
    private var ready = false
    private var closed = false
    private var offered = false
    private var outputTail = false
    private var outputNext = false

    var isActive: Bool { lock.withLock { ready } }
    var hasOutputTail: Bool { lock.withLock { outputTail } }

    func noteOutputTail(_ available: Bool) { lock.withLock { outputTail = available } }
    func noteOutputNext(_ available: Bool) { lock.withLock { outputNext = available } }

    var outputNextRelay: RuntimeClient? { lock.withLock { ready && outputNext ? relay : nil } }

    func route(_ method: String, params: JSONValue) -> RuntimeClient? {
        // A fresh preview can arrive while the old terminal still has output
        // queued. Keep it on the primary, where it can travel independently.
        let output = (method == "session.output" && params["before"] == .null && params["compact_tail"] != .bool(true))
            || method == "terminal.output"
        guard output || (Self.controls.contains(method) && params["instance"] != .null) else { return nil }
        return lock.withLock { ready ? relay : nil }
    }

    func parameters(_ fields: [String: JSONValue], instance: Int64?) -> JSONValue {
        guard let instance, lock.withLock({ offered }) else { return .object(fields) }
        var params = fields
        params["instance"] = .number(Double(instance))
        return .object(params)
    }

    func connect(hello: JSONValue, transport: RuntimeTransport) async throws -> Bool {
        guard case .array(let capabilities) = hello["capabilities"],
              capabilities.contains(.string("terminal_lane_v1")),
              let token = hello["terminal_lane_token"].string else { return false }
        lock.withLock { offered = true }
        let child = try RuntimeClient(transport: transport, beforeOutputDelivery: nil, terminalLaneRelay: true)
        guard lock.withLock({ begin(child) }) else { child.disconnect(); return false }
        child.onDisconnect { [weak self, weak child] _ in
            if let child { self?.retire(child) }
        }
        do {
            let attached = try await child.request("terminal.lane", params: .object(["token": .string(token)]), timeout: 4)
            try Task.checkCancellation()
            if attached["connected"] == .bool(true), lock.withLock({ activate(child) }) { return true }
            retire(child); child.disconnect()
            return false
        } catch {
            retire(child); child.disconnect()
            throw error
        }
    }

    private func begin(_ child: RuntimeClient) -> Bool {
        guard !closed, relay == nil else { return false }
        relay = child
        return true
    }

    private func activate(_ child: RuntimeClient) -> Bool {
        guard relay === child else { return false }
        ready = true
        return true
    }

    private func retire(_ child: RuntimeClient) {
        lock.withLock {
            guard relay === child else { return }
            relay = nil
            ready = false
        }
    }

    func close() {
        let child = lock.withLock {
            closed = true
            ready = false
            outputTail = false
            outputNext = false
            let child = relay
            relay = nil
            return child
        }
        child?.disconnect()
    }
}

extension RuntimeClient {
    public var hasTerminalLane: Bool { terminalLane.isActive }
    public var supportsOutputTail: Bool { isSSHHost && terminalLane.hasOutputTail }

    /// Continue a cursor only on the already negotiated terminal relay. If it
    /// leaves, the caller starts from its last displayed cursor on the primary.
    public func submitOutputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> RuntimeTypedReply<OutputPage>? {
        guard let relay = terminalLane.outputNextRelay else { return nil }
        let params: JSONValue = .object([
            "id": .string(sessionID), "output_stream": .string(stream),
            "after": after.map { .number(Double($0)) } ?? .string("next"),
            "wait_ms": .number(Double(wait.components.seconds * 1000)),
        ])
        return relay.submit("session.output", params: params, timeout: 15 + Double(wait.components.seconds), as: OutputPage.self)
    }

    /// Opens one secondary channel on the already connected SSH master.
    @discardableResult public func connectTerminalLane(hello: JSONValue, transport: RuntimeTransport) async throws -> Bool {
        try await terminalLane.connect(hello: hello, transport: transport)
    }

    /// Bind controls to the task run or shell they were issued for even after
    /// the connection falls back to its primary. Older helpers take their usual fields.
    public func terminalControlParams(_ fields: [String: JSONValue], instance: Int64?) -> JSONValue {
        terminalLane.parameters(fields, instance: instance)
    }

    public static func isTerminalLaneLost(_ error: any Error) -> Bool {
        (error as? RuntimeFailure)?.code == RuntimeTerminalLane.lost.code
    }
}
