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

    /// Rectangles of `sizes` packed in rows toward `aspect`, `gap` apart, from
    /// the origin: each one's origin, in the order given, and the extent.
    static func pack(_ sizes: [GraphSize], gap: Double) -> (origins: [GraphPoint], width: Double, height: Double) {
        guard !sizes.isEmpty else { return ([], 0, 0) }
        let area = sizes.reduce(0) { $0 + ($1.width + gap) * ($1.height + gap) }
        let widest = sizes.map(\.width).max() ?? 0
        let target = max(widest, (area * aspect).squareRoot())
        // Tallest first; ties by width, then by position, so the result is a function of the input.
        let order = sizes.indices.sorted { a, b in
            let (x, y) = (sizes[a], sizes[b])
            return x.height != y.height ? x.height > y.height : x.width != y.width ? x.width > y.width : a < b
        }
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
        // Each root's size: a card its bin, a group its packed children plus padding.
        var inner: [Int: (origins: [GraphPoint], width: Double, height: Double)] = [:]
        var sizes: [GraphSize] = []
        for r in roots {
            let node = nodes[r]
            switch node.kind {
            case .group:
                let children = scene.children[r]
                let packed = pack(children.map { SceneBinTable.size(nodes[$0].sizeBin!) }, gap: frameGap)
                inner[r] = packed
                let minimum = SceneBinTable.minimumGroupSize
                sizes.append(GraphSize(width: max(minimum.width, packed.width + 2 * SceneBinTable.groupPadding),
                                       height: max(minimum.height, packed.height + SceneBinTable.groupHeader + 2 * SceneBinTable.groupPadding)))
            case .card, .port:
                sizes.append(SceneBinTable.size(node.sizeBin!))
            }
        }
        let placed = pack(sizes, gap: groupGap)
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
        return geometry
    }
}
