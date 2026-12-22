import Foundation
import NoonLinkFFI
import Security

// PH9: the phone's connection to the Mac, over NoonLink (noon-phone/link, iroh): dialled
// by the Mac's endpoint ID, directly when the phone can reach it, else through the Mac's
// one relay; end to end encrypted either way. NoonLink's calls block, so each link has a
// thread that reads and a queue that writes; neither is the main thread.

public enum NoonLinkError: Error, LocalizedError, Equatable {
    /// The Mac didn't answer: Noon closed, the Mac asleep or offline, a network that
    /// blocks it.
    case unreachable(String)
    /// PH12: this phone couldn't reach the Mac's relay (named by its host), so the Mac
    /// couldn't be reached through it either.
    case relayUnreachable(String)
    case failed(String)
    /// The Mac's gateway closed the connection with a code and words (1 not paired, 2
    /// the code used or expired, 3 Noon not ready, 4 removed).
    case refused(code: Int32, String)

    public var errorDescription: String? {
        switch self {
        case let .unreachable(why): "The Mac didn’t answer (\(why))."
        case let .relayUnreachable(host): "Can’t reach the relay \(host)."
        case let .failed(why): why
        case let .refused(_, words): words
        }
    }
}

/// A dial that can be given up from another thread, only while its endpoint is there.
private final class Dial: @unchecked Sendable {
    private let lock = NSLock()
    private var endpoint: OpaquePointer?
    private var cancelled = false
    var givenUp: Bool { lock.withLock { cancelled } }
    func began(_ endpoint: OpaquePointer) {
        lock.withLock {
            self.endpoint = endpoint
            if cancelled { noon_link_cancel(endpoint) }
        }
    }
    /// The dial returned; its endpoint may be freed from here on. False: nobody wants it.
    func ended() -> Bool { lock.withLock { endpoint = nil; return !cancelled } }
    func giveUp() {
        lock.withLock {
            cancelled = true
            if let endpoint { noon_link_cancel(endpoint) }
        }
    }
}

public final class NoonLink: @unchecked Sendable {
    public enum Route: Int32, Sendable { case unknown = 0, relay = 1, direct = 2 }

    private let endpoint: OpaquePointer
    private let connection: OpaquePointer
    private let writes = DispatchQueue(label: "dev.thenoonlight.noon.link.write")
    private let reader = DispatchGroup()
    private let lock = NSCondition()
    private var closing = false
    /// PH19: bytes given to `onData` that `took` hasn't said were used. Past the limit the
    /// reader waits, so a fast Mac can't fill the phone's memory.
    private var untaken = 0
    private static let untakenLimit = 256 << 10

    private init(endpoint: OpaquePointer, connection: OpaquePointer) {
        self.endpoint = endpoint; self.connection = connection
    }

    /// The public ID of a 32-byte secret key: what the Mac lets in.
    public static func publicID(of key: Data) -> String? {
        guard key.count == 32 else { return nil }
        var out = [CChar](repeating: 0, count: 128)
        let length = key.withUnsafeBytes { noon_link_public_id($0.bindMemory(to: UInt8.self).baseAddress, &out, out.count) }
        return length > 0 ? String(cString: out) : nil
    }

    /// 32 random bytes: a phone's key, made once and kept in its Keychain.
    public static func newKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        return Data(bytes)
    }

    /// Dials the Mac and starts reading: `onData` for each chunk the Mac sends, then
    /// `onClose` once (nil when the Mac ended the stream or `close()` was called).
    /// Cancelling the task gives up at once (PH20): two endpoints with one key, the old
    /// one still dialling, would take the relay's traffic from each other.
    /// `relayRoot` (a DER certificate) is for tests against a relay on the Mac.
    public static func connect(key: Data, mac: String, relay: String?, addrs: [String], relayRoot: Data? = nil,
                               timeout: Duration = .seconds(15), relayOnly: Bool = false,
                               onData: @escaping @Sendable (Data) -> Void,
                               onClose: @escaping @Sendable (Error?) -> Void) async throws -> NoonLink {
        guard key.count == 32 else { throw NoonLinkError.failed("This phone’s key is damaged: pair it again.") }
        let milliseconds = UInt32(clamping: timeout.components.seconds * 1000)
        let dial = Dial()
        let link: NoonLink = try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                let endpoint = key.withUnsafeBytes { bytes in
                    (relayRoot ?? Data()).withUnsafeBytes { root in
                        noon_link_bind(bytes.bindMemory(to: UInt8.self).baseAddress, relay,
                                       relayRoot == nil ? nil : root.bindMemory(to: UInt8.self).baseAddress, root.count,
                                       relayOnly ? UInt32(NOON_LINK_RELAY_ONLY) : 0)
                    }
                }
                guard let endpoint else {
                    continuation.resume(throwing: NoonLinkError.failed("Couldn’t start the connection: \(lastError())."))
                    return
                }
                dial.began(endpoint)
                let connected = noon_link_connect(endpoint, mac, relay, addrs.joined(separator: ","), milliseconds)
                guard dial.ended(), let connection = connected else {
                    if let connected { noon_link_conn_free(connected) }
                    let why = lastError()
                    // PH17: the Mac answered, and turned this phone away.
                    let refused = noon_link_last_refusal()
                    if refused > 0 {
                        noon_link_free(endpoint)
                        continuation.resume(throwing: NoonLinkError.refused(code: refused, why))
                        return
                    }
                    // PH12: the relay itself out of reach, or the Mac not there.
                    let relayAnswers = relay == nil || (0..<20).contains { _ in
                        dial.givenUp || noon_link_relay_connected(endpoint, 100) != 0
                    }
                    noon_link_free(endpoint)
                    if !relayAnswers, let relay {
                        continuation.resume(throwing: NoonLinkError.relayUnreachable(relayHost(relay)))
                    } else {
                        continuation.resume(throwing: NoonLinkError.unreachable(why))
                    }
                    return
                }
                continuation.resume(returning: NoonLink(endpoint: endpoint, connection: connection))
            }
        } } onCancel: { dial.giveUp() }
        link.startReading(onData: onData, onClose: onClose)
        return link
    }

    private func startReading(onData: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        reader.enter()
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 64 << 10)
            var ending: Error?
            while true {
                let count = noon_link_read(connection, &buffer, buffer.count)
                if count > 0 {
                    // This block runs as long as the link: without a pool of its own, what
                    // the receiver autoreleases (JSON) stays until the link closes.
                    autoreleasepool { onData(Data(buffer[0..<count])) }
                    given(count)
                    continue
                }
                if count < 0, !isClosing { ending = NoonLinkError.failed("The connection dropped: \(Self.lastError()).") }
                // The Mac's own words, when its gateway closed the connection with a code.
                if !isClosing, let refused = closeReason() { ending = refused }
                break
            }
            reader.leave()
            onClose(ending)
        }
    }

    private func given(_ count: Int) {
        lock.withLock {
            untaken += count
            while untaken >= Self.untakenLimit, !closing { lock.wait() }
        }
    }
    /// The owner is done with `count` bytes of what `onData` gave it. Every byte is owed
    /// this, or reading stops.
    public func took(_ count: Int) { lock.withLock { untaken -= count; lock.signal() } }

    private var isClosing: Bool { lock.withLock { closing } }

    /// Sends in order; after `close()` nothing more is sent.
    public func send(_ data: Data) {
        writes.async { [self] in
            guard !isClosing, !data.isEmpty else { return }
            let written = data.withUnsafeBytes { noon_link_write(connection, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            // A failed write ends the read as well; the reader reports it.
            if written < 0 { noon_link_conn_shutdown(connection) }
        }
    }

    private func closeReason() -> NoonLinkError? {
        var out = [CChar](repeating: 0, count: 512)
        let code = noon_link_close_reason(connection, &out, out.count)
        guard code > 0 else { return nil }
        return .refused(code: code, String(cString: out))
    }

    /// How the connection runs now; unknown once closing. Read under the lock, so
    /// close() (which frees the handles only after `closing` is set) can't free them
    /// meanwhile.
    public var route: Route {
        lock.withLock { closing ? .unknown : Route(rawValue: noon_link_route(connection)) ?? .unknown }
    }

    /// Ends the connection (once), then frees it when the reader and the writes are done.
    public func close() {
        let first = lock.withLock { () -> Bool in
            defer { closing = true; lock.broadcast() }
            return !closing
        }
        guard first else { return }
        noon_link_conn_shutdown(connection)
        let (endpoint, connection, writes, reader) = (endpoint, connection, writes, reader)
        writes.async {
            reader.wait()
            noon_link_conn_free(connection)
            noon_link_free(endpoint)
        }
    }

    deinit { close() }

    static func lastError() -> String {
        guard let text = noon_link_last_error() else { return "unknown error" }
        let message = String(cString: text)
        return message.isEmpty ? "unknown error" : message
    }
}

/// A relay's name for words (`https://relay.example.com/?token=…` → `relay.example.com`).
func relayHost(_ relay: String) -> String {
    URL(string: relay)?.host ?? relay
}
