import Foundation

/// SP4a, PL7: the Tasks list's order, as task IDs, in four sections: Needs you (a
/// running agent waiting for an answer or an approval), Working (the other running
/// tasks), both by their agent's number so a row keeps its place within its section;
/// Finished (ended, not merged) and Merged (ended, its work merged somewhere), each
/// newest first. Archived tasks are never listed. `WorkspaceModel` computes it once
/// per change of the sessions (or of the agents' numbers, the merged tasks or the
/// project filter), not per window pass.
public struct TaskListOrder: Equatable, Sendable {
    public var needsYou: [String] = []
    public var working: [String] = []
    public var finished: [String] = []
    public var merged: [String] = []
    public init(needsYou: [String] = [], working: [String] = [], finished: [String] = [], merged: [String] = []) {
        self.needsYou = needsYou; self.working = working; self.finished = finished; self.merged = merged
    }
    /// The running tasks (Needs you, then Working).
    public var running: [String] { needsYou + working }
    /// The ended tasks (Finished, then Merged).
    public var recent: [String] { finished + merged }
    public var all: [String] { running + recent }
    public var isEmpty: Bool { all.isEmpty }

    /// `projectID`: the list's project filter (nil lists every project); `slots`: each
    /// task's agent number (a task without one sorts after those with one); `merged`:
    /// the tasks whose work was merged into a branch.
    public static func make(_ sessions: [SessionRecord], projectID: String?, slots: [String: Int], merged: Set<String> = []) -> TaskListOrder {
        let listed = WorkspaceQueries.projectSessions(projectID, in: sessions).filter { !$0.isArchived }
        let bySlot: (SessionRecord, SessionRecord) -> Bool = {
            (slots[$0.id] ?? .max, $0.createdAt, $0.id) < (slots[$1.id] ?? .max, $1.createdAt, $1.id)
        }
        // Newest first by when it ended (else began).
        let newest: (SessionRecord, SessionRecord) -> Bool = {
            let a = $0.endedAt ?? $0.createdAt, b = $1.endedAt ?? $1.createdAt
            return a == b ? $0.id < $1.id : a > b
        }
        let running = listed.filter { $0.state.isActive }
        let ended = listed.filter { !$0.state.isActive }
        return TaskListOrder(
            needsYou: running.filter(\.awaitsUser).sorted(by: bySlot).map(\.id),
            working: running.filter { !$0.awaitsUser }.sorted(by: bySlot).map(\.id),
            finished: ended.filter { !merged.contains($0.id) }.sorted(by: newest).map(\.id),
            merged: ended.filter { merged.contains($0.id) }.sorted(by: newest).map(\.id))
    }
}

/// SP4a, decision 5: which task rows are on screen, and how often each task's Changes
/// are read. The selected task and tasks whose row shows are read every 3 s; the rest
/// every 15 s (`offscreenChangesInterval`), so an off-screen row's counts may lag by
/// that much. Rows report themselves as they appear and disappear; a row shown twice
/// (moving from Running to Recent appears before the old one disappears) counts twice.
public struct TaskRowVisibility: Equatable, Sendable {
    public static let shownChangesInterval: TimeInterval = 3
    public static let offscreenChangesInterval: TimeInterval = 15
    private var shown: [String: Int] = [:]
    public init() {}

    public mutating func setShown(_ sessionID: String, _ isShown: Bool) {
        let count = (shown[sessionID] ?? 0) + (isShown ? 1 : -1)
        shown[sessionID] = count > 0 ? count : nil
    }
    public func isShown(_ sessionID: String) -> Bool { shown[sessionID] != nil }
    public func changesInterval(sessionID: String, selectedID: String?) -> TimeInterval {
        sessionID == selectedID || isShown(sessionID) ? Self.shownChangesInterval : Self.offscreenChangesInterval
    }
}
