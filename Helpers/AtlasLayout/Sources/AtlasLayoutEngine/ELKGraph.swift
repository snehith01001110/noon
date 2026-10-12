import AtlasCore
import Foundation

/// Converts a validated scene to ELK JSON and ELK's result back to `SceneGeometry`.
/// ELK sees only generated IDs (`n3`, `p3.1`, `e7`, `l7`) and bin sizes; nothing else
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

    public static func json(for scene: ValidatedScene, ordering: Ordering) throws -> Data {
        let input = scene.input
        let placements = scene.edgePlacements()
        let sides = scene.resolvedPortSides()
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
                let minimum = SceneBinTable.minimumGroupSize
                options["elk.padding"] = "[top=\(top),left=\(pad),bottom=\(pad),right=\(pad)]"
                options["elk.nodeSize.constraints"] = "[MINIMUM_SIZE, PORTS]"
                options["elk.nodeSize.minimum"] = "(\(minimum.width), \(minimum.height))"
            }
            if !node.ports.isEmpty {
                options["elk.portConstraints"] = "FIXED_SIDE"
                object["ports"] = ordering.ports[index].map { port in
                    ["id": "p\(index).\(port)", "width": SceneBinTable.portSize.width, "height": SceneBinTable.portSize.height,
                     "layoutOptions": ["elk.port.side": elkSide(sides[index][port])]] as [String: Any]
                }
            }
            if !ordering.children[index].isEmpty { object["children"] = ordering.children[index].map(nodeObject) }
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

        let input = scene.input
        func q(_ value: Double) -> Double { SceneOrder.quantize(value) }
        var frames: [SceneRect] = []
        var ports: [[SceneRect]] = []
        for (index, node) in input.nodes.enumerated() {
            guard let raw = collected.nodes["n\(index)"] else { throw ConversionError("ELK result is missing a node") }
            let size = node.sizeBin.map(SceneBinTable.size) ?? GraphSize(width: q(raw.width), height: q(raw.height))
            frames.append(SceneRect(x: q(raw.x), y: q(raw.y), width: size.width, height: size.height))
            ports.append(try node.ports.indices.map { port in
                guard let frame = collected.ports["p\(index).\(port)"] else { throw ConversionError("ELK result is missing a port") }
                return SceneRect(x: q(frame.x), y: q(frame.y), width: SceneBinTable.portSize.width, height: SceneBinTable.portSize.height)
            })
        }
        var routes: [[GraphPoint]] = []
        var labels: [SceneRect?] = []
        for (index, edge) in input.edges.enumerated() {
            guard let route = collected.edges["e\(index)"] else { throw ConversionError("ELK result is missing an edge") }
            guard route.sections == 1 else { throw ConversionError("ELK routed an edge in \(route.sections) sections") }
            routes.append(route.points.map { GraphPoint(x: q($0.x), y: q($0.y)) })
            if let bin = edge.labelBin {
                guard let raw = collected.labels["l\(index)"] else { throw ConversionError("ELK result is missing a label") }
                let size = SceneBinTable.size(bin)
                labels.append(SceneRect(x: q(raw.x), y: q(raw.y), width: size.width, height: size.height))
            } else {
                labels.append(nil)
            }
        }

        // Quantized content is translated so its bounds start at the 16 pt margin.
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        func include(_ rect: SceneRect) {
            minX = min(minX, rect.minX); minY = min(minY, rect.minY); maxX = max(maxX, rect.maxX); maxY = max(maxY, rect.maxY)
        }
        frames.forEach(include); ports.forEach { $0.forEach(include) }; labels.forEach { $0.map(include) }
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
                               ports: zip(input.nodes[index].ports, ports[index]).map { ScenePortFrame(id: $0.id, frame: move($1)) })
            },
            edges: input.edges.indices.map { index in
                SceneEdgeRoute(id: input.edges[index].id, sections: [routes[index].map { GraphPoint(x: $0.x + dx, y: $0.y + dy) }],
                               label: labels[index].map(move))
            })
        try SceneValidator.validate(geometry, for: scene)
        return geometry
    }
}
