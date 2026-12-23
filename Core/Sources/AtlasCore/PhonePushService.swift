import Foundation

// PN1: sends the paired phones' notifications (docs/PHONE.md, "Notifications"). A phone
// says what it wants over its own link (`push`); from then on, once a second, this looks at
// the tasks and hands what's due, sealed, to Noon's push server (noon-phone/push), which
// passes it to Apple. Nothing is sent, and no connection opened, for a Mac whose phones
// asked for nothing.

/// What became of one push.
public enum PhonePushOutcome: Equatable, Sendable {
    case sent
    /// Apple says the token reaches nothing any more.
    case gone
    /// The server, Apple or the network isn't taking it now.
    case later
    case refused(String)
}

public protocol PhonePushSending: Sendable {
    func send(_ request: PhonePushRequest) async -> PhonePushOutcome
}

/// Noon's push server over HTTPS. The one place Noon opens a network connection for its
/// phones' notifications (scripts/check_network.py).
public struct PhonePushClient: PhonePushSending {
    /// Only the holder of the app's Apple key can send to it, so every Mac sends here,
    /// whatever its relay. It needs no password: it can't read what it's given, and limits
    /// what each sender may send (deploy/push/README.md).
    public static let defaultServer = URL(string: "https://relay.thenoonlight.com:8443")!
    private let server: URL
    private let session: URLSession

    public init(server: URL = PhonePushClient.defaultServer, configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "Noon"]
        self.server = server
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: PhonePushRequest) async -> PhonePushOutcome {
        var post = URLRequest(url: server.appendingPathComponent("v1/push"))
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONEncoder().encode(request) else { return .refused("not a push") }
        post.httpBody = body
        guard let (data, response) = try? await session.data(for: post), let status = (response as? HTTPURLResponse)?.statusCode
        else { return .later }
        switch status {
        case 200: return .sent
        case 410: return .gone
        case 429, 503: return .later
        default:
            let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reason"] as? String
            return .refused(reason ?? "status \(status)")
        }
    }
}

@MainActor public final class PhonePushService {
    struct Phone: Codable, Equatable {
        var registration: PhonePushRegistration
        var plan = PhoneCardPlan()
    }

    /// What the Mac knows at one look.
    public struct Look {
        public var sessions: [SessionRecord]
        public var tasks: [PhoneTask]
        public var mac: String
        /// Phones connected now: their app is open.
        public var connected: Set<String>
        /// The user is at this Mac with Noon in front.
        public var present: Bool
        /// "Show task titles in notifications".
        public var titles: Bool
        public init(sessions: [SessionRecord], tasks: [PhoneTask], mac: String, connected: Set<String>, present: Bool, titles: Bool) {
            self.sessions = sessions; self.tasks = tasks; self.mac = mac; self.connected = connected
            self.present = present; self.titles = titles
        }
    }

    static let file = "phone-push-v1.json"
    /// Pauses before news that didn't get through is tried again.
    static let alertRetries: [Duration] = [.seconds(2), .seconds(10), .seconds(60)]
    /// Notifications aren't getting through: words for Settings, nil once one does.
    public private(set) var problem: String? { didSet { if problem != oldValue { onProblem(problem) } } }
    public var onProblem: (String?) -> Void = { _ in }
    /// PN5: a line for the Mac's log about each push of a card and what became of it: counts
    /// only, no task, phone or key.
    public var onCard: (String) -> Void = { _ in }

    private(set) var phones: [String: Phone] = [:]
    private var saved: [String: Phone] = [:]
    private var queue = PhoneAlertQueue()
    /// Phones with a card push on its way, and the news it calls the user with: one push at a
    /// time each, so they arrive in order.
    private var busy: [String: Set<UUID>] = [:]
    /// News for a phone's card to call the user with, until it got through.
    private struct Call {
        let id = UUID()
        let event: AgentNotificationLedger.Event
        let at: Date
        var tries = 0
        /// Not by the card: Apple or the server wouldn't take it.
        var refused = false
        /// Told by a card the Mac started; the phone has yet to say that it's there.
        var unanswered = false
    }
    private var calls: [String: [Call]] = [:]
    /// iOS starts the closed app for a moment to give the Mac a card's token. A phone that
    /// connected, or gave one, less than this ago doesn't count as open yet.
    static let settling: TimeInterval = 5
    private var settled: [String: Date] = [:]
    /// The alert on its way for each phone and task: a newer one takes its place, so an old
    /// one tried again never lands on top.
    private var underway: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private let folder: URL
    private let sender: any PhonePushSending
    private let retries: [Duration]

    public init(folder: URL, sender: any PhonePushSending = PhonePushClient(), retries: [Duration]? = nil) {
        self.folder = folder; self.sender = sender; self.retries = retries ?? Self.alertRetries
        if let data = try? Data(contentsOf: folder.appendingPathComponent(Self.file)),
           let phones = try? JSONDecoder().decode([String: Phone].self, from: data) {
            self.phones = phones; saved = phones
        }
    }

    public func wants(_ phoneID: String) -> PhonePushRegistration? { phones[phoneID]?.registration }
    /// Whether any phone waits for notifications.
    public var isWanted: Bool { phones.values.contains { !$0.registration.isEmpty } }

    /// The phone said what it wants; nothing at all forgets it, key included.
    public func register(_ phoneID: String, _ registration: PhonePushRegistration, now: Date = Date()) {
        if registration.isEmpty { phones[phoneID] = nil; calls[phoneID] = nil } else {
            var phone = phones[phoneID] ?? Phone(registration: registration)
            let before = phones[phoneID]?.registration.card, installed = phones[phoneID]?.registration.install
            if phone.registration.key != registration.key { phone.plan.rekeyed() }
            phone.registration = registration
            phone.plan.registered(card: registration.card, before: before, since: registration.since, now: now)
            if registration.card == nil, let install = registration.install, install != installed { phone.plan.updated() }
            phones[phoneID] = phone
            if !phone.plan.pending { calls[phoneID]?.removeAll(where: \.unanswered) }
            if registration.card != before { settled[phoneID] = now.addingTimeInterval(Self.settling) }
        }
        if phones.isEmpty { problem = nil }
        save()
    }

    /// Only these phones are still paired.
    public func keep(_ paired: Set<String>) {
        defer { if phones.isEmpty { problem = nil } }
        guard phones.keys.contains(where: { !paired.contains($0) }) else { return }
        phones = phones.filter { paired.contains($0.key) }
        calls = calls.filter { paired.contains($0.key) }
        save()
    }

    /// Once a second. The events are followed even while no phone wants them, so turning
    /// notifications on never replays old ones.
    public func look(_ look: Look, now: Date = Date()) {
        let events = queue.observe(look.sessions, present: look.present, unseen: \.attention, now: now)
        guard !phones.isEmpty else { return }
        let tasks = Dictionary(look.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let card = PhoneCard(mac: look.mac, tasks: look.tasks, titles: look.titles, over: queue.over)
        for id in Array(phones.keys) {
            guard var phone = phones[id] else { continue }
            let open = look.connected.contains(id)
            if !open { settled[id] = nil } else if settled[id] == nil {
                settled[id] = now.addingTimeInterval(Self.settling)
                phone.plan.reached(now: now)
                // Kept while a push is on its way too: that one may have missed it.
                phones[id] = phone
            }
            // Each piece of news goes one way: by the card, or as an ordinary alert.
            let carries = phone.plan.carries(phone.registration, appOpen: open && settled[id].map { now >= $0 } ?? false, now: now)
            let due = news(for: id, events, wanted: phone.registration.alert != nil, now: now)
            // The user is back at the Mac: what's still to be told waits again.
            let apart = look.present ? [] : due.filter { ($0.refused || !carries) && busy[id]?.contains($0.id) != true }
            for call in apart { alert(call.event, to: id, phone.registration, task: tasks[call.event.sessionID], titles: look.titles) }
            let ring = due.filter { call in !apart.contains { $0.id == call.id } }
            calls[id] = ring.isEmpty ? nil : ring
            guard busy[id] == nil else { continue }
            // Told by a card just started: not again while its answer is awaited.
            let telling = look.present || !carries ? [] : ring.filter { !($0.unanswered && phone.plan.pending) && !$0.refused }
            if telling.contains(where: { $0.tries == 0 }) { phone.plan.hurry() }
            let loudest = telling.max { $0.event.kind.weight < $1.event.kind.weight }
            let request = phone.plan.next(card, registration: phone.registration, appOpen: open, call: loudest?.event.kind.what, now: now)
            phones[id] = phone
            guard let request else { continue }
            let told = request.what == nil ? [] : Set(telling.map(\.id))
            busy[id] = told
            Task {
                let outcome = await sender.send(request)
                busy[id] = nil
                onCard(Self.line(request, card, outcome))
                finished(request, phone: id, outcome, told: told)
            }
        }
        save()
    }

    private static func line(_ request: PhonePushRequest, _ card: PhoneCard, _ outcome: PhonePushOutcome) -> String {
        let how = (request.urgent ? ", urgent" : "") + (request.what.map { ", calls (\($0))" } ?? "")
        let became = switch outcome {
        case .sent: "sent"
        case .gone: "gone from the phone"
        case .later: "not taken now"
        case let .refused(why): "refused (\(why))"
        }
        return "iPhone card \(request.kind.rawValue)\(how): \(card.working) working, \(card.waiting) waiting, "
            + "\(card.finished ?? 0) finished, \(card.failed ?? 0) failed: \(became)"
    }

    /// What this phone is still to be told: older news while it's true and unseen on the Mac,
    /// then the new, which takes the place of any about the same task.
    private func news(for id: String, _ events: [AgentNotificationLedger.Event], wanted: Bool, now: Date) -> [Call] {
        guard wanted else { return [] }
        let changed = Set(events.map(\.sessionID))
        // An alert about it still being tried would come on top of the newer card.
        for session in changed { underway["\(id) \(session)"]?.task.cancel() }
        let older = (calls[id] ?? []).filter {
            !changed.contains($0.event.sessionID) && queue.stands($0.event) && now.timeIntervalSince($0.at) < PhoneAlertQueue.keep
        }
        return older + events.map { Call(event: $0, at: now) }
    }

    /// An ordinary alert, for a phone whose card can't tell it.
    private func alert(_ event: AgentNotificationLedger.Event, to id: String, _ wanted: PhonePushRegistration, task: PhoneTask?, titles: Bool) {
        let text = AgentNotificationText.make(kind: event.kind, project: task?.project, taskName: titles ? task?.title : nil)
        let alert = PhoneAlert(task: event.sessionID, title: text.title, body: text.body)
        guard let token = wanted.alert, let sealed = PhonePushSeal.seal(alert, key: wanted.key, for: .alert) else { return }
        let request = PhonePushRequest(to: token, sandbox: wanted.sandbox, kind: .alert, what: event.kind.what, sealed: sealed,
                                       collapse: PhonePushSeal.collapse(task: event.sessionID, key: wanted.key), urgent: true)
        let place = "\(id) \(event.sessionID)", mine = UUID(), before = underway[place]?.task
        before?.cancel()
        underway[place] = (mine, Task {
            defer { if underway[place]?.id == mine { underway[place] = nil } }
            await before?.value
            var outcome = await sender.send(request)
            for pause in retries where outcome == .later {
                if !Task.isCancelled { finished(request, phone: id, outcome) }
                try? await Task.sleep(for: pause)
                // Meanwhile: newer news, turned off, the phone removed, or seen on the Mac.
                guard !Task.isCancelled, phones[id]?.registration.alert == token, queue.stands(event) else { return }
                outcome = await sender.send(request)
            }
            if !Task.isCancelled || outcome != .later { finished(request, phone: id, outcome) }
        })
    }

    /// `told`: the news a card was to call the user with.
    private func finished(_ request: PhonePushRequest, phone id: String, _ outcome: PhonePushOutcome, told: Set<UUID> = []) {
        let now = Date()
        let pause = settle(told, phone: id, outcome, started: request.kind == .start)
        switch outcome {
        case .sent:
            problem = nil
            // Unless the phone shows another card by now.
            if let card = phones[id]?.registration.card, card != request.to { break }
            phones[id]?.plan.succeeded(request.kind, now: now)
        case .gone:
            // That token only; the phone gives new ones when its app next connects.
            guard var phone = phones[id] else { return }
            if phone.registration.alert == request.to { phone.registration.alert = nil }
            if phone.registration.start == request.to {
                phone.registration.start = nil
                phone.plan.failed(.start, now: now)
            }
            if phone.registration.card == request.to {
                phone.registration.card = nil
                phone.plan.registered(card: nil, before: request.to, now: now)
            }
            phones[id] = phone
        case .later, .refused:
            problem = if case let .refused(why) = outcome { "Notifications to your iPhone aren’t being accepted (\(why))." }
                else { "Noon’s notification server can’t be reached, so your iPhone may miss notifications." }
            if request.kind != .alert { phones[id]?.plan.failed(request.kind, now: now, pause: pause) }
        }
        save()
    }

    /// News the card told is done with; by a card just started, once the phone says it's there
    /// (`PhoneCardPlan.answer`). What didn't get through is tried again after the pause this
    /// returns; refused, or failed as often as an alert is tried, it goes as an alert.
    private func settle(_ told: Set<UUID>, phone id: String, _ outcome: PhonePushOutcome, started: Bool) -> TimeInterval {
        guard !told.isEmpty, var calls = calls[id] else { return PhoneCardPlan.retry }
        var pause: TimeInterval?
        let unanswered = started && phones[id]?.plan.pending == true
        if outcome == .sent, !unanswered { calls.removeAll { told.contains($0.id) } }
        for n in calls.indices where told.contains(calls[n].id) {
            if outcome == .sent {
                calls[n].unanswered = true
            } else if outcome == .later, calls[n].tries < retries.count {
                let next = retries[calls[n].tries].components
                let seconds = TimeInterval(next.seconds) + TimeInterval(next.attoseconds) / 1e18
                pause = min(pause ?? seconds, seconds)
                calls[n].tries += 1
            } else if outcome != .gone {
                calls[n].refused = true
            }
        }
        self.calls[id] = calls.isEmpty ? nil : calls
        return pause ?? PhoneCardPlan.retry
    }

    /// The keys and tokens, readable by this account only.
    private func save() {
        func kept(_ phones: [String: Phone]) -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try? encoder.encode(phones)
        }
        guard phones != saved, let data = kept(phones) else { return }
        let changed = data != kept(saved)
        saved = phones
        guard changed else { return }
        let url = folder.appendingPathComponent(Self.file), part = folder.appendingPathComponent(Self.file + ".part")
        try? FileManager.default.removeItem(at: part)
        guard FileManager.default.createFile(atPath: part.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = rename(part.path, url.path)
    }
}
