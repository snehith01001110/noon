import Foundation

/// What the map shows (XP1): every project, one project, or a set of projects.
public enum CanvasScope: Hashable, Sendable {
    case allProjects
    case project(String)
    /// Two or more chosen projects, never all of them: made only by `showing`.
    case projects(Set<String>)

    /// The scope that shows `ids` among `all` (the projects that exist): no known id
    /// shows everything, one shows that project, every project (two or more) is All
    /// projects, else the set.
    public static func showing(_ ids: Set<String>, of all: [String]) -> CanvasScope {
        let known = Set(all)
        let kept = ids.intersection(known)
        if kept.isEmpty { return .allProjects }
        if kept.count == 1, let id = kept.first { return .project(id) }
        if kept == known { return .allProjects }
        return .projects(kept)
    }

    /// Whether the map shows the project.
    public func shows(_ id: String) -> Bool {
        switch self {
        case .allProjects: true
        case .project(let shown): shown == id
        case .projects(let shown): shown.contains(id)
        }
    }

    /// The one project shown, else nil (All projects, or a set).
    public var only: String? {
        if case .project(let id) = self { return id }
        return nil
    }

    /// The shown projects among `order`, in that order.
    public func shown(in order: [String]) -> [String] { order.filter(shows) }

    /// This scope with `id` shown too.
    public func adding(_ id: String, of all: [String]) -> CanvasScope {
        guard all.contains(id), !shows(id) else { return self }
        return Self.showing(Set(shown(in: all)).union([id]), of: all)
    }

    /// This scope without `id`; the last shown project stays (the map never shows nothing).
    public func removing(_ id: String, of all: [String]) -> CanvasScope {
        let remaining = Set(shown(in: all)).subtracting([id])
        guard shows(id), !remaining.isEmpty else { return self }
        return Self.showing(remaining, of: all)
    }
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
    /// A project itself (FV3): the inspector shows its Repository (GP4). Its files are
    /// in the Explorer (WB2).
    case project(String)
    /// A file card inside an opened folder on the map (FC1): the file (raw repository-
    /// relative path) in the project's checkout, and the folder system it was shown in.
    case file(projectID: String, entityID: String, path: [UInt8])

    /// The project a map selection belongs to.
    public var mapProjectID: String? {
        switch self {
        case .area(let project, _), .dependency(let project, _), .entity(let project, _), .mapEdge(let project, _),
             .file(let project, _, _): project
        case .none, .session, .declaredRelationship, .project: nil
        }
    }

    public var sessionID: String? {
        if case .session(let id) = self { return id }
        return nil
    }
}

/// A task's inspector tabs. `files` (FV2's Files tab) was retired with the Explorer
/// (WB2): it still decodes, but no tab shows it and asking for it reveals the task's
/// workspace in the Explorer instead.
public enum SessionDetailTab: String, Codable, Sendable {
    case terminal, changes, files
    /// The tabs the inspector shows, in order (⌘1, ⌘2).
    public static let shown: [SessionDetailTab] = [.terminal, .changes]
    /// The tab shown for a stored choice: a retired one shows the terminal.
    public var shownTab: SessionDetailTab { self == .files ? .terminal : self }
}

/// A project's details: Repository (GP4). `files` (FV3's Files tab) was retired with
/// the Explorer (WB2): it still decodes, and asking for it reveals the project's
/// checkout in the Explorer instead.
public enum ProjectDetailTab: String, Codable, Sendable, CaseIterable {
    case repository, files
}

/// What the details pane shows (WB2): the selection's details, or, with nothing
/// selected, a project's Repository: the scoped project's, else the only project's.
public enum WorkspaceDetailContent: Equatable, Sendable {
    case selection(WorkspaceSelection)
    case repository(projectID: String)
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
    /// The Explorer's selected row per task workspace: a `files.read` ID (FV2; WB2).
    /// Its expanded folders are saved with the workbench (`WorkbenchState`).
    public var selectedPathBySessionID: [String: String] = [:]
    /// The same for a project's checkout (FV3), by project ID.
    public var selectedPathByProjectID: [String: String] = [:]
    public var viewportByScope: [CanvasScope: WorkspaceViewport] = [:]
    /// XP3: the row width several projects were packed to at the scope's last fit,
    /// saved with its camera.
    public var packWidthByScope: [CanvasScope: Double] = [:]
    /// A restored set none of whose projects is reported yet (its computers still
    /// connecting after launch): the map shows All projects meanwhile, and the set
    /// comes back once a shown project is reported. `savedScope` keeps it saved.
    public var awaitedSet: Set<String>?
    /// The scope to save: the awaited set while there is one.
    public var savedScope: CanvasScope { awaitedSet.map(CanvasScope.projects) ?? canvasScope }

    public init() { }

    /// What the details pane shows: a selection with details, else (nothing selected,
    /// or a declared relationship, which has none) the Repository of the scoped project,
    /// or of the only project, when the runtime shows repositories. Nil: no pane.
    public func detailContent(projectIDs: Set<String>, repositoryAvailable: Bool) -> WorkspaceDetailContent? {
        switch selection {
        case .session, .area, .dependency, .entity, .mapEdge, .project, .file: return .selection(selection)
        case .none, .declaredRelationship: break
        }
        guard repositoryAvailable else { return nil }
        if let id = canvasScope.only, projectIDs.contains(id) { return .repository(projectID: id) }
        if projectIDs.count == 1, let id = projectIDs.first { return .repository(projectID: id) }
        return nil
    }

    /// The Explorer's selected row of a Files root.
    public func selectedPath(_ root: FilesRoot) -> String? {
        switch root {
        case .session(let id): selectedPathBySessionID[id]
        case .project(let id): selectedPathByProjectID[id]
        case .computer: nil
        }
    }
    /// One row is selected in the whole Explorer: selecting it leaves the other roots' without.
    public mutating func setSelectedPath(_ fileID: String?, root: FilesRoot) {
        if fileID != nil {
            if selectedPathBySessionID.keys.contains(where: { .session($0) != root }) { selectedPathBySessionID = selectedPathBySessionID.filter { .session($0.key) == root } }
            if selectedPathByProjectID.keys.contains(where: { .project($0) != root }) { selectedPathByProjectID = selectedPathByProjectID.filter { .project($0.key) == root } }
        }
        switch root {
        case .session(let id): if selectedPathBySessionID[id] != fileID { selectedPathBySessionID[id] = fileID }
        case .project(let id): if selectedPathByProjectID[id] != fileID { selectedPathByProjectID[id] = fileID }
        case .computer: break // the Explorer has no section for it
        }
    }

    /// An authoritative runtime snapshot can remove an identity, never substitute one.
    /// Graph selections remain until graph data can validate their local identities.
    /// `complete`: every computer has reported its projects; until then a set keeps the
    /// projects not yet reported (a host still connecting after launch, XP1).
    public mutating func reconcile(projectIDs: Set<String>, sessionIDs: Set<String>, complete: Bool = true) {
        if let awaited = awaitedSet, canvasScope == .allProjects {
            canvasScope = .projects(awaited); awaitedSet = nil
        }
        switch canvasScope {
        case .project(let id): if !projectIDs.contains(id) { canvasScope = .allProjects }
        case .projects(let ids):
            // While a computer is still reporting, a set that shows at least one
            // reported project waits for the rest; one that shows none waits too, with
            // All projects on the map meanwhile (it never shows nothing).
            if complete { canvasScope = .showing(ids, of: Array(projectIDs)) }
            else if ids.isDisjoint(with: projectIDs) { awaitedSet = ids; canvasScope = .allProjects }
        case .allProjects: break
        }
        switch selection {
        case .session(let id):
            if !sessionIDs.contains(id) { selection = .none }
        case .area(let projectID, _), .dependency(let projectID, _), .entity(let projectID, _), .mapEdge(let projectID, _),
             .file(let projectID, _, _):
            if !projectIDs.contains(projectID) { selection = .none }
        case .project(let id):
            if !projectIDs.contains(id) { selection = .none }
        case .none, .declaredRelationship:
            break
        }
        detailTabBySessionID = detailTabBySessionID.filter { sessionIDs.contains($0.key) }
        selectedFileBySessionID = selectedFileBySessionID.filter { sessionIDs.contains($0.key) }
        selectedPathBySessionID = selectedPathBySessionID.filter { sessionIDs.contains($0.key) }
        selectedPathByProjectID = selectedPathByProjectID.filter { projectIDs.contains($0.key) }
        let current = savedScope
        let kept = { (scope: CanvasScope) -> Bool in
            switch scope {
            case .project(let id): projectIDs.contains(id)
            case .projects: scope == current
            case .allProjects: true
            }
        }
        viewportByScope = viewportByScope.filter { kept($0.key) }
        packWidthByScope = packWidthByScope.filter { kept($0.key) }
    }

    /// Keeps at most one set's camera: the current scope's (XP1).
    public mutating func dropOtherSetViewports() {
        let current = savedScope
        viewportByScope = viewportByScope.filter { if case .projects = $0.key { return $0.key == current }; return true }
        packWidthByScope = packWidthByScope.filter { if case .projects = $0.key { return $0.key == current }; return true }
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
            ? "This project has running tasks. Stop them first." : nil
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
