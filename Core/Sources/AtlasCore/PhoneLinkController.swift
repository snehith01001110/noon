import Combine
import Foundation
import Security

// PH8: pairing and the relay for Noon for iPhone over iroh (docs/PHONE.md).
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
    /// Whether the gateway is connected to each relay, by address; empty until it said.
    @Published public private(set) var relayStates: [String: Bool] = [:]
    /// Whether this Mac can be reached through a relay a phone is told of (nil: not known).
    public var relayReached: Bool? {
        guard let relays = book.relays, !relayStates.isEmpty else { return nil }
        return relays.all.contains(where: reaches)
    }
    public func reaches(_ relay: String) -> Bool { relayStates[PhoneRelays.address(relay)] == true }
    /// A phone that knows none of the relays this Mac is connected to: it finds it only on
    /// its own network, and is told there of the main one, once that is reached.
    public func isLost(_ phone: PairedPhone) -> Bool {
        phone.canConnect && mayTell && !book.findsMac(phone.id, states: relayStates)
    }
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
    /// The app's: tell these connected phones the relays changed. Each answers
    /// `relay_heard`, which the app passes to `phoneHeardRelays`. Called once the gateway
    /// reached the new main relay, so that one mistyped never replaces one that works.
    public var tellRelays: (Set<String>, PhoneRelays) -> Void = { _, _ in }
    /// How long phones have to confirm a relay's new token before the gateway uses it.
    public static let relayHeardWait: Duration = .seconds(3)
    /// The app's: the phones listed changed (sockets follow), or a phone left the book.
    public var phonesChanged: () -> Void = {}

    public let configuration: Configuration
    private var gateway: PhoneGateway?
    /// The relays the gateway was started on; nil while it isn't wanted.
    private var running: [String]?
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
    /// When to look for other default relays (PH23, AS2).
    private var relaysDue = ContinuousClock.now + freshenAfter
    static let freshenAfter: Duration = .seconds(600)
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
        stopGateway()
    }

    /// PH21: called every 10 s; starts the gateway again when it's stuck: away from its
    /// relay, or not answering since the last look (`GatewayWatch`). Not under a connected
    /// phone, nor while a code is on screen. `network`: the Mac has one.
    public func look(network: Bool, at now: ContinuousClock.Instant = .now) {
        guard let gateway, running != nil else { return }
        // Any relay will do, also one kept for the phones that know no other.
        let works = relayStates.values.contains(true) && !asked
        asked = true
        gateway.ask()
        let inUse = gatewayInUse
        if watch.shouldRestart(reached: works, network: network, inUse: inUse, at: now) { gateway.restart(); return }
        // Without a network nothing is known of the relays.
        let replaceDefaults = usesOldDefaults
        let relaysWork = self.relaysWork
        if (relaysWork == true && !replaceDefaults) || !network { relaysDue = now + Self.freshenAfter }
        guard !inUse, network else { return }
        // Every phone has heard: the relays kept for them aren't needed any more.
        updateGateway(force: true)
        if relaysWork == false || (relaysWork == true && replaceDefaults), now >= relaysDue {
            relaysDue = now + Self.freshenAfter
            freshenRelays(replacingDefaults: replaceDefaults)
        }
    }

    /// The Mac woke up.
    public func woke(at now: ContinuousClock.Instant = .now) {
        watch.wokeUp(at: now)
        // Asleep, it had no relay either.
        relaysDue = now + Self.freshenAfter
    }

    /// Tests: whether the gateway is running, and whether it owes an answer.
    public var gatewayRunning: Bool { running != nil }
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
        let target: PhoneRelays
        if let custom = book.customRelay {
            target = PhoneRelays(main: custom, spare: book.spare)
        } else if let pinned = book.relays, !book.mayPickRelay {
            target = pinned
        } else {
            do { target = try await pickRelays(executable) }
            catch { if !Task.isCancelled { problem = error.localizedDescription }; return }
        }
        guard !Task.isCancelled else { return }
        await useRelays(target)
        guard !Task.isCancelled else { return }
        updateGateway(force: true)
        guard let ready = await waitForReady(timeout: configuration.readyTimeout), !Task.isCancelled else {
            if !Task.isCancelled { problem = problem ?? "Noon’s phone gateway didn’t start." }
            return
        }
        guard let secret = Self.randomSecret() else { problem = "Couldn’t make a pairing code."; return }
        // The relays the gateway keeps, whether or not it reached them yet (PH8's review).
        guard let relays = book.relays else { problem = "Noon’s phone gateway has no relay."; return }
        let id = Self.newID()
        book.beginPairing(id: id, now: Date())
        save()
        phonesChanged()
        gateway?.addPairing(phone: id, secret: secret, lifetime: configuration.pairingLifetime)
        pairing = PhoneLinkPairing(id: id, mac: macName, endpoint: ready.id, relay: relays.main, spare: relays.spare,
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
                              relayStates: [String: Bool], preparing: Bool) {
        self.book = book; self.pairing = pairing; justPaired = paired
        self.relayStates = relayStates; self.preparing = preparing
    }

    // MARK: The relays

    /// Settings → iPhone → Relay: the user's own relays, or nil for Noon's default ones.
    /// Each phone switches once the gateway reached them and the phone is connected: until
    /// then the gateway keeps the relays it knows (PH23). The choice is saved with the
    /// relays it leads to, so a failed or interrupted change leaves the old ones in force.
    public func setRelays(custom: PhoneRelays?) {
        problem = unread
        guard unread == nil else { return }
        // A code for the old relays would soon be out of date.
        cancelPairing()
        let previous = relayTask
        relayChanges += 1
        relayTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if !Task.isCancelled { await self.changeRelays(custom: custom) }
            self.relayChanges -= 1
        }
    }

    private func changeRelays(custom: PhoneRelays?) async {
        // Nothing depends on the relays yet: the next pairing picks them.
        guard book.relay != nil, let executable = configuration.executable else {
            book.customRelay = custom?.main; book.spare = custom?.spare
            save()
            return
        }
        let target: PhoneRelays
        if let custom { target = custom } else {
            do { target = try await pickRelays(executable) }
            catch { if !Task.isCancelled { problem = error.localizedDescription }; return }
        }
        guard !Task.isCancelled else { return }
        book.customRelay = custom?.main
        await useRelays(target)
        guard !Task.isCancelled else { return }
        updateGateway(force: true)
    }

    /// Whether both work, or they're the user's own to choose; nil while it isn't known (the
    /// gateway is starting).
    private var relaysWork: Bool? {
        guard book.customRelay == nil, let relays = book.relays else { return true }
        guard !relayStates.isEmpty else { return nil }
        return relays.spare != nil && relays.all.allSatisfy(reaches)
    }

    private var gatewayInUse: Bool { !connectedPhones().isEmpty || pairing != nil || preparing }

    /// AS2: healthy relays from an older build also need to move to the configured pair.
    private var usesOldDefaults: Bool {
        guard book.customRelay == nil, let relays = book.relays else { return false }
        let defaults = Set(configuration.defaultRelays.map(PhoneRelays.address))
        return defaults.count >= 2 && !defaults.isSuperset(of: relays.all.map(PhoneRelays.address))
    }

    /// PH23: fewer than two of Noon's default relays have worked for a while (paired before
    /// there was a spare, or one is gone for good): what works stays, and the nearest that
    /// answer join it. AS2 replaces an older default pair only when both new relays answer
    /// and the gateway can still serve every paired phone. Phones hear as they connect.
    private func freshenRelays(replacingDefaults: Bool) {
        guard let relays = book.relays, let executable = configuration.executable else { return }
        let working = relays.all.filter(reaches)
        let previous = relayTask
        relayTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, let found = try? await self.pickRelays(executable),
                  !Task.isCancelled, self.book.relays == relays, self.book.customRelay == nil else { return }
            if replacingDefaults {
                guard found.spare != nil, !self.gatewayInUse, self.relayChanges == 0 else { return }
                var preview = self.book
                preview.move(to: found)
                guard preview.allowed == self.book.allowed else { return }
                await self.useRelays(found)
            } else {
                let new = found.all.filter { url in !working.contains { PhoneRelays.address($0) == PhoneRelays.address(url) } }
                let all = working + new
                await self.useRelays(PhoneRelays(main: all[0], spare: all.dropFirst().first))
            }
            // Under a phone that connected meanwhile, or a code, `look` does it later.
            if !self.gatewayInUse { self.updateGateway(force: true) }
        }
    }

    /// The app's: the relays to tell a phone of as it connects. Until it answers, the
    /// gateway stays where it knew the Mac before too.
    public func relaysToTell(phone: String) -> PhoneRelays? {
        guard mayTell, let relays = book.relaysToTell(phone) else { return nil }
        book.sending(to: phone)
        save()
        return relays
    }

    private var mayTell: Bool { book.relay.map(reaches) == true }

    /// Tells the phones connected now of relays they weren't sent yet.
    private func tellConnected() {
        let phones = connectedPhones().filter(book.unsent)
        guard let relays = book.relays, !phones.isEmpty else { return }
        for phone in phones { book.sending(to: phone) }
        save()
        tellRelays(phones, relays)
    }

    /// The app's: a phone answered `relay_heard`.
    public func phoneHeardRelays(phone: String, _ relays: PhoneRelays) {
        if book.heard(relays, by: phone) { save() }
    }

    private func pickRelays(_ executable: URL) async throws -> PhoneRelays {
        try await PhoneGateway.pickRelays(executable: executable, candidates: configuration.defaultRelays,
                                          relayRoot: configuration.relayRoot)
    }

    /// Moves to these relays and saves them; phones are told once the gateway reached the main
    /// one (`handle`). Not so its new token: a relay takes only one, so once the gateway uses
    /// it a phone with the old one may find the Mac nowhere. The phones connected now are
    /// told of it first, and get a moment to say they have it.
    private func useRelays(_ relays: PhoneRelays) async {
        guard relays != book.relays else { save(); return }
        let newToken = book.gatewayRelays.contains {
            PhoneRelays.address($0) == PhoneRelays.address(relays.main) && !PhoneRelays.same($0, relays.main)
        }
        book.move(to: relays)
        save()
        gateway?.setAllowed(book.allowed)
        phonesChanged()
        guard newToken else { return }
        tellConnected()
        let deadline = ContinuousClock.now + Self.relayHeardWait
        while !connectedPhones().isDisjoint(with: book.unanswered), ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: The gateway

    /// Runs the gateway while a phone is paired over iroh or a pairing is being set up,
    /// on the book's relays; `force` starts it again if its own are out of date.
    private func updateGateway(force: Bool = false) {
        guard let executable = configuration.executable else { return }
        guard book.wantsGateway(pairingOpen: pairing != nil || preparing), book.relay != nil else {
            if running != nil { stopGateway() }
            return
        }
        let relays = book.gatewayRelays
        guard running == nil || (force && running != relays) else { return }
        // One for good, so that never two run at once.
        let gateway = gateway ?? PhoneGateway(executable: executable, dataDirectory: configuration.dataDirectory,
                                              relayRoot: configuration.relayRoot)
        if self.gateway == nil {
            gateway.onEvent = { [weak self] event in Task { @MainActor in self?.handle(event) } }
            self.gateway = gateway
        }
        ready = nil; relayStates = [:]; gatewayError = nil
        asked = false; watch.startedNew()
        gateway.setAllowed(book.allowed)
        gateway.start(relays: relays)
        running = relays
    }

    private func stopGateway() {
        gateway?.stop()
        running = nil
        ready = nil; relayStates = [:]; gatewayProblem = nil
        resumeReadyWaiters(nil)
    }

    private func handle(_ event: PhoneGateway.Event) {
        switch event {
        case let .paired(phoneID, endpoint):
            // Even from a gateway just stopped: the phone did pair.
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
        case let .ready(ready) where running != nil:
            self.ready = ready
            relayStates = ready.relays
            gatewayError = nil; gatewayProblem = nil
            resumeReadyWaiters(ready)
            if mayTell { tellConnected() }
        case let .error(message) where running != nil:
            if preparing || pairing != nil { problem = message }
            let words = Self.sentence(message)
            gatewayError = (words, .now)
            // Not started, or on its way out; one that runs only refused a command.
            if ready == nil { gatewayProblem = words }
        case .alive:
            asked = false
        case let .exited(status, restarting) where running != nil:
            ready = nil; relayStates = [:]; asked = false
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
