import Foundation

/// MG10: one task's agent messaged another's, how often and when last (Unix ms), from
/// the snapshot's `messages`. What it said is never known to Noon.
public struct AgentMessages: Decodable, Equatable, Sendable {
    public let from: String; public let to: String; public let count: Int; public let at: Int64
    public init(from: String, to: String, count: Int, at: Int64) {
        self.from = from; self.to = to; self.count = count; self.at = at
    }
}

/// What a task's row says of them.
public struct AgentMessageLines: Equatable, Sendable {
    /// The newest, on the row while it is recent: "Messaged “Fix the login”".
    public var latest: String?
    /// When it was sent (Unix ms).
    public var at: Int64 = 0
    /// Each, in the row's help and to VoiceOver: "Its agent messaged “Fix the login” 2 times."
    public var all: [String] = []
    /// At most this many are said.
    static let limit = 3

    public init() {}

    /// The messages to and from `task`, in the snapshot's order (newest first); `name` is
    /// a task's name, nil for one that isn't listed (nothing is said of it).
    public init(task: String, messages: [AgentMessages], name: (String) -> String?) {
        for message in messages where message.from != message.to && (message.from == task || message.to == task) {
            let sent = message.from == task
            guard all.count < Self.limit, let other = name(sent ? message.to : message.from) else { continue }
            let times = message.count > 1 ? " \(message.count) times" : ""
            all.append(sent ? "Its agent messaged “\(other)”\(times)." : "“\(other)” messaged its agent\(times).")
            if latest == nil {
                latest = sent ? "Messaged “\(other)”" : "“\(other)” messaged it"
                at = message.at
            }
        }
    }

    /// The row's line: the newest while it is under ten minutes old.
    public func recent(now: Int64) -> String? { now - at <= 10 * 60 * 1000 ? latest : nil }
}
