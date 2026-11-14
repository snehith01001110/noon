import Foundation

/// UI11b: the whole map's bundles routed between the frames instead of straight
/// across them (the user's request, November 6: "a lot of the connections are super
/// cluttered"). The method (TICKETS.md UI11, after Pupyrev et al., "Edge routing with
/// ordered bundles", 2011): frames are obstacles on a grid whose cells are smaller
/// than the gaps UI11a opened between them; each bundle, heaviest first, takes the
/// cheapest way from its frame's border to the other's (A*, a step costs less on
/// cells an earlier route took, so routes share channels and read as one line, and a
/// turn costs more, so they run straight). Routes are polylines in scene points,
/// made once per layout off the main actor; drawing them costs what straight lines do.
public struct WholeMapRoutes: Equatable, Sendable {
    public struct Key: Hashable, Sendable {
        public let a: String, b: String
        public init(_ a: String, _ b: String) { (self.a, self.b) = a < b ? (a, b) : (b, a) }
    }
    /// From `a`'s border to `b`'s (the key's order), scene points.
    public let routes: [Key: [GraphPoint]]
    /// Bundles no way was found for (MZ1: drawn from border to border).
    public let unrouted: Int
    /// MZ1: new routes are being made: a bundle without a route waits (up to
    /// `WholeMapRouting.patience`) instead of being drawn across the frames.
    public let pending: Bool
    public init(routes: [Key: [GraphPoint]], unrouted: Int, pending: Bool = false) {
        self.routes = routes; self.unrouted = unrouted; self.pending = pending
    }
}

extension WholeMapRoutes {
    /// MZ1: the routes still good for a new layout (`obstacles`, the frames that hold
    /// files): each one's ends still on its two frames' borders, and no leg through any
    /// frame. A layout that moved some frames keeps the lines elsewhere drawn while the
    /// new routes are made.
    public func kept(obstacles: [String: SceneRect]) -> [Key: [GraphPoint]] {
        func onBorder(_ p: GraphPoint, _ r: SceneRect) -> Bool {
            let inside = p.x >= r.x - 1 && p.x <= r.x + r.width + 1 && p.y >= r.y - 1 && p.y <= r.y + r.height + 1
            let edge = min(abs(p.x - r.x), abs(p.x - r.x - r.width), abs(p.y - r.y), abs(p.y - r.y - r.height))
            return inside && edge <= 1
        }
        /// Whether a–b passes through `r` shrunk by a point (Liang–Barsky).
        func through(_ a: GraphPoint, _ b: GraphPoint, _ r: SceneRect) -> Bool {
            let x0 = r.x + 1, y0 = r.y + 1, x1 = r.x + r.width - 1, y1 = r.y + r.height - 1
            guard x1 > x0, y1 > y0 else { return false }
            let dx = b.x - a.x, dy = b.y - a.y
            var t0 = 0.0, t1 = 1.0
            for (p, q) in [(-dx, a.x - x0), (dx, x1 - a.x), (-dy, a.y - y0), (dy, y1 - a.y)] {
                if p == 0 { if q < 0 { return false }; continue }
                let t = q / p
                if p < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
                if t0 >= t1 { return false }
            }
            return true
        }
        let frames = Array(obstacles.values)
        var out: [Key: [GraphPoint]] = [:]
        for (key, points) in routes {
            guard points.count >= 2, let a = obstacles[key.a], let b = obstacles[key.b],
                  onBorder(points[0], a), onBorder(points[points.count - 1], b) else { continue }
            let clear = zip(points, points.dropFirst()).allSatisfy { p, q in !frames.contains { through(p, q, $0) } }
            if clear { out[key] = points }
        }
        return out
    }
}

extension WholeMapEdgeSummary {
    /// MZ1: whether this summary should lay the whole map out again after `old`:
    /// a new pair of frames is connected or an old one isn't, or a pair's weight
    /// moved by more than a quarter. Counts that barely moved keep the layout (and
    /// the lines' routes) as they are.
    public func reordersLayout(from old: WholeMapEdgeSummary?, frameByOwner: [String: String]) -> Bool {
        guard let old else { return true }
        let now = frameWeights(frameByOwner: frameByOwner), before = old.frameWeights(frameByOwner: frameByOwner)
        guard Set(now.keys) == Set(before.keys) else { return true }
        for (a, row) in now {
            let previous = before[a] ?? [:]
            guard Set(row.keys) == Set(previous.keys) else { return true }
            for (b, w) in row {
                let p = previous[b] ?? 0
                if Double(abs(w - p)) > 0.25 * Double(max(p, 1)) { return true }
            }
        }
        return false
    }
}


public enum WholeMapRouting {
    /// MZ1: how long a bundle waits for its route before it is drawn border to border.
    public static let patience: Duration = .milliseconds(1500)
    /// The grid's most cells; a larger map gets larger cells.
    public static let cellLimit = 160_000
    /// The most cells one route may look at before it is drawn straight.
    public static let searchLimit = 150_000
    static let shared: Float = 0.4, turn: Float = 3
    /// The heuristic's weight: under 1 the routes find shared channels (crossings fell
    /// 73–84 % on 40–300 groups, against 28–51 % at 1); a search past `searchLimit`
    /// tries again at 1, which heads straight for the target.
    static let weights: [Float] = [0.7, 1]

    /// The grid cell for a laid-out whole map: under the smallest gap
    /// `WholeSceneLayout` leaves between frames (`gapShare` of the extent, at least
    /// 16), so every gap holds a row of cell centres.
    public static func cell(width: Double, height: Double) -> Double {
        0.6 * max(WholeSceneLayout.frameGap, max(width, height * WholeSceneLayout.aspect) * WholeSceneLayout.gapShare)
    }

    /// Routes `bundles` (heaviest first, as `WholeMapBundleSet` lists them) between
    /// the `obstacles` (the frames that hold files, by node ID; a bundle's ends must
    /// be among them). `stop` is asked between routes (a newer layout came).
    public static func route(_ bundles: [WholeMapBundle], obstacles: [String: SceneRect], cell requested: Double,
                             stop: () -> Bool = { false }) -> WholeMapRoutes {
        let rects = obstacles.filter { $0.value.width > 0 && $0.value.height > 0 && $0.value.width.isFinite && $0.value.height.isFinite
            && $0.value.x.isFinite && $0.value.y.isFinite }
        guard !bundles.isEmpty, !rects.isEmpty, requested.isFinite, requested > 0 else { return WholeMapRoutes(routes: [:], unrouted: bundles.count) }
        let minX = rects.values.map(\.x).min()!, minY = rects.values.map(\.y).min()!
        let maxX = rects.values.map { $0.x + $0.width }.max()!, maxY = rects.values.map { $0.y + $0.height }.max()!
        var cell = requested
        var origin = GraphPoint(x: minX - 2 * cell, y: minY - 2 * cell)
        var columns = Int(((maxX - minX) / cell).rounded(.up)) + 4, rows = Int(((maxY - minY) / cell).rounded(.up)) + 4
        if columns * rows > cellLimit {
            cell *= (Double(columns * rows) / Double(cellLimit)).squareRoot()
            origin = GraphPoint(x: minX - 2 * cell, y: minY - 2 * cell)
            columns = Int(((maxX - minX) / cell).rounded(.up)) + 4; rows = Int(((maxY - minY) / cell).rounded(.up)) + 4
        }
        guard columns > 0, rows > 0, columns * rows <= 4 * cellLimit else { return WholeMapRoutes(routes: [:], unrouted: bundles.count) }
        var grid = Grid(columns: columns, rows: rows, cell: cell, origin: origin)
        // A cell is a frame's when its centre is inside it (frames are far larger than
        // a cell and never overlap), so a gap at least a cell wide stays open.
        let ids = rects.keys.sorted()
        for (index, id) in ids.enumerated() { grid.claim(rects[id]!, owner: Int32(index)) }
        let indexOf = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, Int32($0)) })
        var routes: [WholeMapRoutes.Key: [GraphPoint]] = [:]
        var search = Search(count: columns * rows)
        for bundle in bundles {
            if stop() { break }
            guard let a = indexOf[bundle.a], let b = indexOf[bundle.b], a != b,
                  let cells = weights.lazy.compactMap({ search.run(grid: &grid, from: a, fromRect: rects[bundle.a]!, to: b, toRect: rects[bundle.b]!,
                                                                    weight: $0) }).first else { continue }
            for c in cells { grid.used[c] = grid.used[c] &+ 1 }
            let key = WholeMapRoutes.Key(bundle.a, bundle.b)
            var points = Self.polyline(cells, grid: grid, from: rects[bundle.a]!, to: rects[bundle.b]!)
            if key.a != bundle.a { points.reverse() }
            routes[key] = points
        }
        return WholeMapRoutes(routes: routes, unrouted: bundles.count - routes.count)
    }

    /// The route's cells as a polyline: the border point of each end, then the cell
    /// centres where the route turns.
    static func polyline(_ cells: [Int], grid: Grid, from: SceneRect, to: SceneRect) -> [GraphPoint] {
        let centres = cells.map(grid.centre)
        func border(_ p: GraphPoint, _ r: SceneRect) -> GraphPoint {
            GraphPoint(x: min(max(p.x, r.x), r.x + r.width), y: min(max(p.y, r.y), r.y + r.height))
        }
        var points = [border(centres[0], from)]
        for i in centres.indices {
            if i == 0 || i == centres.count - 1 { points.append(centres[i]); continue }
            let (p, q, r) = (centres[i - 1], centres[i], centres[i + 1])
            let straight = (p.x == q.x && q.x == r.x) || (p.y == q.y && q.y == r.y)
            if !straight { points.append(q) }
        }
        points.append(border(centres[centres.count - 1], to))
        // An end cell's centre and its border point can be one: drop repeats.
        var out: [GraphPoint] = []
        for p in points where out.last != p { out.append(p) }
        return out
    }

    struct Grid {
        let columns: Int, rows: Int, cell: Double, origin: GraphPoint
        /// Each cell's frame (index), or -1.
        var owner: [Int32]
        /// How many routes took each cell.
        var used: [UInt16]
        init(columns: Int, rows: Int, cell: Double, origin: GraphPoint) {
            self.columns = columns; self.rows = rows; self.cell = cell; self.origin = origin
            owner = Array(repeating: -1, count: columns * rows); used = Array(repeating: 0, count: columns * rows)
        }
        func centre(_ c: Int) -> GraphPoint {
            GraphPoint(x: origin.x + (Double(c % columns) + 0.5) * cell, y: origin.y + (Double(c / columns) + 0.5) * cell)
        }
        /// The cells whose centres are inside `r` (columns and rows clamped to the grid).
        func span(_ r: SceneRect) -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
            let x0 = max(0, Int(((r.x - origin.x) / cell - 0.5).rounded(.up))), x1 = min(columns - 1, Int(((r.x + r.width - origin.x) / cell - 0.5).rounded(.down)))
            let y0 = max(0, Int(((r.y - origin.y) / cell - 0.5).rounded(.up))), y1 = min(rows - 1, Int(((r.y + r.height - origin.y) / cell - 0.5).rounded(.down)))
            return x0 <= x1 && y0 <= y1 ? (x0...x1, y0...y1) : nil
        }
        mutating func claim(_ r: SceneRect, owner index: Int32) {
            guard let (xs, ys) = span(r) else { return }
            for y in ys { for x in xs { owner[y * columns + x] = index } }
        }
        /// The free cells beside frame `index` (its border, one cell out).
        func border(of r: SceneRect, index: Int32) -> [Int] {
            guard let (xs, ys) = span(r) else {
                // A frame smaller than a cell: the cell holding its centre, if free.
                let x = Int(((r.x + r.width / 2 - origin.x) / cell).rounded(.down)), y = Int(((r.y + r.height / 2 - origin.y) / cell).rounded(.down))
                guard (0..<columns).contains(x), (0..<rows).contains(y), owner[y * columns + x] < 0 else { return [] }
                return [y * columns + x]
            }
            var cells: [Int] = []
            for x in xs {
                if ys.lowerBound > 0, owner[(ys.lowerBound - 1) * columns + x] < 0 { cells.append((ys.lowerBound - 1) * columns + x) }
                if ys.upperBound < rows - 1, owner[(ys.upperBound + 1) * columns + x] < 0 { cells.append((ys.upperBound + 1) * columns + x) }
            }
            for y in ys {
                if xs.lowerBound > 0, owner[y * columns + xs.lowerBound - 1] < 0 { cells.append(y * columns + xs.lowerBound - 1) }
                if xs.upperBound < columns - 1, owner[y * columns + xs.upperBound + 1] < 0 { cells.append(y * columns + xs.upperBound + 1) }
            }
            return cells
        }
    }

    /// A* over (cell, direction) states, its arrays reused between routes.
    struct Search {
        var cost: [Float], parent: [Int32], stamp: [UInt32], goal: [UInt32]
        var generation: UInt32 = 0
        init(count: Int) {
            cost = Array(repeating: 0, count: count * 4); parent = Array(repeating: -1, count: count * 4)
            stamp = Array(repeating: 0, count: count * 4); goal = Array(repeating: 0, count: count)
        }

        mutating func run(grid: inout Grid, from a: Int32, fromRect: SceneRect, to b: Int32, toRect: SceneRect, weight: Float) -> [Int]? {
            let starts = grid.border(of: fromRect, index: a), goals = grid.border(of: toRect, index: b)
            guard !starts.isEmpty, !goals.isEmpty else { return nil }
            generation &+= 1
            if generation == 0 { stamp = Array(repeating: 0, count: stamp.count); goal = Array(repeating: 0, count: goal.count); generation = 1 }
            for g in goals { goal[g] = generation }
            let columns = grid.columns, rows = grid.rows
            // The target's cell box, for the heuristic: a full step a cell, so the search
            // heads for the target first (weighted A*: a route can be a little longer than
            // the cheapest, for a search many times smaller).
            let tx0 = goals.map { $0 % columns }.min()!, tx1 = goals.map { $0 % columns }.max()!
            let ty0 = goals.map { $0 / columns }.min()!, ty1 = goals.map { $0 / columns }.max()!
            func h(_ c: Int) -> Float {
                let x = c % columns, y = c / columns
                return Float(max(0, tx0 - x, x - tx1) + max(0, ty0 - y, y - ty1)) * weight
            }
            var heap = Heap()
            for s in starts { for d in 0..<4 {
                let state = s * 4 + d
                stamp[state] = generation; cost[state] = 0; parent[state] = -1
                heap.push(h(s), Int32(state))
            } }
            var expanded = 0
            let steps = [(1, 0), (-1, 0), (0, 1), (0, -1)]
            while let (_, item) = heap.pop() {
                let state = Int(item), c = state / 4, d = state % 4
                let g = cost[state]
                if goal[c] == generation {
                    var cells: [Int] = [], at = state
                    while at >= 0 { if cells.last != at / 4 { cells.append(at / 4) }; at = Int(parent[at]) }
                    return cells.reversed()
                }
                expanded += 1
                if expanded > WholeMapRouting.searchLimit { return nil }
                let x = c % columns, y = c / columns
                for (nd, (dx, dy)) in steps.enumerated() {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < columns, ny >= 0, ny < rows else { continue }
                    let n = ny * columns + nx
                    guard grid.owner[n] < 0 else { continue }
                    let step: Float = grid.used[n] > 0 ? WholeMapRouting.shared : 1
                    let next = g + step + (nd == d ? 0 : WholeMapRouting.turn)
                    let ns = n * 4 + nd
                    if stamp[ns] == generation, cost[ns] <= next { continue }
                    stamp[ns] = generation; cost[ns] = next; parent[ns] = Int32(state)
                    heap.push(next + h(n), Int32(ns))
                }
            }
            return nil
        }
    }

    /// A binary min-heap of (priority, item); ties by insertion order (deterministic).
    struct Heap {
        private var items: [(Float, UInt32, Int32)] = []
        private var serial: UInt32 = 0
        mutating func push(_ priority: Float, _ item: Int32) {
            serial &+= 1
            items.append((priority, serial, item))
            var i = items.count - 1
            while i > 0 {
                let p = (i - 1) / 2
                guard less(items[i], items[p]) else { break }
                items.swapAt(i, p); i = p
            }
        }
        mutating func pop() -> (Float, Int32)? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1
                    var m = i
                    if l < items.count, less(items[l], items[m]) { m = l }
                    if r < items.count, less(items[r], items[m]) { m = r }
                    if m == i { break }
                    items.swapAt(i, m); i = m
                }
            }
            return (top.0, top.2)
        }
        private func less(_ a: (Float, UInt32, Int32), _ b: (Float, UInt32, Int32)) -> Bool { a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }
    }
}
