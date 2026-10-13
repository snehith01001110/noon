import AtlasCore
import Foundation

struct CanvasEdgeID: Hashable, Comparable {
    let projectID: String
    let edgeID: String
    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.projectID == rhs.projectID ? lhs.edgeID < rhs.edgeID : lhs.projectID < rhs.projectID
    }
}

/// View-space annotations only; never saved as graph placement or connection geometry.
struct CanvasProjectHeaders: Equatable {
    var frames: [String: GraphRect] = [:]
    var anchors: [String: GraphPoint] = [:]
    var overflow: [String] = []
    var overflowFrame: GraphRect?
}

/// Rendering and hit testing share the same routed, scoped geometry. No runtime ownership.
struct WorkspaceCanvasModel {
    var layout: GraphLayout
    var graphs: [String: ProjectGraphSnapshot]
    var scope: CanvasScope
    var collapsed: Set<String>
    var categories = Set(GraphRelationshipCategory.allCases)
    var relationshipFocus: GraphNodeID?
    var agentProjectIDs: Set<String> = []

    var projectIDs: [String] {
        graphs.keys.filter { if case .project(let id) = scope { return $0 == id }; return true }.sorted()
    }
    var nodes: Set<GraphNodeID> {
        let projects = Set(projectIDs)
        return Set(layout.positions.keys.filter { projects.contains($0.projectID) && !collapsed.contains($0.projectID) })
    }
    func groupBounds(_ projectID: String) -> GraphRect? {
        guard let bounds = layout.projectBounds(projectID) else {
            guard let index = projectIDs.firstIndex(of: projectID) else { return nil }
            return GraphRect(origin: GraphPoint(x: 0, y: (layout.bounds()?.maxY ?? -96) + 96 + Double(index) * 96),
                             size: GraphSize(width: 280, height: 80))
        }
        if collapsed.contains(projectID) {
            return GraphRect(origin: GraphPoint(x: bounds.minX - 24, y: bounds.minY - 48), size: GraphSize(width: 280, height: 80))
        }
        return GraphRect(origin: GraphPoint(x: bounds.minX - 24, y: bounds.minY - 48),
                         size: GraphSize(width: bounds.size.width + 48, height: bounds.size.height + 72))
    }
    /// Attached workspace cards have their own lane; observing activity never moves source nodes.
    var agentCardBounds: [String: GraphRect] {
        var result: [String: GraphRect] = [:]
        let groups = projectIDs.compactMap(groupBounds)
        guard let rightEdge = groups.map(\.maxX).max() else { return result }
        let ordered = projectIDs.filter { agentProjectIDs.contains($0) }.sorted {
            let a = groupBounds($0)!.minY, b = groupBounds($1)!.minY
            return a == b ? $0 < $1 : a < b
        }
        var nextY = -Double.greatestFiniteMagnitude
        for id in ordered {
            guard let group = groupBounds(id) else { continue }
            // One vertical lane outside every source group. Taller activity cards
            // must not cascade horizontally and force the canvas into overview.
            let card = GraphRect(origin: GraphPoint(x: rightEdge + 28, y: max(group.minY, nextY)),
                                 size: GraphSize(width: 240, height: 192))
            result[id] = card
            nextY = card.maxY + 16
        }
        return result
    }
    var bounds: GraphRect? { (projectIDs.compactMap(groupBounds) + Array(agentCardBounds.values)).reduce(nil) { $0?.union($1) ?? $1 } }
    func overviewHeaders(viewport: WorkspaceViewport, size: GraphSize) -> CanvasProjectHeaders {
        guard size.isUsable, size.width > 32, size.height >= 52,
              viewport.x.isFinite, viewport.y.isFinite, viewport.scale.isFinite,
              viewport.scale > 0, viewport.scale < 0.4 else { return CanvasProjectHeaders() }
        let width = min(300, size.width - 16), height = 36.0, stride = 44.0
        // Leave the bottom controls clear. A small canvas uses a single overflow control.
        let available = max(height, size.height - 100)
        let capacity = max(1, Int(min(Double(projectIDs.count + 1), floor((available + 8) / stride))))
        let candidates: [(id: String, point: GraphPoint)] = projectIDs.compactMap { id in
            guard let bounds = groupBounds(id), bounds.origin.isFinite,
                  bounds.size.isUsable else { return nil }
            let point = viewport.viewPoint(from: bounds.origin)
            let right = point.x + bounds.size.width * viewport.scale
            let bottom = point.y + bounds.size.height * viewport.scale
            guard point.isFinite, right.isFinite, bottom.isFinite,
                  point.x < size.width, right > 0, point.y < size.height, bottom > 0 else { return nil }
            return (id, GraphPoint(x: point.x + 12, y: point.y + min(8, 48 * viewport.scale - 32)))
        }.sorted {
            if $0.point.y != $1.point.y { return $0.point.y < $1.point.y }
            if $0.point.x != $1.point.x { return $0.point.x < $1.point.x }
            return $0.id < $1.id
        }
        guard !candidates.isEmpty else { return CanvasProjectHeaders() }
        let shown = candidates.count <= capacity ? candidates.count : capacity - 1
        var result = CanvasProjectHeaders()
        result.overflow = candidates.dropFirst(shown).map(\.id)
        let rowCount = shown + (result.overflow.isEmpty ? 0 : 1)
        var rows = candidates.prefix(rowCount).map { max(8, min($0.point.y, 8 + available - height)) }
        for i in rows.indices.dropFirst() { rows[i] = max(rows[i], rows[i - 1] + stride) }
        rows[rows.count - 1] = min(rows.last!, 8 + available - height)
        for i in rows.indices.dropLast().reversed() { rows[i] = min(rows[i], rows[i + 1] - stride) }
        for i in 0..<shown {
            let candidate = candidates[i]
            result.frames[candidate.id] = GraphRect(
                origin: GraphPoint(x: max(8, min(candidate.point.x, size.width - width - 8)), y: rows[i]),
                size: GraphSize(width: width, height: height))
            result.anchors[candidate.id] = candidate.point
        }
        if !result.overflow.isEmpty {
            let point = candidates[shown].point
            result.overflowFrame = GraphRect(
                origin: GraphPoint(x: max(8, min(point.x, size.width - width - 8)), y: rows.last!),
                size: GraphSize(width: width, height: height))
        }
        return result
    }
    func visibleNodes(viewport: WorkspaceViewport, size: GraphSize) -> [GraphNodeID] {
        let visible = viewport.visibleWorldBounds(viewSize: size)
        let allowed = nodes
        return layout.visibleNodes(in: visible).filter { allowed.contains($0) }
    }
    /// Opening/resizing details must leave the inspected area readable, even
    /// when fitting the whole graph would switch to project-only overview.
    func viewportRevealing(_ selection: GraphNodeID?, viewport: WorkspaceViewport, size: GraphSize) -> WorkspaceViewport? {
        guard let selection, size.isUsable, nodes.contains(selection),
              let bounds = layout.nodeBounds(selection) else { return nil }
        let current = viewport.normalized
        let topLeft = current.viewPoint(from: bounds.origin)
        let bottomRight = current.viewPoint(from: GraphPoint(x: bounds.maxX, y: bounds.maxY))
        let scale = max(0.65, current.scale)
        guard current.scale < scale || topLeft.x < 0 || topLeft.y < 0 || bottomRight.x > size.width || bottomRight.y > size.height else { return nil }
        return WorkspaceViewport(x: bounds.center.x - size.width / (2 * scale),
                                 y: bounds.center.y - size.height / (2 * scale), scale: scale)
    }
    /// Relationship inspection must not leave a project-only overview blank.
    /// Frame both endpoints when they fit at readable zoom, otherwise show the
    /// source; the existing endpoint buttons still navigate to a distant target.
    func viewportRevealing(_ selection: WorkspaceSelection, viewport: WorkspaceViewport, size: GraphSize) -> WorkspaceViewport? {
        switch selection {
        case .area(let project, let area):
            return viewportRevealing(GraphNodeID(projectID: project, areaID: area), viewport: viewport, size: size)
        case .dependency(let project, let edgeID):
            guard size.isUsable, let graph = graphs[project],
                  let edge = graph.edges.first(where: { $0.id == edgeID }), includes(edge, projectID: project),
                  graph.areas.contains(where: { $0.id == edge.sourceAreaID }),
                  graph.areas.contains(where: { $0.id == edge.targetAreaID }) else { return nil }
            let source = GraphNodeID(projectID: project, areaID: edge.sourceAreaID)
            let target = GraphNodeID(projectID: project, areaID: edge.targetAreaID)
            guard nodes.contains(source), nodes.contains(target),
                  let a = layout.nodeBounds(source), let b = layout.nodeBounds(target),
                  a.origin.isFinite, b.origin.isFinite, a.center.isFinite, b.center.isFinite else { return nil }
            let bounds = a.union(b)
            let fittingScale = min(size.width / bounds.size.width, size.height / bounds.size.height)
            guard fittingScale >= 0.65 else { return viewportRevealing(source, viewport: viewport, size: size) }
            let current = viewport.normalized
            let topLeft = current.viewPoint(from: bounds.origin)
            let bottomRight = current.viewPoint(from: GraphPoint(x: bounds.maxX, y: bounds.maxY))
            if current.scale >= 0.65, topLeft.x >= 0, topLeft.y >= 0,
               bottomRight.x <= size.width, bottomRight.y <= size.height { return nil }
            let scale = min(max(0.65, current.scale), fittingScale)
            return WorkspaceViewport(x: bounds.center.x - size.width / (2 * scale),
                                     y: bounds.center.y - size.height / (2 * scale), scale: scale)
        case .none, .session, .declaredRelationship, .entity, .mapEdge: return nil
        }
    }
    func includes(_ edge: GraphEdge, projectID: String) -> Bool {
        categories.contains(edge.category) && (relationshipFocus == nil ||
            (relationshipFocus!.projectID == projectID && (edge.sourceAreaID == relationshipFocus!.areaID || edge.targetAreaID == relationshipFocus!.areaID)))
    }
    /// Filter after routing so toggles do not shift surviving connections or node positions.
    func routes(searchBudget: Int = 4096) -> [CanvasEdgeID: [GraphPoint]] {
        var result: [CanvasEdgeID: [GraphPoint]] = [:]
        let allowed = nodes
        var router = CanvasConnectionRouter(layout: layout, searchBudget: searchBudget)
        for project in projectIDs where !collapsed.contains(project) {
            let edges = (graphs[project]?.edges ?? []).filter { $0.sourceAreaID != $0.targetAreaID }.sorted { $0.id < $1.id }
            let outgoing = Dictionary(grouping: edges, by: \.sourceAreaID)
            let incoming = Dictionary(grouping: edges, by: \.targetAreaID)
            var sourcePorts: [String: Double] = [:], targetPorts: [String: Double] = [:]
            func ordered(_ group: [GraphEdge], outgoing: Bool) -> [GraphEdge] {
                group.sorted { lhs, rhs in
                    let p = layout.nodeBounds(GraphNodeID(projectID: project, areaID: outgoing ? lhs.targetAreaID : lhs.sourceAreaID))?.center ?? GraphPoint(x: 0, y: 0)
                    let q = layout.nodeBounds(GraphNodeID(projectID: project, areaID: outgoing ? rhs.targetAreaID : rhs.sourceAreaID))?.center ?? GraphPoint(x: 0, y: 0)
                    if p.y != q.y { return p.y < q.y }
                    if p.x != q.x { return p.x < q.x }
                    return lhs.id < rhs.id
                }
            }
            for group in outgoing.values { for (i, edge) in ordered(group, outgoing: true).enumerated() { sourcePorts[edge.id] = group.count == 1 ? 0.5 : 0.16 + 0.68 * Double(i) / Double(group.count - 1) } }
            for group in incoming.values { for (i, edge) in ordered(group, outgoing: false).enumerated() { targetPorts[edge.id] = group.count == 1 ? 0.5 : 0.16 + 0.68 * Double(i) / Double(group.count - 1) } }
            // Route the complete graph before filtering so lane choices stay stable.
            for (index, edge) in edges.enumerated() {
                let source = GraphNodeID(projectID: project, areaID: edge.sourceAreaID)
                let target = GraphNodeID(projectID: project, areaID: edge.targetAreaID)
                if allowed.contains(source), allowed.contains(target), let route = router.route(GraphConnection(source: source, target: target), sourcePort: sourcePorts[edge.id]!, targetPort: targetPorts[edge.id]!, laneIndex: index) {
                    if includes(edge, projectID: project) { result[CanvasEdgeID(projectID: project, edgeID: edge.id)] = route }
                }
            }
        }
        return result
    }
    func filteredRoutes(_ routes: [CanvasEdgeID: [GraphPoint]]) -> [CanvasEdgeID: [GraphPoint]] {
        let ids = Set(projectIDs.filter { !collapsed.contains($0) }.flatMap { project in
            (graphs[project]?.edges ?? []).filter { includes($0, projectID: project) }.map { CanvasEdgeID(projectID: project, edgeID: $0.id) }
        })
        return routes.filter { ids.contains($0.key) }
    }
    func neighbors(of node: GraphNodeID) -> Set<GraphNodeID> {
        var result: Set<GraphNodeID> = [node]
        for edge in graphs[node.projectID]?.edges ?? [] where includes(edge, projectID: node.projectID) {
            if edge.sourceAreaID == node.areaID { result.insert(GraphNodeID(projectID: node.projectID, areaID: edge.targetAreaID)) }
            if edge.targetAreaID == node.areaID { result.insert(GraphNodeID(projectID: node.projectID, areaID: edge.sourceAreaID)) }
        }
        return result
    }
    static func hitEdges(at point: GraphPoint, routes: [CanvasEdgeID: [GraphPoint]], viewport: WorkspaceViewport,
                         tolerance: Double = 7) -> [CanvasEdgeID] {
        var distances: [(CanvasEdgeID, Double)] = []
        for id in routes.keys.sorted() {
            let path = routes[id]!.map { viewport.viewPoint(from: $0) }
            var distance = Double.infinity
            for (a, b) in zip(path, path.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
                let fraction = length == 0 ? 0 : min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length))
                distance = min(distance, hypot(point.x - a.x - fraction * dx, point.y - a.y - fraction * dy))
            }
            if distance <= tolerance { distances.append((id, distance)) }
        }
        return distances.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.0)
    }
    static func hitEdge(at point: GraphPoint, routes: [CanvasEdgeID: [GraphPoint]], viewport: WorkspaceViewport,
                        tolerance: Double = 7) -> CanvasEdgeID? {
        hitEdges(at: point, routes: routes, viewport: viewport, tolerance: tolerance).first
    }
}

/// Bounded deterministic orthogonal routing. Failure leaves evidence in the relationship list.
struct CanvasConnectionRouter {
    private struct Cell: Hashable { let x: Int; let y: Int }
    let layout: GraphLayout
    private var rectangles: [GraphNodeID: GraphRect] = [:]
    private var projectBounds: [String: GraphRect] = [:]
    private var buckets: [Cell: Set<GraphNodeID>] = [:]
    private var remainingSearchSteps: Int
    init(layout: GraphLayout, searchBudget: Int = 4096) {
        remainingSearchSteps = max(0, searchBudget)
        self.layout = layout
        for id in layout.positions.keys.sorted() {
            guard let r = layout.nodeBounds(id), r.origin.isFinite,
                  abs(r.minX) <= 1_000_000_000, abs(r.minY) <= 1_000_000_000 else { continue }
            projectBounds[id.projectID] = projectBounds[id.projectID]?.union(r) ?? r
            let rect = GraphRect(origin: GraphPoint(x: r.minX - 5, y: r.minY - 5), size: GraphSize(width: r.size.width + 10, height: r.size.height + 10))
            rectangles[id] = rect
            for x in Int(floor(rect.minX / 256))...Int(floor(rect.maxX / 256)) {
                for y in Int(floor(rect.minY / 256))...Int(floor(rect.maxY / 256)) { buckets[Cell(x: x, y: y), default: []].insert(id) }
            }
        }
    }
    private func candidates(_ a: GraphPoint, _ b: GraphPoint) -> Set<GraphNodeID> {
        let x0 = Int(floor(min(a.x, b.x) / 256)), x1 = Int(floor(max(a.x, b.x) / 256))
        let y0 = Int(floor(min(a.y, b.y) / 256)), y1 = Int(floor(max(a.y, b.y) / 256))
        guard Double(x1 - x0 + 1) * Double(y1 - y0 + 1) <= 4096 else { return Set(rectangles.keys) }
        var ids: Set<GraphNodeID> = []
        for x in x0...x1 { for y in y0...y1 { ids.formUnion(buckets[Cell(x: x, y: y)] ?? []) } }
        return ids
    }
    private func clear(_ a: GraphPoint, _ b: GraphPoint, ignoring: Set<GraphNodeID> = []) -> Bool {
        for id in candidates(a, b) where !ignoring.contains(id) {
            let r = rectangles[id]!
            if a.x == b.x {
                if a.x > r.minX && a.x < r.maxX && max(a.y,b.y) > r.minY && min(a.y,b.y) < r.maxY { return false }
            } else if a.y == b.y {
                if a.y > r.minY && a.y < r.maxY && max(a.x,b.x) > r.minX && min(a.x,b.x) < r.maxX { return false }
            } else { return false }
        }
        return true
    }
    mutating func route(_ connection: GraphConnection, sourcePort: Double = 0.5, targetPort: Double = 0.5, laneIndex: Int = 0) -> [GraphPoint]? {
        guard connection.source != connection.target,
              let s = layout.nodeBounds(connection.source), let t = layout.nodeBounds(connection.target),
              rectangles[connection.source] != nil, rectangles[connection.target] != nil else { return nil }
        let start = GraphPoint(x: s.maxX, y: s.minY + s.size.height * sourcePort)
        let end = GraphPoint(x: t.minX, y: t.minY + t.size.height * targetPort)
        let a = GraphPoint(x: start.x + 12 + 10 * sourcePort, y: start.y), b = GraphPoint(x: end.x - 12 - 10 * targetPort, y: end.y)
        guard clear(start, a, ignoring: [connection.source]), clear(b, end, ignoring: [connection.target]) else { return nil }
        let bounds = projectBounds[connection.source.projectID]
        let frame = bounds.map { GraphRect(origin: GraphPoint(x: $0.minX - 23, y: $0.minY - 12), size: GraphSize(width: $0.size.width + 46, height: $0.size.height + 36)) }
        func valid(_ points: [GraphPoint]) -> Bool { points.allSatisfy { frame?.contains($0) ?? true } && zip(points, points.dropFirst()).allSatisfy { clear($0, $1) } }
        if b.x >= a.x {
            let x = (a.x + b.x) / 2 + (sourcePort - targetPort) * min(12, (b.x-a.x)/4)
            let fast = [a, GraphPoint(x: x, y: a.y), GraphPoint(x: x, y: b.y), b]
            if valid(fast) { return simplify([start] + fast + [end]) }
        }
        // Prefer the row gutters inside the project, keeping the header clear.
        // Stable lane offsets separate neighboring relationships without moving nodes.
        if let bounds {
            let offsets = (0..<3).map { 12.0 + Double((max(0, laneIndex) + $0) % 3) * 6 }
            let lanes = offsets.flatMap { offset in [s.maxY + offset, t.maxY + offset] } + [min(s.minY,t.minY)-12, bounds.maxY+12, bounds.minY-12]
            for y in lanes {
                let path = [a,GraphPoint(x:a.x,y:y),GraphPoint(x:b.x,y:y),b]
                if valid(path) { return simplify([start] + path + [end]) }
            }
        }
        guard remainingSearchSteps > 0 else { return nil }
        // Nearby corners form an orthogonal visibility grid; global bounds provide outer escape lanes.
        let near = GraphRect(origin: GraphPoint(x: min(a.x,b.x)-240, y: min(a.y,b.y)-160),
                             size: GraphSize(width: abs(a.x-b.x)+480, height: abs(a.y-b.y)+320))
        let obstacles = rectangles.keys.filter { rectangles[$0]!.intersects(near) }.sorted {
            let p = rectangles[$0]!.center, q = rectangles[$1]!.center
            let dp = abs(p.x-(a.x+b.x)/2)+abs(p.y-(a.y+b.y)/2)
            let dq = abs(q.x-(a.x+b.x)/2)+abs(q.y-(a.y+b.y)/2)
            return dp == dq ? $0 < $1 : dp < dq
        }.prefix(24)
        var xs: Set<Double> = [a.x, b.x], ys: Set<Double> = [a.y, b.y]
        for id in obstacles { let r = rectangles[id]!; xs.formUnion([r.minX-6,r.maxX+6]); ys.formUnion([r.minY-6,r.maxY+6]) }
        if let r = frame { xs.formUnion([r.minX,r.maxX]); ys.formUnion([r.minY,r.maxY]); xs = Set(xs.filter { $0 >= r.minX && $0 <= r.maxX }); ys = Set(ys.filter { $0 >= r.minY && $0 <= r.maxY }) }
        let x = xs.sorted(), y = ys.sorted(), width = x.count
        let first = y.firstIndex(of:a.y)! * width + x.firstIndex(of:a.x)!
        let last = y.firstIndex(of:b.y)! * width + x.firstIndex(of:b.x)!
        func point(_ i: Int) -> GraphPoint { GraphPoint(x:x[i % width],y:y[i / width]) }
        var open: Set<Int> = [first], cost = [first:0.0], previous: [Int:Int] = [:], closed: Set<Int> = []
        var steps = 0
        while !open.isEmpty && steps < 1024 && remainingSearchSteps > 0 {
            steps += 1; remainingSearchSteps -= 1
            let current = open.min {
                let p = point($0), q = point($1)
                let f = cost[$0]! + abs(p.x-b.x)+abs(p.y-b.y), g = cost[$1]! + abs(q.x-b.x)+abs(q.y-b.y)
                return f == g ? $0 < $1 : f < g
            }!
            if current == last {
                var path = [b], i = last
                while let parent = previous[i] { path.append(point(parent)); i = parent }
                return simplify([start] + path.reversed() + [end])
            }
            open.remove(current); closed.insert(current)
            let col = current % width, row = current / width
            let adjacent = [(col-1,row),(col+1,row),(col,row-1),(col,row+1)].filter { $0.0 >= 0 && $0.0 < width && $0.1 >= 0 && $0.1 < y.count }.map { $0.1 * width + $0.0 }
            for next in adjacent where !closed.contains(next) {
                let p = point(current), q = point(next)
                guard clear(p,q) else { continue }
                let value = cost[current]! + abs(p.x-q.x)+abs(p.y-q.y)
                if value < cost[next, default: .infinity] { cost[next] = value; previous[next] = current; open.insert(next) }
            }
        }
        return nil
    }
    private func simplify(_ points: [GraphPoint]) -> [GraphPoint] {
        var result: [GraphPoint] = []
        for p in points where result.last != p {
            if result.count >= 2 {
                let a = result[result.count-2], b = result[result.count-1]
                if (a.x == b.x && b.x == p.x) || (a.y == b.y && b.y == p.y) { result.removeLast() }
            }
            result.append(p)
        }
        return result
    }
}
