import Foundation
@_exported import NoonPhonePush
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
        /// PH15: the size the task's terminal has now, and whether it's this phone's.
        case size(columns: Int, rows: Int, yours: Bool)
        case ended(String?)
    }

    public private(set) var status: Status
    public private(set) var pairing: SavedPairing?
    /// PH17: the Mac this phone was paired with when it read the code it's trying now. It
    /// stays the one kept until the new Mac accepts, and is gone back to if it doesn't.
    public private(set) var previous: SavedPairing?
    /// The other Mac to go back to. Pairing again with the same Mac is no way back: that
    /// Mac may have forgotten this phone, which is why it's pairing again.
    public var otherMac: SavedPairing? {
        previous.flatMap { $0.link.endpoint == pairing?.link.endpoint ? nil : $0 }
    }
    /// Something to tell the user once (an alert): why a code didn't pair, say.
    public var notice: String?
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
    /// The Mac's words on this connection, and why it ended it, if it said.
    private var refusal: (words: String, why: PhoneRefusal?)?
    /// PH17: the store couldn't say yet whether this phone is paired.
    private var unread = false
    /// PH17: the pairing changed and the store hasn't taken it yet.
    private var unsaved = false
    /// The app is on screen.
    private var active = false
    /// PN1: connected from the background only to give the Mac `push`.
    private var delivering = false
    private var wanted: Bool { active || delivering }
    /// PN1: the notifications this phone wants; the ones sent and not yet answered; the
    /// last the Mac kept.
    private var push: PhonePushRegistration?
    private var unheard: [PhonePushRegistration] = []
    private var heard: PhonePushRegistration?
    /// The Mac didn't answer: its Noon is from before notifications.
    public private(set) var pushUnanswered = false
    /// This Mac keeps what the phone wants, so it writes the live card.
    public private(set) var pushAnswered = false
    /// How long the Mac may take to answer (shorter in tests).
    var pushPatience: Duration = .seconds(8)
    /// This pairing is over (unpaired, or another code scanned).
    public var onPairingEnded: () -> Void = {}
    /// There's a pairing now: a code was scanned, or the Keychain could be read at last.
    public var onPaired: () -> Void = {}
    /// PH12: what the Mac last said before going away, and when.
    private var bye: (reason: PhoneByeReason, at: Date)?
    private let networkAvailable: @Sendable () -> Bool
    private let connectTimeout: Duration
    /// `yours`: the terminal has this phone's size, as far as the Mac said (PH15).
    private var terminal: (id: String, columns: Int, rows: Int, yours: Bool, sink: (TerminalEvent) -> Void)?
    /// The Mac pings every 10 s; this long without a byte and the link is dead (25 s;
    /// shorter in tests).
    private let silenceLimit: Duration
    /// Tests only (PH13): never a direct path, as when one can't be found.
    private let relayOnly: Bool

    /// `relayRoot` (a DER certificate) is for tests against a relay on the Mac;
    /// `networkAvailable` stands in for the phone's network (PH12) in tests.
    public init(store: PairingStore = KeychainPairingStore(), relayRoot: Data? = nil,
                networkAvailable: @escaping @Sendable () -> Bool = { NetworkPath.shared.available },
                connectTimeout: Duration = .seconds(15), silenceLimit: Duration = .seconds(25),
                relayOnly: Bool = false) {
        self.store = store
        self.relayRoot = relayRoot
        self.networkAvailable = networkAvailable
        // Watch the network from the start, so the first failure already knows it.
        _ = NetworkPath.shared
        self.connectTimeout = connectTimeout
        self.silenceLimit = silenceLimit
        self.relayOnly = relayOnly
        status = .offline("")
        do { adopt(try store.load()) }
        catch { unread = true; status = .offline(error.localizedDescription) }
    }

    /// Whether a new code would replace a pairing (or may: the store can't say yet).
    public var isPaired: Bool { unread || previous != nil || pairing?.paired == true }

    private func adopt(_ saved: SavedPairing?) {
        pairing = saved
        macName = saved?.mac
        status = saved == nil ? .unpaired : .offline("")
    }

    /// The store again, after it couldn't be read. False: it still can't.
    private func readStore() -> Bool {
        do {
            let saved = try store.load()
            unread = false
            // A code read meanwhile is tried first, and what was kept is gone back to.
            if pairing == nil { adopt(saved); if saved != nil { onPaired() } }
            else if let saved, saved.paired { previous = saved; leave(); onPaired() }
            else { save() }
            return true
        } catch {
            status = .offline(error.localizedDescription)
            return false
        }
    }

    // MARK: Pairing and lifetime

    /// A version 3 code from the Mac. The phone presents its secret on the first
    /// connection, with its own key (made once, kept in the Keychain). PH17: a phone
    /// already paired keeps that pairing until the new Mac accepts.
    public func pair(_ link: PhoneLinkPairing) {
        if let pairing, pairing.paired { previous = pairing }
        // PN1: the Mac being left can hear it only now. Gone back to, it's asked again.
        if pairing != nil { leave() }
        use(SavedPairing(link: link))
    }

    /// PH17: gives up on the code being tried, back to the Mac this phone is paired with.
    public func goBack() {
        guard let previous else { return }
        self.previous = nil
        use(previous)
    }

    private func use(_ pairing: SavedPairing) {
        disconnect()
        self.pairing = pairing
        macName = pairing.mac
        tasks = []; hasHeardFromMac = false; failures = 0; bye = nil
        status = .offline("")
        save()
        onPaired()
        if wanted { connect() }
    }

    public func unpair() {
        do { try store.clear() }
        catch { notice = "Couldn’t unpair. \(error.localizedDescription)"; return }
        leave()
        disconnect()
        pairing = nil; previous = nil; macName = nil; tasks = []; hasHeardFromMac = false
        unread = false; unsaved = false
        status = .unpaired
    }

    /// Keeps the pairing in use; false when the store didn't take it (tried again while
    /// connected). One being tried isn't kept over the one it would replace.
    @discardableResult private func save() -> Bool {
        guard let pairing, previous == nil, !unread else { return false }
        unsaved = (try? store.save(pairing)) == nil
        return !unsaved
    }

    /// This pairing is over: the Mac is asked, if it can hear, to send this phone no more
    /// notifications. The link outlives `disconnect` for a moment, so the words get there.
    private func leave() {
        if welcomed, let link {
            link.send(PhoneMessage.push(PhonePushRegistration(key: Data(count: 32), sandbox: false)).encoded())
            self.link = nil
            Task { try? await Task.sleep(for: .seconds(1)); link.close() }
        }
        push = nil; heard = nil; pushUnanswered = false; pushAnswered = false
        onPairingEnded()
    }

    /// The app is on screen (true) or not: connect, or let go of the link.
    public func setActive(_ active: Bool) {
        let was = self.active
        self.active = active
        if active {
            // A link made in the background has no terminal open.
            if !was, delivering { disconnect() }
            failures = 0; connect()
        } else if !delivering { disconnect() }
    }

    // MARK: Notifications (PN1)

    /// What the Mac should send this phone from now on.
    public func setPush(_ wanted: PhonePushRegistration) {
        guard push != wanted else { return }
        push = wanted
        if welcomed { sendPush() }
    }

    private func sendPush() {
        guard let push else { return }
        unheard.append(push)
        send(.push(push))
        guard !push.isEmpty else { pushUnanswered = false; return }
        let generation = generation
        Task { [weak self] in
            try? await Task.sleep(for: self?.pushPatience ?? .zero)
            guard let self, generation == self.generation, self.welcomed else { return }
            self.pushUnanswered = !self.unheard.isEmpty
            if self.pushUnanswered { self.pushAnswered = false }
        }
    }

    /// From the background: connects just long enough to give the Mac what changed (the
    /// token of a card that started while the app was closed).
    public func deliverPush(within limit: Duration = .seconds(20)) async {
        guard !active, !delivering, pairing?.paired == true, push != heard, !pushUnanswered else { return }
        delivering = true
        failures = 0
        connect()
        let start = ContinuousClock.now
        while push != heard, start.duration(to: .now) < limit, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        delivering = false
        if !active { disconnect() }
    }

    public func reconnect() {
        disconnect()
        failures = 0
        if wanted { connect() }
    }

    /// `retrying`: an automatic retry keeps the reason it can't connect on screen, so
    /// words like "Noon was closed on … at 14:02" don't blink away every few seconds.
    private func connect(retrying: Bool = false) {
        guard status != .unpaired, link == nil, connecting == nil else { return }
        retry?.cancel(); retry = nil
        if unread, !readStore() { scheduleRetry(); return }
        guard let pairing else { return }
        let key: Data
        do { key = try store.phoneKey() }
        catch { status = .offline(error.localizedDescription); scheduleRetry(); return }
        if case let .offline(words) = status, retrying, !words.isEmpty {} else { status = .connecting }
        generation += 1
        let generation = generation
        refusal = nil
        let relayRoot = relayRoot
        let timeout = connectTimeout, relayOnly = relayOnly
        connecting = Task { [weak self] in
            let (events, sink) = AsyncStream<LinkEvent>.makeStream()
            do {
                let link = try await NoonLink.connect(
                    key: key, mac: pairing.link.endpoint, relay: pairing.relay, addrs: pairing.link.addrs,
                    relayRoot: relayRoot, timeout: timeout, relayOnly: relayOnly,
                    onData: { sink.yield(.data($0)) },
                    onClose: { sink.yield(.closed($0)); sink.finish() })
                guard let self, generation == self.generation, self.wanted else { link.close(); return }
                self.connected(link, events: events, generation: generation)
            } catch {
                guard let self, generation == self.generation else { return }
                self.connecting = nil
                if self.turnedAway(Self.refusal(in: error)) { return }
                self.status = .offline(Self.cantConnect(mac: self.macName ?? "the Mac", error: error, bye: self.bye,
                                                        networkAvailable: self.networkAvailable()))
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
        unheard = []
        route = .unknown
        if status != .unpaired { status = .offline("") }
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
                if self.unsaved { self.save() }
                self.route = self.link?.route ?? .unknown
                // The Mac lets go of a phone it hasn't heard from in 30 s.
                if beats % 2 == 0 { self.link?.send(PhoneMessage.ping.encoded()) }
                if self.lastHeard.duration(to: .now) > self.silenceLimit {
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
        unheard = []
        route = .unknown
        let mac = macName ?? "the Mac"
        if turnedAway(refusal ?? Self.refusal(in: error)) { return }
        if let refusal { status = .offline(refusal.words) }
        else if case let .refused(_, words)? = error as? NoonLinkError { status = .offline(words) }
        else if let bye { status = .offline(Self.byeWords(mac: mac, bye.reason, at: bye.at)) }
        else if !wasWelcomed { status = .offline("Noon isn’t open on \(mac).") }
        else { status = .offline((error as? LocalizedError)?.errorDescription ?? "The connection to \(mac) closed.") }
        scheduleRetry()
    }

    private static func refusal(in error: Error?) -> (words: String, why: PhoneRefusal?)? {
        guard case let .refused(code, words)? = error as? NoonLinkError else { return nil }
        return (words, PhoneRefusal(rawValue: Int(code)))
    }

    /// The Mac whose code this phone was trying won't have it: back to the one it's paired
    /// with (PH17). True when that was the case.
    private func turnedAway(_ refusal: (words: String, why: PhoneRefusal?)?) -> Bool {
        guard let refusal, refusal.why?.needsPairing == true, previous != nil else { return false }
        notice = "This iPhone couldn’t pair with \(macName ?? "the Mac"). \(refusal.words)"
            + (otherMac.map { " It’s still paired with \($0.mac)." } ?? "")
        goBack()
        return true
    }

    private func scheduleRetry() {
        guard wanted, status != .unpaired else { return }
        failures += 1
        let delay = [1, 2, 4, 8, 15][min(failures - 1, 4)]
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            self.connect(retrying: true)
        }
    }

    // MARK: Why it can't connect (PH12)

    /// What the phone says when it can't reach the Mac, from what it knows: its own
    /// network, what the Mac said before going away, and whether the relay answered.
    /// A Mac asleep, offline or without Noon open looks the same from here.
    static func cantConnect(mac: String, error: Error, bye: (reason: PhoneByeReason, at: Date)?,
                            networkAvailable: Bool) -> String {
        // It answered, and turned this phone away.
        if case let .refused(_, words)? = error as? NoonLinkError { return words }
        if !networkAvailable { return "This iPhone isn’t connected to the internet." }
        if let bye { return byeWords(mac: mac, bye.reason, at: bye.at) }
        switch error as? NoonLinkError {
        case let .relayUnreachable(host)?:
            return "Can’t reach the relay \(host). Check this iPhone’s connection; if it works, the relay may be down."
        case .unreachable?:
            return "\(mac) isn’t answering. It may be asleep or offline, or Noon may be closed there."
        default:
            return error.localizedDescription
        }
    }

    static func byeWords(mac: String, _ reason: PhoneByeReason, at: Date) -> String {
        let time = at.formatted(date: .omitted, time: .shortened)
        switch reason {
        case .sleep: return "\(mac) went to sleep at \(time). This iPhone reconnects when it wakes."
        case .quit: return "Noon was closed on \(mac) at \(time). This iPhone reconnects when it’s open again."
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
            accepted()
        case let .welcome(_, mac):
            welcomed = true
            failures = 0
            bye = nil
            macName = mac
            hasHeardFromMac = true
            status = .connected
            if pairing?.paired != true { accepted() }
            sendPush()
            // From the background only the notifications are the point: opening the
            // terminal would take its size from whoever uses the Mac.
            if active, let terminal {
                terminal.sink(.reset)
                // Back after a lost connection: the size only if this phone had it.
                send(.open(id: terminal.id, cols: terminal.columns, rows: terminal.rows, take: terminal.yours))
            }
        case let .tasks(list):
            tasks = list
        case let .output(id, data):
            if terminal?.id == id { terminal?.sink(.output(data)) }
        case let .size(id, columns, rows, yours):
            guard terminal?.id == id else { break }
            terminal?.yours = yours
            terminal?.sink(.size(columns: columns, rows: rows, yours: yours))
        case let .ended(id, reason):
            if terminal?.id == id { terminal?.sink(.ended(reason)) }
        case let .relay(url):
            // The Mac moved to another relay. Kept before answering, so an answered
            // change survives the app being closed (the Mac keeps only phones that answer).
            pairing?.relay = url
            if save() { send(.relayHeard(url: url)) }
        case let .error(text, code):
            refusal = (text, code.flatMap(PhoneRefusal.init(rawValue:)) ?? PhoneRefusal(words: text))
        case let .bye(reason):
            // Said while the Mac can still be heard; shown once it can't.
            bye = (reason, Date())
        case .pushHeard:
            if !unheard.isEmpty { heard = unheard.removeFirst() }
            pushUnanswered = false; pushAnswered = true
        case .back:
            // The Mac woke with this link up: the sleep it announced is over.
            bye = nil
        default:
            break
        }
    }

    /// The Mac let this phone in: its pairing is the one kept from now on.
    private func accepted() {
        previous = nil
        pairing?.paired = true
        save()
    }

    private func send(_ message: PhoneMessage) { link?.send(message.encoded()) }

    // MARK: The terminal on screen

    public func openTerminal(_ id: String, columns: Int, rows: Int, sink: @escaping (TerminalEvent) -> Void) {
        if let previous = terminal, previous.id != id { send(.close(id: previous.id)) }
        terminal = (id, columns, rows, true, sink)
        if welcomed { send(.open(id: id, cols: columns, rows: rows)) }
    }

    /// This phone's size for the open terminal; it takes the terminal's size (PH15). Given
    /// back a size the Mac already knows, the screen's own layout says nothing (it could
    /// take the size from someone typing on the Mac); `asked`: the user wants it now.
    public func resizeTerminal(_ id: String, columns: Int, rows: Int, asked: Bool = false) {
        guard let open = terminal, open.id == id, asked || open.columns != columns || open.rows != rows else { return }
        terminal?.columns = columns; terminal?.rows = rows; terminal?.yours = true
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
