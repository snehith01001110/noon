import Foundation

/// Where `RuntimeClient` delivers a request's reply: a caller's continuation
/// (`request`) or a `RuntimeReply` awaited later (`submit`).
struct RuntimeReplySink: Sendable {
    let deliver: @Sendable (Result<JSONValue, any Error>) -> Void
    init(_ deliver: @escaping @Sendable (Result<JSONValue, any Error>) -> Void) { self.deliver = deliver }
    func resume(returning value: JSONValue) { deliver(.success(value)) }
    func resume(throwing error: any Error) { deliver(.failure(error)) }
}

/// A request already on its way to the runtime (SP1); its reply is awaited once.
public final class RuntimeReply: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<JSONValue, any Error>?
    private var waiter: CheckedContinuation<JSONValue, any Error>?

    fileprivate func deliver(_ outcome: Result<JSONValue, any Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = outcome
        let waiting = waiter; waiter = nil
        lock.unlock()
        waiting?.resume(with: outcome)
    }

    /// The reply, or the request's failure. Call once.
    public func value() async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result { lock.unlock(); continuation.resume(with: result) }
            else { waiter = continuation; lock.unlock() }
        }
    }
}

extension RuntimeClient {
    /// Sends a request now and returns before its reply (SP1). Requests submitted one
    /// after another are admitted on the client's state queue and written to the
    /// runtime's input by its one write queue in that order, so a caller that submits
    /// from one serial context (the terminal's input) can keep two in flight in order.
    public func submit(_ method: String, params: JSONValue, timeout: TimeInterval = 15) -> RuntimeReply {
        let reply = RuntimeReply()
        do { try submit(method, params: params, timeout: timeout, reply: RuntimeReplySink { reply.deliver($0) }) }
        catch { reply.deliver(.failure(error)) }
        return reply
    }
}
