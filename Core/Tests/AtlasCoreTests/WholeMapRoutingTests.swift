import Foundation
import Testing
@testable import AtlasCore

/// The length of `a`–`b` inside `r` (Liang–Barsky).
private func inside(_ a: GraphPoint, _ b: GraphPoint, _ r: SceneRect) -> Double {
    let dx = b.x - a.x, dy = b.y - a.y
    var t0 = 0.0, t1 = 1.0
    for (p, q) in [(-dx, a.x - r.x), (dx, r.x + r.width - a.x), (-dy, a.y - r.y), (dy, r.y + r.height - a.y)] {
        if p == 0 { if q < 0 { return 0 }; continue }
        let t = q / p
        if p < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
        if t0 >= t1 { return 0 }
    }
    return (t1 - t0) * (dx * dx + dy * dy).squareRoot()
}
private func across(_ points: [GraphPoint], ends: Set<String>, frames: [String: SceneRect]) -> Double {
    var total = 0.0
    for (a, b) in zip(points, points.dropFirst()) {
        for (id, r) in frames where !ends.contains(id) { total += inside(a, b, r) }
    }
    return total
}
/// Crossings between two polylines' segments (proper intersections).
private func crossings(_ p: [GraphPoint], _ q: [GraphPoint]) -> Int {
    func cross(_ o: GraphPoint, _ a: GraphPoint, _ b: GraphPoint) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
    var n = 0
    for (a, b) in zip(p, p.dropFirst()) { for (c, d) in zip(q, q.dropFirst()) {
        let d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { n += 1 }
    } }
    return n
}

/// A whole map like UI11a's measurements: `groups` groups of 1–9 frames.
private func layout(_ groups: Int) throws -> (frames: [String: SceneRect], geometry: SceneGeometry) {
    var nodes: [SceneNode] = []
    for g in 0..<groups {
        let frames = (0..<(1 + (g * 7) % 9)).map { "f\(g)-\($0)" }
        for (k, frame) in frames.enumerated() { nodes.append(SceneNode(id: frame, kind: .card, sizeBin: SceneSizeBin.frames[1 + (g * 3 + k * 5) % 7])) }
        nodes.append(SceneNode(id: "g\(g)", kind: .group, children: frames))
    }
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: nodes, edges: []).canonicalized()
    let geometry = try WholeSceneLayout.layout(input)
    var frames: [String: SceneRect] = [:]
    for node in geometry.nodes where node.id.hasPrefix("f") { frames[node.id] = node.frame }
    return (frames, geometry)
}

@Test func routedBundlesRunBetweenTheFramesNotAcrossThem() throws {
    for groups in [40, 137, 300] {
        let (frames, geometry) = try layout(groups)
        let ids = frames.keys.sorted()
        var seed: UInt64 = 3
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        var seen = Set<WholeMapRoutes.Key>(), bundles: [WholeMapBundle] = []
        while bundles.count < 100 {
            let a = ids[next(ids.count)], b = ids[next(ids.count)]
            guard a != b, seen.insert(WholeMapRoutes.Key(a, b)).inserted else { continue }
            bundles.append(WholeMapBundle(a: min(a, b), b: max(a, b), exact: 1 + next(500), likely: next(50)))
        }
        bundles.sort { $0.total > $1.total }
        let cell = WholeMapRouting.cell(width: geometry.width, height: geometry.height)
        let start = Date()
        let routed = WholeMapRouting.route(bundles, obstacles: frames, cell: cell)
        let seconds = Date().timeIntervalSince(start)
        func centre(_ r: SceneRect) -> GraphPoint { GraphPoint(x: r.x + r.width / 2, y: r.y + r.height / 2) }
        var straightAcross = 0.0, routedAcross = 0.0, straightCrossings = 0, routedCrossings = 0
        var straight: [[GraphPoint]] = [], drawn: [[GraphPoint]] = []
        for bundle in bundles {
            let line = [centre(frames[bundle.a]!), centre(frames[bundle.b]!)]
            straight.append(line)
            straightAcross += across(line, ends: [bundle.a, bundle.b], frames: frames)
            let route = routed.routes[WholeMapRoutes.Key(bundle.a, bundle.b)] ?? line
            drawn.append(route)
            routedAcross += across(route, ends: [bundle.a, bundle.b], frames: frames)
            #expect(route.count >= 2)
        }
        for i in straight.indices { for j in straight.indices where j > i {
            straightCrossings += crossings(straight[i], straight[j]); routedCrossings += crossings(drawn[i], drawn[j])
        } }
        print("UI11b \(groups) groups, \(frames.count) frames, 100 bundles: across other frames \(Int(straightAcross)) → \(Int(routedAcross)) pt; "
              + "crossings \(straightCrossings) → \(routedCrossings); unrouted \(routed.unrouted); \(Int(seconds * 1000)) ms")
        #expect(routed.unrouted <= 2, "\(groups): bundles left straight")
        #expect(routedAcross <= straightAcross * 0.02, "\(groups): routes over other frames")
        #expect(routedCrossings * 2 <= straightCrossings, "\(groups): crossings at least halved")
        let again = WholeMapRouting.route(bundles, obstacles: frames, cell: cell)
        #expect(again == routed, "deterministic")
    }
}

@Test func routingHandlesTheEdges() {
    let frames = ["a": SceneRect(x: 0, y: 0, width: 100, height: 100), "b": SceneRect(x: 300, y: 0, width: 100, height: 100)]
    let one = [WholeMapBundle(a: "a", b: "b", exact: 3, likely: 0)]
    let routed = WholeMapRouting.route(one, obstacles: frames, cell: 10)
    let route = routed.routes[WholeMapRoutes.Key("a", "b")]
    #expect(routed.unrouted == 0 && route?.first?.x == 100 && route?.last?.x == 300, "border to border")
    // Unknown ends, a bundle to itself, no frames, a bad cell: nothing routed, nothing thrown.
    #expect(WholeMapRouting.route([WholeMapBundle(a: "a", b: "zz", exact: 1, likely: 0)], obstacles: frames, cell: 10).unrouted == 1)
    #expect(WholeMapRouting.route([WholeMapBundle(a: "a", b: "a", exact: 1, likely: 0)], obstacles: frames, cell: 10).unrouted == 1)
    #expect(WholeMapRouting.route(one, obstacles: [:], cell: 10).unrouted == 1)
    #expect(WholeMapRouting.route(one, obstacles: frames, cell: .nan).unrouted == 1)
    #expect(WholeMapRouting.route(one, obstacles: frames, cell: 0.001).routes.count == 1, "a tiny cell grows to the limit")
    // Walled in: a frame inside a ring of others it can't leave.
    var ring = ["in": SceneRect(x: 100, y: 100, width: 100, height: 100), "out": SceneRect(x: 600, y: 600, width: 50, height: 50)]
    ring["top"] = SceneRect(x: 0, y: 0, width: 300, height: 100); ring["bottom"] = SceneRect(x: 0, y: 200, width: 300, height: 100)
    ring["left"] = SceneRect(x: 0, y: 100, width: 100, height: 100); ring["right"] = SceneRect(x: 200, y: 100, width: 100, height: 100)
    #expect(WholeMapRouting.route([WholeMapBundle(a: "in", b: "out", exact: 1, likely: 0)], obstacles: ring, cell: 10).unrouted == 1)
}
