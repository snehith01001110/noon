import Foundation

/// MZ2: the whole map's lines between frames as they are drawn, in scene points,
/// so drawing, pointing and the line's card agree on where each one runs.
public enum WholeMapLines {
    /// The part of the line between two frames' centres outside both (nil when
    /// they touch or overlap along it): MZ1's line without a route.
    public static func borderToBorder(_ a: SceneRect, _ b: SceneRect) -> (GraphPoint, GraphPoint)? {
        let ca = GraphPoint(x: a.x + a.width / 2, y: a.y + a.height / 2), cb = GraphPoint(x: b.x + b.width / 2, y: b.y + b.height / 2)
        /// How far along `from`→`to` the line leaves `rect` (which holds `from`).
        func leave(_ from: GraphPoint, _ to: GraphPoint, _ rect: SceneRect) -> Double {
            let dx = to.x - from.x, dy = to.y - from.y
            let tx = dx > 0 ? (rect.x + rect.width - from.x) / dx : dx < 0 ? (rect.x - from.x) / dx : .infinity
            let ty = dy > 0 ? (rect.y + rect.height - from.y) / dy : dy < 0 ? (rect.y - from.y) / dy : .infinity
            return min(tx, ty)
        }
        let s = leave(ca, cb, a), e = 1 - leave(cb, ca, b)
        guard s.isFinite, e.isFinite, s < e else { return nil }
        return (GraphPoint(x: ca.x + (cb.x - ca.x) * s, y: ca.y + (cb.y - ca.y) * s),
                GraphPoint(x: ca.x + (cb.x - ca.x) * e, y: ca.y + (cb.y - ca.y) * e))
    }

    /// Each drawn bundle's polyline from `a` to `b`: its route; without one, nothing
    /// while routes are `pending`, else border to border. A bundle whose frames aren't
    /// laid out has none, nor one `replaced` by the file lines drawn between its frames
    /// (UI1). The drawing and the pointer both take these, so they never disagree.
    public static func polylines(_ bundles: [WholeMapBundle], routes: [WholeMapRoutes.Key: [GraphPoint]]?, pending: Bool,
                                 frames: [String: SceneRect], replaced: (String, String) -> Bool = { _, _ in false })
        -> [WholeMapRoutes.Key: [GraphPoint]] {
        var out: [WholeMapRoutes.Key: [GraphPoint]] = [:]
        for bundle in bundles where !replaced(bundle.a, bundle.b) {
            let key = WholeMapRoutes.Key(bundle.a, bundle.b)
            guard let ra = frames[key.a], let rb = frames[key.b] else { continue }
            if let route = routes?[key], route.count >= 2 { out[key] = route; continue }
            guard !pending, let (p, q) = borderToBorder(ra, rb) else { continue }
            out[key] = [p, q]
        }
        return out
    }

    /// MZ2 review: what pointing at `hovered` frames lights: their drawn lines, and the
    /// rest step back, only when some drawn line touches them (a frame without lines
    /// leaves every line as it was). Selected frames are always lit.
    public static func lit(lines: [WholeMapRoutes.Key: [GraphPoint]], hovered: Set<String>, selected: Set<String>) -> (lit: Set<String>, dim: Bool) {
        let touched = !hovered.isEmpty && lines.keys.contains { hovered.contains($0.a) || hovered.contains($0.b) }
        return (touched ? selected.union(hovered) : selected, touched)
    }

    /// The line nearest `point` within `tolerance` (scene points), if any; ties by key.
    public static func nearest(_ point: GraphPoint, lines: [WholeMapRoutes.Key: [GraphPoint]], tolerance: Double) -> WholeMapRoutes.Key? {
        var best: (distance: Double, key: WholeMapRoutes.Key)?
        for (key, points) in lines {
            for (a, b) in zip(points, points.dropFirst()) {
                let d = ArchitectureSceneHitTesting.distance(point, a, b)
                guard d <= tolerance else { continue }
                if let current = best, current.distance < d || (current.distance == d && (current.key.a, current.key.b) <= (key.a, key.b)) { continue }
                best = (d, key)
            }
        }
        return best?.key
    }

    /// A line's stroke: 1–4 pt by its weight step (0–3), half a point more when lit.
    public static func width(step: Int, lit: Bool) -> Double { 1 + Double(min(3, max(0, step))) + (lit ? 0.5 : 0) }
    /// Its opacity at rest: proven 60–90 %, likely 45–75 % (in their own colours, so
    /// likely isn't told by being faint); lit 95 %; while another frame is pointed
    /// at, 25 %.
    public static func opacity(step: Int, likely: Bool, lit: Bool, dimmed: Bool) -> Double {
        if lit { return 0.95 }
        if dimmed { return 0.25 }
        return (likely ? 0.45 : 0.6) + 0.1 * Double(min(3, max(0, step)))
    }
    /// The weight step of a bundle of `total` connections.
    public static func step(_ total: Int) -> Int { min(3, Int(log2(Double(max(total, 1))) / 3)) }

    /// The line's card: "AtlasCore ↔ atlas", "34 connections · 12 likely".
    public static func card(_ bundle: WholeMapBundle, titleA: String, titleB: String) -> (title: String, detail: String) {
        var detail = Plural.count(bundle.total, "connection")
        if bundle.likely > 0 { detail += " · \(bundle.likely.formatted()) likely" }
        return ("\(titleA) ↔ \(titleB)", detail)
    }
}
