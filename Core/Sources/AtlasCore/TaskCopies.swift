import Foundation

/// XP9: a snapshot's sessions as tasks, each with its copies of other projects
/// (`copy_of`). A copy whose task is absent is a task of its own (an ordinary
/// ended session, XP7). Copies are never task rows, notifications or tokens of
/// their own: they are their task's.
public struct TaskCopies: Equatable, Sendable {
    public private(set) var tasks: [SessionRecord] = []
    /// Each task's copies, in the order the runtime lists them.
    public private(set) var copies: [String: [SessionRecord]] = [:]
    private var taskByCopy: [String: String] = [:]

    public init() {}

    public static func split(_ sessions: [SessionRecord]) -> TaskCopies {
        let ids = Set(sessions.map(\.id))
        var result = TaskCopies()
        for session in sessions {
            if let task = session.copyOf, ids.contains(task), task != session.id {
                result.copies[task, default: []].append(session)
                result.taskByCopy[session.id] = task
            } else {
                result.tasks.append(session)
            }
        }
        return result
    }

    /// The task of any id: a copy's task, else the id itself.
    public func task(of id: String) -> String { taskByCopy[id] ?? id }
    public func isCopy(_ id: String) -> Bool { taskByCopy[id] != nil }
    /// Every copy, in no particular order.
    public var allCopies: [SessionRecord] { copies.values.flatMap { $0 } }

    /// A copy's name: "TASK · PROJECT".
    public static func name(task: String, project: String) -> String { "\(task) · \(project)" }
}

/// XP9: the other projects a new task also works in ("Also works in"), remembered
/// per starting project and kept to projects that still exist on its computer.
public enum AlsoWorksIn {
    public static let limit = 8
    public static func key(project: String) -> String { "alsoWorksIn.\(project)" }
    /// A stored choice for a starting project, pruned to `available` (the other
    /// projects of its computer, in sidebar order), at most 8.
    public static func remembered(_ stored: [String]?, starting: String, available: [String]) -> [String] {
        let kept = Set(stored ?? []).subtracting([starting])
        return Array(available.filter { kept.contains($0) && $0 != starting }.prefix(limit))
    }
    /// The menu's label: "None", or the names.
    public static func label(_ names: [String]) -> String {
        names.isEmpty ? TaskCopiesText.none : names.joined(separator: ", ")
    }
}

public extension Array where Element == SessionRecord {
    /// XP9 review: running tasks, copies not counted (a copy runs with its task).
    var activeTaskCount: Int { TaskCopies.split(self).tasks.filter { $0.state.isActive }.count }
}
