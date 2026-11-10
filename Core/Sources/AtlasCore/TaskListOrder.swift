import Foundation

/// SP4a: the Tasks list's order, as task IDs: running agents by their number (a row
/// stays where it is as its state changes), then finished tasks newest first. Archived
/// tasks are never listed. `WorkspaceModel` computes it once per change of the
/// sessions (or of the agents' numbers or the project filter), not per window pass.
public struct TaskListOrder: Equatable, Sendable {
    public var running: [String] = []
    public var recent: [String] = []
    public init(running: [String] = [], recent: [String] = []) { self.running = running; self.recent = recent }
    public var all: [String] { running + recent }
    public var isEmpty: Bool { running.isEmpty && recent.isEmpty }

    /// `projectID`: the list's project filter (nil lists every project); `slots`: each
    /// task's agent number (a task without one sorts after those with one).
    public static func make(_ sessions: [SessionRecord], projectID: String?, slots: [String: Int]) -> TaskListOrder {
        let listed = WorkspaceQueries.projectSessions(projectID, in: sessions).filter { !$0.isArchived }
        let running = listed.filter { $0.state.isActive }
            .sorted { (slots[$0.id] ?? .max, $0.createdAt, $0.id) < (slots[$1.id] ?? .max, $1.createdAt, $1.id) }
        let recent = listed.filter { !$0.state.isActive }
            .sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
        return TaskListOrder(running: running.map(\.id), recent: recent.map(\.id))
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
