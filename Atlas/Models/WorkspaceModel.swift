import AtlasCore
import SwiftUI

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var state = WorkspaceState()
    @Published private(set) var sessions: [SessionRecord] = []
    @Published private(set) var graphLayout = GraphLayout()
    @Published private(set) var layoutError: String?
    @Published private(set) var panes = WorkspacePaneState()
    @Published private(set) var presentationError: String?
    @Published private(set) var layoutResetRevision = 0
    @Published private(set) var projectRemovalRevision = 0
    var hasDetailSelection: Bool {
        switch state.selection {
        case .session, .area, .dependency, .entity, .mapEdge: true
        case .none, .declaredRelationship: false
        }
    }
    var inspectorExpanded: Bool { panes.focusMode == .details && hasDetailSelection }
    var detailsVisible: Bool { panes.detailsVisible(hasSelection: hasDetailSelection) }
    @Published private(set) var connectionRoutes: [CanvasEdgeID: [GraphPoint]] = [:]
    @Published private var lastSelectedArea: GraphNodeID?
    private var routingDirty = true
    var relationshipCategories: Set<GraphRelationshipCategory> {
        get { panes.preferences.relationshipCategories }
        set { panes.preferences.relationshipCategories = newValue; persistPresentation() }
    }
    var relationshipsAtSelectedAreaOnly: Bool {
        get { panes.preferences.selectedAreaOnly }
        set { panes.preferences.selectedAreaOnly = newValue; persistPresentation() }
    }
    var relationshipFocus: GraphNodeID? {
        guard relationshipsAtSelectedAreaOnly else { return nil }
        return lastSelectedArea
    }
    func showsRelationship(_ edge: GraphEdge, projectID: String) -> Bool {
        guard relationshipCategories.contains(edge.category) else { return false }
        guard let focus = relationshipFocus else { return true }
        return projectID == focus.projectID && (edge.sourceAreaID == focus.areaID || edge.targetAreaID == focus.areaID)
    }
    private var storage: WorkspaceLayoutStorage?
    private var presentationStorage: WorkspacePresentationStorage?
    private var layoutWritesBlocked = false
    private var presentationWritesBlocked = false
    private var savedLayout = GraphLayout()
    private var graphs: [String: ProjectGraphSnapshot] = [:]
    private var pendingSave: Task<Void, Never>?
    var onPresentationChange: (() -> Void)?

    func configureLayoutStorage(dataDirectory: URL, legacyPanePreferences: WorkspacePresentationPreferences? = nil) {
        pendingSave?.cancel(); pendingSave = nil
        let storage = WorkspaceLayoutStorage(dataDirectory: dataDirectory)
        self.storage = storage
        layoutWritesBlocked = false; layoutError = nil
        do {
            let preferences = try storage.load()
            state = preferences.restoring(into: state)
            savedLayout = preferences.layout
        } catch {
            // Retain failed-load bytes until an explicit Reset Layout authorizes replacement.
            layoutWritesBlocked = true
            layoutError = error.localizedDescription
        }
        let presentationStorage = WorkspacePresentationStorage(dataDirectory: dataDirectory)
        self.presentationStorage = presentationStorage
        presentationWritesBlocked = false; presentationError = nil
        do {
            let exists = FileManager.default.fileExists(atPath: presentationStorage.fileURL.path)
            let preferences = try presentationStorage.load()
            panes = WorkspacePaneState(preferences: !exists ? legacyPanePreferences ?? preferences : preferences)
            if !exists, legacyPanePreferences != nil { persistPresentation() }
        } catch {
            panes = WorkspacePaneState()
            presentationWritesBlocked = true
            presentationError = error.localizedDescription
        }
    }

    var selectedSession: SessionRecord? { WorkspaceQueries.selectedSession(state.selection, in: sessions) }
    var dockSessions: [SessionRecord] { WorkspaceQueries.dockSessions(in: sessions) }
    var historySessions: [SessionRecord] { WorkspaceQueries.historySessions(in: sessions) }

    @Published private(set) var focusRevision = 0
    func focus(_ scope: CanvasScope) {
        // Scope navigation is an explicit request to frame that project/overview.
        // A graph selection from the previous scope must not steal the camera.
        switch state.selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge: select(.none)
        case .session, .none: break
        }
        state.canvasScope = scope
        focusRevision &+= 1
        persistLayout(); onPresentationChange?()
    }
    func clearMapSelection() {
        switch state.selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge: select(.none)
        case .session, .none: break
        }
    }
    func select(_ selection: WorkspaceSelection) {
        state.selection = selection
        switch selection {
        case .area(let project, let area): lastSelectedArea = GraphNodeID(projectID: project, areaID: area)
        case .dependency(let project, _):
            if lastSelectedArea?.projectID != project { lastSelectedArea = nil }
        case .session, .none, .declaredRelationship, .entity, .mapEdge: lastSelectedArea = nil
        }
        if hasDetailSelection { panes.revealDetails(); persistPresentation() }
        panes.reconcile(hasSelection: hasDetailSelection)
        onPresentationChange?()
    }
    func setInspectorExpanded(_ expanded: Bool) {
        if expanded { focusDetails() } else { restoreWorkspace() }
    }
    func hideDetails() { panes.hideDetails(); persistPresentation() }
    func toggleDetails() { panes.toggleDetails(hasSelection: hasDetailSelection); persistPresentation() }
    func toggleNavigator() { panes.toggleNavigator(); persistPresentation() }
    func focusMap() { panes.focusMap() }
    func focusDetails() { panes.focusDetails(hasSelection: hasDetailSelection) }
    func restoreWorkspace() { panes.restore() }
    func showTasks() {
        panes.restore(); panes.preferences.navigatorVisible = true; panes.preferences.navigatorTab = .agents
        persistPresentation()
    }
    func setNavigatorTab(_ tab: WorkspaceNavigatorTab) { panes.preferences.navigatorTab = tab; persistPresentation() }
    func setNavigatorWidth(_ width: Double) {
        guard width.isFinite else { return }
        panes.preferences.navigatorWidth = min(max(200, width), 400); persistPresentation()
    }
    func setDetailWidth(_ width: Double) {
        guard width.isFinite else { return }
        panes.preferences.detailWidth = min(max(340, width), 1600); persistPresentation()
    }
    func persistPresentation() {
        guard let presentationStorage, !presentationWritesBlocked else { return }
        do { try presentationStorage.save(panes.preferences); presentationError = nil }
        catch { presentationError = error.localizedDescription }
    }
    func resetLayout() {
        pendingSave?.cancel(); pendingSave = nil
        panes = WorkspacePaneState()
        state.viewportByScope.removeAll()
        savedLayout = GraphLayout()
        layoutWritesBlocked = false; presentationWritesBlocked = false
        rebuildLayout(); persistLayout(); persistPresentation()
        layoutResetRevision += 1
    }
    func setDetailTab(_ tab: SessionDetailTab, sessionID: String) { state.detailTabBySessionID[sessionID] = tab; onPresentationChange?() }
    func setSelectedFile(_ fileID: String?, sessionID: String) {
        if state.selectedFileBySessionID[sessionID] != fileID {
            state.selectedFileBySessionID[sessionID] = fileID
        }
        onPresentationChange?()
    }
    func setViewport(_ viewport: WorkspaceViewport, scope: CanvasScope) {
        state.viewportByScope[scope] = viewport.normalized
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.persistLayout()
        }
    }

    /// Graphs arrive independently; unrefreshed projects retain their saved coordinates.
    func updateGraph(_ snapshot: ProjectGraphSnapshot) {
        if graphs[snapshot.projectID]?.edges != snapshot.edges { routingDirty = true }
        graphs[snapshot.projectID] = snapshot
        if let focus = lastSelectedArea, focus.projectID == snapshot.projectID,
           focus.areaID != "workspace-only", !snapshot.areas.contains(where: { $0.id == focus.areaID }) { lastSelectedArea = nil }
        switch state.selection {
        case .area(let project, let area) where project == snapshot.projectID && area != "workspace-only":
            if !snapshot.areas.contains(where: { $0.id == area }) { select(.none) }
        case .dependency(let project, let edge) where project == snapshot.projectID:
            if !snapshot.edges.contains(where: { $0.id == edge }) { select(.none) }
        default: break
        }
        rebuildLayout()
    }

    /// Evict indexed structure while retaining saved presentation coordinates.
    func removeGraphSnapshot(projectID: String) {
        guard graphs.removeValue(forKey: projectID) != nil else { return }
        routingDirty = true
        rebuildLayout()
    }

    func arrange(scope: CanvasScope) {
        let input = GraphLayoutInput(snapshots: Array(graphs.values))
        let arranged: GraphLayout
        if case .project(let id) = scope {
            arranged = GraphLayoutEngine.arrangeProject(id, in: input, preserving: savedLayout, reserving: unloadedPlacements)
        } else { arranged = GraphLayoutEngine.layout(input, reserving: unloadedPlacements, arrange: true) }
        let projectIDs = Set(graphs.keys)
        savedLayout.positions = savedLayout.positions.filter { !projectIDs.contains($0.key.projectID) }
            .merging(arranged.positions) { _, new in new }
        rebuildLayout()
    }

    func compactProjects() {
        savedLayout = GraphLayoutEngine.compactProjects(savedLayout)
        rebuildLayout()
        persistLayout()
    }

    func moveNode(_ id: GraphNodeID, to point: GraphPoint) {
        guard graphLayout.positions[id] != nil, point.isFinite,
              abs(point.x) <= 1_000_000_000, abs(point.y) <= 1_000_000_000 else { return }
        graphLayout.positions[id] = point
        savedLayout.positions[id] = point
        connectionRoutes = WorkspaceCanvasModel(layout: graphLayout, graphs: graphs, scope: .allProjects, collapsed: []).routes()
        persistLayout()
    }

    /// A graph that has not arrived (or was evicted) still owns its saved space.
    /// Removed areas in a loaded graph are deliberately excluded and can be pruned.
    private var unloadedPlacements: GraphLayout {
        GraphLayout(positions: savedLayout.positions.filter { graphs[$0.key.projectID] == nil })
    }

    private func rebuildLayout() {
        let previousSaved = savedLayout
        let next = GraphLayoutEngine.layout(GraphLayoutInput(snapshots: Array(graphs.values)),
                                           preserving: savedLayout, reserving: unloadedPlacements)
        let loaded = Set(graphs.keys)
        savedLayout.positions = savedLayout.positions.filter { !loaded.contains($0.key.projectID) }
            .merging(next.positions) { _, new in new }
        let changed = graphLayout != next
        if changed { graphLayout = next }
        if changed || routingDirty {
            connectionRoutes = WorkspaceCanvasModel(layout: next, graphs: graphs, scope: .allProjects, collapsed: []).routes()
            routingDirty = false
        }
        if changed || previousSaved != savedLayout { persistLayout() }
    }

    func persistLayout() {
        pendingSave?.cancel(); pendingSave = nil
        guard let storage, !layoutWritesBlocked else { return }
        do {
            try storage.save(WorkspaceLayoutPreferences(focus: state.canvasScope,
                                                       viewports: state.viewportByScope, layout: savedLayout))
            layoutError = nil
        } catch { layoutError = error.localizedDescription }
    }

    func update(projectIDs: Set<String>, sessions: [SessionRecord]) {
        if self.sessions != sessions { self.sessions = sessions }
        if let focus = lastSelectedArea, !projectIDs.contains(focus.projectID) { lastSelectedArea = nil }
        let previous = state
        var nextState = state
        nextState.reconcile(projectIDs: projectIDs, sessionIDs: Set(sessions.filter { !$0.isArchived }.map(\.id)))
        if nextState != state { state = nextState }
        var nextPanes = panes
        nextPanes.reconcile(hasSelection: hasDetailSelection)
        if nextPanes != panes { panes = nextPanes }
        let removed = Set(graphs.keys).subtracting(projectIDs)
        graphs = graphs.filter { projectIDs.contains($0.key) }
        let oldLayout = savedLayout
        savedLayout.positions = savedLayout.positions.filter { projectIDs.contains($0.key.projectID) }
        if !removed.isEmpty || oldLayout != savedLayout {
            savedLayout = GraphLayoutEngine.compactProjects(savedLayout)
            routingDirty = true; rebuildLayout()
            projectRemovalRevision += 1
        }
        if previous.canvasScope != state.canvasScope || previous.viewportByScope != state.viewportByScope || oldLayout != savedLayout {
            persistLayout()
        }
    }
}
