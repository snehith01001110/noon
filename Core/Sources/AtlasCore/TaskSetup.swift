import Foundation

/// PL3: a project's setup for new tasks (`project.task_setup.get`/`.set`, capability
/// `task_setup_v1`): the ignored files each new workspace gets and a command run in
/// it before the agent. The command is the user's own; Noon never runs one it found
/// in the repository (those are only suggested).
public struct TaskSetup: Codable, Equatable, Sendable {
    public var bring: [String]
    public var command: String?
    public init(bring: [String] = [], command: String? = nil) { self.bring = bring; self.command = command }
    public var isEmpty: Bool { bring.isEmpty && (command?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
}

/// What the runtime suggests from the project's own folder.
public struct TaskSetupSuggestions: Decodable, Equatable, Sendable {
    public struct Bring: Decodable, Equatable, Sendable, Identifiable {
        public let pattern: String
        public let ticked: Bool
        public let reason: String
        public var id: String { pattern }
    }
    public struct Command: Decodable, Equatable, Sendable, Identifiable {
        public let command: String
        public let reason: String
        public var id: String { command }
    }
    public let bring: [Bring]
    public let commands: [Command]
}

public struct TaskSetupState: Decodable, Equatable, Sendable {
    public let setup: TaskSetup?
    public let suggestions: TaskSetupSuggestions
}

/// A task's setup that failed and waits for Run Again or Start the Agent Anyway
/// (the snapshot's `setup`).
public struct TaskSetupFailure: Decodable, Equatable, Sendable {
    public let state: String
    public let exitCode: Int?
    public let timedOut: Bool
    enum CodingKeys: String, CodingKey { case state; case exitCode = "exit_code", timedOut = "timed_out" }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(String.self, forKey: .state)
        exitCode = try c.decodeIfPresent(Int.self, forKey: .exitCode)
        timedOut = try c.decodeIfPresent(Bool.self, forKey: .timedOut) ?? false
    }
    public init(state: String, exitCode: Int?, timedOut: Bool) { self.state = state; self.exitCode = exitCode; self.timedOut = timedOut }

    /// What the task's banner says.
    public var message: String {
        if timedOut { return "The setup command took more than 10 minutes. Its output is in the terminal." }
        if let exitCode { return "The setup command failed with exit status \(exitCode). Its output is in the terminal." }
        return "Setting up this workspace failed. The reason is in the terminal."
    }
}

/// The checklist the project's details show: the saved patterns ticked, then the
/// suggestions not yet saved (ticked as the runtime suggests until the user saves).
public enum TaskSetupChecklist {
    public struct Row: Equatable, Sendable, Identifiable {
        public let pattern: String
        public var ticked: Bool
        public let reason: String?
        public var id: String { pattern }
        public init(pattern: String, ticked: Bool, reason: String?) { self.pattern = pattern; self.ticked = ticked; self.reason = reason }
    }
    public static func rows(saved: TaskSetup?, suggestions: TaskSetupSuggestions) -> [Row] {
        var rows: [Row] = (saved?.bring ?? []).map { Row(pattern: $0, ticked: true, reason: nil) }
        for suggestion in suggestions.bring where !rows.contains(where: { $0.pattern == suggestion.pattern }) {
            rows.append(Row(pattern: suggestion.pattern, ticked: saved == nil && suggestion.ticked, reason: suggestion.reason))
        }
        return rows
    }
}

/// PL4: the question at a project's first task, and its switch's words.
public enum AgentTrustText {
    public static func question(project: String) -> String { "Let agents trust Noon's workspaces of \(project)?" }
    public static let explanation = "Each task works in a fresh copy of this project that Noon makes, and Claude Code and Codex ask whether to trust every new folder. If you say yes, Noon records that trust for each task's workspace as it creates it."
    public static let trust = "Trust for This Project"
    public static let keepAsking = "Keep Asking"
}

extension RuntimeClient {
    /// PL4: the project's agents trust Noon's workspaces of it (or keep asking).
    public func setAgentTrust(projectID: String, trusted: Bool) async throws {
        _ = try await request("project.agent_trust.set", params: .object(["id": .string(projectID), "trusted": .bool(trusted)]))
    }
    public func taskSetup(projectID: String) async throws -> TaskSetupState {
        try await request("project.task_setup.get", params: .object(["id": .string(projectID)]), timeout: 20, as: TaskSetupState.self)
    }
    public func saveTaskSetup(projectID: String, _ setup: TaskSetup) async throws {
        var params: [String: JSONValue] = ["id": .string(projectID), "bring": .array(setup.bring.map { .string($0) })]
        if let command = setup.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { params["command"] = .string(command) }
        _ = try await request("project.task_setup.set", params: .object(params))
    }
    /// After a failed setup: run its command again, or start the agent anyway.
    public func answerTaskSetup(sessionID: String, runAgain: Bool) async throws {
        _ = try await request(runAgain ? "session.setup.retry" : "session.setup.skip", params: .object(["id": .string(sessionID)]))
    }
}
