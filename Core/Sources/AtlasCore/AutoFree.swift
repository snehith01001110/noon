import Foundation

/// PL13: `workspace.auto_free.get`: the user's setting, the standing total of finished
/// workspaces, how many could be freed, why the others are kept, and what was freed.
public struct AutoFreeStatus: Decodable, Equatable, Sendable {
    /// 0 never, else days; nil at once, or from a runtime without `atOnce`, not chosen.
    public let days: Int?
    /// WL3: as soon as merged. Nil from a runtime that can't.
    public let atOnce: Bool?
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
        case finishedBytes = "finished_bytes", canFree = "can_free", atOnce = "at_once"
    }
    public init(days: Int?, atOnce: Bool? = nil, finishedBytes: UInt64, finished: Int, canFree: Int, kept: [Kept], freed: [Freed]) {
        self.days = days; self.atOnce = atOnce; self.finishedBytes = finishedBytes; self.finished = finished; self.canFree = canFree
        self.kept = kept; self.freed = freed
    }
}

/// When merged workspaces are freed (WL3). At once unless the user chose otherwise.
public enum AutoFreeChoice: Hashable, Sendable {
    case atOnce, never, days(Int)
    public static let all: [Self] = [.atOnce, .days(1), .days(3), .days(7), .never]
    /// As kept in the app's settings: -1 at once, 0 never, else days. `earlier` is
    /// the setting before "at once" existed: a Never then still means it, and
    /// waiting some days becomes the default.
    public init(stored: Int?, earlier: Int?) {
        switch stored ?? (earlier == 0 ? 0 : -1) {
        case 0: self = .never
        case let days where days > 0: self = .days(days)
        default: self = .atOnce
        }
    }
    public var stored: Int {
        switch self { case .atOnce: -1; case .never: 0; case .days(let days): days }
    }
    /// Whether a computer already has it. One whose runtime can't free at once
    /// waits its shortest time, a day.
    public func matches(_ status: AutoFreeStatus) -> Bool {
        switch self {
        case .atOnce: status.atOnce ?? (status.days == 1)
        case .never: status.days == 0
        case .days(let days): status.days == days
        }
    }
    func parameters(atOnceAvailable: Bool) -> JSONValue {
        switch self {
        case .atOnce where atOnceAvailable: .object(["at_once": .bool(true)])
        case .atOnce: .object(["days": .number(1)])
        case .never: .object(["days": .number(0)])
        case .days(let days): .object(["days": .number(Double(days))])
        }
    }
}

public enum AutoFreeText {
    /// "12.4 GB in finished workspaces · 3 can be freed".
    public static func foot(bytes: UInt64, canFree: Int) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
        return "\(size) in finished workspaces" + (canFree > 0 ? " · \(canFree) can be freed" : "")
    }
    public static func title(_ choice: AutoFreeChoice) -> String {
        switch choice {
        case .atOnce: "As soon as they’re merged"
        case .never: "Never"
        case .days(1): "After 1 day"
        case .days(let days): "After \(days) days"
        }
    }
    public static let footer = "Once a task’s agent has stopped and its work is merged, Noon deletes its workspace and branch, with files Git ignores, such as build output. Uncommitted or unmerged work always stays. Freed workspaces are listed in Workspace Cleanup."
}

extension RuntimeClient {
    public func autoFreeStatus() async throws -> AutoFreeStatus {
        try await request("workspace.auto_free.get", params: .object([:])).decode(AutoFreeStatus.self)
    }
    public func setAutoFree(_ choice: AutoFreeChoice, on status: AutoFreeStatus) async throws -> AutoFreeStatus {
        try await request("workspace.auto_free.set", params: choice.parameters(atOnceAvailable: status.atOnce != nil)).decode(AutoFreeStatus.self)
    }
    public func reportUnsaved(sessions: [String]) async throws {
        _ = try await request("workspace.auto_free.unsaved", params: .object(["sessions": .array(sessions.map { .string($0) })]))
    }
}
