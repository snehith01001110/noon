import Foundation

/// XP5: which checkout of a project a task stands in.
public enum TaskCheckout: Equatable, Sendable {
    /// The task's own workspace (or, from XP9, its own copy of another project).
    case own
    /// A project's own folder, not a copy.
    case folder
    /// Another checkout: another task's workspace, another worktree.
    case other
}

/// Where a task is: the project of its newest touch, the checkout, and the touch.
public struct TaskWhereabouts: Equatable, Sendable {
    public let projectID: String
    public let checkout: TaskCheckout
    public let touch: ArchitectureTouch
    public init(projectID: String, checkout: TaskCheckout, touch: ArchitectureTouch) {
        self.projectID = projectID; self.checkout = checkout; self.touch = touch
    }
}

public enum TaskWhereaboutsResolver {
    /// A task's touches by the project they are in: its own project for a touch with no
    /// place. Each list keeps the given order.
    public static func byProject(ownProject: String, touches: [ArchitectureTouch]) -> [String: [ArchitectureTouch]] {
        var result: [String: [ArchitectureTouch]] = [:]
        for touch in touches { result[touch.place?.projectID ?? ownProject, default: []].append(touch) }
        return result
    }

    /// Where the task is: its newest touch (`isNewer`), nil before any.
    public static func resolve(ownProject: String, touches: [ArchitectureTouch]) -> TaskWhereabouts? {
        guard let newest = touches.reduce(nil as ArchitectureTouch?, { best, touch in
            best.map { touch.isNewer(than: $0) ? touch : $0 } ?? touch
        }) else { return nil }
        guard let place = newest.place else { return TaskWhereabouts(projectID: ownProject, checkout: .own, touch: newest) }
        let checkout: TaskCheckout = switch place.checkout { case .folder: .folder; case .other: .other; case .own: .own }
        return TaskWhereabouts(projectID: place.projectID, checkout: checkout, touch: newest)
    }
}

/// XP5: an agent that moves into a project the map isn't showing adds that project.
public enum MapScopeFollow {
    /// Projects to add: for each task in `live` whose project changed from one the map
    /// shows to one it doesn't. A task first seen, or one moving between projects the
    /// map doesn't show, adds nothing; a project hidden again stays hidden until an agent
    /// next moves into it.
    public static func additions(previous: [String: String], current: [String: String],
                                 live: Set<String>, shows: (String) -> Bool) -> Set<String> {
        var added: Set<String> = []
        for (task, project) in current where live.contains(task) {
            guard let before = previous[task], before != project, shows(before), !shows(project) else { continue }
            added.insert(project)
        }
        return added
    }
}
