import Foundation

public enum CanvasScope: Hashable, Sendable {
    case allProjects
    case project(String)
}

public enum WorkspaceSelection: Hashable, Sendable {
    case none
    case area(projectID: String, areaID: String)
    case session(String)
    case dependency(projectID: String, edgeID: String)
    case declaredRelationship(String)
    /// A systems-map entity (SM08).
    case entity(projectID: String, entityID: String)
    /// A systems-map edge in the current scene, or one relation (by its ID) found
    /// outside it (SM08).
    case mapEdge(projectID: String, edgeID: String)
    /// A project itself (FV3): the inspector shows its Repository (GP4) and Files.
    case project(String)

    /// The project a map selection belongs to.
    public var mapProjectID: String? {
        switch self {
        case .area(let project, _), .dependency(let project, _), .entity(let project, _), .mapEdge(let project, _): project
        case .none, .session, .declaredRelationship, .project: nil
        }
    }

    public var sessionID: String? {
        if case .session(let id) = self { return id }
        return nil
    }
}

public enum SessionDetailTab: String, Codable, Sendable {
    case terminal, changes, files
}

/// A selected project's inspector tabs: Repository (GP4), shown first and only when the
/// runtime offers `repository_panel_v1`, and Files (FV3).
public enum ProjectDetailTab: String, Codable, Sendable, CaseIterable {
    case repository, files
}

/// x/y are the world origin of the viewport; scale converts world units to view points.
public struct WorkspaceViewport: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var scale: Double

    public init(x: Double = 0, y: Double = 0, scale: Double = 1) {
        self.x = x; self.y = y; self.scale = scale
    }
}

/// Presentation state has no runtime transport or process-control responsibilities.
public struct WorkspaceState: Equatable, Sendable {
    public var canvasScope: CanvasScope = .allProjects
    public var selection: WorkspaceSelection = .none
    public var detailTabBySessionID: [String: SessionDetailTab] = [:]
    public var selectedFileBySessionID: [String: String] = [:]
    /// The Files tab's open file per task: a `files.read` ID (FV2).
    public var selectedPathBySessionID: [String: String] = [:]
    /// The Files tab's expanded folders per task, by `files.list` ID ("" is the root).
    public var expandedDirsBySessionID: [String: Set<String>] = [:]
    /// The same for a project's Files (FV3), by project ID.
    public var selectedPathByProjectID: [String: String] = [:]
    public var expandedDirsByProjectID: [String: Set<String>] = [:]
    /// Each project's inspector tab (GP4); unset is the default (`projectTab`).
    public var detailTabByProjectID: [String: ProjectDetailTab] = [:]
    public var viewportByScope: [CanvasScope: WorkspaceViewport] = [:]

    public init() { }

    /// The project's inspector tab: its choice, else Repository when the runtime shows
    /// repositories, else Files. Never Repository without it.
    public func projectTab(_ projectID: String, repositoryAvailable: Bool) -> ProjectDetailTab {
        let tab = detailTabByProjectID[projectID] ?? (repositoryAvailable ? .repository : .files)
        return tab == .repository && !repositoryAvailable ? .files : tab
    }

    /// The open file of a Files root.
    public func selectedPath(_ root: FilesRoot) -> String? {
        switch root {
        case .session(let id): selectedPathBySessionID[id]
        case .project(let id): selectedPathByProjectID[id]
        }
    }
    /// The expanded folders of a Files root.
    public func expandedDirs(_ root: FilesRoot) -> Set<String> {
        switch root {
        case .session(let id): expandedDirsBySessionID[id] ?? []
        case .project(let id): expandedDirsByProjectID[id] ?? []
        }
    }
    public mutating func setSelectedPath(_ fileID: String?, root: FilesRoot) {
        switch root {
        case .session(let id): if selectedPathBySessionID[id] != fileID { selectedPathBySessionID[id] = fileID }
        case .project(let id): if selectedPathByProjectID[id] != fileID { selectedPathByProjectID[id] = fileID }
        }
    }
    public mutating func setExpandedDirs(_ dirs: Set<String>, root: FilesRoot) {
        let value = dirs.isEmpty ? nil : dirs
        switch root {
        case .session(let id): if expandedDirsBySessionID[id] != value { expandedDirsBySessionID[id] = value }
        case .project(let id): if expandedDirsByProjectID[id] != value { expandedDirsByProjectID[id] = value }
        }
    }

    /// An authoritative runtime snapshot can remove an identity, never substitute one.
    /// Graph selections remain until graph data can validate their local identities.
    public mutating func reconcile(projectIDs: Set<String>, sessionIDs: Set<String>) {
        if case .project(let id) = canvasScope, !projectIDs.contains(id) {
            canvasScope = .allProjects
        }
        switch selection {
        case .session(let id):
            if !sessionIDs.contains(id) { selection = .none }
        case .area(let projectID, _), .dependency(let projectID, _), .entity(let projectID, _), .mapEdge(let projectID, _):
            if !projectIDs.contains(projectID) { selection = .none }
        case .project(let id):
            if !projectIDs.contains(id) { selection = .none }
        case .none, .declaredRelationship:
            break
        }
        detailTabBySessionID = detailTabBySessionID.filter { sessionIDs.contains($0.key) }
        selectedFileBySessionID = selectedFileBySessionID.filter { sessionIDs.contains($0.key) }
        selectedPathBySessionID = selectedPathBySessionID.filter { sessionIDs.contains($0.key) }
        expandedDirsBySessionID = expandedDirsBySessionID.filter { sessionIDs.contains($0.key) }
        selectedPathByProjectID = selectedPathByProjectID.filter { projectIDs.contains($0.key) }
        expandedDirsByProjectID = expandedDirsByProjectID.filter { projectIDs.contains($0.key) }
        detailTabByProjectID = detailTabByProjectID.filter { projectIDs.contains($0.key) }
        viewportByScope = viewportByScope.filter {
            if case .project(let id) = $0.key { return projectIDs.contains(id) }
            return true
        }
    }
}

public enum WorkspaceQueries {
    /// A task-list filter is presentation only. Never discard the global session set.
    public static func projectSessions(_ projectID: String?, in sessions: [SessionRecord]) -> [SessionRecord] {
        guard let projectID else { return sessions }
        return sessions.filter { $0.projectID.lowercased() == projectID.lowercased() }
    }

    public static func projectRemovalBlockReason(_ projectID: String, draftProjectIDs: [String], sessions: [SessionRecord]) -> String? {
        projectSessions(projectID, in: sessions).contains { $0.state.isActive }
            ? "This project has running tasks. Stop or remove them before removing the project." : nil
    }

    public static func selectedSession(_ selection: WorkspaceSelection, in sessions: [SessionRecord]) -> SessionRecord? {
        guard let id = selection.sessionID else { return nil }
        return sessions.first { $0.id == id }
    }

    /// Dock and history are global, independent of canvas scope and display titles.
    public static func dockSessions(in sessions: [SessionRecord]) -> [SessionRecord] {
        sessions.filter { !$0.isArchived && ($0.state.isActive || $0.attention) }.sorted(by: ordered)
    }

    public static func historySessions(in sessions: [SessionRecord]) -> [SessionRecord] {
        sessions.filter { !$0.isArchived && !$0.state.isActive && !$0.attention }.sorted(by: ordered)
    }

    public static func availableDrafts(in drafts: [DraftRecord], sessions: [SessionRecord]) -> [DraftRecord] {
        return drafts.filter { isDraftAvailable($0.id, sessions: sessions) }.sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
    }

    public static func isDraftAvailable(_ id: String, sessions: [SessionRecord]) -> Bool {
        !sessions.contains { $0.draftID == id && $0.state != .failed && $0.state != .interrupted }
    }

    /// The drafts a task already started from, for filtering many drafts at once:
    /// `isDraftAvailable` is `!launchedDraftIDs(sessions).contains(id)`.
    public static func launchedDraftIDs(_ sessions: [SessionRecord]) -> Set<String> {
        Set(sessions.compactMap { $0.state != .failed && $0.state != .interrupted ? $0.draftID : nil })
    }

    private static func ordered(_ lhs: SessionRecord, _ rhs: SessionRecord) -> Bool {
        if lhs.attention != rhs.attention { return lhs.attention }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }
}
