import Foundation

/// A structurally valid, canonicalized scene with lookup tables. Tables are for
/// lookup only; ordered work always iterates the canonical arrays.
public struct ValidatedScene: Sendable {
    public let input: SceneLayoutInput
    public let digest: String
    public let nodeIndex: [String: Int]
    /// Parent node index, or -1 for a top-level node.
    public let parent: [Int]
    public let depth: [Int]
    /// Child node indices in canonical order.
    public let children: [[Int]]
    /// Port ID → owning node index.
    public let portOwner: [String: Int]

    /// The node whose ID has exactly these UTF-8 bytes. String-keyed tables match
    /// canonically equivalent spellings, which the contract treats as different IDs.
    public func node(_ id: String) -> Int? {
        guard let index = nodeIndex[id], input.nodes[index].id.utf8.elementsEqual(id.utf8) else { return nil }
        return index
    }

    /// The node owning the port whose ID has exactly these UTF-8 bytes.
    public func portOwner(_ id: String) -> Int? {
        guard let owner = portOwner[id], input.nodes[owner].ports.contains(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { return nil }
        return owner
    }
}

public enum SceneValidator {
    // MARK: Input

    public static func validate(_ input: SceneLayoutInput) throws -> ValidatedScene {
        typealias L = SceneLayoutLimits
        // Counts first: nothing below allocates in proportion to unchecked input.
        guard input.nodes.count <= L.maxNodes else { throw SceneLayoutError.tooMany(path: "nodes", count: input.nodes.count, limit: L.maxNodes) }
        guard input.edges.count <= L.maxEdges else { throw SceneLayoutError.tooMany(path: "edges", count: input.edges.count, limit: L.maxEdges) }
        var portTotal = 0, childTotal = 0
        for node in input.nodes {
            guard node.ports.count <= L.maxPortsPerNode else {
                throw SceneLayoutError.tooMany(path: "nodes.ports", count: node.ports.count, limit: L.maxPortsPerNode)
            }
            guard node.children.count <= L.maxNodes else {
                throw SceneLayoutError.tooMany(path: "nodes.children", count: node.children.count, limit: L.maxNodes)
            }
            portTotal += node.ports.count; childTotal += node.children.count
        }
        guard portTotal <= L.maxPorts else { throw SceneLayoutError.tooMany(path: "ports", count: portTotal, limit: L.maxPorts) }
        // Every node has at most one parent, so valid scenes never list more children than nodes.
        guard childTotal <= L.maxNodes else { throw SceneLayoutError.tooMany(path: "children", count: childTotal, limit: L.maxNodes) }

        let scene = input.canonicalized()
        // Swift String equality is canonical equivalence, so this also rejects
        // byte-distinct IDs that would collide in any String-keyed table.
        var seen = Set<String>()
        func admit(_ id: String, _ path: String) throws {
            try checkIdentifier(id, path)
            guard seen.insert(id).inserted else { throw SceneLayoutError.duplicateIdentifier(SceneLayoutError.clip(id)) }
        }
        var nodeIndex: [String: Int] = [:]
        var portOwner: [String: Int] = [:]
        nodeIndex.reserveCapacity(scene.nodes.count)
        for (index, node) in scene.nodes.enumerated() {
            try admit(node.id, "nodes[\(index)].id")
            nodeIndex[node.id] = index
            for (portIndex, port) in node.ports.enumerated() {
                try admit(port.id, "nodes[\(index)].ports[\(portIndex)].id")
                portOwner[port.id] = index
            }
        }
        for (index, edge) in scene.edges.enumerated() { try admit(edge.id, "edges[\(index)].id") }
        // References must repeat an ID byte for byte, not merely an equivalent spelling.
        func lookup(_ id: String) -> Int? {
            guard let index = nodeIndex[id], scene.nodes[index].id.utf8.elementsEqual(id.utf8) else { return nil }
            return index
        }

        var parent = Array(repeating: -1, count: scene.nodes.count)
        for (index, node) in scene.nodes.enumerated() {
            let id = SceneLayoutError.clip(node.id)
            switch node.kind {
            case .group:
                guard scene.options.profile == .focus else { throw SceneLayoutError.invalidHierarchy(id: id, reason: "overview scenes are flat") }
                guard node.sizeBin == nil else { throw SceneLayoutError.invalidValue(path: "nodes[\(index)].size_bin", value: "groups are sized by children") }
            case .card, .port:
                guard let bin = node.sizeBin else { throw SceneLayoutError.missingField(path: "nodes[\(index)].size_bin") }
                guard bin.kind == node.kind else { throw SceneLayoutError.invalidValue(path: "nodes[\(index)].size_bin", value: bin.rawValue) }
                guard node.children.isEmpty else { throw SceneLayoutError.invalidHierarchy(id: id, reason: "only groups have children") }
                // Declared sides must fit the bin at the port pitch, and unsided ports must fit what remains.
                var used = 0
                for side in ScenePortSide.allCases {
                    let count = node.ports.filter { $0.side == side }.count, capacity = SceneBinTable.portCapacity(bin, side)
                    guard count <= capacity else {
                        throw SceneLayoutError.tooMany(path: "nodes[\(index)].ports.\(side.rawValue)", count: count, limit: capacity)
                    }
                    used += capacity
                }
                guard node.ports.count <= used else { throw SceneLayoutError.tooMany(path: "nodes[\(index)].ports", count: node.ports.count, limit: used) }
            }
            for child in node.children {
                guard let childIndex = lookup(child) else {
                    throw SceneLayoutError.danglingReference(path: "nodes[\(index)].children", id: SceneLayoutError.clip(child))
                }
                guard childIndex != index else { throw SceneLayoutError.invalidHierarchy(id: id, reason: "contains itself") }
                guard parent[childIndex] == -1 else {
                    throw SceneLayoutError.invalidHierarchy(id: SceneLayoutError.clip(child), reason: "has more than one parent")
                }
                parent[childIndex] = index
            }
        }
        // Each node has at most one parent, so a chain longer than maxDepth is either too deep or a cycle.
        var depth = Array(repeating: 0, count: scene.nodes.count)
        for index in scene.nodes.indices {
            var current = index, steps = 0
            while parent[current] != -1 {
                current = parent[current]; steps += 1
                guard steps > L.maxDepth else { continue }
                var visited = Set<Int>([index]), walker = parent[index]
                while walker != -1 {
                    guard visited.insert(walker).inserted else {
                        throw SceneLayoutError.invalidHierarchy(id: SceneLayoutError.clip(scene.nodes[index].id), reason: "containment cycle")
                    }
                    walker = parent[walker]
                }
                throw SceneLayoutError.depthExceeded(id: SceneLayoutError.clip(scene.nodes[index].id), limit: L.maxDepth)
            }
            depth[index] = steps
        }
        var children = Array(repeating: [Int](), count: scene.nodes.count)
        for (index, spec) in scene.nodes.enumerated() { children[index] = spec.children.map { nodeIndex[$0]! } }

        for (index, edge) in scene.edges.enumerated() {
            for (end, port, path) in [(edge.source, edge.sourcePort, "source"), (edge.target, edge.targetPort, "target")] {
                guard let owner = lookup(end) else {
                    throw SceneLayoutError.danglingReference(path: "edges[\(index)].\(path)", id: SceneLayoutError.clip(end))
                }
                if let port, portOwner[port] != owner || !scene.nodes[owner].ports.contains(where: { $0.id.utf8.elementsEqual(port.utf8) }) {
                    throw SceneLayoutError.danglingReference(path: "edges[\(index)].\(path)_port", id: SceneLayoutError.clip(port))
                }
            }
        }
        // The helper decodes these exact bytes under the input cap, so a valid scene must fit it.
        // Serialization stops just past the cap, so the size reported is a lower bound.
        guard let canonical = scene.canonicalJSON(limit: L.maxInputBytes) else {
            throw SceneLayoutError.inputTooLarge(bytes: L.maxInputBytes + 1, limit: L.maxInputBytes)
        }
        return ValidatedScene(input: scene, digest: SceneOrder.sha256(canonical), nodeIndex: nodeIndex, parent: parent, depth: depth,
                              children: children, portOwner: portOwner)
    }

    static func checkIdentifier(_ id: String, _ path: String) throws {
        guard !id.isEmpty else { throw SceneLayoutError.invalidIdentifier(path: path, reason: "empty") }
        guard id.utf8.count <= SceneLayoutLimits.maxIDBytes else {
            throw SceneLayoutError.invalidIdentifier(path: path, reason: "longer than \(SceneLayoutLimits.maxIDBytes) bytes")
        }
        guard !id.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F ... 0x9F).contains($0.value) }) else {
            throw SceneLayoutError.invalidIdentifier(path: path, reason: "control character")
        }
    }

    // MARK: Geometry

    /// Validates engine output against the input it claims to lay out.
    public static func validate(_ geometry: SceneGeometry, for input: SceneLayoutInput) throws {
        try validate(geometry, for: validate(input))
    }

    /// MZ3: `sizes` overrides a card's bin size by node id (the whole map sizes its
    /// frames to their files, `WholeFrameSize`).
    public static func validate(_ geometry: SceneGeometry, for scene: ValidatedScene, sizes: [String: GraphSize] = [:]) throws {
        typealias L = SceneLayoutLimits
        let input = scene.input
        guard geometry.nodes.count == input.nodes.count else {
            throw SceneLayoutError.geometryMismatch(path: "nodes", reason: "\(geometry.nodes.count) frames for \(input.nodes.count) nodes")
        }
        guard geometry.edges.count == input.edges.count else {
            throw SceneLayoutError.geometryMismatch(path: "edges", reason: "\(geometry.edges.count) routes for \(input.edges.count) edges")
        }
        // Route sizes are bounded before any point is examined. A point needs at least
        // six canonical bytes ("[0,0],"), so more points than that cannot fit the output cap.
        var pointTotal = 0
        for (position, route) in geometry.edges.enumerated() {
            guard (1 ... L.maxSectionsPerEdge).contains(route.sections.count) else {
                throw SceneLayoutError.geometryMismatch(path: "edges[\(position)].sections", reason: "1 to \(L.maxSectionsPerEdge) sections")
            }
            for (sectionIndex, section) in route.sections.enumerated() {
                guard (2 ... L.maxPointsPerSection).contains(section.count) else {
                    throw SceneLayoutError.geometryMismatch(path: "edges[\(position)].sections[\(sectionIndex)]",
                                                            reason: "2 to \(L.maxPointsPerSection) points")
                }
                pointTotal += section.count
            }
        }
        guard pointTotal * 6 <= L.maxOutputBytes else {
            throw SceneLayoutError.outputTooLarge(bytes: pointTotal * 6, limit: L.maxOutputBytes)
        }
        let key = geometry.viewKey
        guard key.inputDigest == scene.digest else { throw SceneLayoutError.geometryMismatch(path: "view_key.input_digest", reason: "different input") }
        guard key.binTableVersion == SceneBinTable.version, key.profile == input.options.profile,
              key.direction == input.options.direction else {
            throw SceneLayoutError.geometryMismatch(path: "view_key", reason: "options differ from the input")
        }
        for (value, path) in [(geometry.width, "width"), (geometry.height, "height")] {
            try checkNumber(value, path)
            guard value >= 2 * L.boundaryMargin, value <= L.maxExtent else { throw SceneLayoutError.outsideBounds(path: path) }
        }
        let content = SceneRect(x: 0, y: 0, width: geometry.width, height: geometry.height).insetBy(L.boundaryMargin)

        var frames = Array(repeating: nil as SceneRect?, count: input.nodes.count)
        var portFrames: [String: SceneRect] = [:]
        var ports: [(owner: Int, id: String, frame: SceneRect)] = []
        for (position, node) in geometry.nodes.enumerated() {
            let path = "nodes[\(position)]"
            guard let index = scene.node(node.id) else {
                throw SceneLayoutError.geometryMismatch(path: path, reason: "unknown node \(SceneLayoutError.clip(node.id))")
            }
            guard frames[index] == nil else { throw SceneLayoutError.duplicateIdentifier(SceneLayoutError.clip(node.id)) }
            let spec = input.nodes[index]
            try checkRect(node.frame, path, content)
            if let bin = spec.sizeBin {
                let size = sizes[node.id] ?? SceneBinTable.size(bin)
                guard node.frame.width == size.width, node.frame.height == size.height else {
                    throw SceneLayoutError.geometryMismatch(path: path, reason: "size differs from bin \(bin.rawValue)")
                }
            } else {
                let minimum = SceneBinTable.minimumGroupSize
                guard node.frame.width >= minimum.width - L.quantum, node.frame.height >= minimum.height - L.quantum else {
                    throw SceneLayoutError.geometryMismatch(path: path, reason: "group smaller than its header and padding")
                }
            }
            frames[index] = node.frame
            guard node.ports.count == spec.ports.count else {
                throw SceneLayoutError.geometryMismatch(path: "\(path).ports", reason: "port count differs")
            }
            for (portPosition, port) in node.ports.enumerated() {
                let portPath = "\(path).ports[\(portPosition)]"
                guard scene.portOwner(port.id) == index, let declared = spec.ports.first(where: { $0.id.utf8.elementsEqual(port.id.utf8) }) else {
                    throw SceneLayoutError.geometryMismatch(path: portPath, reason: "unknown port \(SceneLayoutError.clip(port.id))")
                }
                guard portFrames[port.id] == nil else { throw SceneLayoutError.duplicateIdentifier(SceneLayoutError.clip(port.id)) }
                try checkRect(port.frame, portPath, content)
                let size = SceneBinTable.portSize
                guard port.frame.width == size.width, port.frame.height == size.height else {
                    throw SceneLayoutError.geometryMismatch(path: portPath, reason: "port size")
                }
                // A port sits on its owner's boundary band, on the declared side when one is given.
                let band = size.width + 1
                let outer = node.frame.insetBy(-band), inner = node.frame.insetBy(band)
                let onBand = outer.contains(port.frame) && !(inner.width > 0 && inner.height > 0 && inner.contains(port.frame))
                let mid = GraphPoint(x: port.frame.x + size.width / 2, y: port.frame.y + size.height / 2)
                let onSide = switch declared.side {
                case nil: true
                case .east: mid.x >= node.frame.maxX - band
                case .west: mid.x <= node.frame.minX + band
                case .north: mid.y <= node.frame.minY + band
                case .south: mid.y >= node.frame.maxY - band
                }
                guard onBand, onSide else { throw SceneLayoutError.geometryMismatch(path: portPath, reason: "port is not on its node's boundary") }
                portFrames[port.id] = port.frame
                ports.append((index, port.id, port.frame))
            }
        }
        let resolved = frames.map { $0! }

        // Children keep the group's padding on every side and its header band above them;
        // one quantum of slack absorbs independent rounding of group and child coordinates.
        let pad = SceneBinTable.groupPadding, header = SceneBinTable.groupHeader, slack = L.quantum
        for index in input.nodes.indices where scene.parent[index] != -1 {
            let owner = scene.parent[index]
            let group = resolved[owner], child = resolved[index]
            guard child.minX >= group.minX + pad - slack, child.maxX <= group.maxX - pad + slack,
                  child.minY >= group.minY + header + pad - slack, child.maxY <= group.maxY - pad + slack else {
                throw SceneLayoutError.notContained(child: SceneLayoutError.clip(input.nodes[index].id),
                                                    parent: SceneLayoutError.clip(input.nodes[owner].id))
            }
        }
        // Siblings never overlap; with containment this separates every pair of cards.
        let topLevel = input.nodes.indices.filter { scene.parent[$0] == -1 }
        for siblings in [topLevel] + scene.children where siblings.count > 1 {
            let sorted = siblings.sorted { resolved[$0].minX != resolved[$1].minX ? resolved[$0].minX < resolved[$1].minX : $0 < $1 }
            for (offset, a) in sorted.enumerated() {
                for b in sorted[(offset + 1)...] {
                    if resolved[b].minX >= resolved[a].maxX { break }
                    if resolved[a].intersects(resolved[b]) {
                        throw SceneLayoutError.overlap(SceneLayoutError.clip(input.nodes[a].id), SceneLayoutError.clip(input.nodes[b].id))
                    }
                }
            }
        }
        // Leaves and ports have bin sizes, so each occupies only a few grid cells.
        var grid = SceneGrid()
        for index in input.nodes.indices where input.nodes[index].kind != .group {
            if let other = grid.firstIntersection(resolved[index]) {
                throw SceneLayoutError.overlap(SceneLayoutError.clip(input.nodes[other].id), SceneLayoutError.clip(input.nodes[index].id))
            }
            grid.insert(resolved[index], index)
        }
        // A port may cover its owner's outline but never another card or any other port.
        // (It cannot leave its owner's group: the 9 pt band is inside the 23.5 pt padding.)
        var portGrid = SceneGrid()
        for port in ports {
            let id = SceneLayoutError.clip(port.id)
            if let other = grid.firstIntersection(port.frame, excluding: port.owner) {
                throw SceneLayoutError.overlap(id, SceneLayoutError.clip(input.nodes[other].id))
            }
            if let other = portGrid.firstIntersection(port.frame) {
                throw SceneLayoutError.overlap(id, "a port of " + SceneLayoutError.clip(input.nodes[other].id))
            }
            portGrid.insert(port.frame, port.owner)
        }

        for (position, route) in geometry.edges.enumerated() {
            let path = "edges[\(position)]"
            for section in route.sections {
                for point in section {
                    try checkNumber(point.x, "\(path).points"); try checkNumber(point.y, "\(path).points")
                    guard content.contains(point) else { throw SceneLayoutError.outsideBounds(path: "\(path).points") }
                }
            }
        }
        var edgeIndex: [String: Int] = [:]
        for (index, edge) in input.edges.enumerated() { edgeIndex[edge.id] = index }
        var routed = Array(repeating: false, count: input.edges.count)
        for (position, route) in geometry.edges.enumerated() {
            let path = "edges[\(position)]"
            guard let found = edgeIndex[route.id], input.edges[found].id.utf8.elementsEqual(route.id.utf8), !routed[found] else {
                throw SceneLayoutError.geometryMismatch(path: path, reason: "unknown or repeated edge \(SceneLayoutError.clip(route.id))")
            }
            routed[found] = true
            let edge = input.edges[found]
            let clipped = SceneLayoutError.clip(edge.id)
            // Without a port, an end lies on the node's outline (within 1 pt), never in its interior.
            func attached(_ point: GraphPoint, node: String, port: String?) -> Bool {
                if let port { return portFrames[port]!.insetBy(-1).contains(point) }
                let frame = resolved[scene.node(node)!]
                let interior = point.x > frame.minX + 1 && point.x < frame.maxX - 1 && point.y > frame.minY + 1 && point.y < frame.maxY - 1
                return frame.insetBy(-1).contains(point) && !interior
            }
            guard attached(route.sections[0][0], node: edge.source, port: edge.sourcePort) else {
                throw SceneLayoutError.detachedEndpoint(edge: clipped, end: "source")
            }
            guard attached(route.sections[route.sections.count - 1].last!, node: edge.target, port: edge.targetPort) else {
                throw SceneLayoutError.detachedEndpoint(edge: clipped, end: "target")
            }
            switch (edge.labelBin, route.label) {
            case (nil, nil): break
            case let (bin?, label?):
                try checkRect(label, "\(path).label", content)
                let size = SceneBinTable.size(bin)
                guard label.width == size.width, label.height == size.height else {
                    throw SceneLayoutError.geometryMismatch(path: "\(path).label", reason: "size differs from bin \(bin.rawValue)")
                }
                if let node = grid.firstIntersection(label) ?? portGrid.firstIntersection(label) {
                    throw SceneLayoutError.labelOverlap(edge: clipped, node: SceneLayoutError.clip(input.nodes[node].id))
                }
            default:
                throw SceneLayoutError.geometryMismatch(path: "\(path).label", reason: "label presence differs from label_bin")
            }
        }

        _ = try geometry.canonicalJSON(limit: L.maxOutputBytes)
    }

    static func checkNumber(_ value: Double, _ path: String) throws {
        guard value.isFinite else { throw SceneLayoutError.nonFinite(path: path) }
        guard SceneOrder.isQuantized(value) else { throw SceneLayoutError.notQuantized(path: path) }
    }

    static func checkRect(_ rect: SceneRect, _ path: String, _ content: SceneRect) throws {
        for value in rect.values { try checkNumber(value, path) }
        guard rect.width >= 0, rect.height >= 0, content.contains(rect) else { throw SceneLayoutError.outsideBounds(path: path) }
    }
}

/// Hash grid for collision queries. Bin-sized rectangles use 256 pt cells; larger
/// rectangles (group frames in the reference engine) use coarse cells, so an insert
/// touches few cells however large a group grows.
struct SceneGrid {
    struct Cell: Hashable { let x: Int; let y: Int }
    static let cellSize = 256.0
    static let coarseCellSize = 8_192.0
    private var cells: [Cell: [(SceneRect, Int)]] = [:]
    private var coarse: [Cell: [(SceneRect, Int)]] = [:]
    private var hasCoarse = false

    private static func range(_ rect: SceneRect, _ size: Double) -> [Cell] {
        let x0 = Int((rect.minX / size).rounded(.down)), x1 = Int((rect.maxX / size).rounded(.down))
        let y0 = Int((rect.minY / size).rounded(.down)), y1 = Int((rect.maxY / size).rounded(.down))
        return (x0 ... x1).flatMap { x in (y0 ... y1).map { Cell(x: x, y: $0) } }
    }

    private static func isLarge(_ rect: SceneRect) -> Bool { rect.width > 4 * cellSize || rect.height > 4 * cellSize }

    mutating func insert(_ rect: SceneRect, _ tag: Int) {
        if Self.isLarge(rect) {
            hasCoarse = true
            for cell in Self.range(rect, Self.coarseCellSize) { coarse[cell, default: []].append((rect, tag)) }
        } else {
            for cell in Self.range(rect, Self.cellSize) { cells[cell, default: []].append((rect, tag)) }
        }
    }

    /// Lowest intersecting tag, so the result does not depend on hash order.
    func firstIntersection(_ rect: SceneRect, excluding excluded: Int? = nil) -> Int? {
        var best: Int?
        func consider(_ entries: [(SceneRect, Int)]) {
            for (other, tag) in entries where tag != excluded && other.intersects(rect) { best = min(best ?? tag, tag) }
        }
        if Self.isLarge(rect) {
            // Callers query with bin-sized rectangles; a large query falls back to scanning every fine entry.
            for entries in cells.values { consider(entries) }
        } else {
            for cell in Self.range(rect, Self.cellSize) { consider(cells[cell] ?? []) }
        }
        if hasCoarse { for cell in Self.range(rect, Self.coarseCellSize) { consider(coarse[cell] ?? []) } }
        return best
    }
}
