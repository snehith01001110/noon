import Foundation

public struct GraphPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public var isFinite: Bool { x.isFinite && y.isFinite }
}

public struct GraphSize: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
    public var isUsable: Bool { width.isFinite && height.isFinite && width > 0 && height > 0 }
}

public struct GraphRect: Equatable, Sendable {
    public var origin: GraphPoint
    public var size: GraphSize
    public init(origin: GraphPoint, size: GraphSize) { self.origin = origin; self.size = size }
    public var minX: Double { origin.x }
    public var minY: Double { origin.y }
    public var maxX: Double { origin.x + size.width }
    public var maxY: Double { origin.y + size.height }
    public var center: GraphPoint { GraphPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2) }
    public func contains(_ point: GraphPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
    public func intersects(_ other: GraphRect) -> Bool {
        minX < other.maxX && maxX > other.minX && minY < other.maxY && maxY > other.minY
    }
    public func union(_ other: GraphRect) -> GraphRect {
        let x = min(minX, other.minX), y = min(minY, other.minY)
        return GraphRect(origin: GraphPoint(x: x, y: y),
                         size: GraphSize(width: max(maxX, other.maxX) - x, height: max(maxY, other.maxY) - y))
    }
}

public enum GraphMetrics {
    public static let nodeSize = GraphSize(width: 200, height: 76)
    public static let columnGap = 80.0
    public static let rowGap = 32.0
    public static let componentGap = 64.0
    public static let projectGap = 96.0
    public static let packingWidth = 1600.0
}

/// x/y identify the world coordinate at the view's top-left corner.
public extension WorkspaceViewport {
    // Fit-all must accommodate deep graphs as well as ordinary interactive zoom (MZ10: up
    // to 16, where a whole map's smallest tiles are 64 pt).
    static let scaleRange = 0.000000001...16.0

    /// MZ10: how far a person can zoom a map whose fit is at `fit`: out to half of it, in
    /// to the larger of 400 % and the zoom at which its smallest tile (`smallestTile`
    /// scene points; nil: no tiles) is 64 pt. Follow and Locate keep their own limits.
    static func zoomRange(fit: Double, smallestTile: Double?) -> ClosedRange<Double> {
        let most = min(scaleRange.upperBound, max(4, smallestTile.map { $0 > 0 ? 64 / $0 : 4 } ?? 4))
        let least = min(max(fit / 2, scaleRange.lowerBound), most)
        return least...most
    }

    /// MZ10: this camera with its zoom brought inside `range`, about `anchor` (a view point).
    func clamped(to range: ClosedRange<Double>, anchoredAt anchor: GraphPoint) -> WorkspaceViewport {
        let value = normalized
        let scale = min(max(value.scale, range.lowerBound), range.upperBound)
        return scale == value.scale ? value : value.zoom(to: scale, anchoredAt: anchor)
    }

    var normalized: WorkspaceViewport {
        WorkspaceViewport(x: x.isFinite ? x : 0, y: y.isFinite ? y : 0,
                          scale: scale.isFinite ? min(max(scale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound) : 1)
    }

    func viewPoint(from world: GraphPoint) -> GraphPoint {
        let value = normalized
        return GraphPoint(x: (world.x - value.x) * value.scale, y: (world.y - value.y) * value.scale)
    }

    func worldPoint(from view: GraphPoint) -> GraphPoint {
        let value = normalized
        return GraphPoint(x: view.x / value.scale + value.x, y: view.y / value.scale + value.y)
    }

    func zoom(to requestedScale: Double, anchoredAt cursor: GraphPoint) -> WorkspaceViewport {
        guard cursor.isFinite, requestedScale.isFinite else { return normalized }
        let world = worldPoint(from: cursor)
        let scale = min(max(requestedScale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
        return WorkspaceViewport(x: world.x - cursor.x / scale, y: world.y - cursor.y / scale, scale: scale)
    }

    func panned(by viewDelta: GraphPoint) -> WorkspaceViewport {
        let value = normalized
        guard viewDelta.isFinite else { return value }
        return WorkspaceViewport(x: value.x - viewDelta.x / value.scale,
                                 y: value.y - viewDelta.y / value.scale, scale: value.scale)
    }

    func visibleWorldBounds(viewSize: GraphSize) -> GraphRect {
        let value = normalized
        return GraphRect(origin: GraphPoint(x: value.x, y: value.y),
                         size: GraphSize(width: max(0, viewSize.width) / value.scale, height: max(0, viewSize.height) / value.scale))
    }

    static func fitting(_ bounds: GraphRect?, in viewSize: GraphSize, padding: Double = 32) -> WorkspaceViewport {
        guard let bounds, bounds.origin.isFinite, bounds.size.isUsable, viewSize.isUsable else { return WorkspaceViewport() }
        let inset = padding.isFinite ? max(0, padding) : 32
        let scale = min(max(min(max(1, viewSize.width - 2 * inset) / bounds.size.width,
                               max(1, viewSize.height - 2 * inset) / bounds.size.height), scaleRange.lowerBound), scaleRange.upperBound)
        return WorkspaceViewport(x: bounds.center.x - viewSize.width / (2 * scale),
                                 y: bounds.center.y - viewSize.height / (2 * scale), scale: scale)
    }

    /// The viewport that draws `world` as large as fits inside the view rect `view`,
    /// centered on it: a box handed from one scene to the next stays where it was.
    static func placing(_ world: GraphRect, in view: GraphRect) -> WorkspaceViewport {
        guard world.origin.isFinite, world.size.isUsable, view.origin.isFinite, view.size.isUsable else { return WorkspaceViewport() }
        let scale = min(max(min(view.size.width / world.size.width, view.size.height / world.size.height),
                            scaleRange.lowerBound), scaleRange.upperBound)
        return WorkspaceViewport(x: world.center.x - view.center.x / scale, y: world.center.y - view.center.y / scale, scale: scale)
    }

    /// A camera `fraction` (0...1) of the way to `target` in a view of `viewSize`: the
    /// scale moves geometrically and the view's center linearly, so zooming and panning
    /// together read as one move.
    func interpolated(to target: WorkspaceViewport, fraction: Double, viewSize: GraphSize) -> WorkspaceViewport {
        let from = normalized, to = target.normalized
        guard fraction.isFinite, viewSize.isUsable else { return to }
        let t = min(max(fraction, 0), 1)
        if t == 0 { return from }
        if t == 1 { return to }
        let scale = from.scale * pow(to.scale / from.scale, t)
        let start = from.worldPoint(from: GraphPoint(x: viewSize.width / 2, y: viewSize.height / 2))
        let end = to.worldPoint(from: GraphPoint(x: viewSize.width / 2, y: viewSize.height / 2))
        let center = GraphPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        return WorkspaceViewport(x: center.x - viewSize.width / (2 * scale), y: center.y - viewSize.height / (2 * scale), scale: scale)
    }
}
