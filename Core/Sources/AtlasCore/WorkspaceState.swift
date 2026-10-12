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

    public var sessionID: String? {
        if case .session(let id) = self { return id }
        return nil
    }
}

public enum SessionDetailTab: String, Codable, Sendable {
    case terminal, changes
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
    public var viewportByScope: [CanvasScope: WorkspaceViewport] = [:]

    public init() { }

    /// An authoritative runtime snapshot can remove an identity, never substitute one.
    /// Graph selections remain until graph data can validate their local identities.
    public mutating func reconcile(projectIDs: Set<String>, sessionIDs: Set<String>) {
        if case .project(let id) = canvasScope, !projectIDs.contains(id) {
            canvasScope = .allProjects
        }
        switch selection {
        case .session(let id):
            if !sessionIDs.contains(id) { selection = .none }
        case .area(let projectID, _), .dependency(let projectID, _):
            if !projectIDs.contains(projectID) { selection = .none }
        case .none, .declaredRelationship:
            break
        }
        detailTabBySessionID = detailTabBySessionID.filter { sessionIDs.contains($0.key) }
        selectedFileBySessionID = selectedFileBySessionID.filter { sessionIDs.contains($0.key) }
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
        let hasDrafts = draftProjectIDs.contains { $0.lowercased() == projectID.lowercased() }
        let hasSessions = !projectSessions(projectID, in: sessions).isEmpty
        if hasSessions {
            return hasDrafts
                ? "This project has saved drafts and session history. Atlas keeps it registered to protect its workspaces and history. Stopped and removed sessions still count."
                : "This project has session history. Atlas keeps it registered to protect its workspaces and history. Stopped and removed sessions still count."
        }
        return hasDrafts ? "Remove this project's saved drafts before removing it from Atlas." : nil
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

    private static func ordered(_ lhs: SessionRecord, _ rhs: SessionRecord) -> Bool {
        if lhs.attention != rhs.attention { return lhs.attention }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }
}
