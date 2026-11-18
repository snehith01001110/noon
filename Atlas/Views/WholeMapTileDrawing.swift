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
    /// MS6: a whole map's bundles between frames. MZ2: along `lines` (scene points,
    /// `WholeMapLines.polylines`; `point` maps them to the view), 1–4 pt by weight,
    /// proven in `color` and mostly likely in `likelyColor`, both plainly visible at
    /// rest, with round joins (AL1: corners rounded) and a dot where a line meets a frame. A bundle touching
    /// a `lit` frame (selected or pointed at) is bright; while one is pointed at
    /// (`dimOthers`) the rest step back (MZ7: never replaced by file lines). Shared with the render probe, which holds
    /// it to the 8 ms budget at fit.
    static func drawBundles(_ bundles: [WholeMapBundle], lines: [WholeMapRoutes.Key: [GraphPoint]], lit: Set<String>, dimOthers: Bool = false,
                            color: Color, likelyColor: Color,
                            point: (GraphPoint) -> CGPoint = { CGPoint(x: $0.x, y: $0.y) }, log: WholeMapDrawLog? = nil,
                            context: inout GraphicsContext) {
        // A few strokes, one a (width step, likely, lit) bucket: merged paths are cheap (MS6's probe).
        struct Bucket: Hashable { let step: Int; let likely: Bool; let lit: Bool }
        var paths: [Bucket: Path] = [:]
        for bundle in bundles {
            guard let points = lines[WholeMapRoutes.Key(bundle.a, bundle.b)], points.count >= 2 else { continue }
            let key = Bucket(step: WholeMapLines.step(bundle.total), likely: bundle.dashed, lit: lit.contains(bundle.a) || lit.contains(bundle.b))
            let drawn = points.map(point)
            let width = WholeMapLines.width(step: key.step, lit: key.lit)
            // The end marks are concentric squares in the same stroke (a fill of their own
            // doubled the probe's cost at 100,000 files): a square of side s stroked at the
            // line's width w covers s + w across with a hole of s - w, so sides stepping down
            // by w from the dot's size close every hole: a solid mark `width + 2` across,
            // its corners rounded by the round join.
            var entry = paths[key] ?? Path()
            addRounded(drawn, radius: 12, to: &entry) // AL1: the route's corners rounded
            for end in [drawn[0], drawn[drawn.count - 1]] {
                var side = 2.0
                while side > 0 {
                    entry.addRect(CGRect(x: end.x - side / 2, y: end.y - side / 2, width: side, height: side))
                    side -= width
                }
            }
            paths[key] = entry
            log?.lines.append(.init(kind: .bundle, points: drawn, width: width,
                                    opacity: WholeMapLines.opacity(step: key.step, likely: key.likely, lit: key.lit, dimmed: dimOthers),
                                    likely: key.likely, pair: bundle.a + "|" + bundle.b))
        }
        for (key, entry) in paths.sorted(by: { ($0.key.lit ? 1 : 0, $0.key.step) < ($1.key.lit ? 1 : 0, $1.key.step) }) {
            let tone = (key.likely ? likelyColor : color)
                .opacity(WholeMapLines.opacity(step: key.step, likely: key.likely, lit: key.lit, dimmed: dimOthers))
            context.stroke(entry, with: .color(tone),
                           style: StrokeStyle(lineWidth: WholeMapLines.width(step: key.step, lit: key.lit), lineCap: .round, lineJoin: .round))
        }
    }

    /// AL1: how strongly the lines of a file an agent stands on draw (a pointed-at
    /// file's draw at 1), and while a file is pointed at.
    static let agentStrength = 0.7, agentStrengthBehind = 0.3
    /// AL1 review: the most lines the files agents stand on draw in all (a pointed-at
    /// file draws up to `WholeMapLines.fileLimit`).
    static let agentLinesMost = 120

    /// MZ8: a file's own lines, from its tile (`from`) to each other end: that file's
    /// tile while its frame's tiles are 3 pt or more on screen, else the border of the
    /// box drawn for it (its frame, or its system while that is one block, `far`).
    /// Between two frames a line follows their route (MZ1), its corners rounded (AL1),
    /// else bends in a gentle arc, the files it imports to one side and those importing
    /// it to the other (AL1: two files importing each other draw a lens, not one line);
    /// each leg is cut to the view, so an end off screen leaves it along its way. The
    /// files it imports in `accent`, those importing it in `importer`; likely ones
    /// thinner (never fainter, rule 5). AL1: a dot where an exact line of the file
    /// pointed at meets another file's tile, and a ring on its own tile; `strength` scales it all (an agent's file is quieter
    /// than the one pointed at). An arc wholly in view is drawn as a curve; one the view
    /// cuts is flattened and cut (the review: no halo, no second stroke, MZ8's cost).
    static func drawFileLines(_ lines: [WholeMapFileLine], from: (frame: String, tile: Int), tiles: WholeMapTiles,
                              boxes: [String: SceneRect], scale: Double, far: (String) -> String?,
                              routes: [WholeMapRoutes.Key: [GraphPoint]]?, point: (GraphPoint) -> CGPoint, view: CGRect,
                              palette: WholeMapPalette, strength: Double = 1, log: WholeMapDrawLog? = nil, context: inout GraphicsContext) {
        let bounds = view.insetBy(dx: -8, dy: -8)
        func centre(_ frame: String, _ tile: Int) -> GraphPoint? {
            guard let grid = tiles.frames[frame]?.grid, grid.side * scale >= 3, far(frame) == nil else { return nil }
            let cell = grid.cell(tile)
            return GraphPoint(x: cell.x + cell.width / 2, y: cell.y + cell.height / 2)
        }
        /// Where a line toward `toward` meets the box drawn for `frame`.
        func border(_ frame: String, toward: GraphPoint) -> GraphPoint? {
            guard let rect = boxes[far(frame) ?? frame] else { return nil }
            let tiny = SceneRect(x: toward.x - 0.5, y: toward.y - 0.5, width: 1, height: 1)
            guard let (p, _) = WholeMapLines.borderToBorder(rect, tiny) else { return GraphPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2) }
            return p
        }
        func middle(_ frame: String) -> GraphPoint? {
            boxes[far(frame) ?? frame].map { GraphPoint(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2) }
        }
        var paths: [Bool: [Bool: Path]] = [true: [true: Path(), false: Path()], false: [true: Path(), false: Path()]]
        var dots: [Bool: Path] = [true: Path(), false: Path()]
        let own = centre(from.frame, from.tile).map(point)
        for line in lines {
            // The two ends' boxes, and the route between them when they differ.
            let a = far(from.frame) ?? from.frame, b = far(line.frame) ?? line.frame
            let key = WholeMapRoutes.Key(a, b)
            let route = a == b ? nil : routes?[key].map { key.a == a ? $0 : $0.reversed() }
            guard let towardB = route?.first ?? (line.tile.flatMap { centre(line.frame, $0) } ?? middle(line.frame)),
                  let start = centre(from.frame, from.tile) ?? border(from.frame, toward: towardB) else { continue }
            let towardA = route?.last ?? start
            let tileEnd = line.tile.flatMap { centre(line.frame, $0) }
            guard let end = tileEnd ?? border(line.frame, toward: towardA), end != start else { continue }
            let points = ([start] + (route ?? []) + [end]).map(point), bend = route == nil ? (line.imports ? 1.0 : -1.0) : 0
            var kept: [CGPoint] = [], curved = false
            if points.count == 2, let control = arcControl(points[0], points[1], bend: bend),
               bounds.contains(points[0]), bounds.contains(points[1]), bounds.contains(control) {
                paths[line.imports]?[line.likely]?.move(to: points[0])
                paths[line.imports]?[line.likely]?.addQuadCurve(to: points[1], control: control)
                curved = true
                if log != nil { kept = shaped(points, bend: bend) }
            }
            let legs = curved ? [] : shaped(points, bend: bend)
            for (p, q) in zip(legs, legs.dropFirst()) {
                guard let (p, q) = clip(p, q, to: bounds) else { continue }
                // One subpath while the legs meet (round joins, not a cap at each).
                if kept.last != p { kept.append(p); paths[line.imports]?[line.likely]?.move(to: p) }
                kept.append(q)
                paths[line.imports]?[line.likely]?.addLine(to: q)
            }
            // A dot on each exact end of the file pointed at (the review: their cost; not on agents' quieter lines).
            if strength >= 1, !line.likely, tileEnd != nil, let last = points.last, bounds.contains(last) {
                let r = 2.25
                dots[line.imports]?.addEllipse(in: CGRect(x: last.x - r, y: last.y - r, width: 2 * r, height: 2 * r))
            }
            if let log, kept.count >= 2 {
                log.lines.append(.init(kind: .file, points: kept, width: line.likely ? 1 : 1.75, opacity: 0.9 * strength, likely: line.likely,
                                       pair: from.frame + "|" + line.frame))
            }
        }
        for imports in [true, false] {
            let tone = imports ? palette.accent : palette.importer
            for likely in [false, true] {
                guard let path = paths[imports]?[likely], !path.isEmpty else { continue }
                // MZ8's plain stroke (the corners are rounded in the path itself).
                context.stroke(path, with: .color(tone.opacity(0.9 * strength)), style: StrokeStyle(lineWidth: likely ? 1 : 1.75))
            }
            if let path = dots[imports], !path.isEmpty { context.fill(path, with: .color(tone.opacity(strength))) }
        }
        if let own, bounds.contains(own), !lines.isEmpty {
            let ring = Path(ellipseIn: CGRect(x: own.x - 4.5, y: own.y - 4.5, width: 9, height: 9))
            context.stroke(ring, with: .color(palette.background.opacity(0.6 * strength)), lineWidth: 3.5)
            context.stroke(ring, with: .color(palette.text.opacity(0.85 * strength)), lineWidth: 1.5)
        }
    }

    /// AL1: a line's points as drawn (view points): a straight one (`bend` ±1) bent into
    /// a gentle arc to that side, its bulge 16 % of its length up to 80 pt; a route's
    /// corners rounded (up to 10 pt, never past half a leg). Flattened, so each piece
    /// can be cut to the view.
    static func shaped(_ points: [CGPoint], bend: Double) -> [CGPoint] {
        func quad(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
            let u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
        guard points.count >= 2 else { return points }
        if points.count == 2 {
            let a = points[0], b = points[1]
            guard let control = arcControl(a, b, bend: bend) else { return points }
            let steps = max(6, min(24, Int(hypot(b.x - a.x, b.y - a.y) / 14)))
            return (0...steps).map { quad(a, control, b, Double($0) / Double(steps)) }
        }
        var out = [points[0]]
        for i in 1..<(points.count - 1) {
            let a = points[i - 1], b = points[i], c = points[i + 1]
            let d1 = hypot(b.x - a.x, b.y - a.y), d2 = hypot(c.x - b.x, c.y - b.y)
            let r = min(10, d1 / 2, d2 / 2)
            guard r > 1 else { out.append(b); continue }
            let p1 = CGPoint(x: b.x - (b.x - a.x) * r / d1, y: b.y - (b.y - a.y) * r / d1)
            let p2 = CGPoint(x: b.x + (c.x - b.x) * r / d2, y: b.y + (c.y - b.y) * r / d2)
            out += (0...4).map { quad(p1, b, p2, Double($0) / 4) }
        }
        out.append(points[points.count - 1])
        return out
    }

    /// AL1: the control point of a straight line's arc (`shaped`); nil, straight.
    static func arcControl(_ a: CGPoint, _ b: CGPoint, bend: Double) -> CGPoint? {
        let dx = b.x - a.x, dy = b.y - a.y, length = (dx * dx + dy * dy).squareRoot()
        guard bend != 0, length > 24 else { return nil }
        let offset = min(length * 0.16, 80) * bend
        return CGPoint(x: (a.x + b.x) / 2 - dy / length * offset, y: (a.y + b.y) / 2 + dx / length * offset)
    }

    /// AL1: a polyline with its corners rounded (up to `radius`, never past half a leg),
    /// as curves: a bundle's route reads as one stroke, not a run of elbows.
    static func addRounded(_ points: [CGPoint], radius: Double, to path: inout Path) {
        guard let first = points.first else { return }
        path.move(to: first)
        guard points.count > 2 else { if let last = points.last, points.count == 2 { path.addLine(to: last) }; return }
        for i in 1..<(points.count - 1) {
            let a = points[i - 1], b = points[i], c = points[i + 1]
            let d1 = hypot(b.x - a.x, b.y - a.y), d2 = hypot(c.x - b.x, c.y - b.y)
            let r = min(radius, d1 / 2, d2 / 2)
            guard r > 1 else { path.addLine(to: b); continue }
            path.addLine(to: CGPoint(x: b.x - (b.x - a.x) * r / d1, y: b.y - (b.y - a.y) * r / d1))
            path.addQuadCurve(to: CGPoint(x: b.x + (c.x - b.x) * r / d2, y: b.y + (c.y - b.y) * r / d2), control: b)
        }
        path.addLine(to: points[points.count - 1])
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
        // AL1: an end the view doesn't cut is returned as given, so the next leg starts exactly there.
        return (t0 == 0 ? a : CGPoint(x: a.x + t0 * dx, y: a.y + t0 * dy), t1 == 1 ? b : CGPoint(x: a.x + t1 * dx, y: a.y + t1 * dy))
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
