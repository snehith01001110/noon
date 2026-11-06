import Foundation

/// The map's Follow: a camera that keeps every agent's token in view, centred on the
/// tokens and zoomed onto the parts of the map the agents work in. Pure arithmetic
/// over world rects; the canvas decides when to ask.
public enum MapFollow {
    /// One agent on the canvas.
    public struct Agent: Equatable, Sendable {
        /// Its token.
        public let token: GraphRect
        /// What it works in: the system, file card or whole-map frame it stands on
        /// (its token, when it stands beside its project).
        public let area: GraphRect
        public init(token: GraphRect, area: GraphRect) { self.token = token; self.area = area }
    }

    /// View points kept clear around the tokens, as Fit keeps around the map.
    public static let padding = 56.0
    /// The closest Follow zooms: a small system's card isn't blown up.
    public static let maximumScale = 1.5
    /// How close Follow zooms even onto an area bigger than the view, so the agent's
    /// own file or system reads (whole-map tiles are named from about 14 pt).
    public static let readableScale = 1.0
    /// A move smaller than this isn't made: the zoom within a fifth, the middle within
    /// a tenth of the view's shorter side, and every token inside the view.
    public static let scaleTolerance = 1.2
    public static let centerTolerance = 0.1

    /// The camera that shows `agents` in a view of `view`: centred on their tokens,
    /// zoomed to fit the areas they work in (between `readableScale` and
    /// `maximumScale`), but never so close that a token leaves the view. Nil
    /// without agents or a usable view.
    public static func target(_ agents: [Agent], in view: GraphSize) -> WorkspaceViewport? {
        guard view.isUsable, let tokens = union(agents.map(\.token)), let areas = union(agents.map(\.area)) else { return nil }
        let scale = min(fit(tokens, in: view), maximumScale, max(fit(areas, in: view), readableScale))
        let center = tokens.center
        guard center.isFinite, scale.isFinite, scale > 0 else { return nil }
        return WorkspaceViewport(x: center.x - view.width / (2 * scale), y: center.y - view.height / (2 * scale), scale: scale).normalized
    }

    /// Whether a camera resting at (or moving to) `current` should glide to `target`:
    /// the zoom differs by more than `scaleTolerance`, the middle moved more than
    /// `centerTolerance` of the view, or a token isn't wholly in view.
    public static func shouldMove(from current: WorkspaceViewport, to target: WorkspaceViewport, agents: [Agent],
                                  in view: GraphSize) -> Bool {
        guard view.isUsable else { return false }
        let from = current.normalized, to = target.normalized
        if abs(log(to.scale / from.scale)) > log(scaleTolerance) { return true }
        let middle = GraphPoint(x: view.width / 2, y: view.height / 2)
        let a = from.worldPoint(from: middle), b = to.worldPoint(from: middle)
        let shift = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot() * from.scale
        if shift > centerTolerance * min(view.width, view.height) { return true }
        let visible = from.visibleWorldBounds(viewSize: view)
        return agents.contains { agent in
            agent.token.minX < visible.minX || agent.token.maxX > visible.maxX
                || agent.token.minY < visible.minY || agent.token.maxY > visible.maxY
        }
    }

    /// The scale that fits `rect` inside the view less the padding.
    private static func fit(_ rect: GraphRect, in view: GraphSize) -> Double {
        min(max(1, view.width - 2 * padding) / max(rect.size.width, 1),
            max(1, view.height - 2 * padding) / max(rect.size.height, 1))
    }

    private static func union(_ rects: [GraphRect]) -> GraphRect? {
        rects.filter { $0.origin.isFinite && $0.size.width.isFinite && $0.size.height.isFinite }
            .reduce(nil as GraphRect?) { $0?.union($1) ?? $1 }
    }
}
