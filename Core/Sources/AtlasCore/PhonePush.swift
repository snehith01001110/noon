import CryptoKit
import Foundation

// PN1: notifications for Noon for iPhone (docs/PHONE.md, "Notifications"). What the Mac
// tells a phone whose app is closed: an alert when an agent finishes, needs you or hits an
// error, and the live card's contents. The phone makes a key and gives it to the Mac over
// their own link; everything a notification says is sealed with it, so Noon's push server
// and Apple carry what they can't read. Foundation and CryptoKit only: the iPhone app and
// its two extensions compile this same file (noon-phone/NoonPhoneKit links to it).

/// What a phone wants, and where Apple delivers it. The phone sends the whole of it each
/// time (`push`): a token left out is one the Mac must not use.
public struct PhonePushRegistration: Codable, Equatable, Sendable {
    /// 32 bytes, the phone's: seals what's sent to it.
    public var key: Data
    /// A development build's tokens belong to Apple's test server.
    public var sandbox: Bool
    /// Ordinary notifications; nil when they're off.
    public var alert: String?
    /// Starts the live card while the app is closed (iOS 17.2); nil when it's off.
    public var start: String?
    /// The live card on the phone now.
    public var card: String?
    /// When that card began (seconds since 1970): iOS ends one after 8 hours.
    public var since: Int?

    public init(key: Data, sandbox: Bool, alert: String? = nil, start: String? = nil, card: String? = nil, since: Int? = nil) {
        self.key = key; self.sandbox = sandbox; self.alert = alert; self.start = start; self.card = card; self.since = since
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
    public struct Row: Codable, Equatable, Sendable {
        public let task: String
        /// Nil when the Mac's "Show task titles in notifications" is off.
        public let title: String?
        public let status: String
        public let waiting: Bool
        public init(task: String, title: String?, status: String, waiting: Bool) {
            self.task = task; self.title = title; self.status = status; self.waiting = waiting
        }
    }
    public static let maxRows = 3
    public static let titleCharacters = 60

    public let mac: String
    public let working: Int
    public let waiting: Int
    /// The ones needing you first, then the ones working.
    public let rows: [Row]

    public init(mac: String, working: Int, waiting: Int, rows: [Row]) {
        self.mac = mac; self.working = working; self.waiting = waiting; self.rows = rows
    }

    /// No agent works or waits.
    public var isIdle: Bool { working == 0 && waiting == 0 }

    /// "1 needs you, 2 working", or that they're all done.
    public var summary: String {
        var parts: [String] = []
        if waiting > 0 { parts.append(waiting == 1 ? "1 needs you" : "\(waiting) need you") }
        if working > 0 { parts.append("\(working) working") }
        return parts.isEmpty ? "All agents are done" : parts.joined(separator: ", ")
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
