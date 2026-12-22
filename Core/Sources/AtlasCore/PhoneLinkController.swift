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
        /// How often a list of phones that couldn't be read is tried again.
        public var readAgain: TimeInterval

        public init(dataDirectory: URL, executable: URL?, defaultRelays: [String] = [], relayRoot: URL? = nil,
                    pairingLifetime: TimeInterval = 600, readyTimeout: TimeInterval = 20, readAgain: TimeInterval = 5) {
            self.dataDirectory = dataDirectory; self.executable = executable; self.defaultRelays = defaultRelays
            self.relayRoot = relayRoot; self.pairingLifetime = pairingLifetime; self.readyTimeout = readyTimeout
            self.readAgain = readAgain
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
    /// Settings → iPhone → Relay is being changed (measuring, telling the phones).
    @Published public private(set) var changingRelay = false
    @Published public var problem: String?
    /// PH18: why the gateway isn't running though it should be, until it is again: no
    /// phone can connect meanwhile, and nobody may be looking at a pairing.
    @Published public private(set) var gatewayProblem: String?
    /// The gateway's last words, for when it exits right after them.
    private var gatewayError: (words: String, at: ContinuousClock.Instant)?

    /// The app's: which phones are connected now.
    public var connectedPhones: () -> Set<String> = { [] }
    /// The app's: tell these connected phones the relay changed. Each answers
    /// `relay_heard`, which the app passes to `phoneHeardRelay`.
    public var tellRelay: (Set<String>, String) -> Void = { _, _ in }
    /// How long phones have to confirm a new relay before the gateway moves to it.
    public static let relayHeardWait: Duration = .seconds(3)
    /// The app's: the phones listed changed (sockets follow), or a phone left the book.
    public var phonesChanged: () -> Void = {}

    public let configuration: Configuration
    private var gateway: PhoneGateway?
    private var watch = GatewayWatch()
    /// The gateway was asked whether it still works, and hasn't answered.
    private var asked = false
    private var ready: PhoneGateway.Ready?
    private var readyWaiters: [CheckedContinuation<PhoneGateway.Ready?, Never>] = []
    private var pairingTask: Task<Void, Never>?
    private var pairingExpiry: Task<Void, Never>?
    /// A relay change in progress; a pairing waits for it, and nothing cancels it.
    private var relayTask: Task<Void, Never>?
    private var relayChanges = 0 { didSet { changingRelay = relayChanges > 0 } }
    private var relayAsked: String?
    private var relayHeard: Set<String> = []
    /// PH17: why the saved list of phones can't be read now. Until it can, nothing is
    /// saved (that would forget every phone), and nothing is paired or changed.
    private var unread: String?
    public var listUnread: Bool { unread != nil }
    private var readTask: Task<Void, Never>?

    public init(configuration: Configuration, book: PhoneLinkBook) {
        self.configuration = configuration; self.book = book
    }

    /// Reads the saved list of phones, without the pairings never finished, and runs the
    /// gateway when a phone is paired. PH17: a list that can't be read now is tried again
    /// until it can, and is never saved over meanwhile.
    public func loadAndStart() {
        readTask?.cancel(); readTask = nil
        if readBook() { start(); return }
        let wait = configuration.readAgain
        readTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                if self.readBook() { self.readTask = nil; self.start(); return }
            }
        }
    }

    /// Whether the saved list was read; it's then the book, and the app is told.
    private func readBook() -> Bool {
        do {
            var (book, damage) = try PhoneLinkBook.read(from: configuration.dataDirectory)
            let whole = book
            book.phones = book.phones.filter(\.confirmed)
            if problem == unread { problem = nil }
            unread = nil
            self.book = book
            if book != whole || damage != nil { save() }
            if let damage { problem = damage }
            phonesChanged()
            return true
        } catch {
            unread = error.localizedDescription
            problem = unread
            return false
        }
    }

    /// Runs the gateway when a phone is paired over iroh.
    public func start() { updateGateway() }

    public func stop() {
        readTask?.cancel(); readTask = nil
        pairingTask?.cancel(); pairingExpiry?.cancel(); relayTask?.cancel()
        gateway?.stop(); gateway = nil; ready = nil; relayReached = nil; gatewayProblem = nil
        resumeReadyWaiters(nil)
    }

    /// PH21: called every 10 s; starts the gateway again when it's stuck: away from its
    /// relay, or not answering since the last look (`GatewayWatch`). Not under a connected
    /// phone, nor while a code is on screen. `network`: the Mac has one.
    public func look(network: Bool, at now: ContinuousClock.Instant = .now) {
        guard let gateway else { return }
        let works = relayReached == true && !asked
        asked = true
        gateway.ask()
        let inUse = !connectedPhones().isEmpty || pairing != nil || preparing
        if watch.shouldRestart(reached: works, network: network, inUse: inUse, at: now) { gateway.restart() }
    }

    /// The Mac woke up.
    public func woke(at now: ContinuousClock.Instant = .now) { watch.wokeUp(at: now) }

    /// Tests: whether the gateway is running, and whether it owes an answer.
    public var gatewayRunning: Bool { gateway != nil }
    var waitsForAnAnswer: Bool { asked }

    // MARK: Pairing

    /// Picks the relay if no phone depends on it yet, starts the gateway, opens a
    /// pairing and shows its code. The code carries no key: the phone makes its own.
    public func beginPairing(macName: String) {
        cancelPairing()
        justPaired = nil
        problem = unread
        guard unread == nil else { return }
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
        // A relay change first, whole (PH8's review: cancelling it halfway left the
        // user's choice saved but not pinned).
        await relayTask?.value
        guard !Task.isCancelled else { return }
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
        // The relay the gateway keeps, whether or not it reached it yet (PH8's review).
        guard let relay = book.relay else { problem = "Noon’s phone gateway has no relay."; return }
        let id = Self.newID()
        book.beginPairing(id: id, now: Date())
        save()
        phonesChanged()
        gateway?.addPairing(phone: id, secret: secret, lifetime: configuration.pairingLifetime)
        pairing = PhoneLinkPairing(id: id, mac: macName, endpoint: ready.id, relay: relay,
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

    /// Off-screen renders only: states from made-up data, nothing started or written.
    public func showForRender(book: PhoneLinkBook, pairing: PhoneLinkPairing?, paired: PairedPhone?,
                              relayReached: Bool?, preparing: Bool) {
        self.book = book; self.pairing = pairing; justPaired = paired
        self.relayReached = relayReached; self.preparing = preparing
    }

    // MARK: The relay

    /// Settings → iPhone → Relay: the user's own relay, or nil for Noon's default.
    /// Phones that confirm the new relay keep their pairing; the others must pair
    /// again. The choice is saved only once its relay is pinned, so a failed or
    /// interrupted change leaves the old one in force, and the user can try again.
    public func setRelay(custom: String?) {
        problem = unread
        guard unread == nil else { return }
        // A code for the old relay would strand the phone that used it.
        cancelPairing()
        let previous = relayTask
        relayChanges += 1
        relayTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if !Task.isCancelled { await self.changeRelay(custom: custom) }
            self.relayChanges -= 1
        }
    }

    private func changeRelay(custom: String?) async {
        guard custom != book.customRelay || (custom != nil && custom != book.relay) else { return }
        // Nothing depends on the relay yet: the next pairing picks it.
        guard book.relay != nil, let executable = configuration.executable else {
            book.customRelay = custom
            save()
            return
        }
        let target: String
        if let custom { target = custom } else {
            do { target = try await pickRelay(executable) }
            catch { if !Task.isCancelled { problem = error.localizedDescription }; return }
        }
        guard !Task.isCancelled else { return }
        book.customRelay = custom
        await useRelay(target)
        updateGateway(force: true)
    }

    /// The app's: a phone answered `relay_heard`.
    public func phoneHeardRelay(phone: String, url: String) {
        if url == relayAsked { relayHeard.insert(phone) }
    }

    private func pickRelay(_ executable: URL) async throws -> String {
        try await PhoneGateway.pickRelay(executable: executable, candidates: configuration.defaultRelays,
                                         relayRoot: configuration.relayRoot)
    }

    /// Pins `target` (and saves the book). The phones connected now are told and get
    /// a moment to confirm; those that don't, and those away, must pair again.
    private func useRelay(_ target: String) async {
        guard target != book.relay else { save(); return }
        let connected = connectedPhones().intersection(book.reachablePhones)
        relayAsked = target; relayHeard = []
        if !connected.isEmpty {
            tellRelay(connected, target)
            let deadline = ContinuousClock.now + Self.relayHeardWait
            while !relayHeard.isSuperset(of: connected), ContinuousClock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        let heard = relayHeard
        relayAsked = nil; relayHeard = []
        book.relayChanged(to: target, heard: heard)
        save()
        gateway?.setAllowed(book.allowed)
        phonesChanged()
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
            ready = nil; relayReached = nil; gatewayError = nil
            asked = false; watch.startedNew()
            gateway.start()
        } else if !wanted, let gateway {
            gateway.stop()
            self.gateway = nil
            ready = nil; relayReached = nil; gatewayProblem = nil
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
            gatewayError = nil; gatewayProblem = nil
            resumeReadyWaiters(ready)
        case let .error(message) where source === gateway:
            if preparing || pairing != nil { problem = message }
            let words = Self.sentence(message)
            gatewayError = (words, .now)
            // Not started, or on its way out; one that runs only refused a command.
            if ready == nil { gatewayProblem = words }
        case .alive where source === gateway:
            asked = false
        case let .exited(status, restarting) where source === gateway:
            ready = nil; relayReached = nil; asked = false
            if restarting, status != 0 {
                let said = gatewayError.flatMap { $0.at.duration(to: .now) < .seconds(5) ? $0.words : nil }
                gatewayProblem = said ?? "its helper stopped unexpectedly (\(status))."
            }
        default:
            break
        }
    }

    /// The gateway's words for Settings, which goes on after them.
    static func sentence(_ words: String) -> String {
        let prefix = "noon-phone-gateway: "
        let text = words.hasPrefix(prefix) ? String(words.dropFirst(prefix.count)) : words
        return text.last.map { ".!?…".contains($0) } ?? true ? text : text + "."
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
        guard unread == nil else { return }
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
