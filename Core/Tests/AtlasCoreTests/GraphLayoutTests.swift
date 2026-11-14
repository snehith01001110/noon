import Foundation
import Testing
@testable import AtlasCore

private func node(_ area: String, _ project: String = "p") -> GraphNodeID { GraphNodeID(projectID: project, areaID: area) }
private func edge(_ a: GraphNodeID, _ b: GraphNodeID) -> GraphConnection { GraphConnection(source: a, target: b) }

private func verifyNonoverlap(_ layout: GraphLayout) {
    struct Cell: Hashable { let x: Int; let y: Int }
    var buckets: [Cell: [GraphRect]] = [:]
    for id in layout.positions.keys.sorted() {
        let rect = layout.nodeBounds(id)!
        #expect(rect.origin.isFinite && rect.size.isUsable)
        let xs = Int(floor(rect.minX / 200))...Int(floor(rect.maxX / 200))
        let ys = Int(floor(rect.minY / 76))...Int(floor(rect.maxY / 76))
        for x in xs {
            for y in ys {
                let cell = Cell(x: x, y: y)
                #expect(!buckets[cell, default: []].contains { $0.intersects(rect) })
                buckets[cell, default: []].append(rect)
            }
        }
    }
}

@Test func layoutEmptyDuplicateAndDanglingIdentities() {
    #expect(GraphLayoutEngine.layout(GraphLayoutInput(nodes: [], connections: [])).bounds() == nil)
    let a = node("a"), b = node("b", "q")
    let input = GraphLayoutInput(nodes: [a, b, a], connections: [edge(a, node("missing")), edge(a, b), edge(a, a)])
    let result = GraphLayoutEngine.layout(input)
    #expect(result.positions.count == 2)
    verifyNonoverlap(result)
}

@Test func layoutRanksCyclesAndPacksDisconnectedProjectsDeterministically() throws {
    let a = node("a"), b = node("b"), c = node("c"), d = node("d"), lone = node("lone")
    let other = node("a", "q")
    let input = GraphLayoutInput(nodes: [other, lone, d, c, b, a],
                                connections: [edge(a, b), edge(b, a), edge(b, c), edge(c, d), edge(a, a)])
    let layout = GraphLayoutEngine.layout(input)
    #expect(layout.positions[a]!.x == layout.positions[b]!.x)
    #expect(layout.positions[c]!.x > layout.positions[b]!.x)
    #expect(layout.positions[d]!.x > layout.positions[c]!.x)
    #expect(!layout.projectBounds("p")!.intersects(layout.projectBounds("q")!))
    #expect(GraphLayoutEngine.layout(GraphLayoutInput(nodes: input.nodes.reversed(), connections: input.connections.reversed())) == layout)
    verifyNonoverlap(layout)
}

@Test func layoutRandomizedCycleFixturesStayStableAndDisjoint() {
    var seed: UInt64 = 381
    func next(_ limit: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1
        return Int((seed >> 32) % UInt64(limit))
    }
    for _ in 0..<30 {
        let nodes = (0..<80).map { node(String($0), $0 < 40 ? "p" : "q") }
        let edges = (0..<180).map { _ in edge(nodes[next(80)], nodes[next(80)]) }
        let input = GraphLayoutInput(nodes: nodes, connections: edges)
        let layout = GraphLayoutEngine.layout(input)
        #expect(layout == GraphLayoutEngine.layout(GraphLayoutInput(nodes: nodes.reversed(), connections: edges.reversed())))
        verifyNonoverlap(layout)
    }
}

@Test func layoutRefreshRetainsManualPlacementAndAddsNodesWithoutOverlap() {
    let a = node("a"), b = node("b"), removed = node("removed")
    let saved = GraphLayout(positions: [a: GraphPoint(x: -200, y: 500), b: GraphPoint(x: 900, y: -300), removed: GraphPoint(x: 0, y: 0)])
    let new = (0..<100).map { node("new-\($0)") }
    let input = GraphLayoutInput(nodes: [a, b] + new, connections: new.map { edge(a, $0) })
    let layout = GraphLayoutEngine.layout(input, preserving: saved)
    #expect(layout.positions[a] == saved.positions[a] && layout.positions[b] == saved.positions[b])
    #expect(layout.positions[removed] == nil)
    #expect(layout == GraphLayoutEngine.layout(input, preserving: layout))
    #expect(layout == GraphLayoutEngine.layout(GraphLayoutInput(nodes: input.nodes.reversed(), connections: input.connections.reversed()), preserving: saved))
    #expect(layout.positions[new[0]]!.y >= saved.positions[a]!.y)
    verifyNonoverlap(layout)
    #expect(GraphLayoutEngine.layout(input, preserving: saved, arrange: true) == GraphLayoutEngine.layout(input))
    #expect(GraphLayoutEngine.layout(input, preserving: saved, arrange: true).positions[a] != saved.positions[a])
}

@Test func layoutNewProjectsReserveUnloadedPositionsWithoutExposingNodes() {
    let reservedNode = node("old", "unloaded"), a = node("a"), b = node("b", "q")
    let reserved = GraphLayout(positions: [reservedNode: GraphPoint(x: 0, y: 0)])
    let input = GraphLayoutInput(nodes: [a, b], connections: [])
    let placed = GraphLayoutEngine.layout(input, reserving: reserved)
    #expect(Set(placed.positions.keys) == [a, b])
    #expect(placed.projectBounds("unloaded") == nil)
    for id in [a, b] { #expect(!placed.nodeBounds(id)!.intersects(reserved.nodeBounds(reservedNode)!)) }
    #expect(placed == GraphLayoutEngine.layout(input, preserving: placed, reserving: reserved))
    verifyNonoverlap(placed)
    let invalid = GraphLayout(positions: [reservedNode: GraphPoint(x: .nan, y: .infinity), a: GraphPoint(x: 500, y: 500)])
    #expect(GraphLayoutEngine.layout(input, reserving: invalid) == GraphLayoutEngine.layout(input))
}

@Test func layoutAddedNodesAvoidUnloadedOccupancyWithoutMovingSurvivors() {
    let a = node("a"), b = node("b"), old = node("a", "unloaded")
    let saved = GraphLayout(positions: [a: GraphPoint(x: 0, y: 0)])
    let reserved = GraphLayout(positions: [old: GraphPoint(x: 0, y: 108)])
    let placed = GraphLayoutEngine.layout(GraphLayoutInput(nodes: [a, b], connections: [edge(a, b)]), preserving: saved, reserving: reserved)
    #expect(placed.positions[a] == saved.positions[a])
    #expect(placed.positions[old] == nil)
    #expect(!placed.nodeBounds(b)!.intersects(reserved.nodeBounds(old)!))
    verifyNonoverlap(placed)
}

@Test func layoutArrangeRespectsUnloadedOtherProjectsWithoutReturningReservations() {
    let a = node("a"), b = node("b"), old = node("a", "unloaded")
    let input = GraphLayoutInput(nodes: [a, b], connections: [edge(a, b)])
    let saved = GraphLayout(positions: [a: GraphPoint(x: 0, y: 0), b: GraphPoint(x: 0, y: 108)])
    let reserved = GraphLayout(positions: [old: GraphPoint(x: 0, y: 0)])
    let scoped = GraphLayoutEngine.arrangeProject("p", in: input, preserving: saved, reserving: reserved)
    let all = GraphLayoutEngine.layout(input, preserving: saved, reserving: reserved, arrange: true)
    for arranged in [scoped, all] {
        #expect(Set(arranged.positions.keys) == [a, b])
        #expect(!arranged.projectBounds("p")!.intersects(reserved.projectBounds("unloaded")!))
        verifyNonoverlap(arranged)
    }
}

@Test func layoutIgnoresSnapshotStatusAndDisplayMetadata() throws {
    func snapshot(_ revision: String, _ coverage: String, _ name: String, _ count: Int) throws -> ProjectGraphSnapshot {
        let raw = """
        {"schema_version":1,"project_id":"p","revision":"\(revision)","observed_at":42,"head_commit":"fixture-head",
         "coverage":"\(coverage)","supported_scope":"fixture","diagnostics":[],"file_count":\(count),
         "areas":[{"id":"a","name":"\(name)","kind":"directory","file_count":\(count)}],"edges":[]}
        """
        return try JSONDecoder().decode(ProjectGraphSnapshot.self, from: Data(raw.utf8))
    }
    let first = GraphLayoutInput(snapshots: [try snapshot("first", "inventory_only", "Old title", 1)])
    let second = GraphLayoutInput(snapshots: [try snapshot("second", "partial", "New title", 400)])
    #expect(GraphLayoutEngine.layout(first) == GraphLayoutEngine.layout(second))
    let moved = GraphLayout(positions: [node("a"): GraphPoint(x: 873, y: -30)])
    #expect(GraphLayoutEngine.layout(second, preserving: moved) == moved)
}

@Test func layoutRoutesAndBoundingBoxInteractionUseWorldCoordinates() {
    let a = node("a"), b = node("b"), c = node("c")
    let layout = GraphLayout(positions: [a: GraphPoint(x: 0, y: 0), b: GraphPoint(x: 400, y: 200), c: GraphPoint(x: 0, y: 300)])
    for connection in [edge(a, b), edge(b, a), edge(a, c)] {
        let points = layout.route(connection)!
        #expect(points.allSatisfy { $0.isFinite })
        for pair in zip(points, points.dropFirst()) { #expect(pair.0.x == pair.1.x || pair.0.y == pair.1.y) }
        #expect(points.first!.x == layout.nodeBounds(connection.source)!.maxX)
        #expect(points.last!.x == layout.nodeBounds(connection.target)!.minX)
    }
    #expect(layout.route(edge(a, a)) == nil)
    #expect(layout.route(edge(a, node("missing"))) == nil)
    let viewport = WorkspaceViewport(x: -40, y: 10, scale: 2)
    let click = viewport.viewPoint(from: GraphPoint(x: 100, y: 38))
    #expect(layout.hitTest(worldPoint: viewport.worldPoint(from: click)) == a)
    #expect(layout.hitTest(worldPoint: GraphPoint(x: 300, y: 0)) == nil)
    #expect(layout.visibleNodes(in: GraphRect(origin: GraphPoint(x: -1, y: -1), size: GraphSize(width: 202, height: 78))) == [a])
}

@Test func viewportInverseZoomAnchoringAndPanAgreeAtScaleLimits() {
    for scale in [0.1, 0.75, 1, 4] {
        let viewport = WorkspaceViewport(x: -387, y: 802, scale: scale)
        for cursor in [GraphPoint(x: 0, y: 0), GraphPoint(x: 351.125, y: 299.7)] {
            let world = viewport.worldPoint(from: cursor)
            let roundTrip = viewport.viewPoint(from: world)
            #expect(abs(roundTrip.x - cursor.x) < 0.000001 && abs(roundTrip.y - cursor.y) < 0.000001)
            for requested in [0.01, 0.1, 1.7, 20] {
                let zoomed = viewport.zoom(to: requested, anchoredAt: cursor)
                let anchored = zoomed.viewPoint(from: world)
                #expect(abs(anchored.x - cursor.x) < 0.000001 && abs(anchored.y - cursor.y) < 0.000001)
                #expect(WorkspaceViewport.scaleRange.contains(zoomed.scale))
            }
        }
        let delta = GraphPoint(x: 25, y: -73)
        let world = GraphPoint(x: 17, y: 28)
        let before = viewport.viewPoint(from: world), after = viewport.panned(by: delta).viewPoint(from: world)
        #expect(abs(after.x - before.x - delta.x) < 0.000001)
        #expect(abs(after.y - before.y - delta.y) < 0.000001)
    }
    #expect(WorkspaceViewport(x: .nan, y: .infinity, scale: 0).normalized == WorkspaceViewport(scale: WorkspaceViewport.scaleRange.lowerBound))
}

/// MZ10: zoom stops at half of fit, and goes in to the larger of 400 % and 64 pt tiles;
/// a camera past the range is brought inside it about the anchor, one inside is kept.
@Test func zoomIsClampedBetweenHalfOfFitAndReadableTiles() {
    #expect(WorkspaceViewport.zoomRange(fit: 0.3, smallestTile: 24) == 0.15...4, "24 pt tiles are 64 pt before 400 %")
    #expect(WorkspaceViewport.zoomRange(fit: 0.3, smallestTile: 8) == 0.15...8, "8 pt tiles need 800 %")
    #expect(WorkspaceViewport.zoomRange(fit: 0.3, smallestTile: 1) == 0.15...16, "never past the type's range")
    #expect(WorkspaceViewport.zoomRange(fit: 0.3, smallestTile: nil) == 0.15...4, "no tiles: 400 %")
    #expect(WorkspaceViewport.zoomRange(fit: 20, smallestTile: nil).lowerBound <= 4, "a range is never empty")
    let anchor = GraphPoint(x: 600, y: 400), range = WorkspaceViewport.zoomRange(fit: 0.3, smallestTile: 24)
    let far = WorkspaceViewport(x: -5_000, y: -3_000, scale: 0.01)
    let restored = far.clamped(to: range, anchoredAt: anchor)
    #expect(restored.scale == 0.15, "a far-out camera lands at half of fit")
    let world = far.worldPoint(from: anchor), now = restored.viewPoint(from: world)
    #expect(abs(now.x - anchor.x) < 1e-6 && abs(now.y - anchor.y) < 1e-6, "about the anchor")
    #expect(WorkspaceViewport(x: 0, y: 0, scale: 9).clamped(to: range, anchoredAt: anchor).scale == 4, "one zoomed past 400 % comes back")
    let inside = WorkspaceViewport(x: 12, y: 34, scale: 1)
    #expect(inside.clamped(to: range, anchoredAt: anchor) == inside, "one inside is kept")
}

@Test func viewportFitsAllOrSelectionAndHandlesEmptyView() {
    let layout = GraphLayout(positions: [node("a"): GraphPoint(x: -400, y: 800), node("b"): GraphPoint(x: 1300, y: 1200)])
    let size = GraphSize(width: 1000, height: 600)
    for bounds in [layout.bounds(), layout.bounds(for: [node("a")])] {
        let fitted = WorkspaceViewport.fitting(bounds, in: size)
        let rect = bounds!
        let top = fitted.viewPoint(from: rect.origin), bottom = fitted.viewPoint(from: GraphPoint(x: rect.maxX, y: rect.maxY))
        #expect(top.x >= 32 - 0.000001 && top.y >= 32 - 0.000001)
        #expect(bottom.x <= size.width - 32 + 0.000001 && bottom.y <= size.height - 32 + 0.000001)
    }
    #expect(WorkspaceViewport.fitting(nil, in: size) == WorkspaceViewport())
    #expect(WorkspaceViewport.fitting(layout.bounds(), in: GraphSize(width: 0, height: 0)) == WorkspaceViewport())
}

@Test func layoutPersistenceRoundTripPreservesFocusAndLeavesSessionAndSourceFilesAlone() throws {
    let root = atlasFixtureDirectory.appendingPathComponent("atlas-layout-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let data = root.appendingPathComponent("app-data"), source = root.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let session = data.appendingPathComponent("atlas.sqlite"), file = source.appendingPathComponent("unchanged.js")
    let sentinel = Data("preserve identity and baselines".utf8)
    try sentinel.write(to: session); try sentinel.write(to: file)
    let storage = WorkspaceLayoutStorage(dataDirectory: data)
    #expect(try storage.load() == WorkspaceLayoutPreferences())
    let preferences = WorkspaceLayoutPreferences(focus: .project("q"),
        viewports: [.allProjects: WorkspaceViewport(x: -500, y: 50, scale: 0.2), .project("q"): WorkspaceViewport(x: 300, y: -50, scale: 2)],
        layout: GraphLayout(positions: [node("same", "p"): GraphPoint(x: 100, y: 200), node("same", "q"): GraphPoint(x: 700, y: 900)]))
    try storage.save(preferences)
    let loaded = try WorkspaceLayoutStorage(dataDirectory: data).load()
    #expect(loaded == preferences)
    // MZ10 review: a camera past 400 % keeps its zoom, and the file still holds only scales
    // builds before MZ10 accept (at most 4); a set of shown projects' camera too.
    let close = WorkspaceLayoutPreferences(focus: .projects(["p", "q"]),
        viewports: [.project("q"): WorkspaceViewport(x: 300, y: -50, scale: 9), .projects(["p", "q"]): WorkspaceViewport(x: 1, y: 2, scale: 12)])
    try storage.save(close)
    #expect(try WorkspaceLayoutStorage(dataDirectory: data).load() == close)
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: data.appendingPathComponent("graph-layout-v1.json"))) as? [String: Any]
    let scales = ((json?["viewports"] as? [[String: Any]]) ?? []).compactMap { ($0["value"] as? [String: Any])?["scale"] as? Double }
        + [((json?["shownViewport"] as? [String: Any])?["scale"] as? Double) ?? 0]
    #expect(scales == [4, 4], "older builds read 400 %: \(scales)")
    try storage.save(preferences)
    var state = WorkspaceState(); state.selection = .session("running"); state.detailTabBySessionID = ["running": .changes]
    state = loaded.restoring(into: state)
    state.reconcile(projectIDs: ["p", "q"], sessionIDs: ["running"])
    #expect(state.canvasScope == .project("q") && state.selection == .session("running"))
    #expect(state.detailTabBySessionID == ["running": .changes])
    #expect(state.viewportByScope == preferences.viewports)
    #expect(try Data(contentsOf: session) == sentinel && Data(contentsOf: file) == sentinel)
    #expect(try FileManager.default.contentsOfDirectory(atPath: source.path) == ["unchanged.js"])
    #expect((try FileManager.default.attributesOfItem(atPath: storage.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let bytes = try Data(contentsOf: storage.fileURL); try storage.save(preferences)
    #expect(try Data(contentsOf: storage.fileURL) == bytes)
}

@Test func scopedArrangeKeepsOtherProjectsFixedAndPacksAnExpandedGroup() {
    let p = (0..<3).map { node(String($0), "p") }, q = (0..<20).map { node(String($0), "q") }
    let input = GraphLayoutInput(nodes: p + q, connections: zip(q, q.dropFirst()).map { edge($0.0, $0.1) })
    let saved = GraphLayout(positions: [p[0]: GraphPoint(x: 0, y: 100), p[1]: GraphPoint(x: 600, y: 100),
                                      p[2]: GraphPoint(x: 0, y: 500), q[0]: GraphPoint(x: 0, y: 140)])
    let result = GraphLayoutEngine.arrangeProject("q", in: input, preserving: saved)
    for id in p { #expect(result.positions[id] == saved.positions[id]) }
    #expect(!result.projectBounds("p")!.intersects(result.projectBounds("q")!))
    verifyNonoverlap(result)
    #expect(result == GraphLayoutEngine.arrangeProject("q", in: input, preserving: result))
}

@Test func layoutPersistenceRejectsCorruptionFutureSchemasDuplicatesAndInvalidGeometry() throws {
    let directory = atlasFixtureDirectory.appendingPathComponent("atlas-layout-invalid-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkspaceLayoutStorage(dataDirectory: directory)
    let placement = #"{"id":{"projectID":"p","areaID":"a"},"point":{"x":0,"y":0}}"#
    let cases = ["broken", #"{"schemaVersion":2,"placements":[],"viewports":[]}"#,
                 "{\"schemaVersion\":1,\"placements\":[\(placement),\(placement)],\"viewports\":[]}",
                 #"{"schemaVersion":1,"placements":[],"viewports":[{"value":{"x":0,"y":0,"scale":0}}]}"#,
                 #"{"schemaVersion":1,"placements":[{"id":{"projectID":"p","areaID":"a"},"point":{"x":1e20,"y":0}}],"viewports":[]}"#]
    for raw in cases {
        let bytes = Data(raw.utf8); try bytes.write(to: storage.fileURL)
        #expect(throws: WorkspaceLayoutStorageError.self) { try storage.load() }
        #expect(try Data(contentsOf: storage.fileURL) == bytes)
    }
    #expect(throws: WorkspaceLayoutStorageError.self) {
        try storage.save(WorkspaceLayoutPreferences(layout: GraphLayout(positions: [node("a"): GraphPoint(x: .nan, y: 0)])))
    }
    try Data(repeating: 0, count: 16 * 1024 * 1024 + 1).write(to: storage.fileURL)
    #expect(throws: WorkspaceLayoutStorageError.self) { try storage.load() }
}

@Test func layoutSyntheticStressMeasuresDeepChainsCyclesAndDisconnectedGroups() {
    let nodes = (0..<6000).map { node(String(format: "%05d", $0), "project-\($0 / 1000)") }
    var edges: [GraphConnection] = []
    for i in 0..<4000 where i % 1000 != 999 { edges.append(edge(nodes[i], nodes[i + 1])) }
    for start in [2000, 3000] { edges.append(edge(nodes[start + 999], nodes[start])) }
    let input = GraphLayoutInput(nodes: nodes, connections: edges)
    let clock = ContinuousClock(), start = clock.now
    let layout = GraphLayoutEngine.layout(input)
    let elapsed = start.duration(to: clock.now)
    print("G08 stress: 6000 nodes / \(edges.count) edges, initial layout \(elapsed)")
    #expect(layout.positions.count == 6000)
    let fitted = WorkspaceViewport.fitting(layout.bounds(), in: GraphSize(width: 1120, height: 720))
    let bounds = layout.bounds()!
    let top = fitted.viewPoint(from: bounds.origin)
    let bottom = fitted.viewPoint(from: GraphPoint(x: bounds.maxX, y: bounds.maxY))
    #expect(top.x >= 32 - 0.000001 && top.y >= 32 - 0.000001 && bottom.x <= 1088 + 0.000001 && bottom.y <= 688 + 0.000001)
    #expect(layout == GraphLayoutEngine.layout(GraphLayoutInput(nodes: nodes.reversed(), connections: edges.reversed())))
    verifyNonoverlap(layout)
    for project in 0..<5 {
        #expect(!layout.projectBounds("project-\(project)")!.intersects(layout.projectBounds("project-\(project + 1)")!))
    }
    let refreshStart = clock.now
    #expect(GraphLayoutEngine.layout(input, preserving: layout) == layout)
    print("G08 stress: preserved refresh \(refreshStart.duration(to: clock.now))")
}

@Test func independentlyArrivingProjectsKeepTheirGroupBoundsSeparate() {
    let originalNodes = (0..<4).map { node("area\($0)", "existing") }
    let original = GraphLayoutEngine.layout(GraphLayoutInput(nodes: originalNodes, connections: []))
    let arrivingNodes = (0..<40).map { node("area\($0)", "arriving") }
    let arrivingEdges = zip(arrivingNodes, arrivingNodes.dropFirst()).map { edge($0, $1) }
    let input = GraphLayoutInput(nodes: originalNodes + arrivingNodes, connections: arrivingEdges)
    let result = GraphLayoutEngine.layout(input, preserving: original)
    for id in originalNodes { #expect(result.positions[id] == original.positions[id]) }
    #expect(!result.projectBounds("existing")!.intersects(result.projectBounds("arriving")!))
    let independent = GraphLayoutEngine.layout(GraphLayoutInput(nodes: arrivingNodes, connections: arrivingEdges))
    for (first, second) in zip(arrivingNodes, arrivingNodes.dropFirst()) {
        #expect(result.positions[second]!.x - result.positions[first]!.x == independent.positions[second]!.x - independent.positions[first]!.x)
        #expect(result.positions[second]!.y - result.positions[first]!.y == independent.positions[second]!.y - independent.positions[first]!.y)
    }
    #expect(GraphLayoutEngine.layout(input, preserving: result) == result)
}

@Test func compactProjectsClosesGapsWithoutChangingInternalArrangement() {
    let a = node("a", "first"), b = node("b", "first"), c = node("c", "second")
    let saved = GraphLayout(positions: [a: GraphPoint(x: -400, y: 800), b: GraphPoint(x: -80, y: 920), c: GraphPoint(x: 900, y: 5000)])
    let packed = GraphLayoutEngine.compactProjects(saved)
    #expect(packed.positions[a] == GraphPoint(x: 0, y: 0))
    #expect(packed.positions[b] == GraphPoint(x: 320, y: 120))
    #expect(packed.projectBounds("second")!.minY == packed.projectBounds("first")!.maxY + GraphMetrics.projectGap)
    #expect(GraphLayoutEngine.compactProjects(packed) == packed)
    #expect(Set(packed.positions.keys) == Set(saved.positions.keys))
    #expect(GraphLayoutEngine.compactProjects(GraphLayout()).positions.isEmpty)
}

@Test func viewportPlacesAWorldRectInsideAViewRect() {
    let world = GraphRect(origin: GraphPoint(x: 100, y: 40), size: GraphSize(width: 400, height: 200))
    let view = GraphRect(origin: GraphPoint(x: 30, y: 60), size: GraphSize(width: 280, height: 260))
    let placed = WorkspaceViewport.placing(world, in: view)
    // Width limits: 280 / 400.
    #expect(abs(placed.scale - 0.7) < 1e-9)
    let topLeft = placed.viewPoint(from: world.origin)
    let bottomRight = placed.viewPoint(from: GraphPoint(x: world.maxX, y: world.maxY))
    #expect(abs(topLeft.x - view.minX) < 1e-9 && abs(bottomRight.x - view.maxX) < 1e-9)
    // Centered vertically in the taller view rect.
    #expect(abs((topLeft.y + bottomRight.y) / 2 - view.center.y) < 1e-9)
    let empty = GraphRect(origin: GraphPoint(x: 0, y: 0), size: GraphSize(width: 0, height: 10))
    #expect(WorkspaceViewport.placing(empty, in: view) == WorkspaceViewport())
}

@Test func viewportInterpolationZoomsGeometricallyAndEndsOnTarget() {
    let size = GraphSize(width: 800, height: 600)
    let from = WorkspaceViewport(x: 0, y: 0, scale: 0.5), to = WorkspaceViewport(x: 300, y: 200, scale: 2)
    #expect(from.interpolated(to: to, fraction: 0, viewSize: size) == from)
    #expect(from.interpolated(to: to, fraction: 1, viewSize: size) == to)
    #expect(from.interpolated(to: to, fraction: 1.4, viewSize: size) == to)
    let half = from.interpolated(to: to, fraction: 0.5, viewSize: size)
    #expect(abs(half.scale - 1) < 1e-9)
    // The view's center moves halfway between the two centers.
    let center = half.worldPoint(from: GraphPoint(x: 400, y: 300))
    let a = from.worldPoint(from: GraphPoint(x: 400, y: 300)), b = to.worldPoint(from: GraphPoint(x: 400, y: 300))
    #expect(abs(center.x - (a.x + b.x) / 2) < 1e-9 && abs(center.y - (a.y + b.y) / 2) < 1e-9)
    var last = from.scale
    for step in 1...10 {
        let scale = from.interpolated(to: to, fraction: Double(step) / 10, viewSize: size).scale
        #expect(scale >= last); last = scale
    }
}
