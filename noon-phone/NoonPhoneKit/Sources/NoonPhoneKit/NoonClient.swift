import CryptoKit
import Foundation
import NIOCore
import Observation
#if canImport(UIKit)
import UIKit
#endif

// PH4: the phone's connection to Noon on the paired Mac, as the app's screens use it:
// the task list, kept live, and the one terminal on screen. It tries every address the
// pairing lists at once (Tailscale's first), reconnects on its own, and notices a dead
// link when the Mac's pings stop.

@MainActor @Observable
public final class NoonClient {
    public enum Status: Equatable {
        case unpaired
        case connecting
        case connected
        case offline(String)
    }
    public enum TerminalEvent {
        /// The terminal's history starts again (after a reconnect): clear the screen.
        case reset
        case output(Data)
        case ended(String?)
    }

    public private(set) var status: Status
    public private(set) var pairing: PhonePairing?
    public private(set) var macName: String?
    public private(set) var tasks: [PhoneTask] = []
    public private(set) var hasHeardFromMac = false

    private let store: PairingStore
    private var link: SSHLink?
    private var generation = 0
    private var lines = PhoneLineBuffer()
    private var welcomed = false
    private var lastHeard = ContinuousClock.now
    private var connecting: Task<Void, Never>?
    private var consumer: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var failures = 0
    private var wanted = false
    private var refusal: String?
    private var terminal: (id: String, columns: Int, rows: Int, sink: (TerminalEvent) -> Void)?
    /// The Mac pings every 10 s; this long without a byte and the link is dead.
    static let silenceLimit: Duration = .seconds(25)

    public init(store: PairingStore = KeychainPairingStore()) {
        self.store = store
        let saved = store.load()
        pairing = saved
        macName = saved?.mac
        status = saved == nil ? .unpaired : .offline("")
    }

    // MARK: Pairing and lifetime

    public func pair(_ pairing: PhonePairing) {
        disconnect()
        store.save(pairing)
        self.pairing = pairing
        macName = pairing.mac
        tasks = []; hasHeardFromMac = false; failures = 0
        status = .offline("")
        if wanted { connect() }
    }

    public func unpair() {
        disconnect()
        store.clear()
        pairing = nil; macName = nil; tasks = []; hasHeardFromMac = false
        status = .unpaired
    }

    /// The app is on screen (true) or not: connect, or let go of the link.
    public func setActive(_ active: Bool) {
        wanted = active
        if active { failures = 0; connect() } else { disconnect() }
    }

    public func reconnect() {
        disconnect()
        failures = 0
        if wanted { connect() }
    }

    private func connect() {
        guard let pairing, link == nil, connecting == nil else { return }
        retry?.cancel(); retry = nil
        status = .connecting
        generation += 1
        let generation = generation
        refusal = nil
        connecting = Task { [weak self] in
            do {
                let link: SSHLink, events: AsyncStream<LinkEvent>
                do { (link, events) = try await Self.race(pairing, seed: pairing.key) }
                catch SSHLinkError.refused where pairing.nextKey != nil {
                    // The Mac took the phone's own key but the phone didn't hear so.
                    (link, events) = try await Self.race(pairing, seed: pairing.nextKey!)
                    guard let self, generation == self.generation else { link.close(); return }
                    self.promoteNextKey()
                }
                guard let self, generation == self.generation, self.wanted else { link.close(); return }
                self.connected(link, events: events, generation: generation)
            } catch {
                guard let self, generation == self.generation else { return }
                self.connecting = nil
                self.status = .offline(error.localizedDescription)
                self.scheduleRetry()
            }
        }
    }

    private func disconnect() {
        generation += 1
        connecting?.cancel(); connecting = nil
        consumer?.cancel(); consumer = nil
        watchdog?.cancel(); watchdog = nil
        retry?.cancel(); retry = nil
        link?.close(); link = nil
        welcomed = false
        if pairing != nil { status = .offline("") }
    }

    private func connected(_ link: SSHLink, events: AsyncStream<LinkEvent>, generation: Int) {
        connecting = nil
        self.link = link
        lines = PhoneLineBuffer()
        welcomed = false
        lastHeard = .now
        consumer = Task { [weak self] in
            for await event in events {
                guard let self, generation == self.generation else { return }
                switch event {
                case let .data(bytes): self.received(bytes)
                case let .closed(error): self.closed(error); return
                }
            }
        }
        watchdog = Task { [weak self] in
            var beats = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, generation == self.generation else { return }
                beats += 1
                // The Mac lets go of a phone it hasn't heard from in 30 s.
                if beats % 2 == 0 { self.link?.send(PhoneMessage.ping.encoded()) }
                if self.lastHeard.duration(to: .now) > Self.silenceLimit {
                    self.link?.close()
                    return
                }
            }
        }
        link.send(PhoneMessage.hello(version: PhoneProtocol.version, device: Self.deviceName).encoded())
    }

    private func closed(_ error: Error?) {
        let wasWelcomed = welcomed
        link?.close(); link = nil
        consumer = nil
        watchdog?.cancel(); watchdog = nil
        welcomed = false
        let mac = macName ?? "the Mac"
        if let refusal { status = .offline(refusal) }
        else if !wasWelcomed { status = .offline("Noon isn’t open on \(mac).") }
        else { status = .offline((error as? LocalizedError)?.errorDescription ?? "The connection to \(mac) closed.") }
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard wanted, pairing != nil else { return }
        failures += 1
        let delay = [1, 2, 4, 8, 15][min(failures - 1, 4)]
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            self.connect()
        }
    }

    // MARK: Messages

    private func received(_ bytes: Data) {
        lastHeard = .now
        let messages: [Data]
        do { messages = try lines.append(bytes) }
        catch { link?.close(); return }
        for line in messages {
            guard let message = PhoneMessage.decode(line) else { continue }
            handle(message)
        }
    }

    private func handle(_ message: PhoneMessage) {
        switch message {
        case let .welcome(_, mac):
            welcomed = true
            failures = 0
            macName = mac
            hasHeardFromMac = true
            status = .connected
            rekeyIfNeeded()
            if let terminal {
                terminal.sink(.reset)
                send(.open(id: terminal.id, cols: terminal.columns, rows: terminal.rows))
            }
        case let .tasks(list):
            tasks = list
        case let .output(id, data):
            if terminal?.id == id { terminal?.sink(.output(data)) }
        case let .ended(id, reason):
            if terminal?.id == id { terminal?.sink(.ended(reason)) }
        case .rekeyed:
            promoteNextKey()
        case let .error(text):
            refusal = text
        default:
            break
        }
    }

    private func send(_ message: PhoneMessage) { link?.send(message.encoded()) }

    /// The QR code's key works once: on the first connection the phone makes its own and
    /// the Mac puts it in place of the code's. Kept as `nextKey` until the Mac says so.
    private func rekeyIfNeeded() {
        guard var pairing, pairing.rekeyed != true else { return }
        let seed = pairing.nextKey.flatMap { Data(base64Encoded: $0) }
        guard let key = (seed.flatMap { try? Curve25519.Signing.PrivateKey(rawRepresentation: $0) }) ?? Optional(Curve25519.Signing.PrivateKey())
        else { return }
        pairing.nextKey = key.rawRepresentation.base64EncodedString()
        store.save(pairing)
        self.pairing = pairing
        send(.rekey(key: Self.publicKeyText(key.publicKey.rawRepresentation)))
    }

    private func promoteNextKey() {
        guard var pairing, let next = pairing.nextKey else { return }
        pairing.key = next; pairing.nextKey = nil; pairing.rekeyed = true
        store.save(pairing)
        self.pairing = pairing
    }

    static func publicKeyText(_ raw: Data) -> String {
        func field(_ bytes: Data) -> Data { var length = UInt32(bytes.count).bigEndian; return Data(bytes: &length, count: 4) + bytes }
        return "ssh-ed25519 " + (field(Data("ssh-ed25519".utf8)) + field(raw)).base64EncodedString()
    }

    // MARK: The terminal on screen

    public func openTerminal(_ id: String, columns: Int, rows: Int, sink: @escaping (TerminalEvent) -> Void) {
        if let previous = terminal, previous.id != id { send(.close(id: previous.id)) }
        terminal = (id, columns, rows, sink)
        if welcomed { send(.open(id: id, cols: columns, rows: rows)) }
    }

    public func resizeTerminal(_ id: String, columns: Int, rows: Int) {
        guard terminal?.id == id else { return }
        terminal?.columns = columns; terminal?.rows = rows
        if welcomed { send(.resize(id: id, cols: columns, rows: rows)) }
    }

    public func sendInput(_ id: String, _ bytes: Data) {
        guard terminal?.id == id, welcomed, !bytes.isEmpty else { return }
        send(.input(id: id, data: bytes))
    }

    public func closeTerminal(_ id: String) {
        guard terminal?.id == id else { return }
        terminal = nil
        if welcomed { send(.close(id: id)) }
    }

    // MARK: Connecting

    enum LinkEvent: Sendable { case data(Data), closed(Error?) }

    /// Every address at once, each a moment after the one before it; the first that
    /// completes SSH wins and the others close when they finish.
    static func race(_ pairing: PhonePairing, seed text: String) async throws -> (SSHLink, AsyncStream<LinkEvent>) {
        guard let seed = Data(base64Encoded: text),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { throw SSHLinkError.refused }
        let race = Race(count: pairing.hosts.count)
        return try await withCheckedThrowingContinuation { continuation in
            race.start(continuation)
            for (index, host) in pairing.hosts.enumerated() {
                Task.detached {
                    if index > 0 { try? await Task.sleep(for: .milliseconds(250 * index)) }
                    guard !race.isWon else { race.lost(nil); return }
                    let (events, sink) = AsyncStream<LinkEvent>.makeStream()
                    do {
                        let link = try await SSHLink.connect(host: host, port: pairing.port, user: pairing.user, key: key,
                                                             hostKey: pairing.hostKey,
                                                             onData: { sink.yield(.data($0)) },
                                                             onClose: { sink.yield(.closed($0)); sink.finish() })
                        if !race.win((link, events)) { link.close() }
                    } catch {
                        race.lost(error)
                    }
                }
            }
        }
    }

    static var deviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }
}

/// The first link wins; when all fail, the most telling error is thrown: one from a Mac
/// that answered (a changed host key, a refused key) before an unreachable address.
private final class Race: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(SSHLink, AsyncStream<NoonClient.LinkEvent>), Error>?
    private var remaining: Int
    private var won = false
    private var best: Error?
    init(count: Int) { remaining = count }
    func start(_ continuation: CheckedContinuation<(SSHLink, AsyncStream<NoonClient.LinkEvent>), Error>) {
        lock.withLock { self.continuation = continuation }
    }
    var isWon: Bool { lock.withLock { won } }
    func win(_ result: (SSHLink, AsyncStream<NoonClient.LinkEvent>)) -> Bool {
        let resume = lock.withLock { () -> CheckedContinuation<(SSHLink, AsyncStream<NoonClient.LinkEvent>), Error>? in
            remaining -= 1
            guard !won else { return nil }
            won = true
            defer { continuation = nil }
            return continuation
        }
        resume?.resume(returning: result)
        return resume != nil
    }
    func lost(_ error: Error?) {
        let finish = lock.withLock { () -> (CheckedContinuation<(SSHLink, AsyncStream<NoonClient.LinkEvent>), Error>, Error)? in
            remaining -= 1
            if let error {
                let telling = (error as? SSHLinkError).map { $0 == .hostKeyChanged || $0 == .refused } ?? false
                if best == nil || telling { best = error }
            }
            guard !won, remaining == 0, let continuation else { return nil }
            self.continuation = nil
            return (continuation, best ?? SSHLinkError.unreachable(Unreachable(ChannelError.connectTimeout(.seconds(0))).message))
        }
        if let (continuation, error) = finish { continuation.resume(throwing: error) }
    }
}

// MARK: - Where the pairing is kept

public protocol PairingStore: Sendable {
    func load() -> PhonePairing?
    func save(_ pairing: PhonePairing)
    func clear()
}

/// The Keychain, on this device only (never in backups or iCloud Keychain).
public struct KeychainPairingStore: PairingStore {
    let service = "dev.thenoonlight.noon.pairing"
    public init() {}
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "mac"]
    }
    public func load() -> PhonePairing? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(PhonePairing.self, from: data)
    }
    public func save(_ pairing: PhonePairing) {
        guard let data = try? JSONEncoder().encode(pairing) else { return }
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
    public func clear() { SecItemDelete(query as CFDictionary) }
}

/// Kept in memory only (the probe, tests).
public final class MemoryPairingStore: PairingStore, @unchecked Sendable {
    private let lock = NSLock()
    private var pairing: PhonePairing?
    public init(_ pairing: PhonePairing? = nil) { self.pairing = pairing }
    public func load() -> PhonePairing? { lock.withLock { pairing } }
    public func save(_ pairing: PhonePairing) { lock.withLock { self.pairing = pairing } }
    public func clear() { lock.withLock { pairing = nil } }
}
