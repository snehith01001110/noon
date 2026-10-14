import AtlasCore
import Foundation

/// Converts a validated scene to ELK JSON and ELK's result back to `SceneGeometry`.
/// ELK sees only generated IDs (`n3`, `p3.1`, `e7`, `l7`, `k3` for a block) and bin sizes; nothing else
/// from the input reaches JavaScript.
public enum ELKGraph {
    public struct ConversionError: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// Order in which nodes, children, ports and edges are listed to ELK, as canonical indices.
    public struct Ordering: Sendable {
        var nodes: [Int]
        var children: [[Int]]
        var ports: [[Int]]
        var edges: [Int]

        public static func canonical(_ scene: ValidatedScene) -> Ordering {
            Ordering(nodes: Array(scene.input.nodes.indices), children: scene.children,
                     ports: scene.input.nodes.map { Array($0.ports.indices) }, edges: Array(scene.input.edges.indices))
        }

        /// The caller's original order (measurement only).
        public static func asGiven(_ scene: ValidatedScene, original: SceneLayoutInput) -> Ordering {
            var edgeIndex: [String: Int] = [:]
            for (index, edge) in scene.input.edges.enumerated() { edgeIndex[edge.id] = index }
            var ports = scene.input.nodes.map { Array($0.ports.indices) }
            var children = scene.children
            for node in original.nodes {
                let index = scene.node(node.id)!
                let canonicalPorts = scene.input.nodes[index].ports
                ports[index] = node.ports.map { port in canonicalPorts.firstIndex { $0.id == port.id }! }
                children[index] = node.children.map { scene.node($0)! }
            }
            return Ordering(nodes: original.nodes.map { scene.node($0.id)! }, children: children, ports: ports,
                            edges: original.edges.map { edgeIndex[$0.id]! })
        }
    }

    public static func rootOptions(_ options: SceneLayoutOptions) -> [String: String] {
        [
            "elk.algorithm": "layered",
            "elk.direction": options.direction == .right ? "RIGHT" : "DOWN",
            "elk.edgeRouting": "ORTHOGONAL",
            "elk.randomSeed": "1",
            "elk.spacing.nodeNode": "32",
            // 48 overflows the FastAPI overview's 650 pt height by 10 pt (see LAYOUT_ENGINE_DECISION.md).
            "elk.layered.spacing.nodeNodeBetweenLayers": "40",
            "elk.hierarchyHandling": options.profile == .focus ? "INCLUDE_CHILDREN" : "SEPARATE_CHILDREN",
            // Canonical order is the tie-break wherever ELK has a free choice.
            "elk.layered.considerModelOrder.strategy": "NODES_AND_EDGES",
            "elk.edgeLabels.placement": "CENTER",
            "elk.spacing.edgeLabel": "4",
            // An 8 pt port plus an 8 pt gap keeps ELK at SM01's 16 pt port pitch.
            "elk.spacing.portPort": "8",
            // Every shape, section and label in the result is relative to the root.
            "elk.json.shapeCoords": "ROOT",
            "elk.json.edgeCoords": "ROOT",
        ]
    }

    static func elkSide(_ side: ScenePortSide) -> String {
        switch side {
        case .north: "NORTH"
        case .south: "SOUTH"
        case .east: "EAST"
        case .west: "WEST"
        }
    }

    /// Group ports no edge uses. ELK 0.12 throws ("Expected N hierarchical ports") or
    /// dereferences null when such ports sit on compound nodes beside cross-hierarchy
    /// edges, so they are left out of the ELK graph and placed after layout.
    static func unconnectedGroupPorts(_ scene: ValidatedScene) -> Set<String> {
        var used = Set<String>()
        for edge in scene.input.edges {
            if let port = edge.sourcePort { used.insert(port) }
            if let port = edge.targetPort { used.insert(port) }
        }
        return Set(scene.input.nodes.filter { $0.kind == .group }.flatMap { $0.ports.map(\.id) }.filter { !used.contains($0) })
    }

    /// A group's cards that no edge touches, laid out as one grid. ELK's layered algorithm
    /// puts every such card in its first layer, so an opened system with unconnected children
    /// became one tall column; ELK sees the grid as a single block instead, and the cards are
    /// placed inside it after layout. Columns are as wide as the widest card, and the column
    /// count brings the grid nearest the aspect ratio ELK packs the overview's components to.
    struct Block {
        var members: [Int]
        var offsets: [GraphPoint]
        var size: GraphSize
    }
    static let blockAspectRatio = 1.6
    static let blockSpacing = 32.0

    static func blocks(_ scene: ValidatedScene) -> [Int: Block] {
        var touched = Set<Int>()
        for edge in scene.input.edges {
            touched.insert(scene.nodeIndex[edge.source]!); touched.insert(scene.nodeIndex[edge.target]!)
        }
        var result: [Int: Block] = [:]
        for (group, node) in scene.input.nodes.enumerated() where node.kind == .group {
            // Canonical child order, whatever order ELK is given, so the grid never depends on it.
            // A card with ports keeps them on ELK's side, so it stays out of the grid.
            let members = scene.children[group].filter {
                let card = scene.input.nodes[$0]
                return card.kind == .card && card.sizeBin != nil && card.ports.isEmpty && !touched.contains($0)
            }
            guard members.count >= 2 else { continue }
            let sizes = members.map { SceneBinTable.size(scene.input.nodes[$0].sizeBin!) }
            let column = sizes.map(\.width).max()!, gap = blockSpacing
            func grid(_ columns: Int) -> Block {
                var offsets: [GraphPoint] = [], y = 0.0
                for row in stride(from: 0, to: members.count, by: columns) {
                    let cells = row ..< min(row + columns, members.count)
                    for index in cells { offsets.append(GraphPoint(x: Double(index - row) * (column + gap), y: y)) }
                    y += cells.map { sizes[$0].height }.max()! + gap
                }
                let width = Double(min(columns, members.count)) * (column + gap) - gap
                return Block(members: members, offsets: offsets, size: GraphSize(width: width, height: y - gap))
            }
            let best = (1 ... members.count).map(grid).min { a, b in
                abs(log(a.size.width / a.size.height / blockAspectRatio)) < abs(log(b.size.width / b.size.height / blockAspectRatio))
            }!
            result[group] = best
        }
        return result
    }

    public static func json(for scene: ValidatedScene, ordering: Ordering) throws -> Data {
        let input = scene.input
        let blocks = blocks(scene)
        let placements = scene.edgePlacements()
        let sides = scene.resolvedPortSides()
        let deferred = unconnectedGroupPorts(scene)
        var portRef: [String: String] = [:]
        for (index, node) in input.nodes.enumerated() {
            for (port, spec) in node.ports.enumerated() { portRef[spec.id] = "p\(index).\(port)" }
        }
        var contained = Array(repeating: [Int](), count: input.nodes.count + 1)
        for edge in ordering.edges { contained[placements[edge].container + 1].append(edge) }

        func edgeObject(_ index: Int) -> [String: Any] {
            let edge = input.edges[index]
            var object: [String: Any] = [
                "id": "e\(index)",
                "sources": [edge.sourcePort.map { portRef[$0]! } ?? "n\(scene.nodeIndex[edge.source]!)"],
                "targets": [edge.targetPort.map { portRef[$0]! } ?? "n\(scene.nodeIndex[edge.target]!)"],
            ]
            if let bin = edge.labelBin {
                let size = SceneBinTable.size(bin)
                // ELK's JSON importer drops labels without text. The placeholder never renders;
                // the bin alone sizes the label, so no real label text reaches JavaScript.
                object["labels"] = [["id": "l\(index)", "text": "L", "width": size.width, "height": size.height]]
            }
            return object
        }

        func nodeObject(_ index: Int) -> [String: Any] {
            let node = input.nodes[index]
            var object: [String: Any] = ["id": "n\(index)"]
            var options: [String: String] = [:]
            if let bin = node.sizeBin {
                let size = SceneBinTable.size(bin)
                object["width"] = size.width; object["height"] = size.height
            } else {
                let pad = SceneBinTable.groupPadding, top = SceneBinTable.groupHeader + pad
                // Room for every port at the pitch. Ports placed after layout count twice: ELK
                // spreads its own ports over the side, so the gaps they need must be reserved.
                let count = { (side: ScenePortSide) in
                    Double(node.ports.indices.filter { sides[index][$0] == side }.map { deferred.contains(node.ports[$0].id) ? 2 : 1 }.reduce(0, +))
                }
                let pitch = SceneBinTable.portPitch, minimum = SceneBinTable.minimumGroupSize
                let width = max(minimum.width, pitch * (max(count(.north), count(.south)) + 1))
                let height = max(minimum.height, pitch * (max(count(.east), count(.west)) + 1))
                options["elk.padding"] = "[top=\(top),left=\(pad),bottom=\(pad),right=\(pad)]"
                options["elk.nodeSize.constraints"] = "[MINIMUM_SIZE, PORTS]"
                // ELK 0.12 applies `nodeSize.minimum` of a group *with children* in its rotated
                // frame for DOWN layouts (a 592×80 minimum came back 268×592); a childless group
                // is laid out as a simple node and is not rotated.
                let rotated = input.options.direction == .down && !node.children.isEmpty
                options["elk.nodeSize.minimum"] = rotated ? "(\(height), \(width))" : "(\(width), \(height))"
            }
            let listed = ordering.ports[index].filter { !deferred.contains(node.ports[$0].id) }
            if !listed.isEmpty {
                options["elk.portConstraints"] = "FIXED_SIDE"
                object["ports"] = listed.map { port in
                    ["id": "p\(index).\(port)", "width": SceneBinTable.portSize.width, "height": SceneBinTable.portSize.height,
                     "layoutOptions": ["elk.port.side": elkSide(sides[index][port])]] as [String: Any]
                }
            }
            if let block = blocks[index] {
                // The block takes the place of its first card; the other cards are inside it.
                let packed = Set(block.members)
                var children: [[String: Any]] = [], placed = false
                for child in ordering.children[index] {
                    if !packed.contains(child) { children.append(nodeObject(child)); continue }
                    guard !placed else { continue }
                    placed = true
                    children.append(["id": "k\(index)", "width": block.size.width, "height": block.size.height])
                }
                object["children"] = children
            } else if !ordering.children[index].isEmpty {
                object["children"] = ordering.children[index].map(nodeObject)
            }
            if !contained[index + 1].isEmpty { object["edges"] = contained[index + 1].map(edgeObject) }
            if !options.isEmpty { object["layoutOptions"] = options }
            return object
        }

        let root: [String: Any] = [
            "id": "root",
            "layoutOptions": rootOptions(input.options),
            "children": ordering.nodes.filter { scene.parent[$0] == -1 }.map(nodeObject),
            "edges": contained[0].map(edgeObject),
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    // MARK: Result

    private struct Collected {
        var nodes: [String: SceneRect] = [:]
        var ports: [String: SceneRect] = [:]
        var edges: [String: (points: [GraphPoint], sections: Int)] = [:]
        var labels: [String: SceneRect] = [:]
    }

    private static func number(_ value: Any?, _ what: String) throws -> Double {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else {
            throw ConversionError("ELK result has no finite \(what)")
        }
        return number.doubleValue
    }

    private static func rect(_ object: [String: Any], _ what: String) throws -> SceneRect {
        SceneRect(x: try number(object["x"], "\(what).x"), y: try number(object["y"], "\(what).y"),
                  width: try number(object["width"], "\(what).width"), height: try number(object["height"], "\(what).height"))
    }

    private static func point(_ value: Any?, _ what: String) throws -> GraphPoint {
        guard let object = value as? [String: Any] else { throw ConversionError("ELK result has no \(what)") }
        return GraphPoint(x: try number(object["x"], "\(what).x"), y: try number(object["y"], "\(what).y"))
    }

    /// Reads only the whitelisted fields (ids, positions, sizes, sections, labels); engine
    /// internals such as `$H` are ignored. Coordinates are quantized, translated to the
    /// 16 pt margin and validated against `scene`.
    public static func geometry(from result: Data, scene: ValidatedScene, environment: String) throws -> SceneGeometry {
        guard let root = try JSONSerialization.jsonObject(with: result) as? [String: Any] else {
            throw ConversionError("ELK result is not an object")
        }
        var collected = Collected()
        func walk(_ object: [String: Any], depth: Int) throws {
            guard depth <= SceneLayoutLimits.maxDepth + 1 else { throw ConversionError("ELK result nests too deeply") }
            for child in object["children"] as? [[String: Any]] ?? [] {
                guard let id = child["id"] as? String else { throw ConversionError("ELK node without id") }
                collected.nodes[id] = try rect(child, id)
                for port in child["ports"] as? [[String: Any]] ?? [] {
                    guard let portID = port["id"] as? String else { throw ConversionError("ELK port without id") }
                    collected.ports[portID] = try rect(port, portID)
                }
                try walk(child, depth: depth + 1)
            }
            for edge in object["edges"] as? [[String: Any]] ?? [] {
                guard let id = edge["id"] as? String else { throw ConversionError("ELK edge without id") }
                let sections = edge["sections"] as? [[String: Any]] ?? []
                guard let section = sections.first else { throw ConversionError("ELK routed \(id) without a section") }
                var points = [try point(section["startPoint"], "\(id).start")]
                for bend in section["bendPoints"] as? [Any] ?? [] { points.append(try point(bend, "\(id).bend")) }
                points.append(try point(section["endPoint"], "\(id).end"))
                collected.edges[id] = (points, sections.count)
                for label in edge["labels"] as? [[String: Any]] ?? [] {
                    guard let labelID = label["id"] as? String else { throw ConversionError("ELK label without id") }
                    collected.labels[labelID] = try rect(label, labelID)
                }
            }
        }
        try walk(root, depth: 0)
        for (group, block) in blocks(scene) {
            guard let raw = collected.nodes["k\(group)"] else { throw ConversionError("ELK result is missing a block") }
            for (member, offset) in zip(block.members, block.offsets) {
                let size = SceneBinTable.size(scene.input.nodes[member].sizeBin!)
                collected.nodes["n\(member)"] = SceneRect(x: raw.x + offset.x, y: raw.y + offset.y, width: size.width, height: size.height)
            }
        }

        let input = scene.input
        func q(_ value: Double) -> Double { SceneOrder.quantize(value) }
        let deferred = unconnectedGroupPorts(scene)
        let sides = scene.resolvedPortSides()
        let portSize = SceneBinTable.portSize
        var frames: [SceneRect] = []
        var ports: [[SceneRect?]] = []
        for (index, node) in input.nodes.enumerated() {
            guard let raw = collected.nodes["n\(index)"] else { throw ConversionError("ELK result is missing a node") }
            let size = node.sizeBin.map(SceneBinTable.size) ?? GraphSize(width: q(raw.width), height: q(raw.height))
            frames.append(SceneRect(x: q(raw.x), y: q(raw.y), width: size.width, height: size.height))
            ports.append(try node.ports.indices.map { port in
                if deferred.contains(node.ports[port].id) { return nil }
                guard let frame = collected.ports["p\(index).\(port)"] else { throw ConversionError("ELK result is missing a port") }
                return SceneRect(x: q(frame.x), y: q(frame.y), width: portSize.width, height: portSize.height)
            })
        }
        // Deferred group ports go on their side, flush outside the outline like ELK's own
        // ports, in the first gap that keeps the 16 pt pitch from every port already there.
        // When ELK's spacing leaves no such gap, any non-overlapping gap (9 pt between
        // centres) is used; only a side with no room at all is refused.
        for (index, node) in input.nodes.enumerated() where node.kind == .group {
            let frame = frames[index]
            for side in ScenePortSide.allCases {
                let members = node.ports.indices.filter { sides[index][$0] == side }
                let horizontal = side == .north || side == .south
                let low = horizontal ? frame.minX : frame.minY, high = horizontal ? frame.maxX : frame.maxY
                var taken = members.compactMap { ports[index][$0] }.map { horizontal ? $0.x + portSize.width / 2 : $0.y + portSize.height / 2 }
                for port in members where ports[index][port] == nil {
                    func firstGap(spacing: Double, inset: Double) -> Double? {
                        var centre = low + inset
                        while centre <= high - inset {
                            if !taken.contains(where: { abs($0 - centre) < spacing }) { return centre }
                            centre += SceneLayoutLimits.quantum
                        }
                        return nil
                    }
                    let pitch = SceneBinTable.portPitch, half = portSize.width / 2
                    guard let centre = firstGap(spacing: pitch, inset: pitch) ?? firstGap(spacing: portSize.width + 1, inset: half + 1) else {
                        throw ConversionError("no room on a group side for an unconnected port")
                    }
                    taken.append(centre)
                    let along = q(centre - half)
                    ports[index][port] = switch side {
                    case .north: SceneRect(x: along, y: frame.minY - portSize.height, width: portSize.width, height: portSize.height)
                    case .south: SceneRect(x: along, y: frame.maxY, width: portSize.width, height: portSize.height)
                    case .west: SceneRect(x: frame.minX - portSize.width, y: along, width: portSize.width, height: portSize.height)
                    case .east: SceneRect(x: frame.maxX, y: along, width: portSize.width, height: portSize.height)
                    }
                }
            }
        }
        let grid = LeafGrid(scene: scene, frames: frames)
        var routes: [[GraphPoint]] = []
        var labels: [SceneRect?] = []
        for (index, edge) in input.edges.enumerated() {
            guard let route = collected.edges["e\(index)"] else { throw ConversionError("ELK result is missing an edge") }
            guard route.sections == 1 else { throw ConversionError("ELK routed an edge in \(route.sections) sections") }
            routes.append(try orthogonal(route.points.map { GraphPoint(x: q($0.x), y: q($0.y)) }, edge: index, scene: scene, grid: grid))
            if let bin = edge.labelBin {
                guard let raw = collected.labels["l\(index)"] else { throw ConversionError("ELK result is missing a label") }
                let size = SceneBinTable.size(bin)
                labels.append(SceneRect(x: q(raw.x), y: q(raw.y), width: size.width, height: size.height))
            } else {
                labels.append(nil)
            }
        }

        placeStrandedSelfLoopLabels(&labels, routes: routes, ports: ports.flatMap { $0.compactMap { $0 } }, scene: scene, grid: grid)
        try checkReadability(routes: routes, labels: labels, scene: scene, grid: grid)

        // Quantized content is translated so its bounds start at the 16 pt margin.
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        func include(_ rect: SceneRect) {
            minX = min(minX, rect.minX); minY = min(minY, rect.minY); maxX = max(maxX, rect.maxX); maxY = max(maxY, rect.maxY)
        }
        frames.forEach(include); ports.forEach { $0.forEach { $0.map(include) } }; labels.forEach { $0.map(include) }
        routes.forEach { $0.forEach { include(SceneRect(x: $0.x, y: $0.y, width: 0, height: 0)) } }
        if !minX.isFinite { minX = 0; minY = 0; maxX = 0; maxY = 0 }
        let margin = SceneLayoutLimits.boundaryMargin
        let dx = margin - minX, dy = margin - minY
        func move(_ rect: SceneRect) -> SceneRect { SceneRect(x: rect.x + dx, y: rect.y + dy, width: rect.width, height: rect.height) }
        let key = SceneViewKey(inputDigest: scene.digest, profile: input.options.profile, direction: input.options.direction,
                               engineID: LayoutHelperProtocol.engineID, engineVersion: LayoutHelperProtocol.engineVersion,
                               engineEnvironment: environment)
        let geometry = SceneGeometry(
            viewKey: key, width: maxX - minX + 2 * margin, height: maxY - minY + 2 * margin,
            nodes: input.nodes.indices.map { index in
                SceneNodeFrame(id: input.nodes[index].id, frame: move(frames[index]),
                               ports: zip(input.nodes[index].ports, ports[index]).map { ScenePortFrame(id: $0.id, frame: move($1!)) })
            },
            edges: input.edges.indices.map { index in
                SceneEdgeRoute(id: input.edges[index].id, sections: [routes[index].map { GraphPoint(x: $0.x + dx, y: $0.y + dy) }],
                               label: labels[index].map(move))
            })
        try SceneValidator.validate(geometry, for: scene)
        return geometry
    }

    // MARK: Route quality

    /// Leaves (cards and port nodes) in a coarse grid, for segment queries.
    private struct LeafGrid {
        static let cell = 256.0
        var cells: [Int64: [Int]] = [:]
        let frames: [SceneRect]

        init(scene: ValidatedScene, frames: [SceneRect]) {
            self.frames = frames
            for (index, node) in scene.input.nodes.enumerated() where node.kind != .group {
                for key in Self.keys(frames[index]) { cells[key, default: []].append(index) }
            }
        }

        static func keys(_ rect: SceneRect) -> [Int64] {
            let x0 = Int64((rect.minX / cell).rounded(.down)), x1 = Int64((rect.maxX / cell).rounded(.down))
            let y0 = Int64((rect.minY / cell).rounded(.down)), y1 = Int64((rect.maxY / cell).rounded(.down))
            return (x0 ... x1).flatMap { x in (y0 ... y1).map { x &* 1_000_003 &+ $0 } }
        }

        func overlapsLeaf(_ rect: SceneRect) -> Bool {
            Self.keys(rect).contains { key in (cells[key] ?? []).contains { frames[$0].intersects(rect) } }
        }

        /// Leaves whose interior (inset 1 pt) an axis-aligned segment enters, excluding `allowed`.
        func crossed(_ a: GraphPoint, _ b: GraphPoint, allowed: Set<Int>) -> Int? {
            let span = SceneRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            for key in Self.keys(span) {
                for index in cells[key] ?? [] where !allowed.contains(index) {
                    let inner = frames[index].insetBy(1)
                    if a.y == b.y {
                        if a.y > inner.minY && a.y < inner.maxY && span.maxX > inner.minX && span.minX < inner.maxX { return index }
                    } else if a.x > inner.minX && a.x < inner.maxX && span.maxY > inner.minY && span.minY < inner.maxY { return index }
                }
            }
            return nil
        }
    }

    /// ELK joins the per-level pieces of a cross-hierarchy edge with a straight diagonal.
    /// Each diagonal becomes an elbow (horizontal-first or vertical-first, whichever crosses
    /// no unrelated card); if neither is clear the layout is refused and the caller falls back.
    private static func orthogonal(_ points: [GraphPoint], edge: Int, scene: ValidatedScene, grid: LeafGrid) throws -> [GraphPoint] {
        let spec = scene.input.edges[edge]
        let allowed: Set<Int> = [scene.nodeIndex[spec.source]!, scene.nodeIndex[spec.target]!]
        var result = [points[0]]
        for b in points.dropFirst() {
            let a = result.last!
            if a.x == b.x || a.y == b.y { result.append(b); continue }
            let elbows = [GraphPoint(x: b.x, y: a.y), GraphPoint(x: a.x, y: b.y)]
            guard let corner = elbows.first(where: { grid.crossed(a, $0, allowed: allowed) == nil && grid.crossed($0, b, allowed: allowed) == nil }) else {
                throw ConversionError("a cross-hierarchy route cannot be made orthogonal without crossing a card")
            }
            result.append(corner); result.append(b)
        }
        return result
    }

    /// ELK can leave a self-loop's label hundreds of points from its loop. Such a label moves
    /// beside the loop: above, below, right or left of its route, at the centre and then shifted
    /// along that side. It takes the first spot clear of cards, ports, other labels and every
    /// other edge's route, and either inside or outside (never across) every group outline. If
    /// none is clear it stays put, and the gate below refuses the layout.
    private static func placeStrandedSelfLoopLabels(_ labels: inout [SceneRect?], routes: [[GraphPoint]], ports: [SceneRect],
                                                    scene: ValidatedScene, grid: LeafGrid) {
        func crossesRoute(_ rect: SceneRect, except edge: Int) -> Bool {
            routes.enumerated().contains { other, route in
                other != edge && zip(route, route.dropFirst()).contains { a, b in
                    let span = SceneRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                    return span.minX <= rect.maxX && span.maxX >= rect.minX && span.minY <= rect.maxY && span.maxY >= rect.minY
                }
            }
        }
        let groupFrames = scene.input.nodes.indices.filter { scene.input.nodes[$0].kind == .group }.map { grid.frames[$0] }
        func straddlesGroup(_ rect: SceneRect) -> Bool { groupFrames.contains { $0.intersects(rect) && !$0.contains(rect) } }
        for (index, edge) in scene.input.edges.enumerated() where edge.source == edge.target {
            guard let label = labels[index], distance(label, routes[index]) > 48 else { continue }
            let xs = routes[index].map(\.x), ys = routes[index].map(\.y), gap = 4.0
            let box = SceneRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            let centreX = SceneOrder.quantize(box.minX + box.width / 2 - label.width / 2)
            let centreY = SceneOrder.quantize(box.minY + box.height / 2 - label.height / 2)
            let shifts: [Double] = [0, -24, 24, -48, 48]
            let candidates = shifts.flatMap { shift in [
                SceneRect(x: centreX + shift, y: box.minY - gap - label.height, width: label.width, height: label.height),
                SceneRect(x: centreX + shift, y: box.maxY + gap, width: label.width, height: label.height),
                SceneRect(x: box.maxX + gap, y: centreY + shift, width: label.width, height: label.height),
                SceneRect(x: box.minX - gap - label.width, y: centreY + shift, width: label.width, height: label.height),
            ] }
            let others = labels.enumerated().compactMap { $0.offset == index ? nil : $0.element }
            if let free = candidates.first(where: { candidate in
                !grid.overlapsLeaf(candidate) && !ports.contains { $0.intersects(candidate) } && !others.contains { $0.intersects(candidate) }
                    && !crossesRoute(candidate, except: index) && !straddlesGroup(candidate) && distance(candidate, routes[index]) <= 48
            }) { labels[index] = free }
        }
    }

    private static func distance(_ label: SceneRect, _ route: [GraphPoint]) -> Double {
        zip(route, route.dropFirst()).map { a, b -> Double in
            let dx = max(0, label.minX - max(a.x, b.x), min(a.x, b.x) - label.maxX)
            let dy = max(0, label.minY - max(a.y, b.y), min(a.y, b.y) - label.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }.min() ?? 0
    }

    /// Refuses layouts a reader would misread: a segment through an unrelated card, or a label
    /// more than 48 pt from its own route (ELK can strand self-loop labels far away).
    private static func checkReadability(routes: [[GraphPoint]], labels: [SceneRect?], scene: ValidatedScene, grid: LeafGrid) throws {
        for (index, route) in routes.enumerated() {
            let spec = scene.input.edges[index]
            let allowed: Set<Int> = [scene.nodeIndex[spec.source]!, scene.nodeIndex[spec.target]!]
            for (a, b) in zip(route, route.dropFirst()) where grid.crossed(a, b, allowed: allowed) != nil {
                throw ConversionError("a route passes through an unrelated card")
            }
            guard let label = labels[index] else { continue }
            let nearest = distance(label, route)
            guard nearest <= 48 else { throw ConversionError("a label sits \(Int(nearest)) pt from its route") }
        }
    }
}
