import Foundation

/// PL13: `workspace.auto_free.get`: the user's setting, the standing total of finished
/// workspaces, how many could be freed, why the others are kept, and what was freed.
public struct AutoFreeStatus: Decodable, Equatable, Sendable {
    /// Nil until the user chooses; 0 never; else days.
    public let days: Int?
    public let finishedBytes: UInt64
    public let finished: Int
    public let canFree: Int
    public struct Kept: Decodable, Equatable, Sendable {
        public let sessionID: String; public let reason: String
        enum CodingKeys: String, CodingKey { case reason; case sessionID = "session_id" }
    }
    public let kept: [Kept]
    public struct Freed: Decodable, Equatable, Sendable, Identifiable {
        public let sessionID: String; public let title: String; public let projectID: String
        public let bytes: UInt64?; public let at: Int64
        public var id: String { sessionID }
        enum CodingKeys: String, CodingKey { case title, bytes, at; case sessionID = "session_id", projectID = "project_id" }
    }
    public let freed: [Freed]
    enum CodingKeys: String, CodingKey {
        case days, finished, kept, freed
        case finishedBytes = "finished_bytes", canFree = "can_free"
    }
    public init(days: Int?, finishedBytes: UInt64, finished: Int, canFree: Int, kept: [Kept], freed: [Freed]) {
        self.days = days; self.finishedBytes = finishedBytes; self.finished = finished; self.canFree = canFree
        self.kept = kept; self.freed = freed
    }
}

public enum AutoFreeText {
    /// "12.4 GB in finished workspaces · 3 can be freed".
    public static func foot(bytes: UInt64, canFree: Int) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
        return "\(size) in finished workspaces" + (canFree > 0 ? " · \(canFree) can be freed" : "")
    }
    public static let explanation = "Only once its agent ended and its merge is three days old, and never with "
        + "anything uncommitted, unmerged, unsaved or unrecognised in it. Settings → Workspaces changes it."
    public static func days(_ days: Int?) -> String {
        switch days {
        case nil, 0?: "Never"
        case 1?: "After 1 day"
        case let d?: "After \(d) days"
        }
    }
}

extension RuntimeClient {
    public func autoFreeStatus() async throws -> AutoFreeStatus {
        try await request("workspace.auto_free.get", params: .object([:])).decode(AutoFreeStatus.self)
    }
    public func setAutoFree(days: Int) async throws -> AutoFreeStatus {
        try await request("workspace.auto_free.set", params: .object(["days": .number(Double(days))])).decode(AutoFreeStatus.self)
    }
    public func reportUnsaved(sessions: [String]) async throws {
        _ = try await request("workspace.auto_free.unsaved", params: .object(["sessions": .array(sessions.map { .string($0) })]))
    }
}
