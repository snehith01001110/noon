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
    /// Pauses before an alert is tried again.
    static let alertRetries: [Duration] = [.seconds(2), .seconds(10), .seconds(60)]
    /// Notifications aren't getting through: words for Settings, nil once one does.
    public private(set) var problem: String? { didSet { if problem != oldValue { onProblem(problem) } } }
    public var onProblem: (String?) -> Void = { _ in }

    private(set) var phones: [String: Phone] = [:]
    private var saved: [String: Phone] = [:]
    private var queue = PhoneAlertQueue()
    /// Phones with a card push on its way: one at a time each, so they arrive in order.
    private var busy: Set<String> = []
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
        if registration.isEmpty { phones[phoneID] = nil } else {
            var phone = phones[phoneID] ?? Phone(registration: registration)
            let before = phones[phoneID]?.registration.card
            phone.registration = registration
            phone.plan.registered(card: registration.card, before: before, since: registration.since, now: now)
            phones[phoneID] = phone
        }
        if phones.isEmpty { problem = nil }
        save()
    }

    /// Only these phones are still paired.
    public func keep(_ paired: Set<String>) {
        defer { if phones.isEmpty { problem = nil } }
        guard phones.keys.contains(where: { !paired.contains($0) }) else { return }
        phones = phones.filter { paired.contains($0.key) }
        save()
    }

    /// Once a second. The events are followed even while no phone wants them, so turning
    /// notifications on never replays old ones.
    public func look(_ look: Look, now: Date = Date()) {
        let events = queue.observe(look.sessions, present: look.present, unseen: \.attention, now: now)
        guard !phones.isEmpty else { return }
        if !events.isEmpty {
            let tasks = Dictionary(look.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for event in events { alert(event, task: tasks[event.sessionID], titles: look.titles) }
        }
        let card = PhoneCard(mac: look.mac, tasks: look.tasks, titles: look.titles)
        for id in phones.keys where !busy.contains(id) {
            guard var phone = phones[id] else { continue }
            let request = phone.plan.next(card, registration: phone.registration, appOpen: look.connected.contains(id), now: now)
            phones[id] = phone
            guard let request else { continue }
            busy.insert(id)
            Task {
                let outcome = await sender.send(request)
                busy.remove(id)
                finished(request, phone: id, outcome)
            }
        }
        save()
    }

    private func alert(_ event: AgentNotificationLedger.Event, task: PhoneTask?, titles: Bool) {
        let text = AgentNotificationText.make(kind: event.kind, project: task?.project, taskName: titles ? task?.title : nil)
        let alert = PhoneAlert(task: event.sessionID, title: text.title, body: text.body)
        let what = switch event.kind {
        case .completed: "finished"
        case .approval, .input: "needs_you"
        case .error: "error"
        }
        for (id, phone) in phones {
            let wanted = phone.registration
            guard let token = wanted.alert, let sealed = PhonePushSeal.seal(alert, key: wanted.key, for: .alert) else { continue }
            let request = PhonePushRequest(to: token, sandbox: wanted.sandbox, kind: .alert, what: what, sealed: sealed,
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
    }

    private func finished(_ request: PhonePushRequest, phone id: String, _ outcome: PhonePushOutcome) {
        let now = Date()
        switch outcome {
        case .sent:
            problem = nil
            // Unless the phone shows another card by now.
            if let card = phones[id]?.registration.card, card != request.to { break }
            phones[id]?.plan.succeeded(request.kind)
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
            if request.kind != .alert { phones[id]?.plan.failed(request.kind, now: now) }
        }
        save()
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
