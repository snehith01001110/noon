import Foundation

/// Reference layout engine for the scene contract. It extends `GraphLayoutEngine`'s
/// rank/shelf approach to size bins, groups (focus scenes) and ports, routes edges
/// orthogonally through the channels between columns and places each label at a
/// channel segment midpoint. It is not meant to be beautiful: it exists so the ELK
/// helper (SM02) has a baseline and so tests run without a helper process.
public struct NativeSceneLayout: SceneLayoutEngine {
    public static let engineIdentity = SceneEngineIdentity(id: "atlas.native-reference", version: "1")
    public var identity: SceneEngineIdentity { Self.engineIdentity }
    public init() {}

    public func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry { try Self.layout(input) }

    public static func layout(_ input: SceneLayoutInput) throws -> SceneGeometry {
        let scene = try SceneValidator.validate(input)
        var builder = Builder(scene: scene)
        let geometry = builder.run()
        try SceneValidator.validate(geometry, for: scene)
        return geometry
    }

    enum Metrics {
        static let rowGap = 32.0
        static let plainGap = 80.0
        /// Widest label bin (160) plus 8 pt clearance on each side.
        static let labelGap = 176.0
        static let packingWidth = 1600.0
        static let laneStep = 8.0
        static let labelClearance = 4.0
        static let labelSearchSteps = 48
    }

    private enum EdgePlan {
        case sibling(source: Int, target: Int)
        case selfLoop(Int)
        /// One endpoint is a group containing the other; routed inside that group's frame.
        case ancestor(group: Int)
    }

    private struct Slot {
        var rank = 0
        var component = 0
        var columnLeft = 0.0
        var columnRight = 0.0
        var componentTop = 0.0
    }

    /// Works in layout space: a `down` scene is laid out transposed as `right` and transposed back at the end.
    private struct Builder {
        let scene: ValidatedScene
        let input: SceneLayoutInput
        let transposed: Bool
        var size: [GraphSize]
        /// Origin relative to the parent's frame (or the scene root).
        var position: [GraphPoint]
        /// Port centers relative to their owner's frame, canonical port order.
        var portCenters: [[GraphPoint]]
        var plans: [EdgePlan] = []
        var container: [Int] = []
        var routes: [[GraphPoint]]
        var labels: [SceneRect?]
        var unplaced: [Int] = []
        var slots: [Slot]
        /// Incoming minus outgoing edge ends per port; lookup only.
        let portBalance: [String: Int]

        init(scene: ValidatedScene) {
            self.scene = scene
            input = scene.input
            transposed = input.options.direction == .down
            let count = input.nodes.count
            size = Array(repeating: GraphSize(width: 0, height: 0), count: count)
            position = Array(repeating: GraphPoint(x: 0, y: 0), count: count)
            portCenters = Array(repeating: [], count: count)
            routes = Array(repeating: [], count: input.edges.count)
            labels = Array(repeating: nil, count: input.edges.count)
            slots = Array(repeating: Slot(), count: count)
            var balance: [String: Int] = [:]
            for edge in input.edges {
                if let port = edge.sourcePort { balance[port, default: 0] -= 1 }
                if let port = edge.targetPort { balance[port, default: 0] += 1 }
            }
            portBalance = balance
        }

        func flip(_ size: GraphSize) -> GraphSize { transposed ? GraphSize(width: size.height, height: size.width) : size }

        func layoutSide(_ side: ScenePortSide) -> ScenePortSide {
            guard transposed else { return side }
            switch side {
            case .east: return .south
            case .south: return .east
            case .west: return .north
            case .north: return .west
            }
        }

        mutating func run() -> SceneGeometry {
            planEdges()
            for index in input.nodes.indices where input.nodes[index].kind != .group {
                size[index] = flip(SceneBinTable.size(input.nodes[index].sizeBin!))
                placePorts(index)
            }
            // Deepest groups first, so every group is sized before its parent lays it out.
            let groups = input.nodes.indices.filter { input.nodes[$0].kind == .group }
                .sorted { scene.depth[$0] != scene.depth[$1] ? scene.depth[$0] > scene.depth[$1] : $0 < $1 }
            for group in groups { layoutContainer(group) }
            layoutContainer(-1)
            return finish()
        }

        // MARK: Edge planning

        func chain(_ node: Int) -> [Int] {
            var result = [node], current = node
            while scene.parent[current] != -1 { current = scene.parent[current]; result.append(current) }
            return result
        }

        mutating func planEdges() {
            for edge in input.edges {
                let source = scene.nodeIndex[edge.source]!, target = scene.nodeIndex[edge.target]!
                let sourceChain = chain(source), targetChain = chain(target)
                if source == target {
                    plans.append(.selfLoop(source)); container.append(scene.parent[source])
                } else if targetChain.contains(source) {
                    plans.append(.ancestor(group: source)); container.append(source)
                } else if sourceChain.contains(target) {
                    plans.append(.ancestor(group: target)); container.append(target)
                } else {
                    let targetContainers = targetChain.map { scene.parent[$0] }
                    let common = sourceChain.map { scene.parent[$0] }.first { targetContainers.contains($0) } ?? -1
                    let liftedSource = sourceChain.first { scene.parent[$0] == common }!
                    let liftedTarget = targetChain.first { scene.parent[$0] == common }!
                    plans.append(.sibling(source: liftedSource, target: liftedTarget)); container.append(common)
                }
            }
        }

        // MARK: Ports and attachment

        /// Layout-space side for each port. Declared sides are kept; unsided ports prefer the
        /// side their edges flow through and spill to other sides when a bin's side is full.
        func portSides(_ node: Int) -> [ScenePortSide] {
            let ports = input.nodes[node].ports, bin = input.nodes[node].sizeBin
            var sides = ports.map { $0.side.map(layoutSide) ?? .east }
            var used = Array(repeating: 0, count: ScenePortSide.allCases.count)
            func slot(_ side: ScenePortSide) -> Int { ScenePortSide.allCases.firstIndex(of: side)! }
            for (index, port) in ports.enumerated() where port.side != nil { used[slot(sides[index])] += 1 }
            for (index, port) in ports.enumerated() where port.side == nil {
                let preferred: ScenePortSide = portBalance[port.id, default: 0] > 0 ? .west : .east
                let order: [ScenePortSide] = [preferred, preferred == .east ? .west : .east, .south, .north]
                // Validation guarantees the unsided ports fit somewhere on a bin.
                let side = bin.flatMap { bin in order.first { used[slot($0)] < SceneBinTable.portCapacity(bin, layoutSide($0)) } } ?? preferred
                sides[index] = side; used[slot(side)] += 1
            }
            return sides
        }

        mutating func placePorts(_ node: Int) {
            let ports = input.nodes[node].ports
            guard !ports.isEmpty else { return }
            let sides = portSides(node)
            if input.nodes[node].kind == .group {
                // Groups grow so their ports keep the pitch.
                let pitch = SceneBinTable.portPitch
                let along = { (side: ScenePortSide) in Double(sides.filter { $0 == side }.count) * pitch }
                size[node] = GraphSize(width: max(size[node].width, along(.north), along(.south)),
                                       height: max(size[node].height, along(.east), along(.west)))
            }
            let frame = size[node]
            var centers = Array(repeating: GraphPoint(x: 0, y: 0), count: ports.count)
            for side in ScenePortSide.allCases {
                let members = ports.indices.filter { sides[$0] == side }
                for (rank, port) in members.enumerated() {
                    let fraction = Double(rank + 1) / Double(members.count + 1)
                    switch side {
                    case .east: centers[port] = GraphPoint(x: frame.width, y: q(frame.height * fraction))
                    case .west: centers[port] = GraphPoint(x: 0, y: q(frame.height * fraction))
                    case .north: centers[port] = GraphPoint(x: q(frame.width * fraction), y: 0)
                    case .south: centers[port] = GraphPoint(x: q(frame.width * fraction), y: frame.height)
                    }
                }
            }
            portCenters[node] = centers
        }

        /// Origin of `node`'s frame in the coordinate space of `container` (-1 = scene root).
        func origin(_ node: Int, in container: Int) -> GraphPoint {
            var point = position[node], current = scene.parent[node]
            while current != container && current != -1 {
                point = GraphPoint(x: point.x + position[current].x, y: point.y + position[current].y)
                current = scene.parent[current]
            }
            return point
        }

        func frame(_ node: Int, in container: Int) -> SceneRect {
            let point = origin(node, in: container)
            return SceneRect(x: point.x, y: point.y, width: size[node].width, height: size[node].height)
        }

        func portCenter(_ node: Int, _ port: String, in container: Int) -> GraphPoint {
            let index = input.nodes[node].ports.firstIndex { $0.id == port }!
            let point = origin(node, in: container), center = portCenters[node][index]
            return GraphPoint(x: point.x + center.x, y: point.y + center.y)
        }

        /// Sources leave from the right side and targets enter from the left unless a port is given.
        func attach(_ node: Int, port: String?, outgoing: Bool, in container: Int) -> GraphPoint {
            if let port { return portCenter(node, port, in: container) }
            let rect = frame(node, in: container)
            return GraphPoint(x: outgoing ? rect.maxX : rect.minX, y: q(rect.minY + rect.height / 2))
        }

        // MARK: Containers

        mutating func layoutContainer(_ owner: Int) {
            let items = owner == -1 ? input.nodes.indices.filter { scene.parent[$0] == -1 } : scene.children[owner]
            var local: [Int: Int] = [:]
            for (offset, item) in items.enumerated() { local[item] = offset }
            let edges = input.edges.indices.filter { container[$0] == owner }
            var adjacency = Array(repeating: [Int](), count: items.count)
            var labelled = false
            for edge in edges {
                switch plans[edge] {
                case let .sibling(source, target):
                    adjacency[local[source]!].append(local[target]!)
                    labelled = labelled || input.edges[edge].labelBin != nil
                case .selfLoop:
                    labelled = labelled || input.edges[edge].labelBin != nil
                case .ancestor: break
                }
            }
            adjacency = adjacency.map { Array(Set($0)).sorted() }
            let gap = labelled ? Metrics.labelGap : Metrics.plainGap
            place(items, adjacency: adjacency, gap: gap)

            var obstacles = SceneGrid(), placed = SceneGrid(), lanes: [Int: Int] = [:]
            // Inflated by half a port, so labels also clear ports protruding from item outlines.
            for item in items { obstacles.insert(frame(item, in: owner).insetBy(-SceneBinTable.portSize.width / 2), item) }
            for edge in edges {
                let liftedSource: Int, liftedTarget: Int
                switch plans[edge] {
                case let .sibling(a, b): liftedSource = a; liftedTarget = b
                case let .selfLoop(node): liftedSource = node; liftedTarget = node
                case .ancestor: continue // routed once this group's frame and ports exist
                }
                let spec = input.edges[edge]
                let source = scene.nodeIndex[spec.source]!, target = scene.nodeIndex[spec.target]!
                let start = attach(source, port: spec.sourcePort, outgoing: true, in: owner)
                let end = attach(target, port: spec.targetPort, outgoing: false, in: owner)
                let from = slots[liftedSource], to = slots[liftedTarget]
                let channel = from.columnRight + gap / 2
                var points: [GraphPoint]
                if liftedSource != liftedTarget && from.rank < to.rank {
                    points = [start, GraphPoint(x: channel, y: start.y), GraphPoint(x: channel, y: end.y), end]
                } else {
                    let lane = lanes[from.component, default: 0]
                    lanes[from.component] = lane + 1
                    let top = from.componentTop - Metrics.laneStep * Double(lane + 1)
                    let back = to.columnLeft - gap / 2
                    points = [start, GraphPoint(x: channel, y: start.y), GraphPoint(x: channel, y: top),
                              GraphPoint(x: back, y: top), GraphPoint(x: back, y: end.y), end]
                }
                routes[edge] = simplify(points)
                if let bin = spec.labelBin {
                    let label = flip(SceneBinTable.size(bin))
                    let anchor = q((start.y + end.y) / 2 - label.height / 2)
                    labels[edge] = findLabel(x: channel - label.width / 2, y: anchor, size: label, within: nil,
                                             obstacles: obstacles, placed: &placed, tag: edge)
                    if labels[edge] == nil { unplaced.append(edge) }
                }
            }

            guard owner != -1 else { return }
            // Size the group around its content, then place its ports and route edges to its own descendants.
            var bounds: SceneRect?
            func include(_ rect: SceneRect) { bounds = bounds.map { union($0, rect) } ?? rect }
            for item in items { include(frame(item, in: owner)) }
            for edge in edges { for point in routes[edge] { include(SceneRect(x: point.x, y: point.y, width: 0, height: 0)) } }
            for edge in edges { if let label = labels[edge] { include(label) } }
            let content = bounds ?? SceneRect(x: 0, y: 0, width: 0, height: 0)
            let pad = SceneBinTable.groupPadding, header = SceneBinTable.groupHeader
            let headerX = transposed ? header : 0, headerY = transposed ? 0 : header
            let shift = GraphPoint(x: pad + headerX - content.minX, y: pad + headerY - content.minY)
            for item in items { position[item] = GraphPoint(x: position[item].x + shift.x, y: position[item].y + shift.y) }
            for edge in edges {
                routes[edge] = routes[edge].map { GraphPoint(x: $0.x + shift.x, y: $0.y + shift.y) }
                labels[edge] = labels[edge].map { SceneRect(x: $0.x + shift.x, y: $0.y + shift.y, width: $0.width, height: $0.height) }
            }
            size[owner] = GraphSize(width: content.width + 2 * pad + headerX, height: content.height + 2 * pad + headerY)
            placePorts(owner)

            let groupFrame = SceneRect(x: 0, y: 0, width: size[owner].width, height: size[owner].height)
            obstacles = SceneGrid(); placed = SceneGrid()
            for item in items { obstacles.insert(frame(item, in: owner).insetBy(-SceneBinTable.portSize.width / 2), item) }
            let half = SceneBinTable.portSize.width / 2
            for center in portCenters[owner] {
                obstacles.insert(SceneRect(x: center.x - half, y: center.y - half, width: 2 * half, height: 2 * half), owner)
            }
            for edge in edges { if let label = labels[edge] { placed.insert(label, edge) } }
            for edge in edges {
                guard case .ancestor = plans[edge] else { continue }
                let spec = input.edges[edge]
                let sourceIsGroup = scene.nodeIndex[spec.source]! == owner
                let inner = scene.nodeIndex[sourceIsGroup ? spec.target : spec.source]!
                let outerPort = sourceIsGroup ? spec.sourcePort : spec.targetPort
                let innerPort = sourceIsGroup ? spec.targetPort : spec.sourcePort
                let outer = outerPort.map { portCenter(owner, $0, in: owner) }
                    ?? GraphPoint(x: sourceIsGroup ? 0 : groupFrame.width, y: q(groupFrame.height / 2))
                let innerFrame = frame(inner, in: owner)
                let innerPoint = innerPort.map { portCenter(inner, $0, in: owner) }
                    ?? GraphPoint(x: outer.x <= innerFrame.minX + innerFrame.width / 2 ? innerFrame.minX : innerFrame.maxX,
                                  y: q(innerFrame.minY + innerFrame.height / 2))
                let start = sourceIsGroup ? outer : innerPoint, end = sourceIsGroup ? innerPoint : outer
                let middle = q((start.x + end.x) / 2)
                routes[edge] = simplify([start, GraphPoint(x: middle, y: start.y), GraphPoint(x: middle, y: end.y), end])
                if let bin = spec.labelBin {
                    let label = flip(SceneBinTable.size(bin))
                    labels[edge] = findLabel(x: q(middle - label.width / 2), y: q((start.y + end.y) / 2 - label.height / 2), size: label,
                                             within: groupFrame, obstacles: obstacles, placed: &placed, tag: edge)
                    if labels[edge] == nil { unplaced.append(edge) }
                }
            }
        }

        /// Rank strongly connected components by longest path, columns by rank, weak components packed on shelves.
        mutating func place(_ items: [Int], adjacency: [[Int]], gap: Double) {
            let (component, strong) = strongComponents(adjacency)
            var outgoing = Array(repeating: Set<Int>(), count: strong.count)
            var incoming = Array(repeating: 0, count: strong.count)
            var undirected = Array(repeating: Set<Int>(), count: strong.count)
            for from in items.indices {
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
            let order = strong.indices.sorted { strong[$0][0] < strong[$1][0] }
            var packed = Set<Int>(), shelfX = 0.0, shelfY = 0.0, shelfHeight = 0.0, weakIndex = 0
            for start in order where !packed.contains(start) {
                var weak = [start], scan = 0
                packed.insert(start)
                while scan < weak.count {
                    let node = weak[scan]; scan += 1
                    for next in undirected[node].sorted() where packed.insert(next).inserted { weak.append(next) }
                }
                let ranks = Array(Set(weak.map { rank[$0] })).sorted()
                var columnX: [Int: Double] = [:], columnWidth: [Int: Double] = [:], x = 0.0
                for layer in ranks {
                    let width = weak.filter { rank[$0] == layer }.flatMap { strong[$0] }.map { size[items[$0]].width }.max() ?? 0
                    columnX[layer] = x; columnWidth[layer] = width
                    x += width + gap
                }
                let width = x - gap
                if shelfX > 0 && shelfX + width > Metrics.packingWidth {
                    shelfX = 0; shelfY += shelfHeight + gap; shelfHeight = 0
                }
                for layer in ranks {
                    var y = 0.0
                    for group in weak.filter({ rank[$0] == layer }).sorted(by: { strong[$0][0] < strong[$1][0] }) {
                        for member in strong[group] {
                            let item = items[member]
                            position[item] = GraphPoint(x: shelfX + columnX[layer]!, y: shelfY + y)
                            slots[item] = Slot(rank: layer, component: weakIndex, columnLeft: shelfX + columnX[layer]!,
                                               columnRight: shelfX + columnX[layer]! + columnWidth[layer]!, componentTop: shelfY)
                            y += size[item].height + Metrics.rowGap
                        }
                    }
                    shelfHeight = max(shelfHeight, y - Metrics.rowGap)
                }
                shelfX += width + gap
                weakIndex += 1
            }
        }

        /// Iterative Kosaraju over sorted adjacency; members of each component are sorted.
        func strongComponents(_ adjacency: [[Int]]) -> (component: [Int], groups: [[Int]]) {
            var reverse = Array(repeating: [Int](), count: adjacency.count)
            for (from, targets) in adjacency.enumerated() { for to in targets { reverse[to].append(from) } }
            var visited = Array(repeating: false, count: adjacency.count), order: [Int] = []
            for start in adjacency.indices where !visited[start] {
                visited[start] = true
                var stack = [(start, 0)]
                while let (node, child) = stack.last {
                    if child < adjacency[node].count {
                        stack[stack.count - 1].1 += 1
                        let next = adjacency[node][child]
                        if !visited[next] { visited[next] = true; stack.append((next, 0)) }
                    } else { order.append(node); stack.removeLast() }
                }
            }
            var component = Array(repeating: -1, count: adjacency.count), groups: [[Int]] = []
            for start in order.reversed() where component[start] == -1 {
                let group = groups.count
                component[start] = group
                var stack = [start], collected: [Int] = []
                while let node = stack.popLast() {
                    collected.append(node)
                    for next in reverse[node] where component[next] == -1 { component[next] = group; stack.append(next) }
                }
                groups.append(collected.sorted())
            }
            return (component, groups)
        }

        // MARK: Labels

        /// Tries the segment midpoint, then steps away from it along the channel; nil if every candidate collides.
        func findLabel(x: Double, y: Double, size: GraphSize, within bounds: SceneRect?, obstacles: SceneGrid,
                       placed: inout SceneGrid, tag: Int) -> SceneRect? {
            let step = size.height + Metrics.labelClearance
            for attempt in 0 ... 2 * Metrics.labelSearchSteps {
                let offset = Double((attempt + 1) / 2) * (attempt % 2 == 0 ? 1 : -1)
                let candidate = SceneRect(x: q(x), y: q(y + offset * step), width: size.width, height: size.height)
                if let bounds, !bounds.contains(candidate) { continue }
                let padded = candidate.insetBy(-Metrics.labelClearance / 2)
                if obstacles.firstIntersection(padded) == nil && placed.firstIntersection(padded) == nil {
                    placed.insert(candidate, tag)
                    return candidate
                }
            }
            return nil
        }

        // MARK: Output

        mutating func finish() -> SceneGeometry {
            let count = input.nodes.count
            var absolute = Array(repeating: SceneRect(x: 0, y: 0, width: 0, height: 0), count: count)
            for index in 0 ..< count { absolute[index] = frame(index, in: -1) }
            func containerOrigin(_ owner: Int) -> GraphPoint {
                owner == -1 ? GraphPoint(x: 0, y: 0) : GraphPoint(x: absolute[owner].x, y: absolute[owner].y)
            }
            var points = routes, labelFrames = labels
            for edge in input.edges.indices {
                let origin = containerOrigin(container[edge])
                points[edge] = routes[edge].map { GraphPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
                labelFrames[edge] = labels[edge].map { SceneRect(x: $0.x + origin.x, y: $0.y + origin.y, width: $0.width, height: $0.height) }
            }
            var ports = Array(repeating: [SceneRect](), count: count)
            let half = SceneBinTable.portSize.width / 2
            for index in 0 ..< count {
                ports[index] = portCenters[index].map {
                    SceneRect(x: absolute[index].x + $0.x - half, y: absolute[index].y + $0.y - half,
                              width: SceneBinTable.portSize.width, height: SceneBinTable.portSize.height)
                }
            }
            var bounds: SceneRect?
            func include(_ rect: SceneRect) { bounds = bounds.map { union($0, rect) } ?? rect }
            for index in 0 ..< count { include(absolute[index]); ports[index].forEach(include) }
            for edge in input.edges.indices {
                points[edge].forEach { include(SceneRect(x: $0.x, y: $0.y, width: 0, height: 0)) }
                if let label = labelFrames[edge] { include(label) }
            }
            // Labels that found no free channel position go to a lane below everything.
            if !unplaced.isEmpty {
                let area = bounds ?? SceneRect(x: 0, y: 0, width: 0, height: 0)
                let wrap = max(Metrics.packingWidth, area.width)
                var x = 0.0, y = area.maxY + Metrics.rowGap, rowHeight = 0.0
                for edge in unplaced.sorted() {
                    let label = flip(SceneBinTable.size(input.edges[edge].labelBin!))
                    if x > 0 && x + label.width > wrap { x = 0; y += rowHeight + Metrics.labelClearance; rowHeight = 0 }
                    labelFrames[edge] = SceneRect(x: area.minX + x, y: y, width: label.width, height: label.height)
                    include(labelFrames[edge]!)
                    x += label.width + Metrics.labelClearance; rowHeight = max(rowHeight, label.height)
                }
            }
            let area = bounds ?? SceneRect(x: 0, y: 0, width: 0, height: 0)
            let margin = SceneLayoutLimits.boundaryMargin
            let dx = margin - area.minX, dy = margin - area.minY
            func output(_ rect: SceneRect) -> SceneRect {
                let moved = SceneRect(x: rect.x + dx, y: rect.y + dy, width: rect.width, height: rect.height)
                return transposed ? SceneRect(x: moved.y, y: moved.x, width: moved.height, height: moved.width) : moved
            }
            func output(_ point: GraphPoint) -> GraphPoint {
                transposed ? GraphPoint(x: point.y + dy, y: point.x + dx) : GraphPoint(x: point.x + dx, y: point.y + dy)
            }
            let nodes = input.nodes.indices.map { index in
                SceneNodeFrame(id: input.nodes[index].id, frame: output(absolute[index]),
                               ports: zip(input.nodes[index].ports, ports[index]).map { ScenePortFrame(id: $0.id, frame: output($1)) })
            }
            let edges = input.edges.indices.map { edge in
                SceneEdgeRoute(id: input.edges[edge].id, sections: [points[edge].map(output)], label: labelFrames[edge].map(output))
            }
            let width = area.width + 2 * margin, height = area.height + 2 * margin
            let key = SceneViewKey(inputDigest: scene.digest, profile: input.options.profile, direction: input.options.direction,
                                   engineID: NativeSceneLayout.engineIdentity.id, engineVersion: NativeSceneLayout.engineIdentity.version,
                                   engineEnvironment: NativeSceneLayout.engineIdentity.environment)
            return SceneGeometry(viewKey: key, width: transposed ? height : width, height: transposed ? width : height,
                                 nodes: nodes, edges: edges)
        }
    }
}

private func q(_ value: Double) -> Double { SceneOrder.quantize(value) }

private func union(_ a: SceneRect, _ b: SceneRect) -> SceneRect {
    let x = min(a.minX, b.minX), y = min(a.minY, b.minY)
    return SceneRect(x: x, y: y, width: max(a.maxX, b.maxX) - x, height: max(a.maxY, b.maxY) - y)
}

/// Drops consecutive duplicate points; a route always keeps its two endpoints.
private func simplify(_ points: [GraphPoint]) -> [GraphPoint] {
    var result: [GraphPoint] = []
    for point in points where result.last != point { result.append(point) }
    return result.count >= 2 ? result : [points[0], points[points.count - 1]]
}
