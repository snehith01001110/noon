import Foundation

/// ND4: `session.footprint`, a task's changed files against the project's base
/// grouped by the system that owns them, the most changed first (an added
/// file takes its nearest folder's system; `owner` nil: no system's).
public struct SessionFootprint: Sendable, Equatable {
    public struct System: Sendable, Equatable {
        public let owner: String?
        public let added: Int
        public let modified: Int
        public let deleted: Int
        public let filesTotal: Int
        /// The first files, with their status ("added", "modified", "deleted").
        public let files: [String]
        public var changed: Int { filesTotal }
    }
    public let session: String
    public let revision: Int
    public let systems: [System]
    public let truncated: Bool
    /// FU3: only the first this many changed files (by path) were grouped;
    /// nil when every one was (or an older runtime).
    public let filesLimit: Int?
    public let nextCursor: String?

    /// Nil for `{"status": "none"}`: no code graph, or no overlay for the task.
    public init?(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid footprint")
        if case .string("none") = value["status"] { return nil }
        guard case .string(let session) = value["session"], case .array(let systems) = value["systems"] else { throw invalid }
        func int(_ value: JSONValue) -> Int? {
            if case .number(let n) = value, let i = Int(exactly: n) { return i }
            return nil
        }
        self.session = session
        revision = int(value["revision"]) ?? 0
        self.systems = try systems.map { item in
            var owner: String?
            switch item["owner"] {
            case .string(let o): owner = o
            case .null: owner = nil
            default: throw invalid
            }
            var files: [String] = []
            if case .array(let list) = item["files"] {
                for file in list { if case .string(let path) = file[0] { files.append(path) } }
            }
            return System(owner: owner, added: int(item["added"]) ?? 0, modified: int(item["modified"]) ?? 0,
                          deleted: int(item["deleted"]) ?? 0, filesTotal: int(item["files_total"]) ?? files.count, files: files)
        }
        if case .bool(let t) = value["truncated"] { truncated = t } else { truncated = false }
        filesLimit = int(value["files_limit"])
        if case .string(let c) = value["next_cursor"] { nextCursor = c } else { nextCursor = nil }
    }
}

private extension JSONValue {
    subscript(_ index: Int) -> JSONValue {
        if case .array(let items) = self, index < items.count { return items[index] }
        return .null
    }
}

public enum FootprintText {
    /// "Runtime 12 · Core 3 · +2 more": the systems a task changed, the most
    /// first, `name` naming an owner (nil: no system's). Nil for none.
    public static func summary(_ footprint: SessionFootprint?, limit: Int = 3, name: (String?) -> String) -> String? {
        guard let footprint, !footprint.systems.isEmpty else { return nil }
        var parts = footprint.systems.prefix(limit).map { "\(name($0.owner)) \($0.changed)" }
        // FU3: a next page holds more systems, not one.
        let more = footprint.systems.count - min(limit, footprint.systems.count)
        if footprint.nextCursor != nil { parts.append(more > 0 ? "+\(more) or more" : "more") }
        else if more > 0 { parts.append("+\(more) more") }
        return parts.joined(separator: " · ")
    }

    /// "3 added, 2 modified, 1 deleted": one system's changes.
    public static func counts(_ system: SessionFootprint.System) -> String {
        [(system.added, "added"), (system.modified, "modified"), (system.deleted, "deleted")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }
}

/// ND4: a read of a task's footprint; a new key (its changes moved) is a new read.
public struct FootprintRequest: Hashable, Sendable {
    public let sessionID: String
    public let key: String
    public init(sessionID: String, key: String) { self.sessionID = sessionID; self.key = key }
}
