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
        /// MG12b: the task it made room for, at the worktree limit.
        public let forTask: String?
        public var id: String { sessionID }
        enum CodingKeys: String, CodingKey { case title, bytes, at; case sessionID = "session_id", projectID = "project_id", forTask = "for_task" }
        public init(sessionID: String, title: String, projectID: String, bytes: UInt64?, at: Int64, forTask: String? = nil) {
            self.sessionID = sessionID; self.title = title; self.projectID = projectID; self.bytes = bytes; self.at = at; self.forTask = forTask
        }
    }
    public let freed: [Freed]
    /// MG12b: the days that hold until the user chooses, once the app told them so
    /// (`told`). Nil from a runtime that frees nothing before they choose.
    public let defaultDays: Int?
    public let told: Bool?
    enum CodingKeys: String, CodingKey {
        case days, finished, kept, freed, told
        case defaultDays = "default_days"
        case finishedBytes = "finished_bytes", canFree = "can_free"
    }
    public init(days: Int?, finishedBytes: UInt64, finished: Int, canFree: Int, kept: [Kept], freed: [Freed],
                defaultDays: Int? = nil, told: Bool? = nil) {
        self.days = days; self.finishedBytes = finishedBytes; self.finished = finished; self.canFree = canFree
        self.kept = kept; self.freed = freed; self.defaultDays = defaultDays; self.told = told
    }
}

public enum AutoFreeText {
    /// "12.4 GB in finished workspaces · 3 can be freed".
    public static func foot(bytes: UInt64, canFree: Int) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
        return "\(size) in finished workspaces" + (canFree > 0 ? " · \(canFree) can be freed" : "")
    }
    /// MG12b: shown before the first freeing the user didn't ask for.
    public static let notice = "Merged workspaces are freed after 3 days"
    public static let explanation = "Only when the agent has stopped and nothing is uncommitted or unmerged. When a project reaches its limit of 20 workspaces, starting a task frees the oldest at once. Change this in Settings."
    /// MG12b: "Freed “Login page” to make room for “Fix the build”."
    public static func madeRoom(_ freed: String, for task: String?) -> String {
        "Freed the workspace of “\(freed)”" + (task.map { " to make room for “\($0)”." } ?? " to make room for a new task.")
    }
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
    /// MG12b: the user was shown what Noon does until they choose.
    public func autoFreeTold() async throws -> AutoFreeStatus {
        try await request("workspace.auto_free.told", params: .object([:])).decode(AutoFreeStatus.self)
    }
    public func reportUnsaved(sessions: [String]) async throws {
        _ = try await request("workspace.auto_free.unsaved", params: .object(["sessions": .array(sessions.map { .string($0) })]))
    }
}
