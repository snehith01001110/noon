import Foundation

// PH1: what Noon on the Mac and Noon on an iPhone say to each other (docs/PHONE.md).
// One JSON object a line, over the paired phone's SSH channel, which the phone's key's
// forced command joins to that phone's own socket in the Mac app (`PhoneSocketServer`). Foundation only:
// the iPhone app compiles this same file (noon-phone/NoonPhoneKit links to it).

public enum PhoneProtocol {
    /// 2: the phone pings, and swaps the QR code's key for its own (`rekey`).
    public static let version = 2
    /// The longest line either side accepts; an output message carries at most
    /// `maxOutputBytes` before base64.
    public static let maxLineBytes = 1 << 20
    public static let maxOutputBytes = 256 << 10
    /// `session.input` takes at most 4096 bytes a request.
    public static let maxInputBytes = 4096
    /// The tag that ends each paired phone's line in `authorized_keys`.
    public static let keyTag = "noon-iphone:"
}

/// A task as the phone lists it: what the Mac's Agents list says of it.
public struct PhoneTask: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let project: String
    /// "This Mac", or the SSH computer's name.
    public let computer: String
    public let agent: String
    /// The row's status ("Working", "Needs input", "Response finished", "Stopped"…).
    public let status: String
    /// The agent waits for an answer (an approval or input).
    public let waiting: Bool
    public let working: Bool
    /// Its terminal takes input.
    public let running: Bool
    public init(id: String, title: String, project: String, computer: String, agent: String, status: String,
                waiting: Bool, working: Bool, running: Bool) {
        self.id = id; self.title = title; self.project = project; self.computer = computer; self.agent = agent
        self.status = status; self.waiting = waiting; self.working = working; self.running = running
    }

    /// Waiting tasks first, then working ones, then the rest running, then ended ones;
    /// the order the Mac gave within each.
    public static func ordered(_ tasks: [PhoneTask]) -> [PhoneTask] {
        func rank(_ task: PhoneTask) -> Int { task.waiting ? 0 : task.working ? 1 : task.running ? 2 : 3 }
        return tasks.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

public enum PhoneMessage: Equatable, Sendable {
    // The phone's.
    case hello(version: Int, device: String)
    case open(id: String, cols: Int, rows: Int)
    case input(id: String, data: Data)
    case resize(id: String, cols: Int, rows: Int)
    case close(id: String)
    /// A newly paired phone's own key (`ssh-ed25519 AAAA…`), which replaces the one the
    /// QR code carried, so that code works only once.
    case rekey(key: String)
    /// PH8: the phone took the Mac's new relay (`relay`). Only a phone that answers
    /// so keeps its pairing across the change; the others must pair again.
    case relayHeard(url: String)
    /// PH9: a pairing phone's first line, to the Mac's gateway (PHONE.md, "The
    /// gateway"): the QR code's secret. Never reaches Noon itself.
    case pair(secret: String)
    // The Mac's.
    /// PH9: the gateway accepted `pair`; the phone is paired, and its next lines
    /// reach Noon.
    case paired
    /// The phone's own key replaced the QR code's.
    case rekeyed
    case welcome(version: Int, mac: String)
    case tasks([PhoneTask])
    /// Bytes the task's terminal printed; the first after `open` start its history.
    case output(id: String, data: Data)
    /// The task ended, or its terminal can't be read any more; `message` says why.
    case ended(id: String, message: String?)
    case error(message: String)
    /// Sent every few seconds by each side, so a dead link is noticed on both.
    case ping
    /// PH8: the Mac's relay changed (Settings → iPhone → Relay). The phone dials
    /// this relay from now on.
    case relay(url: String)

    private enum Key: String, CodingKey { case type, version, device, mac, id, cols, rows, data, tasks, message, key, url, secret }

    public func encoded() -> Data {
        var object: [String: Any] = [:]
        switch self {
        case let .hello(version, device): object = ["type": "hello", "version": version, "device": device]
        case let .open(id, cols, rows): object = ["type": "open", "id": id, "cols": cols, "rows": rows]
        case let .input(id, data): object = ["type": "input", "id": id, "data": data.base64EncodedString()]
        case let .resize(id, cols, rows): object = ["type": "resize", "id": id, "cols": cols, "rows": rows]
        case let .close(id): object = ["type": "close", "id": id]
        case let .rekey(key): object = ["type": "rekey", "key": key]
        case .rekeyed: object = ["type": "rekeyed"]
        case let .welcome(version, mac): object = ["type": "welcome", "version": version, "mac": mac]
        case let .tasks(tasks):
            let rows = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(tasks))) ?? []
            object = ["type": "tasks", "tasks": rows]
        case let .output(id, data): object = ["type": "output", "id": id, "data": data.base64EncodedString()]
        case let .ended(id, message):
            object = ["type": "ended", "id": id]
            if let message { object["message"] = message }
        case let .error(message): object = ["type": "error", "message": message]
        case .ping: object = ["type": "ping"]
        case let .relay(url): object = ["type": "relay", "url": url]
        case let .relayHeard(url): object = ["type": "relay_heard", "url": url]
        case let .pair(secret): object = ["type": "pair", "secret": secret]
        case .paired: object = ["type": "paired"]
        }
        var line = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        line.append(0x0a)
        return line
    }

    /// One line, without its newline; nil for anything not understood (a newer side's
    /// message, or a shell's greeting before the channel's first JSON).
    public static func decode(_ line: Data) -> PhoneMessage? {
        guard line.count <= PhoneProtocol.maxLineBytes,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        func string(_ key: Key) -> String? { object[key.rawValue] as? String }
        func int(_ key: Key) -> Int? { (object[key.rawValue] as? NSNumber).map { $0.intValue } }
        func bytes(_ key: Key) -> Data? { string(key).flatMap { Data(base64Encoded: $0) } }
        switch type {
        case "hello": return int(.version).map { .hello(version: $0, device: string(.device) ?? "iPhone") }
        case "open":
            guard let id = string(.id), let cols = int(.cols), let rows = int(.rows) else { return nil }
            return .open(id: id, cols: cols, rows: rows)
        case "input":
            guard let id = string(.id), let data = bytes(.data) else { return nil }
            return .input(id: id, data: data)
        case "resize":
            guard let id = string(.id), let cols = int(.cols), let rows = int(.rows) else { return nil }
            return .resize(id: id, cols: cols, rows: rows)
        case "close": return string(.id).map { .close(id: $0) }
        case "rekey": return string(.key).map { .rekey(key: $0) }
        case "rekeyed": return .rekeyed
        case "welcome": return int(.version).map { .welcome(version: $0, mac: string(.mac) ?? "Mac") }
        case "tasks":
            guard let rows = object[Key.tasks.rawValue],
                  let data = try? JSONSerialization.data(withJSONObject: rows),
                  let tasks = try? JSONDecoder().decode([PhoneTask].self, from: data) else { return nil }
            return .tasks(tasks)
        case "output":
            guard let id = string(.id), let data = bytes(.data) else { return nil }
            return .output(id: id, data: data)
        case "ended": return string(.id).map { .ended(id: $0, message: string(.message)) }
        case "error": return .error(message: string(.message) ?? "Something went wrong on the Mac.")
        case "ping": return .ping
        case "relay": return string(.url).map { .relay(url: $0) }
        case "relay_heard": return string(.url).map { .relayHeard(url: $0) }
        case "pair": return string(.secret).map { .pair(secret: $0) }
        case "paired": return .paired
        default: return nil
        }
    }
}

/// Splits a byte stream into lines, refusing one longer than `limit`.
public struct PhoneLineBuffer: Sendable {
    public struct TooLong: Error {}
    private var pending = Data()
    private let limit: Int
    public init(limit: Int = PhoneProtocol.maxLineBytes) { self.limit = limit }
    public mutating func append(_ bytes: Data) throws -> [Data] {
        pending.append(bytes)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 0x0a) {
            var line = pending[pending.startIndex..<newline]
            if line.last == 0x0d { line = line.dropLast() }
            lines.append(Data(line))
            pending.removeSubrange(pending.startIndex...newline)
        }
        if pending.count > limit { throw TooLong() }
        pending = Data(pending)
        return lines
    }
}

/// What the Mac's QR code carries: everything the phone needs to reach this Mac's
/// SSH server as this user and prove it is the paired phone. The key is the phone's
/// own, made for it alone; the Mac keeps only its public half (in `authorized_keys`).
public struct PhonePairing: Codable, Equatable, Sendable {
    public static let scheme = "noon"
    /// Which paired phone this is (the tag in `authorized_keys`).
    public let id: String
    public let mac: String
    public let user: String
    /// Addresses to try, in order: Tailscale's first, then the local network's.
    public let hosts: [String]
    public let port: Int
    /// The Mac's SSH host key ("ssh-ed25519 AAAA…"), so the phone talks only to it.
    public let hostKey: String
    /// The phone's Ed25519 private key: its 32-byte seed, base64. The QR code's until
    /// the phone's first connection replaces it with one the phone made (`rekey`).
    public var key: String
    /// The phone's own key, kept while the Mac is told of it; nil once it is `key`.
    public var nextKey: String?
    /// Whether `key` is the phone's own (false: still the QR code's).
    public var rekeyed: Bool?

    public init(id: String, mac: String, user: String, hosts: [String], port: Int = 22, hostKey: String, key: String) {
        self.id = id; self.mac = mac; self.user = user; self.hosts = hosts; self.port = port
        self.hostKey = hostKey; self.key = key
    }

    /// `noon://pair#<base64url JSON>`: the system camera opens it in Noon for iPhone.
    public var url: URL {
        let json = (try? JSONEncoder().encode(self)) ?? Data()
        let encoded = json.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: "\(Self.scheme)://pair#\(encoded)")!
    }

    public init?(url: URL) {
        guard url.scheme == Self.scheme, url.host == "pair", let fragment = url.fragment, !fragment.isEmpty else { return nil }
        var base64 = fragment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64),
              let decoded = try? JSONDecoder().decode(PhonePairing.self, from: data),
              !decoded.hosts.isEmpty, (1...65535).contains(decoded.port),
              Data(base64Encoded: decoded.key)?.count == 32 else { return nil }
        self = decoded
    }

    public init?(text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }
}

/// PH8: what a version-3 QR code carries (docs/PHONE_ANYWHERE_SPRINT.md, "Pairing,
/// version 3"). No private key: the phone makes its own when it scans, dials the Mac by
/// its endpoint ID and presents `secret` first; the Mac's gateway spends it once.
public struct PhoneLinkPairing: Codable, Equatable, Sendable {
    public static let version = 3
    public static let scheme = PhonePairing.scheme
    public let v: Int
    /// Which paired phone this is on the Mac (it names the phone's socket there).
    public let id: String
    /// The Mac's name, as the phone shows it.
    public let mac: String
    /// The Mac's endpoint ID: its public key, 64 hex characters. The phone talks only
    /// to the holder of its private half.
    public let endpoint: String
    /// The one relay the Mac keeps a connection to.
    public let relay: String?
    /// The Mac's addresses on its own networks: hints for a direct path.
    public let addrs: [String]
    /// 32 random bytes, base64: good once, for 10 minutes.
    public let secret: String

    public init(id: String, mac: String, endpoint: String, relay: String?, addrs: [String], secret: Data) {
        self.v = Self.version; self.id = id; self.mac = mac; self.endpoint = endpoint; self.relay = relay
        self.addrs = addrs; self.secret = secret.base64EncodedString()
    }

    /// `noon://pair#<base64url JSON>`, as version 2's: the system camera opens it in
    /// Noon for iPhone.
    public var url: URL {
        let json = (try? JSONEncoder().encode(self)) ?? Data()
        let encoded = json.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: "\(PhonePairing.scheme)://pair#\(encoded)")!
    }

    /// The version a pairing link says it is: 2 for an SSH-era link (it has no `v`),
    /// nil for anything that isn't a Noon pairing link.
    public static func version(of url: URL) -> Int? {
        guard let object = json(url) else { return nil }
        return (object["v"] as? NSNumber)?.intValue ?? 2
    }

    public init?(url: URL) {
        guard let object = Self.json(url), (object["v"] as? NSNumber)?.intValue == Self.version,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let decoded = try? JSONDecoder().decode(PhoneLinkPairing.self, from: data),
              Self.validPhoneID(decoded.id), Self.validEndpoint(decoded.endpoint),
              Data(base64Encoded: decoded.secret)?.count == 32,
              decoded.relay.map({ URL(string: $0)?.scheme == "https" || URL(string: $0)?.scheme == "http" }) ?? true
        else { return nil }
        self = decoded
    }

    public init?(text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }

    /// The gateway's rule (noon-phone/link/src/gateway.rs): 1–32 lowercase letters and digits.
    public static func validPhoneID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 32 && id.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) }
    }

    static func validEndpoint(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    private static func json(_ url: URL) -> [String: Any]? {
        guard url.scheme == PhonePairing.scheme, url.host == "pair", let fragment = url.fragment, !fragment.isEmpty else { return nil }
        var base64 = fragment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
