import AtlasCore
import Foundation

struct AtlasProject: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let path: String
    let isDemo: Bool
    var hostID: HostID? = nil
    var folderPresent: Bool? = nil

    static let demo = AtlasProject(
        id: UUID(uuidString: "A71A5000-0000-0000-0000-000000000001")!,
        name: "payments", path: "Example project", isDemo: true
    )
}

struct TaskDraft: Identifiable, Codable, Equatable {
    let id: UUID
    let projectID: UUID
    let title: String
    let provider: String
    let createdAt: Date
    let requestedScope: TaskScope?
    let requestedContext: ArchitectureTaskContext?
    init(id: UUID, projectID: UUID, title: String, provider: String, createdAt: Date, requestedScope: TaskScope? = nil,
         requestedContext: ArchitectureTaskContext? = nil) {
        self.id = id; self.projectID = projectID; self.title = title; self.provider = provider; self.createdAt = createdAt; self.requestedScope = requestedScope
        self.requestedContext = requestedContext
    }
    /// The name the draft goes by: the first line of its instructions.
    var headline: String { TaskInstructions.headline(title) }
}

/// SP4b: the store's properties a snapshot changes together, held in one published
/// value, so a snapshot that changes several of them publishes once (and one that
/// changes none, not at all). The rare ones (sheets, alerts, requests) stay their own.
struct StoreTick: Equatable {
    var projects: [AtlasProject] = [.demo]
    var drafts: [TaskDraft] = []
    /// PA5: tasks waiting for another to be merged, from every runtime.
    var waitingTasks: [WaitingTask] = []
    var projectsNeedingConfirmation: Set<UUID> = []
    /// The first snapshot after connecting has loaded the projects; before it, an
    /// empty project list means "not known yet", not "no projects".
    var projectsLoaded = false
    /// Each listed task's agent number, color and name (presentation only; saved in
    /// the data folder).
    var agents = AgentRoster()
    /// Each task's newest file to appear in its change set: how a Codex edit, or a file
    /// a command wrote, moves the agent on the map.
    var agentChangeTouches: [String: ArchitectureTouch] = [:]
    /// G13-B: latest merge attempt per session and completed targets per session.
    var mergeAttempts: [String: IntegrationAttempt] = [:]
    var integratedTargets: [String: [String]] = [:]
}

/// Publishes a `StoreTick` (the store, and the idle harness's stand-in): outside a
/// batch each change assigns `tick` once, and only when it differs; inside
/// `batchTick` (a snapshot's `apply`) changes collect in `pendingTick` and `tick` is
/// assigned once at the end.
@MainActor protocol TickPublishing: AnyObject {
    var tick: StoreTick { get set }
    var pendingTick: StoreTick? { get set }
}

@MainActor extension TickPublishing {
    var currentTick: StoreTick { pendingTick ?? tick }

    func updateTick(_ change: (inout StoreTick) -> Void) {
        if var pending = pendingTick {
            change(&pending)
            pendingTick = pending
        } else {
            var next = tick
            change(&next)
            if next != tick { tick = next }
        }
    }

    /// Runs `body` with the tick's changes held, then publishes them at most once.
    func batchTick<T>(_ body: () throws -> T) rethrows -> T {
        guard pendingTick == nil else { return try body() }
        pendingTick = tick
        defer {
            let next = pendingTick ?? tick
            pendingTick = nil
            if next != tick { tick = next }
        }
        return try body()
    }

    var projects: [AtlasProject] {
        get { currentTick.projects }
        set { updateTick { $0.projects = newValue } }
    }
    var drafts: [TaskDraft] {
        get { currentTick.drafts }
        set { updateTick { $0.drafts = newValue } }
    }
    var waitingTasks: [WaitingTask] {
        get { currentTick.waitingTasks }
        set { updateTick { $0.waitingTasks = newValue } }
    }
    var projectsNeedingConfirmation: Set<UUID> {
        get { currentTick.projectsNeedingConfirmation }
        set { updateTick { $0.projectsNeedingConfirmation = newValue } }
    }
    var projectsLoaded: Bool {
        get { currentTick.projectsLoaded }
        set { updateTick { $0.projectsLoaded = newValue } }
    }
    var agents: AgentRoster {
        get { currentTick.agents }
        set { updateTick { $0.agents = newValue } }
    }
    var agentChangeTouches: [String: ArchitectureTouch] {
        get { currentTick.agentChangeTouches }
        set { updateTick { $0.agentChangeTouches = newValue } }
    }
    var mergeAttempts: [String: IntegrationAttempt] {
        get { currentTick.mergeAttempts }
        set { updateTick { $0.mergeAttempts = newValue } }
    }
    var integratedTargets: [String: [String]] {
        get { currentTick.integratedTargets }
        set { updateTick { $0.integratedTargets = newValue } }
    }
}
