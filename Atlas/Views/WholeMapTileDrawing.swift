import AtlasCore
import SwiftUI

/// LM8b, LM8c: one whole-map frame's tiles drawn into a canvas, apart from the
/// view so the render probe (LM11, `scripts/measure_tile_render.swift`) draws
/// exactly what the map draws.
///
/// The cost follows what is on screen. Under 3 px a tile, a frame is one or
/// two filled rects. Otherwise each visible row is a strip cut at folder
/// boundaries, alternate folders a shade apart (a folder band), clipped to
/// the visible tile columns, so gaps show the frame.
enum WholeMapTileDrawing {
    /// MS6: a whole map's bundles between frames' centres (view points): a
    /// straight line each, its width by its connections (log scale, 0.75–3 pt),
    /// lighter when mostly likely, bright when it touches a selected frame.
    /// Shared with the render probe, which holds it to the 8 ms budget at fit
    /// (dashes, curves and one merged path each cost several times more).
    /// UI1: a bundle `replaced` by the file lines drawn between its frames is left out.
    /// UI11b: a bundle with a route in `routes` (scene points, from `a`'s border to
    /// `b`'s; `point` maps them to the view) is drawn along it, between the frames;
    /// routes sharing a channel merge into one line.
    /// MZ1: a bundle without a route is skipped while routes are `pending`, then drawn
    /// from `a`'s border to `b`'s (`rects`, view points), never across its frames.
    static func drawBundles(_ set: WholeMapBundleSet, centers: [String: CGPoint], selected: Set<String>, color: Color,
                            replaced: (String, String) -> Bool = { _, _ in false }, routes: [WholeMapRoutes.Key: [GraphPoint]]? = nil,
                            pending: Bool = false, rects: [String: CGRect] = [:],
                            point: (GraphPoint) -> CGPoint = { CGPoint(x: $0.x, y: $0.y) }, log: WholeMapDrawLog? = nil,
                            context: inout GraphicsContext) {
        // A few strokes, one a (width step, likely, lit) bucket: straight lines
        // merge cheaply (MS6's probe).
        struct Bucket: Hashable { let step: Int; let likely: Bool; let lit: Bool }
        var paths: [Bucket: Path] = [:]
        for bundle in set.bundles where !replaced(bundle.a, bundle.b) {
            guard let a = centers[bundle.a], let b = centers[bundle.b] else { continue }
            let step = min(3, Int(log2(Double(max(bundle.total, 1))) / 3))
            let key = Bucket(step: step, likely: bundle.dashed, lit: selected.contains(bundle.a) || selected.contains(bundle.b))
            var drawn: [CGPoint]
            if let points = routes?[WholeMapRoutes.Key(bundle.a, bundle.b)], let first = points.first, points.count >= 2 {
                paths[key, default: Path()].move(to: point(first))
                for next in points.dropFirst() { paths[key, default: Path()].addLine(to: point(next)) }
                drawn = log == nil ? [] : points.map(point)
            } else if pending {
                continue
            } else {
                guard let (p, q) = borderToBorder(a, b, rects[bundle.a], rects[bundle.b]) else { continue }
                paths[key, default: Path()].move(to: p)
                paths[key, default: Path()].addLine(to: q)
                drawn = [p, q]
            }
            log?.lines.append(.init(kind: .bundle, points: drawn, width: width(key.step, key.lit), opacity: opacity(key.step, key.likely, key.lit),
                                    likely: key.likely, pair: bundle.a + "|" + bundle.b))
        }
        for (key, path) in paths.sorted(by: { ($0.key.lit ? 1 : 0, $0.key.step) < ($1.key.lit ? 1 : 0, $1.key.step) }) {
            context.stroke(path, with: .color(color.opacity(opacity(key.step, key.likely, key.lit))), lineWidth: width(key.step, key.lit))
        }
    }
    /// MZ1: the part of the line between two frames' centres outside both frames
    /// (nil when they touch or overlap along it).
    static func borderToBorder(_ a: CGPoint, _ b: CGPoint, _ ra: CGRect?, _ rb: CGRect?) -> (CGPoint, CGPoint)? {
        /// How far along `from`→`to` the line leaves `rect` (which holds `from`).
        func leave(_ from: CGPoint, _ to: CGPoint, _ rect: CGRect?) -> Double {
            guard let rect, rect.contains(from) else { return 0 }
            let dx = to.x - from.x, dy = to.y - from.y
            let tx = dx > 0 ? (rect.maxX - from.x) / dx : dx < 0 ? (rect.minX - from.x) / dx : .infinity
            let ty = dy > 0 ? (rect.maxY - from.y) / dy : dy < 0 ? (rect.minY - from.y) / dy : .infinity
            return min(tx, ty)
        }
        let s = leave(a, b, ra), e = 1 - leave(b, a, rb)
        guard s < e else { return nil }
        return (CGPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s), CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e))
    }

    /// A bundle's stroke by its weight step, whether it is mostly likely, and lit (selected).
    static func width(_ step: Int, _ lit: Bool) -> Double { 0.75 + 0.75 * Double(step) + (lit ? 0.5 : 0) }
    static func opacity(_ step: Int, _ likely: Bool, _ lit: Bool) -> Double { lit ? 0.9 : (likely ? 0.18 : 0.32) + 0.06 * Double(step) }

    /// LM8d: each edge a line between its files' tiles while both frames' tiles
    /// are big enough on screen (`drawn`); likely ones lighter and thinner; those
    /// of the highlighted tile brighter. At most 2,000 (the request's limit), one
    /// path of each kind. `point` maps a scene point to the view.
    /// UI1: the cost follows the view (the render probe: dashes took 1.4 s a frame
    /// for 2,000 lines, so likely lines are no longer dashed). Each line is cut to
    /// `view`. A line between two frames is always drawn: it stands for their
    /// bundle. One inside a frame needs an end on screen, and they are drawn
    /// strongest first (the reply's order) until `lengthBudget` points of them.
    static let lengthBudget = 100_000.0
    static func drawFileEdges(_ found: WholeMapEdges, tiles: WholeMapTiles, highlighted: (frame: String, tile: Int)?,
                              drawn: (String) -> Bool, point: (GraphPoint) -> CGPoint, view: CGRect, color: Color,
                              stale: Bool = false, routes: [WholeMapRoutes.Key: [GraphPoint]]? = nil, log: WholeMapDrawLog? = nil,
                              context: inout GraphicsContext) {
        let bounds = view.insetBy(dx: -8, dy: -8)
        var exact = Path(), likely = Path(), bright = Path()
        var budget = lengthBudget
        func center(_ place: (frame: String, tile: Int)) -> CGPoint? {
            guard drawn(place.frame), let frame = tiles.frames[place.frame] else { return nil }
            let cell = frame.grid.cell(place.tile)
            return point(GraphPoint(x: cell.x + cell.width * 0.44, y: cell.y + cell.height * 0.44))
        }
        for edge in found.edges {
            guard let from = tiles.tile(ofFile: edge.source), let to = tiles.tile(ofFile: edge.target),
                  let a = center(from), let b = center(to) else { continue }
            let lit = highlighted.map { ($0.frame == from.frame && $0.tile == from.tile) || ($0.frame == to.frame && $0.tile == to.tile) } ?? false
            let within = from.frame == to.frame && !lit
            if within, budget <= 0 || !(bounds.contains(a) || bounds.contains(b)) { continue }
            // UI11c: a line between two frames follows their bundle's route (tile, its
            // frame's border, the channels, the other border, tile), each leg cut to the view.
            var legs = [a, b]
            if from.frame != to.frame, let route = routes?[WholeMapRoutes.Key(from.frame, to.frame)], route.count >= 2 {
                let ordered = WholeMapRoutes.Key(from.frame, to.frame).a == from.frame ? route : route.reversed()
                legs = [a] + ordered.map(point) + [b]
            }
            var kept: [CGPoint] = []
            for (p, q) in zip(legs, legs.dropFirst()) {
                guard let (p, q) = clip(p, q, to: bounds) else { continue }
                if log != nil { if kept.last != p { kept.append(p) }; kept.append(q) }
                if within { budget -= hypot(q.x - p.x, q.y - p.y) }
                if lit { bright.move(to: p); bright.addLine(to: q) }
                else if edge.confidence == "exact" { exact.move(to: p); exact.addLine(to: q) }
                else { likely.move(to: p); likely.addLine(to: q) }
            }
            if let log, kept.count >= 2 {
                let fade = stale ? 0.45 : 1
                log.lines.append(.init(kind: .file, points: kept, width: lit ? 1.5 : edge.confidence == "exact" ? 1 : 0.75,
                                       opacity: lit ? 0.95 : (edge.confidence == "exact" ? 0.28 : 0.16) * fade,
                                       likely: edge.confidence != "exact", pair: from.frame + "|" + to.frame))
            }
        }
        // UI10: lines answering an older request (the view moved, a new one is in flight) are dimmed.
        let fade = stale ? 0.45 : 1
        context.stroke(exact, with: .color(color.opacity(0.28 * fade)), lineWidth: 1)
        context.stroke(likely, with: .color(color.opacity(0.16 * fade)), lineWidth: 0.75)
        context.stroke(bright, with: .color(color.opacity(0.95)), lineWidth: 1.5)
    }

    /// The part of the line a–b inside `rect` (Liang–Barsky), or nil. Its start
    /// stays on a whole 6 pt step from `a` (a dash period, should lines be dashed again).
    static func clip(_ a: CGPoint, _ b: CGPoint, to rect: CGRect) -> (CGPoint, CGPoint)? {
        let dx = b.x - a.x, dy = b.y - a.y
        var t0 = 0.0, t1 = 1.0
        for (p, q) in [(-dx, a.x - rect.minX), (dx, rect.maxX - a.x), (-dy, a.y - rect.minY), (dy, rect.maxY - a.y)] {
            if p == 0 { if q < 0 { return nil }; continue }
            let t = q / p
            if p < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
            if t0 > t1 { return nil }
        }
        let length = (dx * dx + dy * dy).squareRoot()
        if length > 0, t0 > 0 { t0 = (t0 * length / 6).rounded(.down) * 6 / length }
        return (CGPoint(x: a.x + t0 * dx, y: a.y + t0 * dy), CGPoint(x: a.x + t1 * dx, y: a.y + t1 * dy))
    }

    /// A whole-map frame's title and file count at a fixed, readable size, kept
    /// inside its band; nothing when the frame is too small on screen to hold it.
    /// UI8: here, so the render probe can draw what the map draws.
    static func drawFrameTitle(_ title: String, files: Int, in rect: CGRect, header: Double, size: Double, weight: Font.Weight,
                               text: Color, muted: Color, owner: String? = nil, log: WholeMapDrawLog? = nil,
                               context: inout GraphicsContext) {
        guard rect.width >= 48, rect.height >= size + 6 else { return }
        let y = rect.minY + min(max(header, size + 6), rect.height) / 2
        let count = files == 1 ? "1 file" : "\(files.formatted()) files"
        let name = context.resolve(Text(title).font(.system(size: size, weight: weight)).foregroundColor(text))
        let files = rect.width >= 160 ? context.resolve(Text(count).font(.system(size: size - 1)).foregroundColor(muted)) : nil
        // UI8: a clip only when the text passes the frame's inset (a clip per title was
        // most of a frame's cost in the render probe: 21 ms against 9.7 at a 12 pt pitch).
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: size * 3)
        let width = 8 + name.measure(in: unbounded).width + (files.map { 16 + $0.measure(in: unbounded).width } ?? 0) + 8
        var clipped = context
        let clip = rect.insetBy(dx: 4, dy: 0)
        if width > rect.width - 8 { clipped.clip(to: Path(clip)) }
        clipped.draw(name, at: CGPoint(x: rect.minX + 8, y: y), anchor: .leading)
        if let files { clipped.draw(files, at: CGPoint(x: rect.maxX - 8, y: y), anchor: .trailing) }
        if let log {
            let n = name.measure(in: unbounded)
            log.texts.append(.init(kind: .title, owner: owner, rect: CGRect(x: rect.minX + 8, y: y - n.height / 2, width: n.width, height: n.height)
                .intersection(width > rect.width - 8 ? clip : .infinite), size: size, text: title, backed: false))
            if let files {
                let f = files.measure(in: unbounded)
                log.texts.append(.init(kind: .count, owner: owner, rect: CGRect(x: rect.maxX - 8 - f.width, y: y - f.height / 2, width: f.width, height: f.height)
                    .intersection(width > rect.width - 8 ? clip : .infinite), size: size - 1, text: count, backed: false))
            }
        }
    }

    enum Drawn: Equatable {
        /// Nothing of the frame is on screen: the caller draws nothing over it.
        case offscreen
        /// Tiles too small to draw one by one: the frame's area filled.
        case filled
        /// The tile rows and columns in view (for labels).
        case tiles(rows: Range<Int>, columns: Range<Int>)
    }

    /// `left` and `top` are the grid content's top-left corner, `pixels` a tile's
    /// pitch and `gap` its gap, all in view points. `view` is the visible rect,
    /// and `displayScale` the screen's pixels per point.
    static func draw(_ frame: WholeMapTiles.Frame, left: Double, top: Double, pixels: Double, gap: Double,
                     view: CGRect, displayScale: Double, muted: Color, context: inout GraphicsContext) -> Drawn {
        let grid = frame.grid
        guard grid.columns > 0, grid.count > 0 else { return .offscreen }
        let fullRows = grid.count / grid.columns, rest = grid.count % grid.columns
        let bottom = top + Double(grid.rows) * pixels
        guard left < view.maxX, top < view.maxY, bottom > view.minY,
              left + Double(grid.columns) * pixels > view.minX else { return .offscreen }
        let tone = muted.opacity(pixels < 3 ? 0.22 : 0.5)
        if pixels < 3 {
            var fill = Path()
            if fullRows > 0 { fill.addRect(CGRect(x: left, y: top, width: Double(grid.columns) * pixels, height: Double(fullRows) * pixels)) }
            if rest > 0 { fill.addRect(CGRect(x: left, y: top + Double(fullRows) * pixels, width: Double(rest) * pixels, height: pixels)) }
            context.fill(fill, with: .color(tone))
            return .filled
        }
        let gap = max(1 / displayScale, (gap * displayScale).rounded() / displayScale)
        let rows = max(0, Int(((view.minY - top) / pixels).rounded(.down)))..<min(grid.rows, Int(((view.maxY - top) / pixels).rounded(.up)))
        let columns = max(0, Int(((view.minX - left) / pixels).rounded(.down)))..<min(grid.columns, Int(((view.maxX - left) / pixels).rounded(.up)))
        var strips = Path(), alternate = Path()
        for row in rows {
            let n = row < fullRows ? grid.columns : (row == fullRows ? rest : 0)
            guard n > 0 else { continue }
            let start = row * grid.columns
            for run in frame.folders(overlapping: start..<(start + n)) {
                let from = max(run.first, start) - start, to = min(run.first + run.count, start + n) - start
                let rect = CGRect(x: left + Double(from) * pixels, y: top + Double(row) * pixels,
                                  width: Double(to - from) * pixels, height: pixels - gap)
                if run.parity == 0 { strips.addRect(rect) } else { alternate.addRect(rect) }
            }
        }
        var tileColumns = Path()
        let clipTop = max(view.minY, top), clipBottom = min(view.maxY, bottom)
        for column in columns where clipBottom > clipTop {
            tileColumns.addRect(CGRect(x: left + Double(column) * pixels, y: clipTop, width: pixels - gap, height: clipBottom - clipTop))
        }
        var clipped = context
        clipped.clip(to: tileColumns, style: FillStyle(antialiased: false))
        clipped.fill(strips, with: .color(tone), style: FillStyle(antialiased: false))
        clipped.fill(alternate, with: .color(muted.opacity(0.36)), style: FillStyle(antialiased: false))
        return .tiles(rows: rows, columns: columns)
    }
}
