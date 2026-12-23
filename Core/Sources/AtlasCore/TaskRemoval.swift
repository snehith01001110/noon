import Foundation

/// WL4: what removing a task would delete that is nowhere else, as the runtime
/// counted it (`session.discard.preview`): the task's workspace, then its copies'.
public struct TaskLoss: Decodable, Equatable, Sendable {
    public struct Workspace: Decodable, Equatable, Sendable {
        public let sessionID: String
        public let projectID: String
        /// Nil: it couldn't be read.
        public let commits: Int?
        public let changedFiles: Int?
        public let untrackedFiles: Int?
        /// What the user is asked about; compared again before anything is deleted.
        public let state: String
        enum CodingKeys: String, CodingKey {
            case commits, state
            case sessionID = "session_id", projectID = "project_id", changedFiles = "changed_files", untrackedFiles = "untracked_files"
        }
        public init(sessionID: String, projectID: String, commits: Int?, changedFiles: Int?, untrackedFiles: Int?, state: String) {
            self.sessionID = sessionID; self.projectID = projectID; self.commits = commits
            self.changedFiles = changedFiles; self.untrackedFiles = untrackedFiles; self.state = state
        }
    }
    public let workspaces: [Workspace]
    public init(workspaces: [Workspace]) { self.workspaces = workspaces }

    /// Some workspace couldn't be read, so what it holds isn't known.
    public var unknown: Bool { workspaces.contains { $0.commits == nil || $0.changedFiles == nil || $0.untrackedFiles == nil } }
    public var commits: Int { workspaces.reduce(0) { $0 + ($1.commits ?? 0) } }
    public var files: Int { workspaces.reduce(0) { $0 + ($1.changedFiles ?? 0) + ($1.untrackedFiles ?? 0) } }
    public var nothing: Bool { !unknown && commits == 0 && files == 0 }
    var states: JSONValue { .object(Dictionary(workspaces.map { ($0.sessionID, .string($0.state)) }, uniquingKeysWith: { $1 })) }
}

public enum TaskRemovalText {
    public static func title(_ loss: TaskLoss) -> String { loss.nothing ? "Remove this task?" : "Delete this task and its work?" }
    public static func button(_ loss: TaskLoss) -> String { loss.nothing ? "Remove" : "Delete" }

    public static func message(_ loss: TaskLoss, name: String) -> String {
        let gone = "Its workspace, branch and history are deleted. You can’t undo this."
        if loss.nothing { return "“\(name)” has no work that isn’t already in your project. " + gone }
        let held = [loss.commits > 0 ? Plural.count(loss.commits, "commit") : nil,
                    loss.files > 0 ? Plural.count(loss.files, "uncommitted file") : nil].compactMap { $0 }.joined(separator: " and ")
        let one = loss.commits + loss.files == 1
        var said = held.isEmpty ? "" : "“\(name)” has \(held) that \(one ? "isn’t" : "aren’t") anywhere else. "
        if loss.unknown {
            said += held.isEmpty ? "Noon couldn’t check what “\(name)” holds, so work that isn’t merged may be lost. "
                                 : "Noon couldn’t check all of it, so there may be more. "
        }
        return said + "To keep work, cancel, then merge or push it first. " + gone
    }
    /// NL3: the task is gone; something of it was kept, which is no failure.
    public static func removed(_ name: String) -> String { "“\(name)” was removed" }
    public static func stillStopping(_ name: String) -> String { "“\(name)” is still stopping, so nothing was deleted. Remove it again once it has stopped." }
    public static let stopping = "It stops now. If it has work that isn’t merged, Noon asks before deleting it."
    public static func project(finished: Int) -> String {
        "Your project folder stays as it is. Noon deletes the workspaces of its \(Plural.count(finished, "finished task")) once they hold no work of their own; the others stay in File → Workspace Cleanup until you delete them."
    }
}

extension RuntimeClient {
    /// Asked again while the runtime is busy for a moment (a look at the workspace).
    private func whileBusy<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        var tries = 0
        while true {
            do { return try await operation() } catch let error as RuntimeFailure where error.safeToRepeat && tries < 40 {
                tries += 1
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    public func previewTaskRemoval(sessionID: String) async throws -> TaskLoss {
        try await whileBusy {
            try await request("session.discard.preview", params: .object(["id": .string(sessionID)]), timeout: 45).decode(TaskLoss.self)
        }
    }
    /// Deletes the task and everything Noon kept for it. Returns what was kept, and why.
    public func removeTask(sessionID: String, confirmed loss: TaskLoss) async throws -> [String] {
        let params = JSONValue.object(["id": .string(sessionID), "confirmed": .bool(true), "states": loss.states])
        let answer = try await whileBusy { try await request("session.discard", params: params, timeout: 300) }
        guard case .array(let notes) = answer["notes"] else { return [] }
        return notes.compactMap(\.string)
    }
}
