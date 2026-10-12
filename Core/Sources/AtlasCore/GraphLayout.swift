import Foundation

public struct GraphNodeID: Codable, Hashable, Comparable, Sendable {
    public let projectID: String
    public let areaID: String
    public init(projectID: String, areaID: String) { self.projectID = projectID; self.areaID = areaID }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.projectID == rhs.projectID ? lhs.areaID < rhs.areaID : lhs.projectID < rhs.projectID
    }
}

public struct GraphConnection: Hashable, Sendable {
    public let source: GraphNodeID
    public let target: GraphNodeID
    public init(source: GraphNodeID, target: GraphNodeID) { self.source = source; self.target = target }
}

/// Only topology participates in layout; titles, revisions, coverage and session status do not.
public struct GraphLayoutInput: Sendable {
    public var nodes: [GraphNodeID]
    public var connections: [GraphConnection]
    public init(nodes: [GraphNodeID], connections: [GraphConnection]) {
        self.nodes = nodes; self.connections = connections
    }
    public init(snapshots: [ProjectGraphSnapshot]) {
        nodes = snapshots.flatMap { graph in graph.areas.map { GraphNodeID(projectID: graph.projectID, areaID: $0.id) } }
        connections = snapshots.flatMap { graph in
            graph.edges.map { GraphConnection(source: GraphNodeID(projectID: graph.projectID, areaID: $0.sourceAreaID),
                                             target: GraphNodeID(projectID: graph.projectID, areaID: $0.targetAreaID)) }
        }
    }
}

public struct GraphLayout: Equatable, Sendable {
    public var positions: [GraphNodeID: GraphPoint]
    public init(positions: [GraphNodeID: GraphPoint] = [:]) { self.positions = positions }
    public func nodeBounds(_ id: GraphNodeID) -> GraphRect? {
        positions[id].map { GraphRect(origin: $0, size: GraphMetrics.nodeSize) }
    }
    public func bounds(for nodes: Set<GraphNodeID>? = nil) -> GraphRect? {
        positions.reduce(nil as GraphRect?) { result, entry in
            guard nodes?.contains(entry.key) ?? true else { return result }
            let rect = GraphRect(origin: entry.value, size: GraphMetrics.nodeSize)
            return result.map { $0.union(rect) } ?? rect
        }
    }
    public func projectBounds(_ projectID: String) -> GraphRect? {
        bounds(for: Set(positions.keys.filter { $0.projectID == projectID }))
    }
    public func hitTest(worldPoint: GraphPoint) -> GraphNodeID? {
        // Stable precedence also handles intentionally overlapping manually placed nodes.
        positions.keys.sorted().first { nodeBounds($0)?.contains(worldPoint) == true }
    }
    public func visibleNodes(in worldBounds: GraphRect) -> [GraphNodeID] {
        positions.keys.filter { nodeBounds($0)?.intersects(worldBounds) == true }.sorted()
    }
    /// Overview self-loops are suppressed; their evidence remains available in the graph contract.
    public func route(_ connection: GraphConnection) -> [GraphPoint]? {
        guard connection.source != connection.target,
              let source = nodeBounds(connection.source), let target = nodeBounds(connection.target) else { return nil }
        let start = GraphPoint(x: source.maxX, y: source.center.y)
        let end = GraphPoint(x: target.minX, y: target.center.y)
        if end.x > start.x {
            let middle = (start.x + end.x) / 2
            return [start, GraphPoint(x: middle, y: start.y), GraphPoint(x: middle, y: end.y), end]
        }
        let top = min(source.minY, target.minY) - GraphMetrics.rowGap / 2
        return [start, GraphPoint(x: start.x + 16, y: start.y), GraphPoint(x: start.x + 16, y: top),
                GraphPoint(x: end.x - 16, y: top), GraphPoint(x: end.x - 16, y: end.y), end]
    }
}

public enum GraphLayoutEngine {
    /// Pack project groups while preserving each area's position relative to its siblings.
    public static func compactProjects(_ layout: GraphLayout) -> GraphLayout {
        let groups = Set(layout.positions.keys.map(\.projectID)).compactMap { id in
            layout.projectBounds(id).map { (id, $0) }
        }.sorted { a, b in
            if a.1.minY != b.1.minY { return a.1.minY < b.1.minY }
            if a.1.minX != b.1.minX { return a.1.minX < b.1.minX }
            return a.0 < b.0
        }
        var result = layout
        var y = 0.0
        for (project, bounds) in groups {
            for (id, point) in layout.positions where id.projectID == project {
                result.positions[id] = GraphPoint(x: point.x - bounds.minX, y: point.y - bounds.minY + y)
            }
            y += bounds.size.height + GraphMetrics.projectGap
        }
        return result
    }

    /// Scoped Arrange retains other projects and places the newly ranked group near its previous origin.
    public static func arrangeProject(_ projectID: String, in input: GraphLayoutInput, preserving saved: GraphLayout,
                                      reserving reserved: GraphLayout = GraphLayout()) -> GraphLayout {
        var result = layout(input, preserving: saved, reserving: reserved)
        let scoped = GraphLayoutInput(nodes: input.nodes.filter { $0.projectID == projectID },
                                      connections: input.connections.filter { $0.source.projectID == projectID })
        let arranged = layout(scoped, arrange: true)
        guard let bounds = arranged.bounds() else { return result }
        let oldOrigin = result.projectBounds(projectID)?.origin ?? GraphPoint(x: 0, y: 0)
        let occupied = GraphLayout(positions: reserved.positions.filter { WorkspaceLayoutPreferences.validPosition($0.value) }
            .merging(result.positions) { _, loaded in loaded })
        let otherProjects = Set(occupied.positions.keys.map(\.projectID)).subtracting([projectID])
        let otherBounds = otherProjects.sorted().compactMap { occupied.projectBounds($0) }.sorted { $0.minY < $1.minY }
        var origin = oldOrigin
        for other in otherBounds {
            if GraphRect(origin: origin, size: bounds.size).intersects(other) { origin.y = other.maxY + GraphMetrics.projectGap }
        }
        result.positions = result.positions.filter { $0.key.projectID != projectID }
        for (id, point) in arranged.positions {
            result.positions[id] = GraphPoint(x: point.x + origin.x - bounds.minX, y: point.y + origin.y - bounds.minY)
        }
        return result
    }

    /// Arrange ignores loaded saved placement. Unloaded project reservations only
    /// occupy space; they never become nodes in the returned layout.
    public static func layout(_ input: GraphLayoutInput, preserving saved: GraphLayout = GraphLayout(),
                              reserving reserved: GraphLayout = GraphLayout(), arrange: Bool = false) -> GraphLayout {
        let nodes = Array(Set(input.nodes)).sorted()
        let valid = Set(nodes)
        let edges = Set(input.connections.filter {
            valid.contains($0.source) && valid.contains($0.target) && $0.source.projectID == $0.target.projectID
        })
        let automatic = initial(nodes: nodes, edges: edges)
        let reservations = reserved.positions.filter { !valid.contains($0.key) && WorkspaceLayoutPreferences.validPosition($0.value) }
        var retained = arrange ? [:] : saved.positions.filter { valid.contains($0.key) && WorkspaceLayoutPreferences.validPosition($0.value) }
        guard !retained.isEmpty || !reservations.isEmpty else { return automatic }
        let original = retained
        // Independently arriving projects must keep their automatic internal layout
        // and form a separate group, rather than filling holes inside another project.
        let existingProjects = Set(original.keys.map(\.projectID))
        let newProjects = Set(nodes.map(\.projectID)).subtracting(existingProjects)
        let grouped = Dictionary(grouping: nodes, by: \.projectID)
        for project in newProjects.sorted() {
            guard let bounds = automatic.projectBounds(project) else { continue }
            let occupied = reservations.merging(retained) { _, loaded in loaded }
            let originY = (GraphLayout(positions: occupied).bounds()?.maxY ?? -GraphMetrics.projectGap) + GraphMetrics.projectGap
            for id in grouped[project] ?? [] {
                let point = automatic.positions[id]!
                retained[id] = GraphPoint(x: point.x - bounds.minX, y: point.y - bounds.minY + originY)
            }
        }
        var occupancy = Occupancy(positions: reservations.merging(retained) { _, loaded in loaded })
        var projectAnchors: [String: GraphPoint] = [:]
        for id in original.keys.sorted() { if projectAnchors[id.projectID] == nil { projectAnchors[id.projectID] = original[id] } }
        var neighbors: [GraphNodeID: [GraphNodeID]] = [:]
        for edge in edges { neighbors[edge.source, default: []].append(edge.target); neighbors[edge.target, default: []].append(edge.source) }
        var nextSlot: [GraphPoint: Int] = [:]
        for id in nodes where retained[id] == nil {
            let neighbor = (neighbors[id] ?? []).sorted().first { retained[$0] != nil }
            let anchor = neighbor.flatMap { retained[$0] } ?? projectAnchors[id.projectID]
            let preferred: GraphPoint
            if let anchor { preferred = GraphPoint(x: anchor.x, y: anchor.y + GraphMetrics.nodeSize.height + GraphMetrics.rowGap) }
            else { preferred = automatic.positions[id]! }
            // A compact grid grows near the group's anchor; spatial buckets avoid scanning all rectangles.
            var slot = nextSlot[preferred, default: 0]
            var point: GraphPoint
            repeat {
                point = GraphPoint(x: preferred.x + Double(slot % 5) * (GraphMetrics.nodeSize.width + GraphMetrics.columnGap),
                                   y: preferred.y + Double(slot / 5) * (GraphMetrics.nodeSize.height + GraphMetrics.rowGap))
                slot += 1
            } while occupancy.overlaps(point)
            nextSlot[preferred] = slot
            retained[id] = point; occupancy.insert(point)
            if projectAnchors[id.projectID] == nil { projectAnchors[id.projectID] = point }
        }
        return GraphLayout(positions: retained)
    }

    private static func initial(nodes: [GraphNodeID], edges: Set<GraphConnection>) -> GraphLayout {
        let groups = Dictionary(grouping: nodes, by: \.projectID)
        let edgesByProject = Dictionary(grouping: edges, by: { $0.source.projectID })
        var positions: [GraphNodeID: GraphPoint] = [:]
        var projectY = 0.0
        for project in groups.keys.sorted() {
            let members = groups[project]!
            let index = Dictionary(uniqueKeysWithValues: members.enumerated().map { ($0.element, $0.offset) })
            var adjacency = Array(repeating: [Int](), count: members.count)
            var reverse = adjacency
            for edge in edgesByProject[project] ?? [] {
                let from = index[edge.source]!, to = index[edge.target]!
                adjacency[from].append(to); reverse[to].append(from)
            }
            for i in members.indices { adjacency[i].sort(); reverse[i].sort() }
            // Iterative Kosaraju traversal avoids stack overflow on deep dependency chains.
            var visited = Set<Int>(), order: [Int] = []
            for start in members.indices where !visited.contains(start) {
                visited.insert(start)
                var stack = [(start, 0)]
                while let (node, child) = stack.last {
                    if child < adjacency[node].count {
                        stack[stack.count - 1].1 += 1
                        let next = adjacency[node][child]
                        if visited.insert(next).inserted { stack.append((next, 0)) }
                    } else { order.append(node); stack.removeLast() }
                }
            }
            var component = Array(repeating: -1, count: members.count), strong: [[Int]] = []
            for start in order.reversed() where component[start] == -1 {
                let group = strong.count
                component[start] = group
                var stack = [start], collected: [Int] = []
                while let node = stack.popLast() {
                    collected.append(node)
                    for next in reverse[node] where component[next] == -1 { component[next] = group; stack.append(next) }
                }
                strong.append(collected.sorted())
            }
            var outgoing = Array(repeating: Set<Int>(), count: strong.count)
            var incoming = Array(repeating: 0, count: strong.count)
            var undirected = Array(repeating: Set<Int>(), count: strong.count)
            for from in members.indices {
                for to in adjacency[from] where component[from] != component[to] {
                    let a = component[from], b = component[to]
                    if outgoing[a].insert(b).inserted { incoming[b] += 1 }
                    undirected[a].insert(b); undirected[b].insert(a)
                }
            }
            var queue = strong.indices.filter { incoming[$0] == 0 }, cursor = 0
            var rank = Array(repeating: 0, count: strong.count)
            while cursor < queue.count {
                let node = queue[cursor]; cursor += 1
                for next in outgoing[node].sorted() {
                    rank[next] = max(rank[next], rank[node] + 1)
                    incoming[next] -= 1
                    if incoming[next] == 0 { queue.append(next) }
                }
            }
            let sortedGroups = strong.indices.sorted { strong[$0][0] < strong[$1][0] }
            var packed = Set<Int>(), shelfX = 0.0, shelfY = 0.0, shelfHeight = 0.0
            for start in sortedGroups where !packed.contains(start) {
                var weak = [start], scan = 0
                packed.insert(start)
                while scan < weak.count {
                    let node = weak[scan]; scan += 1
                    for next in undirected[node].sorted() where packed.insert(next).inserted { weak.append(next) }
                }
                let layers = Dictionary(grouping: weak, by: { rank[$0] })
                var local: [Int: GraphPoint] = [:], height = 0.0
                for layer in layers.keys.sorted() {
                    var y = 0.0
                    for group in layers[layer]!.sorted(by: { strong[$0][0] < strong[$1][0] }) {
                        for node in strong[group] {
                            local[node] = GraphPoint(x: Double(layer) * (GraphMetrics.nodeSize.width + GraphMetrics.columnGap), y: y)
                            y += GraphMetrics.nodeSize.height + GraphMetrics.rowGap
                        }
                    }
                    height = max(height, y - GraphMetrics.rowGap)
                }
                let width = Double(layers.keys.max() ?? 0) * (GraphMetrics.nodeSize.width + GraphMetrics.columnGap) + GraphMetrics.nodeSize.width
                if shelfX > 0 && shelfX + width > GraphMetrics.packingWidth {
                    shelfX = 0; shelfY += shelfHeight + GraphMetrics.componentGap; shelfHeight = 0
                }
                for (node, point) in local { positions[members[node]] = GraphPoint(x: point.x + shelfX, y: point.y + shelfY + projectY) }
                shelfX += width + GraphMetrics.componentGap; shelfHeight = max(shelfHeight, height)
            }
            projectY += shelfY + shelfHeight + GraphMetrics.projectGap
        }
        return GraphLayout(positions: positions)
    }

    private struct Occupancy {
        struct Cell: Hashable { let x: Int; let y: Int }
        var buckets: [Cell: [GraphRect]] = [:]
        init(positions: [GraphNodeID: GraphPoint]) { for point in positions.values { insert(point) } }
        func cells(_ rect: GraphRect) -> [Cell] {
            let width = GraphMetrics.nodeSize.width, height = GraphMetrics.nodeSize.height
            return (Int(floor(rect.minX / width))...Int(floor(rect.maxX / width))).flatMap { x in
                (Int(floor(rect.minY / height))...Int(floor(rect.maxY / height))).map { Cell(x: x, y: $0) }
            }
        }
        mutating func insert(_ point: GraphPoint) {
            let rect = GraphRect(origin: point, size: GraphMetrics.nodeSize)
            for cell in cells(rect) { buckets[cell, default: []].append(rect) }
        }
        func overlaps(_ point: GraphPoint) -> Bool {
            let rect = GraphRect(origin: point, size: GraphMetrics.nodeSize)
            return cells(rect).contains { buckets[$0, default: []].contains { $0.intersects(rect) } }
        }
    }
}
