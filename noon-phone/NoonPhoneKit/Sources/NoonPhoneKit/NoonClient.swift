import Foundation
@_exported import NoonPhonePush
import Observation
#if canImport(UIKit)
import UIKit
#endif

// PH4, PH9: the phone's connection to Noon on the paired Mac, as the app's screens use it:
// the task list, kept live, and the one terminal on screen. It dials the Mac over NoonLink
// (by its endpoint ID, through its relays or directly), reconnects on its own, notices a
// dead link when the Mac's pings stop, and follows the Mac to new relays.

@MainActor @Observable
public final class NoonClient {
    public enum Status: Equatable {
        case unpaired
        case connecting
        case connected
        case offline(String)
        /// PH18: the Mac doesn't let this phone in any more (removed there, or its code
        /// expired). Dialling again won't help, so it doesn't: only a new code does.
        case needsPairing(String)
    }
    public enum TerminalEvent {
        /// The terminal's history starts again (what the screen shows can't be gone on
        /// from): clear the screen.
        case reset
        case output(Data)
        /// PH15: the size the task's terminal has now, and whether it's this phone's.
        case size(columns: Int, rows: Int, yours: Bool)
        /// PH26: the terminal is asked for again; what it printed meanwhile comes now.
        case opening
        /// Said once after opening: what the task had printed is all here (from a Mac
        /// before PH26, some of it), or it ended.
        case caughtUp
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
    /// PH18: what the screen says of the open terminal.
    public private(set) var openTerminal: OpenTerminal?

    private let reviewDemo: PhoneReviewDemo?
    public var isReviewDemo: Bool { reviewDemo != nil }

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
    /// PH20: a network change settling, and the Mac asked whether the link still works:
    /// anything it says answers, and by `due` the link is given up.
    private var settling: Task<Void, Never>?
    private var question: (due: ContinuousClock.Instant, task: Task<Void, Never>)?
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
    /// How often in a row the Mac turned away this phone's dial as not one of its own. Once
    /// could be a Mac just starting (Noon 0.6.0's gateway); twice is an answer.
    private var turnedAwayCount = 0
    /// What the Mac's app can do beyond version 2 (PH16).
    private var features: Set<PhoneFeature> = []
    private var typing = TypingLedger()
    /// The last input sent when the open terminal's typing notice went up, and when that was.
    private var noticeAfter = 0
    private var noticeUp = ContinuousClock.now
    /// Someone who types on through a short gap must still see the notice: what arrives
    /// takes it down only once it has been up this long.
    var noticeStays: Duration = .seconds(5)
    /// The open terminal is asked for again: how often so far, and when it ended.
    private var reopen: Task<Void, Never>?
    private var reopens = 0
    private var endedAt: ContinuousClock.Instant?
    private var sawItStopped = false
    /// PH12: what the Mac last said before going away, and when.
    private var bye: (reason: PhoneByeReason, at: Date)?
    private let networkAvailable: @Sendable () -> Bool
    private let connectTimeout: Duration
    /// `yours`: the terminal has this phone's size, as far as the Mac said (PH15).
    /// `end`: what the screen shows of its output, for going on from there (PH19).
    private var terminal: (id: String, columns: Int, rows: Int, yours: Bool, end: PhoneOutputPosition?, sink: (TerminalEvent) -> Void)?
    /// While locked the display is gone. Keep who owned its size, and
    /// openTerminal for the task ID and any typing answer still on its way.
    private var ownedSizeBeforeLock: Bool?
    /// PH26: opened, and not yet `caughtUp`.
    private var catchingUp = false
    /// The Mac pings every 10 s; this long without a byte and the link is dead (25 s;
    /// shorter in tests).
    private let silenceLimit: Duration
    /// Tests only (PH13): never a direct path, as when one can't be found.
    private let relayOnly: Bool
    /// PH24: what happened to the connection, for "Copy Connection Details".
    private let log: ConnectionLog

    /// `relayRoot` (a DER certificate) is for tests against a relay on the Mac;
    /// `networkAvailable` stands in for the phone's network (PH12) in tests.
    public init(store: PairingStore = KeychainPairingStore(), relayRoot: Data? = nil,
                networkAvailable: @escaping @Sendable () -> Bool = { NetworkPath.shared.available },
                connectTimeout: Duration = .seconds(15), silenceLimit: Duration = .seconds(25),
                relayOnly: Bool = false, log: ConnectionLog? = nil) {
        reviewDemo = nil
        self.store = store
        self.log = log ?? ConnectionLog()
        self.relayRoot = relayRoot
        self.networkAvailable = networkAvailable
        self.connectTimeout = connectTimeout
        self.silenceLimit = silenceLimit
        self.relayOnly = relayOnly
        status = .offline("")
        do { adopt(try store.load()) }
        catch { unread = true; status = .offline(error.localizedDescription); self.log.add("couldn’t read the pairing: \(error.localizedDescription)") }
        // From the start, so the first failure already knows the network.
        NetworkPath.shared.observe { [weak self] in Task { @MainActor in self?.networkChanged() } }
    }

    public static func makeReviewDemo() -> NoonClient { NoonClient(reviewDemo: PhoneReviewDemo()) }

    private init(reviewDemo: PhoneReviewDemo) {
        self.reviewDemo = reviewDemo
        store = MemoryPairingStore()
        log = ConnectionLog()
        relayRoot = nil
        networkAvailable = { false }
        connectTimeout = .zero
        silenceLimit = .zero
        relayOnly = false
        status = .connected
        welcomed = true
        features = [.typed]
        handle(.tasks(reviewDemo.tasks))
    }

    public func leaveReviewDemo() {
        guard let reviewDemo else { return }
        reviewDemo.close()
        disconnect()
        tasks = []
        status = .unpaired
    }

    /// Whether a new code would replace a pairing (or may: the store can't say yet).
    public var isPaired: Bool { unread || previous != nil || (pairing?.paired == true && !mustPairAgain) }
    private var mustPairAgain: Bool { pairing?.over != nil && previous == nil }

    private func adopt(_ saved: SavedPairing?) {
        pairing = saved
        macName = saved?.mac
        status = saved == nil ? .unpaired : saved?.over.map(Status.needsPairing) ?? .offline("")
    }

    /// The store again, after it couldn't be read. False: it still can't.
    private func readStore() -> Bool {
        do {
            let saved = try store.load()
            unread = false
            // A code read meanwhile is tried first, and what was kept is gone back to.
            if pairing == nil { adopt(saved); if saved != nil { onPaired() } }
            else if let saved, saved.paired, saved.over == nil { previous = saved; leave(); onPaired() }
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
        guard !isReviewDemo else { return }
        if let pairing, pairing.paired, !mustPairAgain { previous = pairing }
        // PN1: the Mac being left can hear it only now. Gone back to, it's asked again.
        if pairing != nil { leave() }
        log.add("a code was read")
        use(SavedPairing(link: link))
    }

    /// PH17: gives up on the code being tried, back to the Mac this phone is paired with.
    public func goBack() {
        guard let previous else { return }
        log.add("back to the pairing before")
        self.previous = nil
        use(previous)
    }

    private func use(_ pairing: SavedPairing) {
        disconnect()
        self.pairing = pairing
        macName = pairing.mac
        tasks = []; hasHeardFromMac = false; failures = 0; turnedAwayCount = 0; bye = nil; features = []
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
        log.add("unpaired here")
        pairing = nil; previous = nil; macName = nil; tasks = []; hasHeardFromMac = false
        unread = false; unsaved = false
        status = .unpaired
    }

    /// Keeps the pairing in use; false when the store didn't take it (tried again while
    /// connected). One being tried isn't kept over the one it would replace.
    @discardableResult private func save() -> Bool {
        guard let pairing, previous == nil, !unread else { return false }
        unsaved = (try? store.save(pairing)) == nil
        if unsaved { log.add("couldn’t save the pairing") }
        return !unsaved
    }

    /// This pairing is over: the Mac is asked, if it can hear, to send this phone no more
    /// notifications. The link outlives `disconnect` for a moment, so the words get there.
    private func leave() {
        if welcomed, let link {
            if let openTerminal { link.send(PhoneMessage.close(id: openTerminal.id).encoded()) }
            link.send(PhoneMessage.push(PhonePushRegistration(key: Data(count: 32), sandbox: false)).encoded())
            self.link = nil
            Task { try? await Task.sleep(for: .seconds(1)); link.close() }
        }
        push = nil; heard = nil; pushUnanswered = false; pushAnswered = false
        if ownedSizeBeforeLock != nil { ownedSizeBeforeLock = nil; openTerminal = nil }
        onPairingEnded()
    }

    /// The app is on screen (true) or not: connect, or let go of the link.
    public func setActive(_ active: Bool) {
        guard !isReviewDemo else { return }
        let was = self.active
        onScreen(active)
        if active {
            // A link made in the background has no terminal open.
            if !was, delivering { disconnect() }
            failures = 0; connect()
        } else if !delivering { disconnect() }
    }

    private func onScreen(_ now: Bool) {
        if now != active { log.add(now ? "the app is on screen" : "the app left the screen") }
        active = now
    }

    /// PH18: the app left the screen. What was just typed gets a moment to arrive first;
    /// back on screen meanwhile, the link simply stays (false).
    public func leaveScreen(waiting limit: Duration = .seconds(2)) async -> Bool {
        onScreen(false)
        let deadline = ContinuousClock.now + limit
        while !active, welcomed, typing.unsure, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard !active else { return false }
        let leaving = closeTerminalOnMac()
        setActive(false)
        if let leaving { try? await Task.sleep(for: .milliseconds(300)); leaving.close() }
        // Back on screen during that moment: it's on a new link already.
        return !active
    }

    /// PH19: a phone put away gives the terminal's size back at once; the Mac keeps a lost
    /// one's for a while. Returns the link that carries the words, for the caller to close
    /// a moment later, unless it stays for notifications.
    private func closeTerminalOnMac() -> NoonLink? {
        guard welcomed, let link, let openTerminal else { return nil }
        link.send(PhoneMessage.close(id: openTerminal.id).encoded())
        guard !delivering else { return nil }
        self.link = nil
        return link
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
        guard !active, !delivering, pairing?.paired == true, !mustPairAgain, push != heard, !pushUnanswered else { return }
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

    // MARK: Another network (PH20)

    /// The phone's network is gone, back, or another one. A link may live through that
    /// (iroh moves it), or be dead without a word: the Mac is asked. With no link, the Mac
    /// is dialled now, not when the next try is due; a dial begun before is given up.
    public func networkChanged() {
        guard !isReviewDemo else { return }
        settling?.cancel()
        // A change comes as several.
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            let available = self.networkAvailable()
            if self.active { self.log.add(available ? "the network changed" : "no network") }
            guard self.wanted, available else { return }
            switch self.status {
            case .unpaired, .needsPairing: return
            default: break
            }
            if self.link != nil { self.askTheMac(within: .milliseconds(2500)) } else { self.redial() }
        }
    }

    private func redial() {
        disconnectDial()
        failures = 0
        // What the Mac said before going away stays on screen; "no internet" is over.
        connect(retrying: bye != nil)
    }

    private func disconnectDial() {
        guard connecting != nil else { return }
        generation += 1
        connecting?.cancel(); connecting = nil
    }

    /// Dials again unless the Mac is heard from by then. One question at a time: the one
    /// due first.
    private func askTheMac(within limit: Duration) {
        guard let link else { return }
        // Noon 0.6.0 answers nothing, but pings every 10 s.
        let due = ContinuousClock.now + (features.contains(.pong) ? limit : .seconds(15))
        if let question, question.due <= due { return }
        answered()
        link.send(PhoneMessage.ping.encoded())
        let generation = generation
        question = (due, Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled, let self, generation == self.generation else { return }
            self.question = nil
            guard self.link != nil else { return }
            self.log.add("asked whether it still works, the Mac didn’t answer")
            self.disconnect()
            self.redial()
        })
    }

    private func answered() { question?.task.cancel(); question = nil }

    public func reconnect() {
        guard !isReviewDemo else { return }
        log.add("Reconnect was tapped")
        disconnect()
        failures = 0
        if wanted { connect() }
    }

    /// `retrying`: an automatic retry keeps the reason it can't connect on screen, so
    /// words like "Noon was closed on … at 14:02" don't blink away every few seconds.
    private func connect(retrying: Bool = false) {
        guard !isReviewDemo, status != .unpaired, link == nil, connecting == nil else { return }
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
        let timeout = connectTimeout, relayOnly = relayOnly, began = ContinuousClock.now
        connecting = Task { [weak self] in
            do {
                let (link, events) = try await NoonLink.connect(
                    key: key, mac: pairing.link.endpoint, relays: pairing.relays, addrs: pairing.link.addrs,
                    relayRoot: relayRoot, timeout: timeout, relayOnly: relayOnly)
                guard let self, generation == self.generation, self.wanted else { link.close(); return }
                self.log.add("connected \(Self.words(link.route)) after \(Self.seconds(since: began))")
                self.connected(link, events: events, generation: generation)
            } catch {
                guard let self, generation == self.generation else { return }
                self.connecting = nil
                self.log.add("couldn’t connect: \(Self.plainWords(error))")
                let refusal = Self.refusal(in: error)
                if self.turnedAway(refusal) { return }
                // It said so before; a Mac with no phone left answers nothing at all.
                if refusal == nil, self.mustPairAgain, let words = self.pairing?.over { self.status = .needsPairing(words); return }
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
        answered()
        link?.close(); link = nil
        linkGone()
        if status != .unpaired { status = .offline("") }
    }

    private func connected(_ link: NoonLink, events: AsyncStream<NoonLink.Event>, generation: Int) {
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
                case let .data(bytes): self.received(bytes); link.took(bytes.count)
                case let .closed(error): self.closed(error); return
                }
            }
        }
        // Every 5 s, a ping every 10.
        let beat = silenceLimit / 5
        watchdog = Task { [weak self] in
            var beats = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: beat)
                guard let self, generation == self.generation else { return }
                beats += 1
                if self.unsaved { self.save() }
                let route = self.link?.route ?? .unknown
                if route != self.route, route != .unknown { self.log.add("now \(Self.words(route))") }
                self.route = route
                // The Mac lets go of a phone it hasn't heard from in 30 s.
                if beats % 2 == 0 { self.link?.send(PhoneMessage.ping.encoded()) }
                if self.link?.relayLost == true { self.askTheMac(within: .milliseconds(2500)) }
                if self.lastHeard.duration(to: .now) > self.silenceLimit {
                    self.log.add("nothing heard for \(Int(self.silenceLimit / .seconds(1))) s")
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
        log.add("the connection ended" + (wasWelcomed ? "" : " before Noon answered") + (error.map { ": \(Self.plainWords($0))" } ?? ""))
        link?.close(); link = nil
        consumer = nil
        watchdog?.cancel(); watchdog = nil
        answered()
        linkGone()
        let mac = macName ?? "the Mac"
        if turnedAway(refusal ?? Self.refusal(in: error), welcomed: wasWelcomed) { return }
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

    /// The Mac won't have this phone. Trying another Mac's code, it's back to the one it's
    /// paired with (PH17); else it needs a new code, and stops dialling (PH18). True when
    /// that settled it. Said to a connection it had `welcomed`, or as "removed", it's no Mac
    /// that is only starting, and there may be no second answer (its last phone is gone).
    private func turnedAway(_ refusal: (words: String, why: PhoneRefusal?)?, welcomed: Bool = false) -> Bool {
        // Out of reach says nothing of it.
        guard let refusal else { return false }
        guard refusal.why?.needsPairing == true else { turnedAwayCount = 0; return false }
        turnedAwayCount += 1
        guard welcomed || refusal.why == .removed || turnedAwayCount > 1 else { return false }
        if previous == nil {
            pairing?.over = refusal.words
            save()
            status = .needsPairing(refusal.words)
            return true
        }
        notice = "This iPhone couldn’t pair with \(macName ?? "the Mac"). \(refusal.words)"
            + (otherMac.map { " It’s still paired with \($0.mac)." } ?? "")
        goBack()
        return true
    }

    /// The link ended, however it did.
    private func linkGone() {
        welcomed = false
        unheard = []
        route = .unknown
        reopen?.cancel(); reopen = nil
        if typing.unsure { log.add("the last typing may not have arrived"); typingFailed(OpenTerminal.typingUnsure) }
        typing = TypingLedger(); noticeAfter = 0
        switch openTerminal?.state {
        case .live?, .interrupted?: openTerminal?.state = .loading
        default: break
        }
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
        answered()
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
        case let .welcome(_, mac, features):
            welcomed = true
            self.features = features
            failures = 0
            turnedAwayCount = 0
            bye = nil
            macName = mac
            hasHeardFromMac = true
            status = .connected
            log.add("Noon answered")
            if pairing?.paired != true || pairing?.over != nil { accepted() }
            sendPush()
            reopens = 0
            openAgain()
        case let .tasks(list):
            tasks = list
            reopenIfResumed()
        case let .output(id, data, n, end, fresh, more):
            // Also of a terminal closed meanwhile: it's off the way.
            defer { if let n { send(.got(n: n)) } }
            guard terminal?.id == id else { break }
            openTerminal?.state = .live
            reopens = 0
            terminal?.end = end
            if fresh { terminal?.sink(.reset) }
            if !data.isEmpty { terminal?.sink(.output(data)) }
            if !more { caughtUp() }
        case let .size(id, columns, rows, yours):
            guard terminal?.id == id else { break }
            terminal?.yours = yours
            // Opened: a terminal that printed nothing yet is live too.
            if openTerminal?.state == .loading { openTerminal?.state = .live }
            terminal?.sink(.size(columns: columns, rows: rows, yours: yours))
        case let .ended(id, reason):
            if terminal?.id == id { ended(reason) }
        case let .interrupted(id, message):
            guard terminal?.id == id else { break }
            openTerminal?.state = message.map { .interrupted($0) } ?? .live
            // Its history comes only now.
            if message == nil, catchingUp { terminal?.sink(.opening) }
            log.add(message == nil ? "the terminal can be read again" : "the Mac couldn’t read the terminal")
        case let .typed(id, n, problem, unsure):
            guard typing.answered(n) else { break }
            if unsure || problem != nil { log.add("the Mac couldn’t type\(unsure ? " for sure" : "")") }
            if unsure { typingFailed(OpenTerminal.typingUnsure, in: id) }
            else if let problem { typingFailed("\(PhoneProtocol.typingFailed). \(problem)", in: id) }
            // Typed after the notice was up, and that long enough to be seen.
            else if n > noticeAfter, noticeUp.duration(to: .now) >= noticeStays, openTerminal?.id == id { openTerminal?.typingNotice = nil }
        case let .relay(relays):
            // The Mac's relays changed. Kept before answering, so an answered change
            // survives the app being closed (until then the Mac keeps the old ones too).
            log.add("the Mac’s relays changed")
            pairing?.relays = relays
            if save() { send(.relayHeard(relays)) }
        case let .error(text, nil) where welcomed && text.hasPrefix(PhoneProtocol.typingFailed):
            // Noon 0.6.0's way to say it; the connection goes on.
            typingFailed(text)
        case let .error(text, code):
            refusal = (text, code.flatMap(PhoneRefusal.init(rawValue:)) ?? PhoneRefusal(words: text))
            log.add("the Mac turned this phone away\(refusal?.why.map { " (\($0))" } ?? "")")
        case let .bye(reason):
            // Said while the Mac can still be heard; shown once it can't.
            bye = (reason, Date())
            log.add(reason == .sleep ? "the Mac is going to sleep" : "Noon is closing on the Mac")
        case .pushHeard:
            if !unheard.isEmpty { heard = unheard.removeFirst() }
            pushUnanswered = false; pushAnswered = true
        case .back:
            // The Mac woke with this link up: the sleep it announced is over.
            bye = nil
            log.add("the Mac woke")
        default:
            break
        }
    }

    /// The Mac let this phone in: its pairing is the one kept from now on.
    private func accepted() {
        log.add("paired")
        previous = nil
        pairing?.paired = true
        pairing?.over = nil
        save()
    }

    private func send(_ message: PhoneMessage) {
        if let reviewDemo {
            reviewDemo.respond(to: message) { [weak self] reply in self?.handle(reply) }
        } else {
            link?.send(message.encoded())
        }
    }

    // MARK: The terminal on screen

    /// Before SwiftUI dismantles the locked screen, detach its sink. The
    /// subsequent close from that view is a no-op. leaveScreen still waits
    /// for pending typing and returns the size to the Mac as usual.
    public func lockTerminal() {
        guard let terminal else { return }
        ownedSizeBeforeLock = terminal.yours
        self.terminal = nil
        reopen?.cancel(); reopen = nil
    }

    public func openTerminal(_ id: String, columns: Int, rows: Int, sink: @escaping (TerminalEvent) -> Void) {
        if let previous = openTerminal, previous.id != id { send(.close(id: previous.id)) }
        let returning = ownedSizeBeforeLock != nil && openTerminal?.id == id
        let take = returning ? ownedSizeBeforeLock == true : true
        ownedSizeBeforeLock = nil
        terminal = (id, columns, rows, take, nil, sink)
        catchingUp = true
        if returning { openTerminal?.state = .loading }
        else { openTerminal = OpenTerminal(id: id) }
        reopen?.cancel(); reopen = nil
        reopens = 0; endedAt = nil; sawItStopped = false
        if welcomed { send(.open(id: id, cols: columns, rows: rows, take: take)) }
    }

    /// Asks for the open terminal again: for what's new, or, from a Mac before PH19, all of
    /// it on a clean screen; the size only if this phone
    /// had it (PH15), and not when the task was resumed, which is done on the Mac.
    private func openAgain(resumed: Bool = false) {
        reopen?.cancel(); reopen = nil
        // From the background only the notifications are the point (PN1): opening the
        // terminal would take its size from whoever uses the Mac.
        guard active, welcomed, let terminal else { return }
        openTerminal?.state = .loading
        catchingUp = true
        terminal.sink(.opening)
        endedAt = nil; sawItStopped = false
        let end = features.contains(.flow) ? terminal.end : nil
        if end == nil { self.terminal?.end = nil; terminal.sink(.reset) }
        send(.open(id: terminal.id, cols: terminal.columns, rows: terminal.rows, take: terminal.yours && !resumed, after: end))
    }

    private func caughtUp() {
        guard catchingUp else { return }
        catchingUp = false
        terminal?.sink(.caughtUp)
    }

    private func ended(_ reason: String?) {
        // Noon 0.6.0 says a task ended when its terminal couldn't be read once: while the
        // list still has it running, it's asked for again.
        if let reason, !features.contains(.interrupted), task(terminal?.id)?.running == true {
            openTerminal?.state = .interrupted(reason)
            let delay = [1, 2, 4, 8, 15][min(reopens, 4)]
            reopens += 1
            reopen = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.openAgain()
            }
            return
        }
        openTerminal?.state = .ended(reason)
        caughtUp()
        endedAt = .now
        sawItStopped = task(terminal?.id)?.running != true
    }

    /// PH18: the task whose terminal ended runs again (Resume on the Mac): it's live here
    /// again too. The list can lag the end by a second, so "running" counts once the list
    /// has said it wasn't, or a little later.
    private func reopenIfResumed() {
        guard case .ended? = openTerminal?.state, let endedAt else { return }
        if task(terminal?.id)?.running != true { sawItStopped = true }
        else if sawItStopped || endedAt.duration(to: .now) > .seconds(3) { openAgain(resumed: true) }
    }

    private func task(_ id: String?) -> PhoneTask? { tasks.first { $0.id == id } }

    /// `id`: the task it was typed in, when that's known; another one may be open by now.
    private func typingFailed(_ words: String, in id: String? = nil) {
        guard openTerminal != nil, id == nil || id == openTerminal?.id else { notice = words; return }
        noticeAfter = typing.sent; noticeUp = .now
        openTerminal?.typingNotice = words
    }

    public func dismissTypingNotice() { openTerminal?.typingNotice = nil }

    /// Whether what's typed now would reach the agent.
    public var canType: Bool {
        guard terminal != nil, status == .connected else { return false }
        switch openTerminal?.state {
        case .live?, .loading?: return true
        default: return false
        }
    }

    /// Why the open terminal isn't live, in words; nil while it is, or once it ended.
    public var terminalTrouble: String? {
        guard openTerminal != nil else { return nil }
        switch status {
        case .connected:
            if case let .interrupted(words)? = openTerminal?.state { return "\(words) Trying again…" }
            return nil
        case let .offline(words) where !words.isEmpty: return words
        case .connecting, .offline: return hasHeardFromMac ? "Reconnecting…" : "Connecting…"
        case let .needsPairing(words): return words
        case .unpaired: return "Not paired."
        }
    }

    /// This phone's size for the open terminal; it takes the terminal's size (PH15). Given
    /// back a size the Mac already knows, the screen's own layout says nothing (it could
    /// take the size from someone typing on the Mac); `asked`: the user wants it now.
    public func resizeTerminal(_ id: String, columns: Int, rows: Int, asked: Bool = false) {
        guard let open = terminal, open.id == id, asked || open.columns != columns || open.rows != rows else { return }
        terminal?.columns = columns; terminal?.rows = rows; terminal?.yours = true
        if welcomed { send(.resize(id: id, cols: columns, rows: rows)) }
    }

    /// False: it wasn't sent, because it couldn't arrive now (`canType`).
    @discardableResult
    public func sendInput(_ id: String, _ bytes: Data) -> Bool {
        guard !bytes.isEmpty else { return true }
        guard terminal?.id == id, welcomed, canType else { return false }
        // An older Mac never answers, so its phone never claims to know.
        let n = features.contains(.typed) ? typing.next(typing: !TerminalInput.isScrolling(bytes)) : nil
        // Typed into a link that's been quiet: find out now, not after 25 s. Asked first, so
        // the answer doesn't wait for a long paste to go up.
        if lastHeard.duration(to: .now) > .seconds(3) { askTheMac(within: .seconds(5)) }
        send(.input(id: id, data: bytes, n: n))
        return true
    }

    public func closeTerminal(_ id: String) {
        guard terminal?.id == id else { return }
        terminal = nil
        openTerminal = nil
        reopen?.cancel(); reopen = nil
        if welcomed { send(.close(id: id)) }
    }

    // MARK: Connection details (PH24)

    /// What "Copy Connection Details" copies. `about`: the app's version and iOS's.
    public func connectionDetails(about: [String]) -> String {
        let state = switch status {
        case .unpaired: "not paired"
        case .connecting: "connecting"
        case .connected: "connected \(Self.words(route))"
        case .offline: "not connected"
        case .needsPairing: "needs a new code"
        }
        let relays = pairing?.relays?.all.count ?? 0
        return log.text(about: about + [
            "Now: \(state)\(networkAvailable() ? "" : ", no network")",
            "Relays: \(relays). Tasks: \(tasks.count).",
            "The Mac’s Noon can: \(features.isEmpty ? "not known" : features.map(\.rawValue).sorted().joined(separator: ", "))",
        ])
    }

    private static func words(_ route: NoonLink.Route) -> String {
        switch route {
        case .relay: "through a relay"
        case .direct: "directly"
        case .unknown: "(path not known yet)"
        }
    }
    private static func seconds(since start: ContinuousClock.Instant) -> String {
        "\((start.duration(to: .now) / .seconds(1)).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX")))) s"
    }
    /// Without the relay's or the Mac's name.
    private static func plainWords(_ error: Error) -> String {
        switch error as? NoonLinkError {
        case .unreachable?: "the Mac didn’t answer"
        case .relayUnreachable?: "no relay answered"
        case let .refused(code, _)?: "turned away (\(PhoneRefusal(rawValue: Int(code)).map { "\($0)" } ?? "\(code)"))"
        case let .failed(why)?: why
        case nil: error.localizedDescription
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
