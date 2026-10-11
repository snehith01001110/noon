import AtlasCore
import Foundation

private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw RuntimeFailure(message) }
}
private func say(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
private func snapshot(_ project: String, count: Int = 3, revision: String = "r1") -> JSONValue {
    .object(["schema_version": .number(1), "project_id": .string(project), "revision": .string(revision), "observed_at": .number(1),
             "head_commit": .string("head"), "coverage": .string("partial"), "supported_scope": .string("Fixture"),
             "diagnostics": .array([]), "file_count": .number(Double(count)),
             "areas": .array((0..<count).map { .object(["id": .string("area\($0)"), "name": .string("Long area \($0)"), "kind": .string("directory"), "file_count": .number(1)]) }),
             "edges": .array((0..<max(0,count-1)).map { .object(["id": .string("edge\($0)"), "source_area_id": .string("area\($0)"), "target_area_id": .string("area\($0+1)"),
                "kind": .string("js_import"), "evidence_count": .number(2), "evidence_sample": .array([])]) })])
}
private func evidencePage(_ key: GraphEvidenceKey, id: String = "one", next: String? = "next", total: Int = 2, revision: String? = nil) -> JSONValue {
    .object(["schema_version": .number(1), "project_id": .string(key.projectID), "revision": .string(revision ?? key.revision), "edge_id": .string(key.edgeID),
             "total_count": .number(Double(total)), "next_cursor": next.map(JSONValue.string) ?? .null,
             "evidence": .array([.object(["id": .string(id), "source_file_id": .string("file:\(key.projectID):YS5qcw"), "target_file_id": .string("file:\(key.projectID):Yi5qcw"),
                "import_specifier": .string("./b.js"), "resolver_kind": .string("fixture"), "source_location": .object(["line": .number(1), "column": .number(1)])])])])
}
private actor EvidenceLoader: InspectionLoading {
    var held: Set<InspectionKey> = []
    var waits: [InspectionKey: CheckedContinuation<Void,Never>] = [:]
    var values: [InspectionKey: JSONValue] = [:]
    var calls: [InspectionKey] = []
    func set(_ key: InspectionKey, _ value: JSONValue) { values[key] = value }
    func hold(_ key: InspectionKey) { held.insert(key) }
    func release(_ key: InspectionKey) { held.remove(key); waits.removeValue(forKey: key)?.resume() }
    func history() -> [InspectionKey] { calls }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        calls.append(key)
        let value = values[key]
        if held.contains(key) { await withCheckedContinuation { waits[key] = $0 } }
        if let value { return value }
        if case .graph(let id) = key { return snapshot(id) }
        throw RuntimeFailure("Unexpected fixture inspection")
    }
}
@MainActor private func drain(_ coordinator: InspectionCoordinator) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while coordinator.queue.inFlightCount > 0 || coordinator.queue.pendingCount > 0 {
        if ContinuousClock.now > deadline { throw RuntimeFailure("Fixture queue stalled") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
@main struct GraphShellFixture {
    @MainActor static func main() async throws {
        let graphs = try ["p", "q"].map { try snapshot($0).decode(ProjectGraphSnapshot.self) }
        let layout = GraphLayoutEngine.layout(GraphLayoutInput(snapshots: graphs))
        let model = WorkspaceCanvasModel(layout: layout, graphs: Dictionary(uniqueKeysWithValues: graphs.map { ($0.projectID,$0) }), scope: .allProjects, collapsed: [])
        let viewport = WorkspaceViewport(x: -40, y: -70, scale: 1)
        let visible = model.visibleNodes(viewport: viewport, size: GraphSize(width: 260, height: 180))
        try check(visible.count < model.nodes.count && visible.contains(GraphNodeID(projectID:"p",areaID:"area0")), "Offscreen controls were not culled")
        var focused = model; focused.scope = .project("q")
        try check(focused.nodes.allSatisfy { $0.projectID == "q" } && focused.routes().keys.allSatisfy { $0.projectID == "q" }, "Scope leaked project geometry")
        focused.collapsed = ["q"]
        try check(focused.nodes.isEmpty && focused.routes().isEmpty && focused.bounds?.size.height == 80, "Collapsed projects retained interactive nodes/edges")
        let selected = GraphNodeID(projectID: "p", areaID: "area0")
        let detailSize = GraphSize(width: 460, height: 700)
        let overview = WorkspaceViewport.fitting(model.bounds, in: detailSize)
        let revealed = model.viewportRevealing(selected, viewport: WorkspaceViewport(x: overview.x, y: overview.y, scale: 0.34), size: detailSize)!
        try check(revealed.scale >= 0.65 && model.visibleNodes(viewport: revealed, size: detailSize).contains(selected), "Opening details hid selected source area at overview zoom")
        try check(model.viewportRevealing(selected, viewport: revealed, size: detailSize) == nil, "Readable selection needlessly moved viewport")
        try check(focused.viewportRevealing(selected, viewport: revealed, size: detailSize) == nil, "Selection reveal escaped scope/collapse")
        try check(model.layout.positions == layout.positions, "Selection framing rearranged source nodes")
        say("PASS inspected area remains readable after overview zoom or pane resize without moving topology")
        // Relationship-first search previously passed an area-only nil into
        // reveal, leaving deep project maps below the card visibility threshold.
        let source = GraphNodeID(projectID: "p", areaID: "area0")
        let target = GraphNodeID(projectID: "p", areaID: "area1")
        let third = GraphNodeID(projectID: "p", areaID: "area2")
        let nearLayout = GraphLayout(positions: [source: GraphPoint(x: 4200, y: -6100),
            target: GraphPoint(x: 4480, y: -6100), third: GraphPoint(x: 4800, y: -6100)])
        let relationshipModel = WorkspaceCanvasModel(layout: nearLayout, graphs: ["p": graphs[0]], scope: .project("p"), collapsed: [])
        let relationship = WorkspaceSelection.dependency(projectID: "p", edgeID: "edge0")
        let distantOverview = WorkspaceViewport(x: -50, y: 60, scale: 0.02)
        guard let firstRelationship = relationshipModel.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) else {
            throw RuntimeFailure("Relationship-first selection left source cards hidden in project-only overview")
        }
        func fullyVisible(_ id: GraphNodeID, in projection: WorkspaceCanvasModel, viewport: WorkspaceViewport, size: GraphSize) -> Bool {
            guard let bounds = projection.layout.nodeBounds(id) else { return false }
            let a = viewport.viewPoint(from: bounds.origin)
            let b = viewport.viewPoint(from: GraphPoint(x: bounds.maxX, y: bounds.maxY))
            return viewport.scale >= 0.65 && a.x >= -0.000001 && a.y >= -0.000001 && b.x <= size.width + 0.000001 && b.y <= size.height + 0.000001
        }
        try check(fullyVisible(source, in: relationshipModel, viewport: firstRelationship, size: detailSize) &&
                  fullyVisible(target, in: relationshipModel, viewport: firstRelationship, size: detailSize), "Readable adjacent relationship endpoints were not both framed")
        try check(relationshipModel.viewportRevealing(relationship, viewport: firstRelationship, size: detailSize) == nil, "Already readable relationship moved the viewpoint")
        let zoomed = relationshipModel.viewportRevealing(relationship, viewport: WorkspaceViewport(x: 4200, y: -6100, scale: 4), size: detailSize)!
        try check(fullyVisible(source, in: relationshipModel, viewport: zoomed, size: detailSize) && fullyVisible(target, in: relationshipModel, viewport: zoomed, size: detailSize), "Zoomed relationship did not fit both readable endpoints")
        let nextRelationship = relationshipModel.viewportRevealing(.dependency(projectID: "p", edgeID: "edge1"), viewport: firstRelationship, size: detailSize)!
        try check(nextRelationship != firstRelationship && fullyVisible(third, in: relationshipModel, viewport: nextRelationship, size: detailSize), "Dependency-to-dependency selection did not reframe its endpoints")
        try check(relationshipModel.layout == nearLayout, "Relationship selection rearranged source nodes")
        say("PASS relationship-first and repeated edge selection reveal readable endpoints while preserving already visible views")

        var farRelationshipModel = relationshipModel
        farRelationshipModel.layout.positions[target] = GraphPoint(x: 4480, y: 8000)
        let farLayout = farRelationshipModel.layout
        let far = farRelationshipModel.viewportRevealing(relationship, viewport: distantOverview, size: detailSize)!
        try check(fullyVisible(source, in: farRelationshipModel, viewport: far, size: detailSize), "Distant endpoints hid source by fitting below readable zoom")
        let narrowSize = GraphSize(width: 180, height: 160)
        let narrow = farRelationshipModel.viewportRevealing(relationship, viewport: far, size: narrowSize)!
        try check(fullyVisible(source, in: farRelationshipModel, viewport: narrow, size: narrowSize), "Pane resize hid selected relationship source")
        let followedTarget = farRelationshipModel.viewportRevealing(.area(projectID: "p", areaID: "area1"), viewport: narrow, size: narrowSize)!
        try check(fullyVisible(target, in: farRelationshipModel, viewport: followedTarget, size: narrowSize) && farRelationshipModel.layout == farLayout, "Explicit distant endpoint navigation lost readable area or placement")
        say("PASS distant relationship and narrow pane retain readable source with explicit target navigation")

        for selection in [WorkspaceSelection.none, .session("owned-running"), .declaredRelationship("future"),
                          .dependency(projectID: "missing", edgeID: "edge0"), .dependency(projectID: "p", edgeID: "gone")] {
            try check(relationshipModel.viewportRevealing(selection, viewport: distantOverview, size: detailSize) == nil, "Invalid/non-source selection fabricated framing")
        }
        try check(relationshipModel.viewportRevealing(relationship, viewport: distantOverview, size: GraphSize(width: 0, height: 700)) == nil, "Unusable view accepted relationship framing")
        var excluded = relationshipModel
        excluded.scope = .project("q")
        try check(excluded.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) == nil, "Relationship framing escaped project scope")
        excluded = relationshipModel; excluded.collapsed = ["p"]
        try check(excluded.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) == nil && excluded.collapsed == ["p"], "Pure reveal changed collapsed project state")
        excluded = relationshipModel; excluded.categories = []
        try check(excluded.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) == nil && excluded.categories.isEmpty, "Framing enabled a hidden relationship type")
        excluded = relationshipModel; excluded.relationshipFocus = GraphNodeID(projectID: "q", areaID: "area0")
        try check(excluded.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) == nil, "Framing bypassed relationship focus")
        excluded = relationshipModel; excluded.layout.positions.removeValue(forKey: target)
        try check(excluded.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) == nil, "Missing endpoint fabricated a relationship")
        excluded = relationshipModel; excluded.layout.positions[target] = GraphPoint(x: .infinity, y: 0)
        try check(excluded.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) == nil, "Nonfinite endpoint produced a saved viewport")
        excluded = relationshipModel
        if case .object(var fields) = snapshot("p") {
            fields["areas"] = .array([.object(["id": .string("area0"), "name": .string("Source"), "kind": .string("directory"), "file_count": .number(1)])])
            excluded.graphs["p"] = try JSONValue.object(fields).decode(ProjectGraphSnapshot.self)
        }
        try check(excluded.viewportRevealing(relationship, viewport: distantOverview, size: detailSize) == nil, "Stale layout invented a missing graph area")
        var selfModel = relationshipModel
        if case .object(var fields) = snapshot("p") {
            fields["edges"] = .array([.object(["id": .string("self"), "source_area_id": .string("area0"), "target_area_id": .string("area0"), "kind": .string("js_import"), "evidence_count": .number(1), "evidence_sample": .array([])])])
            selfModel.graphs["p"] = try JSONValue.object(fields).decode(ProjectGraphSnapshot.self)
        }
        let selfView = selfModel.viewportRevealing(.dependency(projectID: "p", edgeID: "self"), viewport: distantOverview, size: detailSize)!
        try check(fullyVisible(source, in: selfModel, viewport: selfView, size: detailSize) && selfModel.layout == nearLayout, "Self relationship lost readable source or placement")
        say("PASS relationship reveal respects invalid selections, missing endpoints, scope, collapse, type and focus filters")
        var withAgents = model
        withAgents.agentProjectIDs = ["p", "q"]
        let cards = withAgents.agentCardBounds
        try check(cards.count == 2 && withAgents.layout.positions == model.layout.positions, "Agent cards moved source topology")
        for card in cards.values {
            for group in model.projectIDs.compactMap(model.groupBounds) {
                try check(!(card.minX < group.maxX && card.maxX > group.minX && card.minY < group.maxY && card.maxY > group.minY), "Agent card overlaps source group")
            }
            try check(withAgents.bounds!.maxX >= card.maxX && withAgents.bounds!.maxY >= card.maxY, "Fit excludes agent card")
        }
        withAgents.collapsed = ["p", "q"]
        try check(withAgents.agentCardBounds.count == 2, "Collapsed project lost workspace card")
        withAgents.scope = .project("p")
        try check(Set(withAgents.agentCardBounds.keys) == ["p"], "Agent card escaped project scope")
        say("PASS agent card geometry preserves source topology, avoids groups and participates in scope/fit")
        let smallGraphs = try ["a", "b"].map { try snapshot($0, count: 1).decode(ProjectGraphSnapshot.self) }
        let closeLayout = GraphLayout(positions: [GraphNodeID(projectID: "a", areaID: "area0"): GraphPoint(x: 0, y: 0),
            GraphNodeID(projectID: "b", areaID: "area0"): GraphPoint(x: 0, y: 174)])
        let closeModel = WorkspaceCanvasModel(layout: closeLayout,
            graphs: Dictionary(uniqueKeysWithValues: smallGraphs.map { ($0.projectID, $0) }), scope: .allProjects,
            collapsed: [], agentProjectIDs: ["a", "b"])
        let closeCards = closeModel.agentCardBounds
        try check(closeCards["a"]!.minX == closeCards["b"]!.minX, "Taller cards cascaded horizontally and forced overview zoom")
        try check(closeCards["b"]!.minY >= closeCards["a"]!.maxY + 16, "Adjacent activity cards overlap")
        try check(closeModel.layout.positions == closeLayout.positions, "Activity lane changed source positions")
        say("PASS tall activity cards share a bounded vertical lane without source movement or overlap")
        let emptyGraph = try snapshot("empty", count:0).decode(ProjectGraphSnapshot.self)
        let emptyModel = WorkspaceCanvasModel(layout:GraphLayout(),graphs:["empty":emptyGraph],scope:.allProjects,collapsed:[])
        try check(emptyModel.bounds != nil && emptyModel.nodes.isEmpty && emptyModel.routes().isEmpty, "Empty repository lost its project group")
        say("PASS scoped culling, collapsed/empty bounds and project-namespaced nodes")
        let routes = model.routes(), key = CanvasEdgeID(projectID:"p",edgeID:"edge0")
        let segment = routes[key]!, world = GraphPoint(x:(segment[0].x+segment[1].x)/2,y:segment[0].y)
        for scale in [0.4, 1.0, 3.0] {
            let v = WorkspaceViewport(x:-20,y:30,scale:scale), p = v.viewPoint(from:world)
            try check(WorkspaceCanvasModel.hitEdge(at:p,routes:routes,viewport:v) == key, "Evidence hit did not follow rendered transform")
            try check(WorkspaceCanvasModel.hitEdge(at:GraphPoint(x:p.x,y:p.y+9),routes:[key:segment],viewport:v) == nil, "Edge tolerance changed with zoom")
        }
        try check(model.neighbors(of:GraphNodeID(projectID:"p",areaID:"area1")) == Set((0..<3).map { GraphNodeID(projectID:"p",areaID:"area\($0)") }), "Neighbor highlighting lost directed adjacency")
        say("PASS evidence hit testing at three zoom scales and selected neighbors")
        let workspace = WorkspaceModel()
        workspace.update(projectIDs:["p","q"], sessions:[])
        for graph in graphs { workspace.updateGraph(graph) }
        let saved = workspace.graphLayout
        workspace.select(.dependency(projectID:"p",edgeID:"edge0")); workspace.focus(.project("q"))
        workspace.setInspectorExpanded(true)
        workspace.update(projectIDs:["p","q"],sessions:[])
        try check(workspace.inspectorExpanded, "Authoritative snapshots reset graph inspector expansion")
        workspace.select(.area(projectID:"p", areaID:"area0"))
        try check(workspace.inspectorExpanded, "Selecting an area unexpectedly collapsed expanded details")
        workspace.select(.dependency(projectID:"p", edgeID:"edge0"))
        try check(workspace.inspectorExpanded, "Following a relationship unexpectedly collapsed expanded details")
        workspace.hideDetails()
        try check(!workspace.inspectorExpanded, "Closing details retained an empty expanded inspector")
        try check(workspace.graphLayout == saved && workspace.state.selection == .dependency(projectID:"p",edgeID:"edge0") && !workspace.detailsVisible && workspace.state.canvasScope == .project("q"), "Hiding details changed selected identity or saved geometry")
        say("PASS graph detail/focus/hide leave layout and runtime ownership independent")
        let logicalID = GraphNodeID(projectID: "p", areaID: "area0")
        workspace.moveNode(logicalID, to: GraphPoint(x: 333, y: 222))
        var renamed = snapshot("p", revision: "renamed")
        if case .object(var fields) = renamed, case .array(var areas) = fields["areas"], case .object(var first) = areas[0] {
            first["name"] = .string("Renamed logical area"); first["kind"] = .string("logical")
            areas[0] = .object(first); fields["areas"] = .array(areas); renamed = .object(fields)
        }
        workspace.updateGraph(try renamed.decode(ProjectGraphSnapshot.self))
        try check(workspace.graphLayout.positions[logicalID] == GraphPoint(x: 333, y: 222), "Renaming logical area changed saved placement")
        say("PASS logical rename retains identity and custom placement")
        let stressGraphs = try (0..<6).map { try snapshot("stress\($0)", count:1000).decode(ProjectGraphSnapshot.self) }
        let stressLayout = GraphLayoutEngine.layout(GraphLayoutInput(snapshots:stressGraphs))
        let stress = WorkspaceCanvasModel(layout:stressLayout,graphs:Dictionary(uniqueKeysWithValues:stressGraphs.map { ($0.projectID,$0) }),scope:.allProjects,collapsed:[])
        let start = ContinuousClock.now
        let stressVisible = stress.visibleNodes(viewport:WorkspaceViewport(),size:GraphSize(width:1120,height:720))
        let stressRoutes = stress.routes()
        try check(stressVisible.count < 100 && stressRoutes.count == 5994, "Stress rendering failed to cull controls or retain relationships")
        say("PASS 6000-node/5994-edge render projection; \(stressVisible.count) visible controls; projection \(start.duration(to:.now))")
        try overviewHeaderFixtures()
        try routingFixtures()
        try await evidenceFixtures()
        try await RefreshPublicationFixtures.run()
        say("G09/G10-F: 18 graph shell fixtures plus refresh publication regression passed")
    }
    @MainActor static func overviewHeaderFixtures() throws {
        let graphs = try (0..<12).map { try snapshot(String(format: "overview%02d", $0), count: 1).decode(ProjectGraphSnapshot.self) }
        let positions = Dictionary(uniqueKeysWithValues: graphs.enumerated().map { i, graph in
            (GraphNodeID(projectID: graph.projectID, areaID: "area0"), GraphPoint(x: 0, y: Double(i) * 174))
        })
        let model = WorkspaceCanvasModel(layout: GraphLayout(positions: positions),
            graphs: Dictionary(uniqueKeysWithValues: graphs.map { ($0.projectID, $0) }), scope: .allProjects, collapsed: [])
        let viewport = WorkspaceViewport(x: -2000, y: -3000, scale: 0.02)
        let size = GraphSize(width: 1000, height: 720)
        let headers = model.overviewHeaders(viewport: viewport, size: size)
        func validate(_ result: CanvasProjectHeaders, size: GraphSize) throws {
            let rectangles = Array(result.frames.values) + (result.overflowFrame.map { [$0] } ?? [])
            for (i, a) in rectangles.enumerated() {
                try check(a.origin.isFinite && a.size.isUsable && a.minX >= 8 && a.minY >= 8 && a.maxX <= size.width - 8 && a.maxY <= size.height - 8, "Overview header left usable canvas bounds")
                for b in rectangles.dropFirst(i + 1) {
                    try check(!a.intersects(b), "Zoomed-out project headers overlap in screen space")
                }
            }
            try check(Set(result.frames.keys).intersection(result.overflow).isEmpty, "Overflow duplicates a displayed project")
        }
        try validate(headers, size: size)
        try check(headers.frames.count == 12 && headers.overflow.isEmpty && headers.frames.values.allSatisfy { $0.size.width >= 280 }, "Clustered overview lost readable project labels")
        let order = headers.frames.sorted { $0.value.minY < $1.value.minY }.map(\.key)
        try check(order == graphs.map(\.projectID), "Overview annotations changed relative project order")
        var reordered = model
        reordered.graphs = Dictionary(uniqueKeysWithValues: graphs.reversed().map { ($0.projectID, $0) })
        try check(reordered.overviewHeaders(viewport: viewport, size: size) == headers, "Dictionary insertion order shifted overview labels")
        try check(model.layout.positions == positions && model.routes() == reordered.routes() && viewport == WorkspaceViewport(x: -2000, y: -3000, scale: 0.02), "Overview label packing changed saved topology or viewpoint")
        say("PASS zoomed-out clustered project headers separate readable labels without changing topology or viewport")

        let narrowSize = GraphSize(width: 180, height: 180)
        let narrow = model.overviewHeaders(viewport: viewport, size: narrowSize)
        try validate(narrow, size: narrowSize)
        try check(narrow.overflowFrame != nil && !narrow.overflow.isEmpty && Set(narrow.frames.keys).union(narrow.overflow) == Set(model.projectIDs), "Constrained canvas silently lost overflow project controls")
        var scoped = model; scoped.scope = .project("overview03"); scoped.collapsed = ["overview03"]
        let scopedHeaders = scoped.overviewHeaders(viewport: viewport, size: size)
        try check(Set(scopedHeaders.frames.keys) == ["overview03"] && scopedHeaders.overflow.isEmpty && scoped.collapsed == ["overview03"], "Overview escaped project scope or expanded a collapsed group")
        scoped = model; scoped.graphs["empty"] = try snapshot("empty", count: 0).decode(ProjectGraphSnapshot.self)
        try check(scoped.overviewHeaders(viewport: viewport, size: size).frames["empty"] != nil, "Empty repository lost its overview controls")
        try check(model.overviewHeaders(viewport: WorkspaceViewport(x: 1e7, y: 1e7, scale: 0.02), size: size).frames.isEmpty, "Offscreen project got fabricated overview controls")
        for invalid in [WorkspaceViewport(x: .infinity, y: 0, scale: 0.02), WorkspaceViewport(x: 0, y: .nan, scale: 0.02), WorkspaceViewport(x: 0, y: 0, scale: .nan), WorkspaceViewport(x: 0, y: 0, scale: -1), WorkspaceViewport(x: 0, y: 0, scale: 0.4)] {
            try check(model.overviewHeaders(viewport: invalid, size: size) == CanvasProjectHeaders(), "Invalid/readable viewport produced low-zoom annotations")
        }
        for invalid in [GraphSize(width: 0, height: 720), GraphSize(width: .nan, height: 720), GraphSize(width: 1000, height: .infinity)] {
            try check(model.overviewHeaders(viewport: viewport, size: invalid) == CanvasProjectHeaders(), "Unusable size produced overview annotations")
        }
        try validate(model.overviewHeaders(viewport: viewport, size: GraphSize(width: 1000, height: Double.greatestFiniteMagnitude)), size: GraphSize(width: 1000, height: Double.greatestFiniteMagnitude))
        try check(model.overviewHeaders(viewport: WorkspaceViewport(x: viewport.x, y: viewport.y, scale: 1), size: size) == CanvasProjectHeaders(), "Readable zoom rendering was replaced by overview annotations")
        say("PASS overview headers retain scoped collapsed empty groups and explicit constrained overflow with invalid geometry boundaries")
    }
    @MainActor static func routingFixtures() throws {
        let a = GraphNodeID(projectID:"p",areaID:"a"), b = GraphNodeID(projectID:"p",areaID:"b"), block = GraphNodeID(projectID:"p",areaID:"block")
        let layout = GraphLayout(positions:[a:GraphPoint(x:0,y:0),b:GraphPoint(x:600,y:0),block:GraphPoint(x:300,y:0)])
        var router = CanvasConnectionRouter(layout:layout)
        let route = router.route(GraphConnection(source:a,target:b))!
        let obstacle = layout.nodeBounds(block)!
        for (p,q) in zip(route,route.dropFirst()) {
            try check(p.x == q.x || p.y == q.y, "Route contains a diagonal")
            if p.y == q.y { try check(!(p.y > obstacle.minY && p.y < obstacle.maxY && max(p.x,q.x) > obstacle.minX && min(p.x,q.x) < obstacle.maxX), "Route crosses an unrelated source area") }
            else { try check(!(p.x > obstacle.minX && p.x < obstacle.maxX && max(p.y,q.y) > obstacle.minY && min(p.y,q.y) < obstacle.maxY), "Route crosses an unrelated source area") }
        }
        var again = CanvasConnectionRouter(layout:layout)
        try check(again.route(GraphConnection(source:a,target:b)) == route, "Obstacle route is nondeterministic")
        say("PASS deterministic orthogonal blocker detour")
        let backward = router.route(GraphConnection(source:b,target:a))!
        try check(backward.first!.x == 800 && backward.last!.x == 0 && backward.allSatisfy(\.isFinite), "Cycle/backward connection lost source-target direction")
        try check(router.route(GraphConnection(source:a,target:a)) == nil && router.route(GraphConnection(source:a,target:GraphNodeID(projectID:"p",areaID:"gone"))) == nil, "Self/dangling connection drawn")
        say("PASS backward/cycle routing and retained self/dangling boundaries")
        var limited = CanvasConnectionRouter(layout:layout,searchBudget:0)
        try check(limited.route(GraphConnection(source:a,target:b)) != nil, "Bounded router lost a simple outer detour")
        var overlapped = CanvasConnectionRouter(layout:GraphLayout(positions:[a:GraphPoint(x:0,y:0),b:GraphPoint(x:100,y:0)]))
        try check(overlapped.route(GraphConnection(source:a,target:b)) == nil, "Manual overlap emitted a misleading route")

        let top = GraphNodeID(projectID:"p",areaID:"top"), bottom = GraphNodeID(projectID:"p",areaID:"bottom")
        var mazePositions = layout.positions;mazePositions[top] = GraphPoint(x:201,y:-100);mazePositions[bottom] = GraphPoint(x:201,y:100)
        var exhausted = CanvasConnectionRouter(layout:GraphLayout(positions:mazePositions),searchBudget:1)
        var searching = CanvasConnectionRouter(layout:GraphLayout(positions:mazePositions),searchBudget:4096)
        try check(exhausted.route(GraphConnection(source:a,target:b)) != nil, "Interior row-gutter route unnecessarily consumed visibility search")
        try check(searching.route(GraphConnection(source:a,target:b)) != nil, "Bounded visibility grid failed a route around multiple blockers")
        say("PASS bounded search and honest manually overlapping fallback")
        var denseRaw = snapshot("dense",count:36)
        if case .object(var fields) = denseRaw {
            fields["edges"] = .array((0..<180).map { i in .object(["id":.string("dense-\(i)"),"source_area_id":.string("area\(i/5)"),"target_area_id":.string("area\((i/5+i%5+1)%36)"),"kind":.string("import"),"evidence_count":.number(1),"evidence_sample":.array([])]) });denseRaw = .object(fields)
        }
        let dense = try denseRaw.decode(ProjectGraphSnapshot.self), denseLayout = GraphLayoutEngine.layout(GraphLayoutInput(snapshots:[dense]))
        let timer = ContinuousClock.now
        let denseRoutes = WorkspaceCanvasModel(layout:denseLayout,graphs:["dense":dense],scope:.allProjects,collapsed:[]).routes()
        try check(denseRoutes.count == 180 && denseRoutes.values.flatMap { $0 }.allSatisfy(\.isFinite), "Dense cycles exceeded routing bounds or lost simple outer routes")
        say("Dense 36-node/180-cycle routing: \(timer.duration(to:.now))")

        let one = CanvasEdgeID(projectID:"p",edgeID:"one"), two = CanvasEdgeID(projectID:"p",edgeID:"two")
        let shared = [one:route,two:route]
        for scale in [0.4,1,3] {
            let viewport = WorkspaceViewport(x:-20,y:10,scale:scale)
            let point = viewport.viewPoint(from:GraphPoint(x:(route[0].x+route[1].x)/2,y:route[0].y))
            try check(WorkspaceCanvasModel.hitEdges(at:point,routes:shared,viewport:viewport) == [one,two], "Shared connection click silently selected only one edge")
        }
        say("PASS ambiguous shared paths return all real identities under zoom")
        var raw = snapshot("p",count:3)
        if case .object(var fields) = raw {
            fields["edges"] = .array([("module","import"),("types","type_import"),("resource","css_asset"),("future","future_kind")].map { id,kind in
                .object(["id":.string(id),"source_area_id":.string("area0"),"target_area_id":.string("area1"),"kind":.string(kind),"evidence_count":.number(2),"evidence_sample":.array([])])
            });raw = .object(fields)
        }
        let graph = try raw.decode(ProjectGraphSnapshot.self)
        let workspace = WorkspaceModel();workspace.update(projectIDs:["p"],sessions:[]);workspace.updateGraph(graph)
        let positions = workspace.graphLayout.positions, paths = workspace.connectionRoutes
        workspace.relationshipCategories = [.types]
        let model = WorkspaceCanvasModel(layout:workspace.graphLayout,graphs:["p":graph],scope:.allProjects,collapsed:[],categories:[.types])
        let filtered = model.filteredRoutes(paths)
        try check(filtered.count == 1 && filtered[CanvasEdgeID(projectID:"p",edgeID:"types")] == paths[CanvasEdgeID(projectID:"p",edgeID:"types")], "Filter shifted or leaked type geometry")
        try check(workspace.graphLayout.positions == positions && graph.edges.last!.category == .other && graph.edges.last!.typeLabel.contains("future_kind"), "Filter changed topology or discarded an unknown kind")
        try check(Set(paths.values).count == paths.count, "Parallel kinds have identical ports")
        say("PASS typed/unknown filtering with stable separated ports and source coordinates")
        var screenshotRaw = snapshot("arrows", count: 7)
        let pairs = [(0,1),(0,5),(0,6),(2,5),(2,6),(3,5),(3,6),(4,5),(4,6),(5,6)]
        if case .object(var fields) = screenshotRaw {
            fields["edges"] = .array(pairs.enumerated().map { i, pair in
                .object(["id":.string("arrow-\(i)"),"source_area_id":.string("area\(pair.0)"),"target_area_id":.string("area\(pair.1)"),"kind":.string("js_import"),"evidence_count":.number(1),"evidence_sample":.array([])])
            }); screenshotRaw = .object(fields)
        }
        let screenshotGraph = try screenshotRaw.decode(ProjectGraphSnapshot.self)
        let coordinates = [(0.0,0.0),(280,0),(560,0),(560,108),(560,216),(840,0),(1120,0)]
        let screenshotLayout = GraphLayout(positions: Dictionary(uniqueKeysWithValues: coordinates.enumerated().map { i, p in
            (GraphNodeID(projectID:"arrows",areaID:"area\(i)"),GraphPoint(x:p.0,y:p.1))
        }))
        let screenshotModel = WorkspaceCanvasModel(layout:screenshotLayout,graphs:["arrows":screenshotGraph],scope:.allProjects,collapsed:[])
        let screenshotRoutes = screenshotModel.routes(), group = screenshotModel.groupBounds("arrows")!
        try check(screenshotRoutes.count == pairs.count && screenshotRoutes.values.flatMap { $0 }.allSatisfy { group.contains($0) && $0.y >= -12 }, "Screenshot reproduction routes escaped the project or crossed its title")
        let entrances = pairs.enumerated().filter { $0.element.1 == 5 }.map { screenshotRoutes[CanvasEdgeID(projectID:"arrows",edgeID:"arrow-\($0.offset)")]!.last!.y }
        try check(entrances == entrances.sorted() && Set(entrances).count == entrances.count, "Shared target ports do not follow source position")
        var scopedScreenshot = screenshotModel;scopedScreenshot.relationshipFocus = GraphNodeID(projectID:"arrows",areaID:"area0")
        try check(scopedScreenshot.routes() == scopedScreenshot.filteredRoutes(screenshotRoutes), "Focus filtering moved surviving lanes")
        try check(screenshotLayout.positions == screenshotModel.layout.positions, "Routing moved source areas")
        say("PASS screenshot reproduction stays in project gutters with ordered entrances and stable focused routes")
        workspace.relationshipsAtSelectedAreaOnly = true;workspace.select(.area(projectID:"p",areaID:"area0"))
        let focus = workspace.relationshipFocus;workspace.select(.dependency(projectID:"p",edgeID:"types"))
        try check(workspace.relationshipFocus == focus && workspace.showsRelationship(graph.edges[1],projectID:"p"), "Following evidence lost the selected-area filter")
        workspace.relationshipCategories = Set(GraphRelationshipCategory.allCases)
        workspace.relationshipsAtSelectedAreaOnly = false
        try check(workspace.connectionRoutes == paths && graph.edges.allSatisfy { workspace.showsRelationship($0,projectID:"p") }, "Restoring filters rerouted or lost connections")
        say("PASS selected-area focus survives evidence selection and filter restoration")
    }
    @MainActor static func evidenceFixtures() async throws {
        let loader = EvidenceLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace:workspace,reviews:reviews,loader:loader)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        workspace.update(projectIDs:["p","q"],sessions:[]); coordinator.update(projectIDs:["p","q"],sessions:[])
        try await drain(coordinator)
        let first = GraphEvidenceKey(projectID:"p",revision:"r1",edgeID:"edge0",cursor:nil)
        let second = GraphEvidenceKey(projectID:"p",revision:"r1",edgeID:"edge0",cursor:"next")
        await loader.set(.evidence(first),evidencePage(first))
        await loader.set(.evidence(second),evidencePage(second,id:"two",next:nil))
        workspace.select(.dependency(projectID:"p",edgeID:"edge0")); try await drain(coordinator)
        try check(coordinator.evidence?.records.count == 1 && coordinator.evidence?.nextCursor == "next", "Evidence preloaded beyond requested preview")
        for _ in 0..<100 { coordinator.syncSelection() }
        try await drain(coordinator)
        let calls = await loader.history()
        try check(calls.filter { $0 == .evidence(first) }.count == 1, "Redraw repeated evidence requests")
        coordinator.loadMoreEvidence(); try await drain(coordinator)
        try check(coordinator.evidence?.records.count == 2 && coordinator.evidence?.nextCursor == nil && coordinator.queue.maximumObservedInFlight <= 2, "Shared evidence pagination/cap failed")
        say("PASS selected evidence shares admission, coalesces and paginates on demand")
        workspace.select(.none)
        let held = GraphEvidenceKey(projectID:"p",revision:"r1",edgeID:"edge1",cursor:nil)
        await loader.set(.evidence(held),evidencePage(held,next:nil,total:1)); await loader.hold(.evidence(held))
        workspace.select(.dependency(projectID:"p",edgeID:"edge1"))
        while !(await loader.history()).contains(.evidence(held)) { await Task.yield() }
        workspace.select(.dependency(projectID:"q",edgeID:"edge0"))
        let other = GraphEvidenceKey(projectID:"q",revision:"r1",edgeID:"edge0",cursor:nil)
        await loader.release(.evidence(held)); try await drain(coordinator)
        try check(coordinator.evidence?.projectID == "q" && coordinator.evidence?.records.isEmpty == true, "Late selected edge evidence overwrote another project")
        workspace.select(.none); await loader.set(.evidence(other),evidencePage(other,next:nil,total:1,revision:"forged"))
        workspace.select(.dependency(projectID:"q",edgeID:"edge0")); try await drain(coordinator)
        try check(coordinator.evidence?.error != nil && coordinator.evidence?.records.isEmpty == true, "Forged evidence revision was accepted")
        say("PASS late edge selection and forged revisions cannot replace another preview")
        workspace.select(.none)
        await loader.set(.evidence(first),evidencePage(first))
        await loader.set(.evidence(second),evidencePage(second,id:"two",next:"next"))
        workspace.select(.dependency(projectID:"p",edgeID:"edge0")); try await drain(coordinator)
        coordinator.loadMoreEvidence(); try await drain(coordinator)
        try check(coordinator.evidence?.error != nil && coordinator.evidence?.records.count == 1, "Repeated evidence cursor lost last successful data")
        coordinator.shutdown()
        say("PASS repeated evidence cursor fails visibly while retaining successful preview")
    }
}
