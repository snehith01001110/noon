import Foundation

/// Where `RuntimeClient` delivers a request's reply, undecoded (SP2): a caller's
/// continuation (`request`) or a `RuntimeReply` awaited later (`submit`). `deliver`
/// runs on the client's state queue, so it only hands the frame on; `admitted` runs
/// there too, once the request is on the write queue (it is never called for a
/// request refused before sending).
struct RuntimeReplySink: Sendable {
    let deliver: @Sendable (Result<RuntimeReplyData, any Error>) -> Void
    var admitted: (@Sendable () -> Void)?
    init(admitted: (@Sendable () -> Void)? = nil, _ deliver: @escaping @Sendable (Result<RuntimeReplyData, any Error>) -> Void) {
        self.deliver = deliver; self.admitted = admitted
    }
    func resume(returning value: RuntimeReplyData) { deliver(.success(value)) }
    func resume(throwing error: any Error) { deliver(.failure(error)) }

    /// A sink that decodes the reply as `T` on `RuntimeClient.decoding`, never the state queue.
    static func decoding<T: Decodable & Sendable>(_ type: T.Type, admitted: (@Sendable () -> Void)? = nil,
                                                    _ resume: @escaping @Sendable (Result<T, any Error>) -> Void) -> RuntimeReplySink {
        RuntimeReplySink(admitted: admitted) { outcome in
            switch outcome {
            case .failure(let error): resume(.failure(error))
            case .success(let reply): RuntimeClient.decoding.async { resume(Result { try reply.decode(T.self) }) }
            }
        }
    }
}

/// A request already on its way to the runtime (SP1); its reply is awaited once.
public typealias RuntimeReply = RuntimeTypedReply<JSONValue>

public final class RuntimeTypedReply<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, any Error>?
    private var waiter: CheckedContinuation<Value, any Error>?
    /// Whether the client put the request on its write queue (true), or refused it
    /// before sending (false); nil until it decided.
    private var sentState: Bool?
    private var sentWaiters: [CheckedContinuation<Bool, Never>] = []

    fileprivate func markSent(_ sent: Bool) {
        lock.lock()
        guard sentState == nil else { lock.unlock(); return }
        sentState = sent
        let waiting = sentWaiters; sentWaiters = []
        lock.unlock()
        for waiter in waiting { waiter.resume(returning: sent) }
    }

    fileprivate func deliver(_ outcome: Result<Value, any Error>) {
        // An outcome before the request was admitted means it was never sent.
        markSent(false)
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = outcome
        let waiting = waiter; waiter = nil
        lock.unlock()
        waiting?.resume(with: outcome)
    }

    /// True once the request is on its way to the runtime (written in submission order);
    /// false when the client refused it before sending (`value()` then throws why).
    /// SP2: the terminal sends input N+1 only after input N is on its way.
    public func sent() async -> Bool {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let sentState { lock.unlock(); continuation.resume(returning: sentState) }
            else { sentWaiters.append(continuation); lock.unlock() }
        }
    }

    /// The reply, or the request's failure. Call once.
    public func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result { lock.unlock(); continuation.resume(with: result) }
            else { waiter = continuation; lock.unlock() }
        }
    }
}

extension RuntimeClient {
    /// A local timeout or a poll refused while an earlier one is outstanding.
    public static func isAwaitingReply(_ error: any Error) -> Bool {
        guard let failure = error as? RuntimeFailure else { return false }
        return failure.code == "local_timeout" || failure.code == "pending"
    }

    /// Sends a request now and returns before its reply (SP1). Requests submitted one
    /// after another are encoded on the client's one encoding queue, admitted on its
    /// state queue and written to the runtime's input by its one write queue, each in
    /// that order, so a caller that submits from one serial context (the terminal's
    /// input) can keep two in flight in order.
    public func submit(_ method: String, params: JSONValue, timeout: TimeInterval = 15) -> RuntimeReply {
        submit(method, params: params, timeout: timeout, as: JSONValue.self)
    }

    func submit<Value: Decodable & Sendable>(_ method: String, params: JSONValue, timeout: TimeInterval,
                                            as type: Value.Type) -> RuntimeTypedReply<Value> {
        let reply = RuntimeTypedReply<Value>()
        let sink = RuntimeReplySink.decoding(type, admitted: { reply.markSent(true) }) { reply.deliver($0) }
        do { try submit(method, params: params, timeout: timeout, reply: sink) }
        catch { reply.deliver(.failure(error)) }
        return reply
    }

    /// The reply as a `JSONValue`, decoded on `decoding` (SP2): never on the client's
    /// state queue, nor on the caller's actor.
    public func request(_ method: String, params: JSONValue = .object([:]), timeout: TimeInterval = 15) async throws -> JSONValue {
        try await request(method, params: params, timeout: timeout, as: JSONValue.self)
    }

    /// The reply's result decoded straight into `T` on `decoding`, without a `JSONValue` in between.
    public func request<T: Decodable & Sendable>(_ method: String, params: JSONValue = .object([:]), timeout: TimeInterval = 15,
                                                 as type: T.Type) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            do { try submit(method, params: params, timeout: timeout, reply: .decoding(T.self) { continuation.resume(with: $0) }) }
            catch { continuation.resume(throwing: error) }
        }
    }

    /// The reply undecoded (SP2): the caller decodes it in its own context (the
    /// inspection queue's detached task), and sizes it by its bytes.
    public func requestReply(_ method: String, params: JSONValue = .object([:]), timeout: TimeInterval = 15) async throws -> RuntimeReplyData {
        try await withCheckedThrowingContinuation { continuation in
            do { try submit(method, params: params, timeout: timeout, reply: RuntimeReplySink { continuation.resume(with: $0) }) }
            catch { continuation.resume(throwing: error) }
        }
    }
}
