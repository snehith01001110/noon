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
            }
            for child in node.children {
                guard let childIndex = nodeIndex[child] else {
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
        for (index, node) in scene.nodes.enumerated() { children[index] = node.children.map { nodeIndex[$0]! } }

        for (index, edge) in scene.edges.enumerated() {
            for (end, port, path) in [(edge.source, edge.sourcePort, "source"), (edge.target, edge.targetPort, "target")] {
                guard let owner = nodeIndex[end] else {
                    throw SceneLayoutError.danglingReference(path: "edges[\(index)].\(path)", id: SceneLayoutError.clip(end))
                }
                if let port, portOwner[port] != owner {
                    throw SceneLayoutError.danglingReference(path: "edges[\(index)].\(path)_port", id: SceneLayoutError.clip(port))
                }
            }
        }
        return ValidatedScene(input: scene, digest: scene.digest, nodeIndex: nodeIndex, parent: parent, depth: depth,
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

    public static func validate(_ geometry: SceneGeometry, for scene: ValidatedScene) throws {
        typealias L = SceneLayoutLimits
        let input = scene.input
        guard geometry.nodes.count == input.nodes.count else {
            throw SceneLayoutError.geometryMismatch(path: "nodes", reason: "\(geometry.nodes.count) frames for \(input.nodes.count) nodes")
        }
        guard geometry.edges.count == input.edges.count else {
            throw SceneLayoutError.geometryMismatch(path: "edges", reason: "\(geometry.edges.count) routes for \(input.edges.count) edges")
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
        for (position, node) in geometry.nodes.enumerated() {
            let path = "nodes[\(position)]"
            guard let index = scene.nodeIndex[node.id] else {
                throw SceneLayoutError.geometryMismatch(path: path, reason: "unknown node \(SceneLayoutError.clip(node.id))")
            }
            guard frames[index] == nil else { throw SceneLayoutError.duplicateIdentifier(SceneLayoutError.clip(node.id)) }
            let spec = input.nodes[index]
            try checkRect(node.frame, path, content)
            if let bin = spec.sizeBin {
                let size = SceneBinTable.size(bin)
                guard node.frame.width == size.width, node.frame.height == size.height else {
                    throw SceneLayoutError.geometryMismatch(path: path, reason: "size differs from bin \(bin.rawValue)")
                }
            } else if node.frame.width <= 0 || node.frame.height <= 0 {
                throw SceneLayoutError.geometryMismatch(path: path, reason: "empty group frame")
            }
            frames[index] = node.frame
            guard node.ports.count == spec.ports.count else {
                throw SceneLayoutError.geometryMismatch(path: "\(path).ports", reason: "port count differs")
            }
            for (portPosition, port) in node.ports.enumerated() {
                let portPath = "\(path).ports[\(portPosition)]"
                guard scene.portOwner[port.id] == index else {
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
                let side = spec.ports.first { $0.id == port.id }?.side
                let onSide = switch side {
                case nil: true
                case .east: mid.x >= node.frame.maxX - band
                case .west: mid.x <= node.frame.minX + band
                case .north: mid.y <= node.frame.minY + band
                case .south: mid.y >= node.frame.maxY - band
                }
                guard onBand, onSide else { throw SceneLayoutError.geometryMismatch(path: portPath, reason: "port is not on its node's boundary") }
                portFrames[port.id] = port.frame
            }
        }
        let resolved = frames.map { $0! }

        for index in input.nodes.indices where scene.parent[index] != -1 {
            let owner = scene.parent[index]
            guard resolved[owner].contains(resolved[index]) else {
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
        // Leaves have bin sizes, so each occupies only a few grid cells.
        var grid = SceneGrid()
        for index in input.nodes.indices where input.nodes[index].kind != .group {
            if let other = grid.firstIntersection(resolved[index]) {
                throw SceneLayoutError.overlap(SceneLayoutError.clip(input.nodes[other].id), SceneLayoutError.clip(input.nodes[index].id))
            }
            grid.insert(resolved[index], index)
        }

        var edgeIndex: [String: Int] = [:]
        for (index, edge) in input.edges.enumerated() { edgeIndex[edge.id] = index }
        var routed = Array(repeating: false, count: input.edges.count)
        for (position, route) in geometry.edges.enumerated() {
            let path = "edges[\(position)]"
            let found = edgeIndex[route.id]
            guard let found, !routed[found] else {
                throw SceneLayoutError.geometryMismatch(path: path, reason: "unknown or repeated edge \(SceneLayoutError.clip(route.id))")
            }
            routed[found] = true
            let edge = input.edges[found]
            guard (1 ... L.maxSectionsPerEdge).contains(route.sections.count) else {
                throw SceneLayoutError.geometryMismatch(path: "\(path).sections", reason: "1 to \(L.maxSectionsPerEdge) sections")
            }
            for (sectionIndex, section) in route.sections.enumerated() {
                guard (2 ... L.maxPointsPerSection).contains(section.count) else {
                    throw SceneLayoutError.geometryMismatch(path: "\(path).sections[\(sectionIndex)]", reason: "2 to \(L.maxPointsPerSection) points")
                }
                for point in section {
                    try checkNumber(point.x, "\(path).points"); try checkNumber(point.y, "\(path).points")
                    guard content.contains(point) else { throw SceneLayoutError.outsideBounds(path: "\(path).points") }
                }
            }
            let clipped = SceneLayoutError.clip(edge.id)
            let sourceFrame = edge.sourcePort.flatMap { portFrames[$0] } ?? resolved[scene.nodeIndex[edge.source]!]
            let targetFrame = edge.targetPort.flatMap { portFrames[$0] } ?? resolved[scene.nodeIndex[edge.target]!]
            guard sourceFrame.insetBy(-1).contains(route.sections[0][0]) else { throw SceneLayoutError.detachedEndpoint(edge: clipped, end: "source") }
            guard targetFrame.insetBy(-1).contains(route.sections[route.sections.count - 1].last!) else {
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
                if let node = grid.firstIntersection(label) {
                    throw SceneLayoutError.labelOverlap(edge: clipped, node: SceneLayoutError.clip(input.nodes[node].id))
                }
            default:
                throw SceneLayoutError.geometryMismatch(path: "\(path).label", reason: "label presence differs from label_bin")
            }
        }

        let bytes = try geometry.canonicalJSON().count
        guard bytes <= L.maxOutputBytes else { throw SceneLayoutError.outputTooLarge(bytes: bytes, limit: L.maxOutputBytes) }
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

/// Uniform hash grid for bin-sized rectangles (callers never insert unbounded frames).
struct SceneGrid {
    struct Cell: Hashable { let x: Int; let y: Int }
    static let cellSize = 256.0
    private var cells: [Cell: [(SceneRect, Int)]] = [:]

    private func range(_ rect: SceneRect) -> [Cell] {
        let x0 = Int((rect.minX / Self.cellSize).rounded(.down)), x1 = Int((rect.maxX / Self.cellSize).rounded(.down))
        let y0 = Int((rect.minY / Self.cellSize).rounded(.down)), y1 = Int((rect.maxY / Self.cellSize).rounded(.down))
        return (x0 ... x1).flatMap { x in (y0 ... y1).map { Cell(x: x, y: $0) } }
    }

    mutating func insert(_ rect: SceneRect, _ tag: Int) {
        for cell in range(rect) { cells[cell, default: []].append((rect, tag)) }
    }

    /// Lowest tag among intersecting rectangles, so diagnostics do not depend on hash order.
    func firstIntersection(_ rect: SceneRect) -> Int? {
        var best: Int?
        for cell in range(rect) {
            for (other, tag) in cells[cell] ?? [] where other.intersects(rect) { best = min(best ?? tag, tag) }
        }
        return best
    }
}
