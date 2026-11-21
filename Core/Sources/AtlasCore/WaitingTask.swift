import Foundation

/// PA5 (PARALLEL_SPRINT.md): a task waiting for another to be merged before it
/// starts (`start_after_v1`; the snapshot's `waiting`).
public struct WaitingTask: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    /// The task it waits for.
    public let after: String
    public let projectID: String
    public let title: String
    public let provider: String
    /// `waiting` or `starting`.
    public let state: String
    /// Why it still waits when the awaited task ended without a merge.
    public let reason: String?
    /// Why its start failed, when it did.
    public let error: String?

    public init(id: String, after: String, projectID: String, title: String, provider: String,
                state: String, reason: String?, error: String?) {
        self.id = id; self.after = after; self.projectID = projectID; self.title = title
        self.provider = provider; self.state = state; self.reason = reason; self.error = error
    }

    enum CodingKeys: String, CodingKey { case id, after, start, state, reason, error }
    enum StartKeys: String, CodingKey { case projectID = "project_id", title, provider }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        after = try c.decode(String.self, forKey: .after)
        let start = try c.nestedContainer(keyedBy: StartKeys.self, forKey: .start)
        projectID = try start.decode(String.self, forKey: .projectID)
        title = try start.decode(String.self, forKey: .title)
        provider = try start.decode(String.self, forKey: .provider)
        state = (try? c.decode(String.self, forKey: .state)) ?? "waiting"
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
        error = try? c.decodeIfPresent(String.self, forKey: .error)
    }

    /// The row's line: "Waiting for “X” to be merged", or why it can't start.
    public func line(awaitedName: String) -> String {
        if let error { return "Couldn’t start: \(error)" }
        if let reason { return reason }
        return state == "starting" ? "Starting…" : "Waiting for \(awaitedName) to be merged"
    }
}
