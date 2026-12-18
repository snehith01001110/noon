import Combine
import Foundation
import Security

// PH8: pairing and the relay for Noon for iPhone over iroh (docs/PHONE_ANYWHERE_SPRINT.md).
// It keeps the book of paired phones, runs the gateway (`PhoneGateway`) on the pinned
// relay while a phone is paired or a pairing is being set up, opens pairings and finishes
// them when the gateway says a phone presented the secret. The app's PhoneBridge serves
// the phones' sockets and relays (it lists the phones this book holds) and tells
// connected phones of a new relay. Here, so the whole flow is tested against the real
// gateway (scripts/test_phone_gateway.sh).

@MainActor
public final class PhoneLinkController: ObservableObject {
    public struct Configuration: Sendable {
        public var dataDirectory: URL
        /// `noon-phone-gateway`; nil when the app doesn't carry it.
        public var executable: URL?
        /// The relays measured for the nearest; empty for n0's public relays.
        public var defaultRelays: [String]
        /// Tests only: the local relay's certificate.
        public var relayRoot: URL?
        public var pairingLifetime: TimeInterval
        public var readyTimeout: TimeInterval

        public init(dataDirectory: URL, executable: URL?, defaultRelays: [String] = [], relayRoot: URL? = nil,
                    pairingLifetime: TimeInterval = 600, readyTimeout: TimeInterval = 20) {
            self.dataDirectory = dataDirectory; self.executable = executable; self.defaultRelays = defaultRelays
            self.relayRoot = relayRoot; self.pairingLifetime = pairingLifetime; self.readyTimeout = readyTimeout
        }
    }

    @Published public private(set) var book: PhoneLinkBook
    /// The pairing the sheet shows, until its phone pairs or the sheet closes.
    @Published public private(set) var pairing: PhoneLinkPairing?
    /// Measuring the relay or starting the gateway before the code can show.
    @Published public private(set) var preparing = false
    /// The phone that just finished pairing.
    @Published public private(set) var justPaired: PairedPhone?
    /// Whether the gateway reached its relay (nil while it isn't running).
    @Published public private(set) var relayReached: Bool?
    @Published public var problem: String?

    /// The app's: which phones are connected now.
    public var connectedPhones: () -> Set<String> = { [] }
    /// The app's: tell these connected phones the relay changed.
    public var tellRelay: (Set<String>, String) -> Void = { _, _ in }
    /// The app's: the phones listed changed (sockets follow), or a phone left the book.
    public var phonesChanged: () -> Void = {}

    public let configuration: Configuration
    private var gateway: PhoneGateway?
    private var ready: PhoneGateway.Ready?
    private var readyWaiters: [CheckedContinuation<PhoneGateway.Ready?, Never>] = []
    private var pairingTask: Task<Void, Never>?
    private var pairingExpiry: Task<Void, Never>?

    public init(configuration: Configuration, book: PhoneLinkBook) {
        self.configuration = configuration; self.book = book
    }

    /// Runs the gateway when a phone is paired over iroh.
    public func start() { updateGateway() }

    public func stop() {
        pairingTask?.cancel(); pairingExpiry?.cancel()
        gateway?.stop(); gateway = nil; ready = nil; relayReached = nil
        resumeReadyWaiters(nil)
    }

    /// Tests: whether the gateway is running.
    public var gatewayRunning: Bool { gateway != nil }

    // MARK: Pairing

    /// Picks the relay if no phone depends on it yet, starts the gateway, opens a
    /// pairing and shows its code. The code carries no key: the phone makes its own.
    public func beginPairing(macName: String) {
        cancelPairing()
        problem = nil; justPaired = nil
        guard let executable = configuration.executable else { problem = "Noon’s phone gateway is missing from the app."; return }
        preparing = true
        pairingTask = Task { [weak self] in
            await self?.preparePairing(executable, macName: macName)
            guard let self, !Task.isCancelled else { return }
            self.preparing = false
            self.updateGateway()
        }
    }

    private func preparePairing(_ executable: URL, macName: String) async {
        let target: String
        if let custom = book.customRelay {
            target = custom
        } else if let pinned = book.relay, !book.mayPickRelay {
            target = pinned
        } else {
            do { target = try await pickRelay(executable) }
            catch { if !Task.isCancelled { problem = error.localizedDescription }; return }
        }
        guard !Task.isCancelled else { return }
        await useRelay(target)
        guard !Task.isCancelled else { return }
        updateGateway(force: true)
        guard let ready = await waitForReady(timeout: configuration.readyTimeout), !Task.isCancelled else {
            if !Task.isCancelled { problem = problem ?? "Noon’s phone gateway didn’t start." }
            return
        }
        guard let secret = Self.randomSecret() else { problem = "Couldn’t make a pairing code."; return }
        let id = Self.newID()
        book.beginPairing(id: id, now: Date())
        save()
        phonesChanged()
        gateway?.addPairing(phone: id, secret: secret, lifetime: configuration.pairingLifetime)
        pairing = PhoneLinkPairing(id: id, mac: macName, endpoint: ready.id, relay: ready.relay,
                                   addrs: ready.addrs, secret: secret)
        let lifetime = configuration.pairingLifetime
        pairingExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            guard !Task.isCancelled else { return }
            self?.cancelPairing()
        }
    }

    /// The sheet closed or the code expired: a pairing no phone used is taken out again.
    public func cancelPairing() {
        pairingTask?.cancel(); pairingTask = nil
        pairingExpiry?.cancel(); pairingExpiry = nil
        preparing = false
        if let pairing {
            self.pairing = nil
            gateway?.cancelPairing(phone: pairing.id)
            book.cancel(id: pairing.id)
            save()
            phonesChanged()
        }
        updateGateway()
    }

    public func dismissPaired() { justPaired = nil }

    /// Forgets the phone; the gateway closes its connections.
    public func remove(_ id: String) {
        book.remove(id: id)
        save()
        gateway?.setAllowed(book.allowed)
        phonesChanged()
        updateGateway()
    }

    public func seen(id: String, device: String) {
        book.seen(id: id, device: device, at: Date())
        save()
    }

    /// The app's own record changed (SSH-era phones at launch).
    public func replaceBook(_ book: PhoneLinkBook) {
        self.book = book
        save()
    }

    /// Off-screen renders only: states from made-up data, nothing started or written.
    public func showForRender(book: PhoneLinkBook, pairing: PhoneLinkPairing?, paired: PairedPhone?,
                              relayReached: Bool?, preparing: Bool) {
        self.book = book; self.pairing = pairing; justPaired = paired
        self.relayReached = relayReached; self.preparing = preparing
    }

    // MARK: The relay

    /// Settings → iPhone → Relay: the user's own relay, or nil for Noon's default.
    /// Phones connected now are told; the others must pair again.
    public func setRelay(custom: String?) {
        guard custom != book.customRelay else { return }
        problem = nil
        book.customRelay = custom
        save()
        // Nothing depends on the relay yet: the next pairing picks it.
        guard book.relay != nil, let executable = configuration.executable else { return }
        pairingTask?.cancel()
        pairingTask = Task { [weak self] in
            guard let self else { return }
            let target: String
            if let custom { target = custom } else {
                do { target = try await self.pickRelay(executable) }
                catch { self.problem = error.localizedDescription; return }
            }
            guard !Task.isCancelled else { return }
            await self.useRelay(target)
            self.updateGateway(force: true)
        }
    }

    private func pickRelay(_ executable: URL) async throws -> String {
        try await PhoneGateway.pickRelay(executable: executable, candidates: configuration.defaultRelays,
                                         relayRoot: configuration.relayRoot)
    }

    /// Pins `target`: connected phones are told of it (and given a moment to hear it
    /// before the gateway restarts on it), the others marked to pair again.
    private func useRelay(_ target: String) async {
        guard target != book.relay else { return }
        let told = Set(book.relayChanged(to: target, connected: connectedPhones()))
        save()
        gateway?.setAllowed(book.allowed)
        phonesChanged()
        if !told.isEmpty {
            tellRelay(told, target)
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: The gateway

    /// Runs the gateway while a phone is paired over iroh or a pairing is being set up,
    /// on the pinned relay; `force` starts it again if its relay is out of date.
    private func updateGateway(force: Bool = false) {
        guard let executable = configuration.executable else { return }
        let wanted = book.wantsGateway(pairingOpen: pairing != nil || preparing) && book.relay != nil
        if wanted, gateway == nil || (force && gateway?.relay != book.relay) {
            gateway?.stop()
            let gateway = PhoneGateway(executable: executable, dataDirectory: configuration.dataDirectory,
                                       relay: book.relay, relayRoot: configuration.relayRoot)
            gateway.onEvent = { [weak self, weak gateway] event in
                Task { @MainActor in self?.handle(event, from: gateway) }
            }
            gateway.setAllowed(book.allowed)
            self.gateway = gateway
            ready = nil; relayReached = nil
            gateway.start()
        } else if !wanted, let gateway {
            gateway.stop()
            self.gateway = nil
            ready = nil; relayReached = nil
            resumeReadyWaiters(nil)
        }
    }

    private func handle(_ event: PhoneGateway.Event, from source: PhoneGateway?) {
        switch event {
        case let .paired(phoneID, endpoint):
            // Even from a gateway just replaced: the phone did pair.
            guard let phone = book.paired(phone: phoneID, endpoint: endpoint) else { return }
            save()
            gateway?.setAllowed(book.allowed)
            if pairing?.id == phoneID {
                pairingExpiry?.cancel(); pairingExpiry = nil
                pairing = nil
                justPaired = phone
            }
            phonesChanged()
            updateGateway()
        case let .ready(ready) where source === gateway:
            self.ready = ready
            relayReached = ready.online
            resumeReadyWaiters(ready)
        case let .error(message) where source === gateway:
            if preparing || pairing != nil { problem = message }
        case .exited where source === gateway:
            ready = nil; relayReached = nil
        default:
            break
        }
    }

    private func waitForReady(timeout: TimeInterval) async -> PhoneGateway.Ready? {
        if let ready { return ready }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.resumeReadyWaiters(nil)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { readyWaiters.append($0) }
    }

    private func resumeReadyWaiters(_ ready: PhoneGateway.Ready?) {
        let waiters = readyWaiters
        readyWaiters = []
        for waiter in waiters { waiter.resume(returning: ready) }
    }

    private func save() {
        do { try book.save(to: configuration.dataDirectory) } catch { problem = error.localizedDescription }
    }

    static func newID() -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return String((0..<12).map { _ in alphabet.randomElement()! })
    }

    static func randomSecret() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }
}
