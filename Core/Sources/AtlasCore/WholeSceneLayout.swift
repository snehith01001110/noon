import Foundation

/// LM7: the whole map's layout. A whole scene has no edges (yet), so it is a
/// packing problem, not a graph drawing one: ELK's layered algorithm put every
/// root group in one tall column and every frame in a cell as wide as its
/// group's widest (LM7a review). This engine packs, deterministically:
/// - inside each group, its frames in rows, tallest first (next fit by
///   decreasing height), toward a 1.6 : 1 shape;
/// - the groups the same way, with wider gaps.
/// Its geometry is validated like any engine's. Other scenes keep their engines.
public struct WholeSceneLayout: SceneLayoutEngine {
    public static let engineIdentity = SceneEngineIdentity(id: "atlas.whole-pack", version: "1")
    public var identity: SceneEngineIdentity { Self.engineIdentity }
    public init() {}

    /// The shape rows are packed toward, width over height.
    static let aspect = 1.6
    static let frameGap = 16.0
    static let groupGap = 48.0

    public func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry { try Self.layout(input) }

    /// MS7: the order groups (and each group's frames) were packed in, by node
    /// id: what the next layout keeps while it is about as good (`anchor`).
    public struct Order: Equatable, Sendable {
        public var roots: [String]
        public var children: [String: [String]]
        public init(roots: [String] = [], children: [String: [String]] = [:]) { self.roots = roots; self.children = children }
    }

    /// MS7: an anchored order is kept while its adjacency is at least this share
    /// of the new order's.
    static let keep = 0.9

    /// Tallest first; ties by width, then by position, so the result is a function of the input.
    static func tallest(_ sizes: [GraphSize]) -> [Int] {
        sizes.indices.sorted { a, b in
            let (x, y) = (sizes[a], sizes[b])
            return x.height != y.height ? x.height > y.height : x.width != y.width ? x.width > y.width : a < b
        }
    }

    /// MS7: weights between rectangles by position, sparse: `neighbours[a]` is
    /// `b → weight` (both directions).
    typealias Neighbours = [[Int: Int]]

    /// MS7: the order that keeps connected rectangles next to each other: the
    /// most connected first, then repeatedly the one most connected to those
    /// placed (ties: most connected overall, then tallest); unconnected ones
    /// tallest first. No weights: `tallest`. Linear in the connections, plus
    /// a scan of those left each step.
    static func connected(_ sizes: [GraphSize], neighbours: Neighbours) -> [Int] {
        let n = sizes.count
        let degree = neighbours.map { $0.values.reduce(0, +) }
        guard degree.contains(where: { $0 > 0 }) else { return tallest(sizes) }
        let rank = Dictionary(uniqueKeysWithValues: tallest(sizes).enumerated().map { ($1, $0) })
        var placed: [Int] = [], left = Set(0..<n), toPlaced = [Int](repeating: 0, count: n)
        while !left.isEmpty {
            let next = left.max { a, b in (toPlaced[a], degree[a], -rank[a]!) < (toPlaced[b], degree[b], -rank[b]!) }!
            placed.append(next)
            left.remove(next)
            for (other, w) in neighbours[next] where left.contains(other) { toPlaced[other] += w }
        }
        return placed
    }

    /// MS7: how well an order keeps connected ones together: neighbours in it
    /// count fully, those one apart half.
    static func adjacency(_ order: [Int], neighbours: Neighbours) -> Double {
        var score = 0.0
        for i in order.indices {
            if i + 1 < order.count { score += Double(neighbours[order[i]][order[i + 1]] ?? 0) }
            if i + 2 < order.count { score += Double(neighbours[order[i]][order[i + 2]] ?? 0) / 2 }
        }
        return score
    }

    /// MS7: the connected order, unless `anchor` (node ids, as last packed) names
    /// the same nodes and keeps at least `keep` of its adjacency.
    static func ordered(_ sizes: [GraphSize], ids: [String], anchor: [String]?, neighbours: Neighbours) -> [Int] {
        let fresh = connected(sizes, neighbours: neighbours)
        guard let anchor, anchor.count == ids.count, Set(anchor) == Set(ids) else { return fresh }
        let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let kept = anchor.map { index[$0]! }
        return adjacency(kept, neighbours: neighbours) >= keep * adjacency(fresh, neighbours: neighbours) ? kept : fresh
    }

    /// MS7: the sparse weights among `ids` (their positions), from `weights`
    /// by node id; `owner` maps a node id to the position it counts for.
    static func neighbours(count: Int, weights: [String: [String: Int]], owner: [String: Int]) -> Neighbours {
        var out = Neighbours(repeating: [:], count: count)
        for (a, row) in weights {
            guard let x = owner[a] else { continue }
            for (b, w) in row {
                guard let y = owner[b], x != y else { continue }
                out[x][y, default: 0] += w
            }
        }
        return out
    }

    /// Rectangles of `sizes` packed in rows toward `aspect`, `gap` apart, from
    /// the origin, in `order` (tallest first when nil): each one's origin, in
    /// the order given, and the extent.
    static func pack(_ sizes: [GraphSize], gap: Double, order given: [Int]? = nil) -> (origins: [GraphPoint], width: Double, height: Double) {
        guard !sizes.isEmpty else { return ([], 0, 0) }
        let area = sizes.reduce(0) { $0 + ($1.width + gap) * ($1.height + gap) }
        let widest = sizes.map(\.width).max() ?? 0
        let target = max(widest, (area * aspect).squareRoot())
        let order = given ?? tallest(sizes)
        var origins = Array(repeating: GraphPoint(x: 0, y: 0), count: sizes.count)
        var (x, y, row, width) = (0.0, 0.0, 0.0, 0.0)
        for i in order {
            let size = sizes[i]
            if x > 0 && x + size.width > target {
                y += row + gap
                (x, row) = (0, 0)
            }
            origins[i] = GraphPoint(x: x, y: y)
            x += size.width + gap
            row = max(row, size.height)
            width = max(width, x - gap)
        }
        return (origins, width, y + row)
    }

    public static func layout(_ input: SceneLayoutInput) throws -> SceneGeometry {
        try layout(input, weights: [:], anchor: nil).geometry
    }

    /// MS7: laid out with `weights` between nodes (frame node ids, both
    /// directions; a group's are its frames' toward other groups') so connected
    /// ones sit together, keeping `anchor`'s order while it is about as good.
    /// Returns the order packed, for the next layout's anchor. No weights: as
    /// `layout(_:)` always was.
    public static func layout(_ input: SceneLayoutInput, weights: [String: [String: Int]], anchor: Order?) throws
        -> (geometry: SceneGeometry, order: Order) {
        let scene = try SceneValidator.validate(input)
        let nodes = scene.input.nodes
        // Whole scenes only: root groups of cards, or root cards; no ports or edges.
        guard scene.input.edges.isEmpty else {
            throw SceneLayoutError.invalidValue(path: "edges", value: "the whole map's packing draws no edges")
        }
        for (index, node) in nodes.enumerated() {
            let nested = scene.parent[index] >= 0
            guard node.ports.isEmpty, node.kind != .port, !(nested && node.kind == .group) else {
                throw SceneLayoutError.invalidHierarchy(id: SceneLayoutError.clip(node.id), reason: "the whole map packs root groups of cards")
            }
        }
        let roots = nodes.indices.filter { scene.parent[$0] < 0 }
        // A root's weight toward another: its frames' (or its own) toward theirs.
        func members(_ r: Int) -> [String] {
            nodes[r].kind == .group ? scene.children[r].map { nodes[$0].id } : [nodes[r].id]
        }
        var order = Order()
        // Each root's size: a card its bin, a group its packed children plus padding.
        var inner: [Int: (origins: [GraphPoint], width: Double, height: Double)] = [:]
        var sizes: [GraphSize] = []
        for r in roots {
            let node = nodes[r]
            switch node.kind {
            case .group:
                let children = scene.children[r]
                let childSizes = children.map { SceneBinTable.size(nodes[$0].sizeBin!) }
                let ids = children.map { nodes[$0].id }
                // MS7 review: an anchor applies with no weights too (a new file
                // set laid out before its summary keeps the order: no jump).
                let childOrder = weights.isEmpty && anchor == nil ? nil
                    : ordered(childSizes, ids: ids, anchor: anchor?.children[node.id],
                              neighbours: neighbours(count: ids.count, weights: weights,
                                                     owner: Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })))
                if let childOrder { order.children[node.id] = childOrder.map { ids[$0] } }
                let packed = pack(childSizes, gap: frameGap, order: childOrder)
                inner[r] = packed
                let minimum = SceneBinTable.minimumGroupSize
                sizes.append(GraphSize(width: max(minimum.width, packed.width + 2 * SceneBinTable.groupPadding),
                                       height: max(minimum.height, packed.height + SceneBinTable.groupHeader + 2 * SceneBinTable.groupPadding)))
            case .card, .port:
                sizes.append(SceneBinTable.size(node.sizeBin!))
            }
        }
        let rootIDs = roots.map { nodes[$0].id }
        // A root counts for its frames' weights (a card for its own).
        var rootOf: [String: Int] = [:]
        for (k, r) in roots.enumerated() { for id in members(r) { rootOf[id] = k } }
        let rootOrder = weights.isEmpty && anchor == nil ? nil
            : ordered(sizes, ids: rootIDs, anchor: anchor?.roots,
                      neighbours: neighbours(count: roots.count, weights: weights, owner: rootOf))
        if let rootOrder { order.roots = rootOrder.map { rootIDs[$0] } }
        let placed = pack(sizes, gap: groupGap, order: rootOrder)
        // Everything sits the scene's boundary margin inside its bounds.
        let margin = SceneLayoutLimits.boundaryMargin
        var frames: [SceneNodeFrame] = []
        for (k, r) in roots.enumerated() {
            let origin = GraphPoint(x: placed.origins[k].x + margin, y: placed.origins[k].y + margin)
            frames.append(SceneNodeFrame(id: nodes[r].id, frame: SceneRect(x: origin.x, y: origin.y, width: sizes[k].width, height: sizes[k].height)))
            guard let packed = inner[r] else { continue }
            for (j, c) in scene.children[r].enumerated() {
                let size = SceneBinTable.size(nodes[c].sizeBin!)
                let at = packed.origins[j]
                frames.append(SceneNodeFrame(id: nodes[c].id, frame: SceneRect(
                    x: origin.x + SceneBinTable.groupPadding + at.x,
                    y: origin.y + SceneBinTable.groupHeader + SceneBinTable.groupPadding + at.y,
                    width: size.width, height: size.height)))
            }
        }
        frames.sort { SceneOrder.precedes($0.id, $1.id) }
        let key = SceneViewKey(inputDigest: scene.digest, profile: scene.input.options.profile, direction: scene.input.options.direction,
                               engineID: engineIdentity.id, engineVersion: engineIdentity.version)
        let geometry = SceneGeometry(viewKey: key, width: max(placed.width, 0) + 2 * margin, height: max(placed.height, 0) + 2 * margin,
                                     nodes: frames, edges: []).quantized()
        try SceneValidator.validate(geometry, for: scene)
        return (geometry, order)
    }
}
