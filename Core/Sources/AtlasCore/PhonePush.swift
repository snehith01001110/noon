import CryptoKit
import Foundation

// PN1: notifications for Noon for iPhone (docs/PHONE.md, "Notifications"). What the Mac
// tells a phone whose app is closed: the live card's contents, and that an agent finished,
// needs you or hit an error (by the card, or an ordinary alert when there's none). The phone
// makes a key and gives it to the Mac over their own link; everything a notification says is
// sealed with it, so Noon's push server and Apple carry what they can't read. Foundation and
// CryptoKit only: the iPhone app and its two extensions compile this same file
// (noon-phone/NoonPhoneKit links to it).

/// What a phone wants, and where Apple delivers it. The phone sends the whole of it each
/// time (`push`): a token left out is one the Mac must not use.
public struct PhonePushRegistration: Codable, Equatable, Sendable {
    /// 32 bytes, the phone's: seals what's sent to it.
    public var key: Data
    /// A development build's tokens belong to Apple's test server.
    public var sandbox: Bool
    /// Ordinary notifications; nil when alerts are off, and then the card stays silent too.
    public var alert: String?
    /// Starts the live card while the app is closed (iOS 17.2); nil when it's off.
    public var start: String?
    /// The live card on the phone now.
    public var card: String?
    /// When that card began (seconds since 1970): iOS ends one after 8 hours.
    public var since: Int?
    /// PN4: which installation of the app this is; another after each update, with which iOS
    /// takes the card away. Nil after the user swiped the card away, or from an older app.
    public var install: String?

    public init(key: Data, sandbox: Bool, alert: String? = nil, start: String? = nil, card: String? = nil, since: Int? = nil,
                install: String? = nil) {
        self.key = key; self.sandbox = sandbox; self.alert = alert; self.start = start; self.card = card; self.since = since
        self.install = install
    }

    /// Nothing to send: the phone turned both off.
    public var isEmpty: Bool { alert == nil && start == nil && card == nil }

    /// A key of 32 bytes, and tokens the push server takes (64–512 lowercase hex digits).
    public var isValid: Bool {
        key.count == 32 && [alert, start, card].compactMap { $0 }.allSatisfy(Self.validToken)
    }

    public static func validToken(_ token: String) -> Bool {
        (64...512).contains(token.utf8.count) && token.utf8.count % 2 == 0
            && token.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    public static func token(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}

/// An ordinary notification, as the phone shows it.
public struct PhoneAlert: Codable, Equatable, Sendable {
    /// The task it's about: a tap opens it.
    public let task: String
    public let title: String
    public let body: String
    public init(task: String, title: String, body: String) {
        self.task = task; self.title = title; self.body = body
    }
}

/// The live card: what the agents are doing now.
public struct PhoneCard: Codable, Equatable, Sendable {
    /// How a task the user hasn't opened since on the Mac ended.
    public enum Over: String, Codable, Sendable { case finished, failed }
    public struct Row: Codable, Equatable, Sendable {
        public let task: String
        /// Nil when the Mac's "Show task titles in notifications" is off.
        public let title: String?
        public let status: String
        public let waiting: Bool
        /// Left out by a Mac from before the card named these.
        public let over: Over?
        public init(task: String, title: String?, status: String, waiting: Bool, over: Over? = nil) {
            self.task = task; self.title = title; self.status = status; self.waiting = waiting; self.over = over
        }
    }
    public static let maxRows = 3
    public static let titleCharacters = 60

    public let mac: String
    public let working: Int
    public let waiting: Int
    /// The ones needing you first, then what ended (errors, then finished), then the ones working.
    public let rows: [Row]
    /// Ended, and not opened since on the Mac. Nil: none, or a Mac that doesn't say.
    public let finished: Int?
    public let failed: Int?

    public init(mac: String, working: Int, waiting: Int, rows: [Row], finished: Int = 0, failed: Int = 0) {
        self.mac = mac; self.working = working; self.waiting = waiting; self.rows = rows
        self.finished = finished > 0 ? finished : nil; self.failed = failed > 0 ? failed : nil
    }

    /// No agent works or waits.
    public var isIdle: Bool { working == 0 && waiting == 0 }

    /// "1 needs you, 2 working", or that they're all done.
    public var summary: String {
        var parts: [String] = []
        if waiting > 0 { parts.append(waiting == 1 ? "1 needs a response" : "\(waiting) need a response") }
        if let failed { parts.append("\(failed) hit an error") }
        if working > 0 { parts.append("\(working) working") }
        return parts.isEmpty ? "All agents are done" : parts.joined(separator: ", ")
    }

    /// What the card says large, by what matters most: who needs you, else an error, else
    /// who works, else that they're done.
    public enum Topic: Equatable, Sendable { case waiting, failed, working, done }
    public var topic: Topic { waiting > 0 ? .waiting : failed != nil ? .failed : working > 0 ? .working : .done }

    /// How many that is; nil when they're all done.
    public var count: Int? {
        switch topic {
        case .waiting: waiting
        case .failed: failed
        case .working: working
        case .done: nil
        }
    }

    /// The number it says large, from two: most people have one agent, and a "1" tells them nothing.
    public var number: Int? { count.flatMap { $0 > 1 ? $0 : nil } }

    /// The words beside that number, or all of it for one.
    public var headline: String {
        let one = number == nil
        return switch topic {
        case .waiting: one ? "Agent needs a response" : "agents need a response"
        case .failed: one ? "Agent hit an error" : "agents hit an error"
        case .working: one ? "Agent working" : "agents working"
        case .done: "All agents are done"
        }
    }

    /// The one agent that needs a response, hit an error or works: the card says its title
    /// largest. Nil when there are several or none, or its row didn't fit.
    public var alone: Row? {
        guard count == 1 else { return nil }
        return rows.first { row in
            switch topic {
            case .waiting: row.waiting
            case .failed: row.over == .failed
            case .working: !row.waiting && row.over == nil
            case .done: false
            }
        }
    }

    /// The task a tap on the card opens: the one it names largest.
    public var tapped: String? { (alone ?? rows.first)?.task }

    /// The others, in few words: "3 working · 1 finished". Empty when there are none.
    public var others: String {
        var parts: [String] = []
        if topic != .failed, let failed { parts.append("\(failed) hit an error") }
        if topic != .working, working > 0 { parts.append("\(working) working") }
        if let finished { parts.append("\(finished) finished") }
        return parts.joined(separator: " · ")
    }
}

/// Seals what a notification says with the phone's key (ChaCha20-Poly1305, a fresh nonce
/// each time), for one use: an alert's bytes can't be passed off as a card's.
public enum PhonePushSeal {
    public enum Use: String, Sendable { case alert = "noon alert 1", card = "noon card 1" }

    public static func seal(_ value: some Encodable, key: Data, for use: Use) -> String? {
        guard key.count == 32, let plain = try? JSONEncoder().encode(value),
              let box = try? ChaChaPoly.seal(plain, using: SymmetricKey(data: key), authenticating: Data(use.rawValue.utf8))
        else { return nil }
        return box.combined.base64EncodedString()
    }

    public static func open<Value: Decodable>(_ type: Value.Type, from sealed: String, key: Data, for use: Use) -> Value? {
        guard key.count == 32, let data = Data(base64Encoded: sealed), let box = try? ChaChaPoly.SealedBox(combined: data),
              let plain = try? ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: Data(use.rawValue.utf8))
        else { return nil }
        return try? JSONDecoder().decode(type, from: plain)
    }

    /// What tells Apple two alerts are about one task, so the newer replaces the older,
    /// without telling which task.
    public static func collapse(task: String, key: Data) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(task.utf8), using: SymmetricKey(data: key))
        return code.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
