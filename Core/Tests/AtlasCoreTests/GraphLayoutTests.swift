import Foundation
import Testing
@testable import AtlasCore

private func node(_ area: String, _ project: String = "p") -> GraphNodeID { GraphNodeID(projectID: project, areaID: area) }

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
    let one = GraphRect(origin: GraphPoint(x: -400, y: 800), size: GraphMetrics.nodeSize)
    let all = one.union(GraphRect(origin: GraphPoint(x: 1300, y: 1200), size: GraphMetrics.nodeSize))
    let size = GraphSize(width: 1000, height: 600)
    for rect in [all, one] {
        let fitted = WorkspaceViewport.fitting(rect, in: size)
        let top = fitted.viewPoint(from: rect.origin), bottom = fitted.viewPoint(from: GraphPoint(x: rect.maxX, y: rect.maxY))
        #expect(top.x >= 32 - 0.000001 && top.y >= 32 - 0.000001)
        #expect(bottom.x <= size.width - 32 + 0.000001 && bottom.y <= size.height - 32 + 0.000001)
    }
    #expect(WorkspaceViewport.fitting(nil, in: size) == WorkspaceViewport())
    #expect(WorkspaceViewport.fitting(all, in: GraphSize(width: 0, height: 0)) == WorkspaceViewport())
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
