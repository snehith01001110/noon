import AtlasCore
import SwiftUI

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var state = WorkspaceState()
    @Published private(set) var sessions: [SessionRecord] = []
    @Published private(set) var graphLayout = GraphLayout()
    @Published private(set) var layoutError: String?
    @Published private(set) var inspectorExpanded = false
    @Published private(set) var connectionRoutes: [CanvasEdgeID: [GraphPoint]] = [:]
    private var routingDirty = true
    @Published var relationshipCategories = Set(GraphRelationshipCategory.allCases)
    @Published var relationshipsAtSelectedAreaOnly = false
    @Published private var lastSelectedArea: GraphNodeID?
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
    private var savedLayout = GraphLayout()
    private var graphs: [String: ProjectGraphSnapshot] = [:]
    private var pendingSave: Task<Void, Never>?
    var onPresentationChange: (() -> Void)?

    func configureLayoutStorage(dataDirectory: URL) {
        let storage = WorkspaceLayoutStorage(dataDirectory: dataDirectory)
        self.storage = storage
        do {
            let preferences = try storage.load()
            state = preferences.restoring(into: state)
            savedLayout = preferences.layout
        } catch {
            // Invalid presentation preferences never reach runtime or session storage.
            layoutError = error.localizedDescription
        }
    }

    var selectedSession: SessionRecord? { WorkspaceQueries.selectedSession(state.selection, in: sessions) }
    var dockSessions: [SessionRecord] { WorkspaceQueries.dockSessions(in: sessions) }
    var historySessions: [SessionRecord] { WorkspaceQueries.historySessions(in: sessions) }

    func focus(_ scope: CanvasScope) { state.canvasScope = scope; persistLayout(); onPresentationChange?() }
    func select(_ selection: WorkspaceSelection) {
        state.selection = selection
        if case .area(let project, let area) = selection { lastSelectedArea = GraphNodeID(projectID: project, areaID: area) }
        if selection == .none { inspectorExpanded = false }
        onPresentationChange?()
    }
    func setInspectorExpanded(_ expanded: Bool) { inspectorExpanded = expanded }
    func closeInspector() { select(.none) }
    func setDetailTab(_ tab: SessionDetailTab, sessionID: String) { state.detailTabBySessionID[sessionID] = tab; onPresentationChange?() }
    func setSelectedFile(_ fileID: String?, sessionID: String) { state.selectedFileBySessionID[sessionID] = fileID; onPresentationChange?() }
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
        if let focus = lastSelectedArea, focus.projectID == snapshot.projectID, !snapshot.areas.contains(where: { $0.id == focus.areaID }) { lastSelectedArea = nil }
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
            arranged = GraphLayoutEngine.arrangeProject(id, in: input, preserving: savedLayout)
        } else { arranged = GraphLayoutEngine.layout(input, arrange: true) }
        let projectIDs = Set(graphs.keys)
        savedLayout.positions = savedLayout.positions.filter { !projectIDs.contains($0.key.projectID) }
            .merging(arranged.positions) { _, new in new }
        rebuildLayout()
    }

    func moveNode(_ id: GraphNodeID, to point: GraphPoint) {
        guard graphLayout.positions[id] != nil, point.isFinite,
              abs(point.x) <= 1_000_000_000, abs(point.y) <= 1_000_000_000 else { return }
        graphLayout.positions[id] = point
        savedLayout.positions[id] = point
        connectionRoutes = WorkspaceCanvasModel(layout: graphLayout, graphs: graphs, scope: .allProjects, collapsed: []).routes()
        persistLayout()
    }

    private func rebuildLayout() {
        let previousSaved = savedLayout
        let next = GraphLayoutEngine.layout(GraphLayoutInput(snapshots: Array(graphs.values)), preserving: savedLayout)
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
        guard let storage else { return }
        do {
            try storage.save(WorkspaceLayoutPreferences(focus: state.canvasScope,
                                                       viewports: state.viewportByScope, layout: savedLayout))
            layoutError = nil
        } catch { layoutError = error.localizedDescription }
    }

    func update(projectIDs: Set<String>, sessions: [SessionRecord]) {
        self.sessions = sessions
        if let focus = lastSelectedArea, !projectIDs.contains(focus.projectID) { lastSelectedArea = nil }
        let previous = state
        state.reconcile(projectIDs: projectIDs, sessionIDs: Set(sessions.map(\.id)))
        if state.selection == .none { inspectorExpanded = false }
        let removed = Set(graphs.keys).subtracting(projectIDs)
        graphs = graphs.filter { projectIDs.contains($0.key) }
        let oldLayout = savedLayout
        savedLayout.positions = savedLayout.positions.filter { projectIDs.contains($0.key.projectID) }
        if !removed.isEmpty { routingDirty = true; rebuildLayout() }
        if previous.canvasScope != state.canvasScope || previous.viewportByScope != state.viewportByScope || oldLayout != savedLayout {
            persistLayout()
        }
    }
}
