import Foundation

/// PH24: the last things that happened to the connection, for "Copy Connection Details": a
/// report that can be acted on, as Noon sends no analytics. Never what a terminal printed
/// or what was typed, no task's or computer's name, no address, key or token. Kept on this
/// phone only, across launches: iOS ends an app that is out of sight.
@MainActor public final class ConnectionLog {
    struct Entry: Codable, Equatable {
        var at: Date
        var what: String
        /// How often in a row, and when last: a phone away for an hour dials 240 times.
        var times = 1
        var last: Date?
    }
    static let limit = 100, key = "connectionLog"
    private(set) var entries: [Entry]
    private let defaults: UserDefaults?

    /// `defaults`: where it's kept; nil keeps it only while the app runs.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        entries = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    func add(_ what: String, at now: Date = Date()) {
        let what = Self.plain(what)
        if let same = entries.indices.last, entries[same].what == what {
            entries[same].times += 1; entries[same].last = now
        } else {
            entries.append(Entry(at: now, what: what))
            entries.removeFirst(max(0, entries.count - Self.limit))
        }
        defaults?.set(try? JSONEncoder().encode(entries), forKey: Self.key)
    }

    /// Libraries' words can hold a key, an address or a relay with its token.
    static func plain(_ words: String) -> String {
        words.replacing(#/[A-Za-z]+:\/\/\S+/#, with: "…")
            .replacing(#/[0-9A-Fa-f]{16,}/#, with: "…")
            .replacing(#/\d{1,3}(\.\d{1,3}){3}(:\d+)?/#, with: "…")
            .replacing(#/\[?[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,}(%\w+)?\]?(:\d+)?/#, with: "…")
    }

    /// The text to copy: `about` first, then what happened, oldest first, in UTC.
    func text(about: [String]) -> String {
        let time = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false)
        let lines = entries.map { entry in
            "\(entry.at.formatted(time))  \(entry.what)"
                + (entry.last.map { "  (\(entry.times) times, last \($0.formatted(time)))" } ?? "")
        }
        return (["Noon for iPhone, connection details", ""] + about + ["", "What happened (UTC):"] + lines).joined(separator: "\n") + "\n"
    }
}
