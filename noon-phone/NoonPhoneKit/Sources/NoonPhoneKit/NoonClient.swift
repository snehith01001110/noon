import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

// PH4, PH9: the phone's connection to Noon on the paired Mac, as the app's screens use it:
// the task list, kept live, and the one terminal on screen. It dials the Mac over NoonLink
// (by its endpoint ID, through its relay or directly), reconnects on its own, notices a
// dead link when the Mac's pings stop, and follows the Mac to a new relay.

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
    public private(set) var pairing: SavedPairing?
    public private(set) var macName: String?
    public private(set) var tasks: [PhoneTask] = []
    public private(set) var hasHeardFromMac = false
    /// How the connection runs now (shown on the status line).
    public private(set) var route: NoonLink.Route = .unknown

    private let store: PairingStore
    private let relayRoot: Data?
    private var link: NoonLink?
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

    /// `relayRoot` (a DER certificate) is for tests against a relay on the Mac.
    public init(store: PairingStore = KeychainPairingStore(), relayRoot: Data? = nil) {
        self.store = store
        self.relayRoot = relayRoot
        let saved = store.load()
        pairing = saved
        macName = saved?.link.mac
        status = saved == nil ? .unpaired : .offline("")
    }

    // MARK: Pairing and lifetime

    /// A version 3 code from the Mac. The phone presents its secret on the first
    /// connection, with its own key (made once, kept in the Keychain).
    public func pair(_ link: PhoneLinkPairing) {
        disconnect()
        let saved = SavedPairing(link: link)
        store.save(saved)
        pairing = saved
        macName = link.mac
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
        let key = store.phoneKey()
        let relayRoot = relayRoot
        connecting = Task { [weak self] in
            let (events, sink) = AsyncStream<LinkEvent>.makeStream()
            do {
                let link = try await NoonLink.connect(
                    key: key, mac: pairing.link.endpoint, relay: pairing.relay, addrs: pairing.link.addrs,
                    relayRoot: relayRoot,
                    onData: { sink.yield(.data($0)) },
                    onClose: { sink.yield(.closed($0)); sink.finish() })
                guard let self, generation == self.generation, self.wanted else { link.close(); return }
                self.connected(link, events: events, generation: generation)
            } catch {
                guard let self, generation == self.generation else { return }
                self.connecting = nil
                let mac = self.macName ?? "the Mac"
                if case .unreachable = error as? NoonLinkError {
                    self.status = .offline("Can’t reach \(mac). Is Noon open there, and the Mac awake?")
                } else {
                    self.status = .offline(error.localizedDescription)
                }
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
        route = .unknown
        if pairing != nil { status = .offline("") }
    }

    private func connected(_ link: NoonLink, events: AsyncStream<LinkEvent>, generation: Int) {
        connecting = nil
        self.link = link
        lines = PhoneLineBuffer()
        welcomed = false
        lastHeard = .now
        route = link.route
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
                self.route = self.link?.route ?? .unknown
                // The Mac lets go of a phone it hasn't heard from in 30 s.
                if beats % 2 == 0 { self.link?.send(PhoneMessage.ping.encoded()) }
                if self.lastHeard.duration(to: .now) > Self.silenceLimit {
                    self.link?.close()
                    return
                }
            }
        }
        // A phone not yet paired presents the code's secret first; the gateway passes
        // the lines after it (hello) to Noon once it accepts.
        if pairing?.paired != true, let secret = pairing?.link.secret {
            link.send(PhoneMessage.pair(secret: secret).encoded())
        }
        link.send(PhoneMessage.hello(version: PhoneProtocol.version, device: Self.deviceName).encoded())
    }

    private func closed(_ error: Error?) {
        let wasWelcomed = welcomed
        link?.close(); link = nil
        consumer = nil
        watchdog?.cancel(); watchdog = nil
        welcomed = false
        route = .unknown
        let mac = macName ?? "the Mac"
        if let refusal { status = .offline(refusal) }
        else if case let .refused(_, words)? = error as? NoonLinkError { status = .offline(words) }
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
        case .paired:
            // The code's secret is spent: from now on the phone's key is enough.
            update { $0.paired = true }
        case let .welcome(_, mac):
            welcomed = true
            failures = 0
            macName = mac
            hasHeardFromMac = true
            status = .connected
            if pairing?.paired != true { update { $0.paired = true } }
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
        case let .relay(url):
            // The Mac moved to another relay. Kept before answering, so an answered
            // change survives the app being closed (the Mac keeps only phones that answer).
            update { $0.relay = url }
            send(.relayHeard(url: url))
        case let .error(text):
            refusal = text
        default:
            break
        }
    }

    private func update(_ change: (inout SavedPairing) -> Void) {
        guard var pairing else { return }
        change(&pairing)
        store.save(pairing)
        self.pairing = pairing
    }

    private func send(_ message: PhoneMessage) { link?.send(message.encoded()) }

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

    static var deviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }
}

// MARK: - Where the pairing is kept

/// The phone's pairing with one Mac: the code it scanned, the relay the Mac keeps now
/// (it can move: `relay`), and whether the code's secret was spent.
public struct SavedPairing: Codable, Equatable, Sendable {
    public var link: PhoneLinkPairing
    public var relay: String?
    public var paired: Bool

    public init(link: PhoneLinkPairing) { self.link = link; relay = link.relay; paired = false }
    public var mac: String { link.mac }
}

public protocol PairingStore: Sendable {
    func load() -> SavedPairing?
    func save(_ pairing: SavedPairing)
    func clear()
    /// The phone's own key, made on first use and kept for good (pairing again with
    /// the same key replaces the phone's place on the Mac instead of adding one).
    func phoneKey() -> Data
}

/// The Keychain, on this device only (never in backups or iCloud Keychain). A pairing
/// from before PH9 (SSH, under another account) isn't read: the phone pairs again.
public struct KeychainPairingStore: PairingStore {
    let service = "dev.thenoonlight.noon.pairing"
    public init() {}
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    private func read(_ account: String) -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }
    private func write(_ data: Data, _ account: String) {
        SecItemDelete(query(account) as CFDictionary)
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
    public func load() -> SavedPairing? {
        read("mac-v3").flatMap { try? JSONDecoder().decode(SavedPairing.self, from: $0) }
    }
    public func save(_ pairing: SavedPairing) {
        guard let data = try? JSONEncoder().encode(pairing) else { return }
        write(data, "mac-v3")
    }
    public func clear() {
        SecItemDelete(query("mac-v3") as CFDictionary)
        SecItemDelete(query("mac") as CFDictionary)
    }
    public func phoneKey() -> Data {
        if let key = read("phone-key"), key.count == 32 { return key }
        let key = NoonLink.newKey()
        write(key, "phone-key")
        return key
    }
}

/// Kept in memory only (the probe, tests).
public final class MemoryPairingStore: PairingStore, @unchecked Sendable {
    private let lock = NSLock()
    private var pairing: SavedPairing?
    private let key: Data
    public init(_ pairing: SavedPairing? = nil, key: Data = NoonLink.newKey()) { self.pairing = pairing; self.key = key }
    public func load() -> SavedPairing? { lock.withLock { pairing } }
    public func save(_ pairing: SavedPairing) { lock.withLock { self.pairing = pairing } }
    public func clear() { lock.withLock { pairing = nil } }
    public func phoneKey() -> Data { key }
}
