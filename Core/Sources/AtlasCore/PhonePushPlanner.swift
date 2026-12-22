import Foundation

// PN1: when a paired phone's live card starts, changes, calls the user and ends, and which
// news it gets. Values only: the app gives it the time and the tasks once a second
// (`PhonePushService`), and it says what to send.

/// One push, as Noon's push server takes it (noon-phone/push/src/request.rs).
public struct PhonePushRequest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case alert, start, update, end }
    public var to: String
    public var sandbox: Bool
    public var kind: Kind
    /// Which of the server's fixed sentences goes with it. An alert always has one, shown
    /// if the phone can't open it. A card's start or update has one when the card is to
    /// call the user: it lights the screen, sounds and opens large.
    public var what: String?
    public var sealed: String
    public var collapse: String?
    public var urgent: Bool
    /// Seconds until a card not updated again says so.
    public var stale: Int?
}

extension AgentNotificationLedger.Kind {
    /// The server's name for it.
    var what: String {
        switch self {
        case .completed: "finished"
        case .approval, .input: "needs_you"
        case .error: "error"
        }
    }
    /// Of several things a card says at once, the one it calls the user for.
    var weight: Int {
        switch self {
        case .completed: 0
        case .error: 1
        case .approval, .input: 2
        }
    }
}

extension PhoneCard {
    /// Who it's about: who needs a response, ended or works (PN5), and how many. Not their
    /// titles or their order, nor what one at work is doing.
    fileprivate var who: Set<String> {
        Set(["\(waiting) \(failed ?? 0) \(finished ?? 0) \(working)"]
            + rows.map { $0.waiting || $0.over != nil ? "\($0.task) \($0.status)" : $0.task })
    }
}

/// One phone's live card, as the Mac keeps it.
public struct PhoneCardPlan: Codable, Equatable, Sendable {
    /// An agent works this long before a card starts by itself.
    static let startAfter: TimeInterval = 20
    /// Between two updates, news aside (`call`): what the server allows a phone.
    static let gap: TimeInterval = 5
    /// Who it's about changed (`PhoneCard.who`): the card is sent again this long after. Apple
    /// tries a silent change once and says nothing if the phone didn't get it, and a card that's
    /// red for an agent you answered (PN3), or leaves one out (PN5), must not stay.
    static let again: [TimeInterval] = [30, 120, 300]
    /// An unchanged card is sent again this often, before it goes stale.
    static let refresh: TimeInterval = 10 * 60
    static let stale = 20 * 60
    /// All agents done this long: the card goes.
    static let endAfter: TimeInterval = 10 * 60
    /// iOS ends a card after 8 hours.
    static let life: TimeInterval = 8 * 3600
    /// After a push that didn't get through.
    static let retry: TimeInterval = 30

    /// A card the Mac started and the phone hasn't answered for this long may be gone (swiped
    /// away at once, or refused by iOS).
    static let answer: TimeInterval = 30

    /// A card gone this close to its 8 hours was ended by iOS, not swiped away.
    static let slack: TimeInterval = 10 * 60

    /// The card on the phone began; or, while `pending`, the Mac started one.
    private(set) var began: Date?
    /// Started from here, and the phone hasn't given its token yet.
    private(set) var pending = false
    /// A card already started for the agents' work now: one the user swiped away
    /// doesn't come back until the agents were all done and begin again.
    private(set) var started = false
    private var workingSince: Date?
    private var idleSince: Date?
    private var sent: PhoneCard?
    private var sentAt: Date?
    /// The last urgent one: Apple may drop the others for a phone asleep, as it doesn't keep
    /// them, so one at least every `refresh` is urgent.
    private var urgentAt: Date?
    private var notBefore: Date?
    /// When it's to be sent again though nothing changed.
    private var repeats: [Date] = []
    /// When the last card was ended. Apple doesn't keep an end for a phone that's off, so
    /// it's sent again now and then until Apple says that the card is gone.
    private var ended: Date?
    private var endedAt: Date?

    public init() {}
    /// What outlives a quit; the rest starts again.
    private enum CodingKeys: String, CodingKey { case began, started, pending }

    /// The phone said which card it shows (nil: none) and since when; or Apple said that the
    /// one it showed is gone.
    mutating func registered(card: String?, before: String?, since: Int? = nil, now: Date) {
        guard card != before else { return }
        sent = nil; notBefore = nil; repeats = []
        if card != nil {
            // A phone's clock can be wrong: a card is never from the future, nor past its life.
            let said = since.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? now
            let from = said <= now && now.timeIntervalSince(said) < Self.life ? said : now
            began = pending ? min(began ?? from, from) : from
            started = true; pending = false; ended = nil
        } else if !pending {
            // At its 8 hours iOS ended it, and working agents get a new one.
            if let began, now.timeIntervalSince(began) >= Self.life - Self.slack { started = false }
            began = nil
        }
    }

    /// The app was updated, and iOS took the card with the old one: the user didn't swipe it
    /// away, so there may be another. Not one the Mac just started, which this app is
    /// launched to answer for.
    mutating func updated() {
        guard began == nil, !pending else { return }
        started = false; notBefore = nil
    }

    private mutating func none() { began = nil; started = false; pending = false; sent = nil; repeats = [] }

    /// Whether the card tells the user the news, so that no ordinary alert does: there is one
    /// on the phone, or one can start. Not while the app is open, where iOS shows no card, nor
    /// after the user swiped it away. One just started is waited for, open or not: iOS starts
    /// the app to tell the Mac its token, which looks the same from here.
    func carries(_ registration: PhonePushRegistration, appOpen: Bool, now: Date) -> Bool {
        if let began, now.timeIntervalSince(began) < Self.life {
            return pending ? now.timeIntervalSince(began) < Self.answer : registration.card != nil && !appOpen
        }
        return !appOpen && registration.start != nil && (!started || began != nil)
    }

    /// What to send now, if anything, as the last thing sent. `call`: the news it's to call
    /// the user with (`PhonePushRequest.what`), given again until it got through.
    mutating func next(_ card: PhoneCard, registration: PhonePushRegistration, appOpen: Bool, call: String? = nil, now: Date) -> PhonePushRequest? {
        workingSince = card.working > 0 ? workingSince ?? now : nil
        idleSince = card.isIdle ? idleSince ?? now : nil
        let longIdle = idleSince.map { now.timeIntervalSince($0) >= Self.endAfter } ?? false
        if let began, now.timeIntervalSince(began) >= Self.life { none() }
        if let notBefore, now < notBefore { return nil }
        guard let token = registration.card, began != nil, !pending else {
            if longIdle { none() }
            // The open app starts its own card, and tells the Mac its token.
            let worked = workingSince.map { now.timeIntervalSince($0) >= Self.startAfter } ?? false
            guard !appOpen, !started, let start = registration.start, call != nil || worked,
                  let request = request(.start, to: start, card, registration, urgent: true, call)
            else { return endAgain(card, registration, now) }
            started = true; pending = true; began = now; ended = nil
            if card.isIdle { idleSince = now }
            return request
        }
        if let call {
            // Its ten minutes begin again.
            if card.isIdle { idleSince = now }
            return update(token, card, registration, urgent: true, call, now)
        }
        // Until it got through (`succeeded`), again after each failure.
        if longIdle { return request(.end, to: token, card, registration, urgent: true) }
        let since = sentAt.map { now.timeIntervalSince($0) } ?? .infinity
        // The first word, or one after a push that failed: what the phone shows isn't known,
        // so it's sent again as a change is.
        guard let sent else {
            repeats = Self.again.map(now.addingTimeInterval)
            return update(token, card, registration, urgent: true, nil, now)
        }
        guard since >= Self.gap else { return nil }
        // Someone else needs you, ended or works: answered or opened on the Mac, or another
        // agent began, say. Urgent, as Apple may drop the others for a phone asleep.
        let news = card.who != sent.who
        if news { repeats = Self.again.map(now.addingTimeInterval) }
        let again = repeats.contains { now >= $0 }
        repeats.removeAll { now >= $0 }
        guard news || again || card != sent || since >= Self.refresh else { return nil }
        return update(token, card, registration, urgent: news || again, nil, now)
    }

    /// PN5: the phone connected, so it can be reached: it gets the card again, whatever it
    /// missed. On a bad network it connects again and again: no closer than any two.
    mutating func reached(now: Date) {
        let due = max(now, sentAt.map { $0.addingTimeInterval(Self.gap) } ?? now)
        if !repeats.contains(due) { repeats.append(due) }
    }

    private mutating func endAgain(_ card: PhoneCard, _ registration: PhonePushRegistration, _ now: Date) -> PhonePushRequest? {
        guard let token = registration.card, let ended, let endedAt, now.timeIntervalSince(ended) < Self.life,
              now.timeIntervalSince(endedAt) >= Self.refresh else { return nil }
        self.endedAt = now
        return request(.end, to: token, card, registration, urgent: true)
    }

    private mutating func update(_ token: String, _ card: PhoneCard, _ registration: PhonePushRegistration, urgent: Bool, _ call: String?,
                                 _ now: Date) -> PhonePushRequest? {
        let urgent = urgent || urgentAt.map { now.timeIntervalSince($0) >= Self.refresh } ?? true
        sent = card; sentAt = now
        if urgent { urgentAt = now }
        return request(.update, to: token, card, registration, urgent: urgent, call)
    }

    private func request(_ kind: PhonePushRequest.Kind, to token: String, _ card: PhoneCard,
                         _ registration: PhonePushRegistration, urgent: Bool, _ call: String? = nil) -> PhonePushRequest? {
        PhonePushSeal.seal(card, key: registration.key, for: .card).map {
            PhonePushRequest(to: token, sandbox: registration.sandbox, kind: kind, what: call, sealed: $0, urgent: urgent, stale: Self.stale)
        }
    }

    /// The phone has a new key: it can't read the card it shows.
    mutating func rekeyed() { sent = nil; notBefore = nil }

    /// The last push didn't get through: the card is sent again, a little later.
    mutating func failed(_ kind: PhonePushRequest.Kind, now: Date, pause: TimeInterval = PhoneCardPlan.retry) {
        notBefore = now.addingTimeInterval(pause)
        sent = nil
        if kind == .start, pending { none() }
    }

    mutating func succeeded(_ kind: PhonePushRequest.Kind, now: Date = Date()) {
        guard kind == .end, began != nil else { return }
        none()
        ended = now; endedAt = now
    }

    /// News that hasn't been tried yet doesn't wait for a silent change that failed.
    mutating func hurry() { notBefore = nil }
}

/// News waiting to be told on the phones, by their card or an alert. While the user is at
/// the Mac in Noon they see what happens there, so it waits; it's dropped once they've seen
/// it, and sent when they've gone.
public struct PhoneAlertQueue: Sendable {
    public struct Item: Equatable, Sendable {
        public let event: AgentNotificationLedger.Event
        let at: Date
    }
    /// An alert held longer than this is old news.
    static let keep: TimeInterval = 30 * 60
    private var ledger = AgentNotificationLedger()
    /// Tasks seen before: one first met already finished (Noon just opened, a computer just
    /// connected) is no news, unless it only just began.
    private var known: Set<String> = []
    private(set) var waiting: [Item] = []
    /// Tasks still calling for the user on the Mac, at the last look.
    private var calling: Set<String> = []
    /// A task that ended stays on the card until it's opened on the Mac, this long at most.
    static let showEnded: TimeInterval = 60 * 60
    private var ended: [String: (kind: AgentNotificationLedger.Kind, at: Date)] = [:]
    /// The tasks that ended and still call for the user, for the card.
    var over: [String: PhoneCard.Over] { ended.mapValues { $0.kind == .error ? .failed : .finished } }

    public init() {}

    /// Whether an alert is still true and unseen: one that didn't get through at first
    /// isn't sent again after that.
    func stands(_ event: AgentNotificationLedger.Event) -> Bool {
        ledger.current[event.sessionID] == event.kind && calling.contains(event.sessionID)
    }

    /// `present`: the user is at the Mac with Noon in front. `unseen`: whether the task
    /// still calls for them there. Returns the alerts to send now.
    public mutating func observe(_ sessions: [SessionRecord], present: Bool, unseen: (SessionRecord) -> Bool, now: Date) -> [AgentNotificationLedger.Event] {
        let recent = Set(sessions.filter { now.timeIntervalSince1970 - Double($0.createdAt) / 1000 < 60 }.map(\.id))
        let events = ledger.observe(sessions).filter { known.contains($0.sessionID) || recent.contains($0.sessionID) }
        known = Set(sessions.map(\.id))
        let changed = Set(events.map(\.sessionID))
        waiting.removeAll { item in
            changed.contains(item.event.sessionID) || ledger.current[item.event.sessionID] != item.event.kind
                || now.timeIntervalSince(item.at) > Self.keep
        }
        // Opening a task on the Mac clears its call: that one was seen. One reported just
        // now gets until the next look for that.
        calling = Set(sessions.filter(unseen).map(\.id))
        waiting.removeAll { !calling.contains($0.event.sessionID) }
        waiting += events.map { Item(event: $0, at: now) }
        ended = ended.filter { id, was in
            ledger.current[id] == was.kind && calling.contains(id) && now.timeIntervalSince(was.at) < Self.showEnded
        }
        for event in events where event.kind == .completed || event.kind == .error { ended[event.sessionID] = (event.kind, now) }
        guard !present else { return [] }
        defer { waiting = [] }
        return waiting.map(\.event)
    }
}
