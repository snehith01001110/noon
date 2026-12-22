import Foundation
#if canImport(NoonPhonePush)
import NoonPhonePush
#endif

// PH1, PH9: what Noon on the Mac and Noon on an iPhone say to each other (docs/PHONE.md).
// One JSON object a line, over the phone's NoonLink stream, which the Mac's gateway joins
// to that phone's own socket in the Mac app (`PhoneSocketServer`). Foundation only: the
// iPhone app compiles this same file (noon-phone/NoonPhoneKit links to it).

public enum PhoneProtocol {
    /// Frozen (PH16): Noon 0.6.0 and the first phone apps refuse any other number, so a
    /// new one would cut every phone off from every Mac not updated the same day. New
    /// abilities are messages or fields an older side ignores, and `features`.
    public static let version = 2
    /// What this build can do beyond version 2, said in `hello` and `welcome`. Each side
    /// uses only what the other named; an older one names nothing.
    public static let features: Set<PhoneFeature> = Set(PhoneFeature.allCases)
    /// The longest line either side accepts.
    public static let maxLineBytes = 1 << 20
    /// The terminal bytes in one `output` to a phone without `flow` (Noon 0.6.0 sent up to
    /// 256 KiB); to one with it, the link's speed decides (`PhoneOutputWindow`).
    public static let pieceBytes = 32 << 10
    /// How a Mac's words about typing that failed start, to a phone that sends no `n`
    /// (and from Noon 0.6.0 to every phone).
    public static let typingFailed = "Your typing didn’t reach the agent"
    /// `session.input` takes at most 4096 bytes a request.
    public static let maxInputBytes = 4096
}

/// Names on the wire: never change one, only add.
public enum PhoneFeature: String, CaseIterable, Sendable {
    /// The Mac answers a numbered `input` with `typed` (PH18).
    case typed
    /// The phone understands `interrupted` (PH18).
    case interrupted
    /// Output is numbered and placed, the phone answers it with `got`, and `open` can go
    /// on from what the phone already drew (PH19).
    case flow
    /// The Mac answers `ping` with `ping` at once, so a phone can ask whether its link
    /// still works (PH20).
    case pong
}

/// PH19: a place in a task's output: everything up to the runtime's chunk `seq`, and
/// `plus` bytes of the one after it. `redraw`: the agent has yet to draw its screen again
/// for the phone, as output before it was skipped; the phone gives it back with the place,
/// so a link lost meanwhile doesn't lose that.
public struct PhoneOutputPosition: Equatable, Sendable {
    public var seq: Int64
    public var plus: Int
    public var redraw: Bool
    public init(seq: Int64, plus: Int = 0, redraw: Bool = false) { self.seq = seq; self.plus = plus; self.redraw = redraw }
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

extension PhoneCard {
    /// The live card for these tasks (here, not in PhonePush.swift, which the phone's
    /// extensions compile without the tasks). `over`: the tasks that ended and still call
    /// for the user. Each task is counted once; one with an error that still works, as working.
    public init(mac: String, tasks: [PhoneTask], titles: Bool = true, over: [String: Over] = [:]) {
        func ended(_ task: PhoneTask) -> Over? { task.waiting ? nil : over[task.id] }
        func rank(_ task: PhoneTask) -> Int { task.waiting ? 0 : ended(task) == .failed ? 1 : ended(task) == .finished ? 2 : 3 }
        var shown = tasks.enumerated().filter { $0.element.waiting || $0.element.working || ended($0.element) != nil }
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        let idle = shown.filter { !$0.waiting && !$0.working }
        // The one at work is what the card names largest (`alone`): several that finished
        // don't push it off.
        let busy = shown.indices.filter { shown[$0].working && !shown[$0].waiting }
        if busy.count == 1, busy[0] >= Self.maxRows, !shown.contains(where: { $0.waiting || ended($0) == .failed }) {
            shown.insert(shown.remove(at: busy[0]), at: Self.maxRows - 1)
        }
        self.init(mac: String(mac.prefix(Self.titleCharacters)), working: tasks.filter { $0.working && !$0.waiting }.count,
                  waiting: tasks.filter(\.waiting).count,
                  rows: shown.prefix(Self.maxRows).map { task in
                      let status = switch ended(task) {
                      case .failed: "Hit an error"
                      case .finished: "Finished"
                      // PN3: in the card's words; the Mac's row says "Needs input".
                      case nil: task.waiting && task.status == "Needs input" ? "Needs a response" : String(task.status.prefix(Self.titleCharacters))
                      }
                      return Row(task: task.id, title: titles ? String(task.title.prefix(Self.titleCharacters)) : nil,
                                 status: status, waiting: task.waiting, over: ended(task))
                  },
                  finished: idle.filter { ended($0) == .finished }.count, failed: idle.filter { ended($0) == .failed }.count)
    }
}

public enum PhoneMessage: Equatable, Sendable {
    // The phone's.
    case hello(version: Int, device: String, features: Set<PhoneFeature> = PhoneProtocol.features)
    /// `take` false (PH15): the phone comes back after a lost connection without having
    /// had the terminal's size, so it doesn't take it. Left out (true) by older phones.
    /// `after` (PH19): the phone still shows the terminal up to there; send what's new.
    case open(id: String, cols: Int, rows: Int, take: Bool = true, after: PhoneOutputPosition? = nil)
    /// `n` (PH18): the phone's own count, which `typed` answers.
    case input(id: String, data: Data, n: Int? = nil)
    case resize(id: String, cols: Int, rows: Int)
    case close(id: String)
    /// PH19: the phone drew every `output` up to `n`.
    case got(n: Int)
    /// PH8, PH23: the relays the phone kept from the Mac's `relay`, and dials from now on.
    /// Until it says so, the Mac stays where it can find it. (Noon 0.6.0's keeps no spare.)
    case relayHeard(PhoneRelays)
    /// PH9: a pairing phone's first line, to the Mac's gateway (PHONE.md, "The
    /// gateway"): the QR code's secret. Never reaches Noon itself.
    case pair(secret: String)
    /// PN1: the notifications this phone wants, whole each time: after every `welcome`,
    /// and when they change. An older Mac ignores it, and never answers `push_heard`.
    case push(PhonePushRegistration)
    // The Mac's.
    /// PN1: the Mac kept the phone's `push`.
    case pushHeard
    /// PH9: the gateway accepted `pair`; the phone is paired, and its next lines
    /// reach Noon.
    case paired
    case welcome(version: Int, mac: String, features: Set<PhoneFeature> = PhoneProtocol.features)
    case tasks([PhoneTask])
    /// Bytes the task's terminal printed; the first after `open` start its history. PH19:
    /// `n` numbers the message for `got`; `end` is where the phone is after it. `fresh`:
    /// what the phone asked to go on from is gone, so its screen is cleared first. `more`
    /// (PH26): further output is there already, so the phone isn't at the newest yet.
    case output(id: String, data: Data, n: Int? = nil, end: PhoneOutputPosition? = nil, fresh: Bool = false, more: Bool = false)
    /// PH15: the size the open task's terminal has now. `yours`: it's this phone's, so the
    /// phone draws at its own size; else another device's, whose grid the phone draws
    /// whole, scaled to fit. Typing, or `resize`, takes it. An older phone ignores it.
    case size(id: String, cols: Int, rows: Int, yours: Bool)
    /// The task ended, or its terminal can't be read any more; `message` says why.
    case ended(id: String, message: String?)
    /// PH18: the task runs on, but its terminal can't be read right now (its computer is
    /// reconnecting, say). The Mac keeps trying; without a `message`, it's read again.
    case interrupted(id: String, message: String?)
    /// PH18: every `input` up to `n` reached the agent; with a `problem`, `n` didn't;
    /// `unsure`, it may not have (the runtime went away with it).
    case typed(id: String, n: Int, problem: String? = nil, unsure: Bool = false)
    /// Something went wrong. With `code`, the Mac ends the connection for that reason
    /// (PH17; an older Mac sends only its words, `PhoneRefusal.init(words:)`).
    case error(message: String, code: Int? = nil)
    /// Sent every few seconds by each side, so a dead link is noticed on both.
    case ping
    /// PH8, PH23: the Mac's relays, when the phone dials others. It dials these from now on.
    case relay(PhoneRelays)
    /// PH12: the Mac is about to go away: it's going to sleep (the link drops when it
    /// does), or Noon is quitting (the Mac closes the link after it). The phone says so
    /// while it can't reach the Mac, rather than guessing.
    case bye(reason: PhoneByeReason)
    /// PH12 (its review): the Mac woke with the link still up (a short sleep, or one
    /// that didn't happen): an earlier `bye` no longer says why it can't be reached.
    case back

    private enum Key: String, CodingKey {
        case type, version, device, mac, id, cols, rows, data, tasks, message, url, secret, reason, take, yours, code
        case key, sandbox, alert, start, card, since, install, features, n, problem, unsure, seq, plus, redraw, fresh, more, spare
    }

    public func encoded() -> Data {
        var object: [String: Any] = [:]
        func place(_ position: PhoneOutputPosition?) {
            guard let position else { return }
            object["seq"] = position.seq
            if position.plus > 0 { object["plus"] = position.plus }
            if position.redraw { object["redraw"] = true }
        }
        switch self {
        case let .hello(version, device, features):
            object = ["type": "hello", "version": version, "device": device, "features": features.map(\.rawValue).sorted()]
        case let .open(id, cols, rows, take, after):
            object = ["type": "open", "id": id, "cols": cols, "rows": rows]
            if !take { object["take"] = false }
            place(after)
        case let .size(id, cols, rows, yours):
            object = ["type": "size", "id": id, "cols": cols, "rows": rows, "yours": yours]
        case let .input(id, data, n):
            object = ["type": "input", "id": id, "data": data.base64EncodedString()]
            if let n { object["n"] = n }
        case let .resize(id, cols, rows): object = ["type": "resize", "id": id, "cols": cols, "rows": rows]
        case let .close(id): object = ["type": "close", "id": id]
        case let .got(n): object = ["type": "got", "n": n]
        case let .welcome(version, mac, features):
            object = ["type": "welcome", "version": version, "mac": mac, "features": features.map(\.rawValue).sorted()]
        case let .tasks(tasks):
            let rows = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(tasks))) ?? []
            object = ["type": "tasks", "tasks": rows]
        case let .output(id, data, n, end, fresh, more):
            object = ["type": "output", "id": id, "data": data.base64EncodedString()]
            if let n { object["n"] = n }
            if fresh { object["fresh"] = true }
            if more { object["more"] = true }
            place(end)
        case let .ended(id, message):
            object = ["type": "ended", "id": id]
            if let message { object["message"] = message }
        case let .interrupted(id, message):
            object = ["type": "interrupted", "id": id]
            if let message { object["message"] = message }
        case let .typed(id, n, problem, unsure):
            object = ["type": "typed", "id": id, "n": n]
            if let problem { object["problem"] = problem }
            if unsure { object["unsure"] = true }
        case let .error(message, code):
            object = ["type": "error", "message": message]
            if let code { object["code"] = code }
        case .ping: object = ["type": "ping"]
        case let .relay(relays), let .relayHeard(relays):
            object = ["type": "relay", "url": relays.main]
            if case .relayHeard = self { object["type"] = "relay_heard" }
            if let spare = relays.spare { object["spare"] = spare }
        case let .pair(secret): object = ["type": "pair", "secret": secret]
        case .paired: object = ["type": "paired"]
        case let .bye(reason): object = ["type": "bye", "reason": reason.rawValue]
        case .back: object = ["type": "back"]
        case let .push(wanted):
            object = ["type": "push", "key": wanted.key.base64EncodedString(), "sandbox": wanted.sandbox]
            object["alert"] = wanted.alert; object["start"] = wanted.start; object["card"] = wanted.card; object["since"] = wanted.since
            object["install"] = wanted.install
        case .pushHeard: object = ["type": "push_heard"]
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
        func bool(_ key: Key) -> Bool? { (object[key.rawValue] as? NSNumber).map { $0.boolValue } }
        func bytes(_ key: Key) -> Data? { string(key).flatMap { Data(base64Encoded: $0) } }
        var position: PhoneOutputPosition? {
            (object[Key.seq.rawValue] as? NSNumber).map { .init(seq: max(0, $0.int64Value), plus: max(0, int(.plus) ?? 0), redraw: bool(.redraw) ?? false) }
        }
        // An older side names none, a newer one some this build doesn't know.
        var features: Set<PhoneFeature> {
            Set((object[Key.features.rawValue] as? [Any] ?? []).compactMap { ($0 as? String).flatMap(PhoneFeature.init(rawValue:)) })
        }
        switch type {
        case "hello": return int(.version).map { .hello(version: $0, device: string(.device) ?? "iPhone", features: features) }
        case "open":
            guard let id = string(.id), let cols = int(.cols), let rows = int(.rows) else { return nil }
            return .open(id: id, cols: cols, rows: rows, take: bool(.take) ?? true, after: position)
        case "size":
            guard let id = string(.id), let cols = int(.cols), let rows = int(.rows), let yours = bool(.yours) else { return nil }
            return .size(id: id, cols: cols, rows: rows, yours: yours)
        case "input":
            guard let id = string(.id), let data = bytes(.data) else { return nil }
            return .input(id: id, data: data, n: int(.n))
        case "resize":
            guard let id = string(.id), let cols = int(.cols), let rows = int(.rows) else { return nil }
            return .resize(id: id, cols: cols, rows: rows)
        case "close": return string(.id).map { .close(id: $0) }
        case "got": return int(.n).map { .got(n: $0) }
        case "welcome": return int(.version).map { .welcome(version: $0, mac: string(.mac) ?? "Mac", features: features) }
        case "tasks":
            // PH16: a row this build can't read costs that row, not the list.
            guard let rows = object[Key.tasks.rawValue] as? [Any] else { return nil }
            return .tasks(rows.compactMap { row in
                guard row is [String: Any], let data = try? JSONSerialization.data(withJSONObject: row) else { return nil }
                return try? JSONDecoder().decode(PhoneTask.self, from: data)
            })
        case "output":
            guard let id = string(.id), let data = bytes(.data) else { return nil }
            return .output(id: id, data: data, n: int(.n), end: position, fresh: bool(.fresh) ?? false, more: bool(.more) ?? false)
        case "ended": return string(.id).map { .ended(id: $0, message: string(.message)) }
        case "interrupted": return string(.id).map { .interrupted(id: $0, message: string(.message)) }
        case "typed":
            guard let id = string(.id), let n = int(.n) else { return nil }
            return .typed(id: id, n: n, problem: string(.problem), unsure: bool(.unsure) ?? false)
        case "error": return .error(message: string(.message) ?? "Something went wrong on the Mac.", code: int(.code))
        case "ping": return .ping
        case "relay": return string(.url).map { .relay(PhoneRelays(main: $0, spare: string(.spare))) }
        case "relay_heard": return string(.url).map { .relayHeard(PhoneRelays(main: $0, spare: string(.spare))) }
        case "pair": return string(.secret).map { .pair(secret: $0) }
        case "paired": return .paired
        case "back": return .back
        case "push":
            guard let key = bytes(.key) else { return nil }
            let wanted = PhonePushRegistration(key: key, sandbox: bool(.sandbox) ?? false, alert: string(.alert),
                                               start: string(.start), card: string(.card), since: int(.since),
                                               install: string(.install).flatMap { $0.utf8.count <= 64 ? $0 : nil })
            return wanted.isValid ? .push(wanted) : nil
        case "push_heard": return .pushHeard
        case "bye": return string(.reason).flatMap(PhoneByeReason.init(rawValue:)).map { .bye(reason: $0) }
        default: return nil
        }
    }
}

/// PH17: why the Mac turned a phone away. 1 to 4 are also the codes the gateway closes a
/// connection with (`close` in noon-phone/link/src/gateway.rs).
public enum PhoneRefusal: Int, Sendable {
    case notPaired = 1, codeRefused = 2, notReady = 3, removed = 4, updatePhone = 5, updateMac = 6

    /// The phone can't get in until it's paired with a new code: dialling again won't help.
    public var needsPairing: Bool { self == .notPaired || self == .codeRefused || self == .removed }

    /// What a Mac that sends no code (0.6.0) meant, from its words. They are fixed there.
    public init?(words: String) {
        let known: [(String, PhoneRefusal)] = [
            ("This iPhone isn't paired with this Mac.", .notPaired),
            ("This phone isn't paired with Noon on this Mac.", .notPaired),
            ("This phone must pair again", .notPaired),
            ("This pairing code was already used or has expired.", .codeRefused),
            ("Noon on the Mac isn't ready.", .notReady),
            ("This iPhone was removed", .removed), ("This phone was removed", .removed),
            ("Update Noon on your iPhone", .updatePhone), ("Update Noon on this Mac", .updateMac),
        ]
        guard let match = known.first(where: { words.hasPrefix($0.0) }) else { return nil }
        self = match.1
    }
}

/// Why the Mac said `bye` (PH12).
public enum PhoneByeReason: String, Sendable {
    case sleep, quit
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

/// PH23: the relays a Mac can be reached through, `https://name/`, with `?token=…` for one
/// that asks for it. A phone dials the main one, and the spare when that doesn't answer.
public struct PhoneRelays: Codable, Equatable, Sendable {
    public var main: String
    public var spare: String?

    public init(main: String, spare: String? = nil) { self.main = main; self.spare = spare }
    public var all: [String] { [main] + (spare.map { [$0] } ?? []) }

    /// Which relay it is: its address without the token, in one spelling (a name in capitals
    /// or with `:443` is the same relay).
    public static func address(_ relay: String) -> String {
        var address = relay.prefix { $0 != "?" }.lowercased()
        if !address.hasSuffix("/") { address += "/" }
        for (scheme, port) in [("https://", ":443/"), ("http://", ":80/")] where address.hasPrefix(scheme) && address.hasSuffix(port) {
            address = address.dropLast(port.count) + "/"
        }
        return address
    }
    /// The same relay, asked with the same token.
    static func same(_ one: String, _ other: String) -> Bool {
        address(one) == address(other) && one.drop { $0 != "?" } == other.drop { $0 != "?" }
    }
}

/// PH8: what a version-3 QR code carries (docs/PHONE.md,
/// "Pairing"). No private key: the phone makes its own when it scans, dials the Mac by
/// its endpoint ID and presents `secret` first; the Mac's gateway spends it once.
public struct PhoneLinkPairing: Codable, Equatable, Sendable {
    public static let version = 3
    public static let scheme = "noon"
    /// PH22: the same code as a web link, which leads somewhere on a phone without the
    /// app. The phone reads both; the Mac shows `noon://` until that page is there. What
    /// follows the `#` is never sent to the site.
    public static let webHost = "thenoonlight.com", webPath = "/pair"
    public let v: Int
    /// Which paired phone this is on the Mac (it names the phone's socket there).
    public let id: String
    /// The Mac's name, as the phone shows it.
    public let mac: String
    /// The Mac's endpoint ID: its public key, 64 hex characters. The phone talks only
    /// to the holder of its private half.
    public let endpoint: String
    /// The Mac's main relay, and its spare (PH23; a phone from before that ignores it).
    public let relay: String?
    public let spare: String?
    /// The Mac's addresses on its own networks: hints for a direct path.
    public let addrs: [String]
    /// 32 random bytes, base64: good once, for 10 minutes.
    public let secret: String

    public init(id: String, mac: String, endpoint: String, relay: String?, spare: String? = nil, addrs: [String], secret: Data) {
        self.v = Self.version; self.id = id; self.mac = mac; self.endpoint = endpoint; self.relay = relay; self.spare = spare
        self.addrs = addrs; self.secret = secret.base64EncodedString()
    }

    /// `noon://pair#<base64url JSON>`, as version 2's: the system camera opens it in
    /// Noon for iPhone.
    public var url: URL {
        let json = (try? JSONEncoder().encode(self)) ?? Data()
        let encoded = json.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: "\(Self.scheme)://pair#\(encoded)")!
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
              [decoded.relay, decoded.spare].allSatisfy({ $0.map { ["https", "http"].contains(URL(string: $0)?.scheme) } ?? true })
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
        let to = (url.scheme?.lowercased(), url.host?.lowercased())
        let isApp = to == (scheme, "pair")
        let isWeb = to == ("https", webHost) && [webPath, webPath + "/"].contains(url.path(percentEncoded: false))
        guard isApp || isWeb, let fragment = url.fragment, !fragment.isEmpty else { return nil }
        var base64 = fragment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
