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
    static func drawBundles(_ set: WholeMapBundleSet, centers: [String: CGPoint], selected: Set<String>, color: Color,
                            context: inout GraphicsContext) {
        // A few strokes, one a (width step, likely, lit) bucket: straight lines
        // merge cheaply (MS6's probe).
        struct Bucket: Hashable { let step: Int; let likely: Bool; let lit: Bool }
        var paths: [Bucket: Path] = [:]
        for bundle in set.bundles {
            guard let a = centers[bundle.a], let b = centers[bundle.b] else { continue }
            let step = min(3, Int(log2(Double(max(bundle.total, 1))) / 3))
            let key = Bucket(step: step, likely: bundle.dashed, lit: selected.contains(bundle.a) || selected.contains(bundle.b))
            paths[key, default: Path()].move(to: a)
            paths[key, default: Path()].addLine(to: b)
        }
        for (key, path) in paths.sorted(by: { ($0.key.lit ? 1 : 0, $0.key.step) < ($1.key.lit ? 1 : 0, $1.key.step) }) {
            let width = 0.75 + 0.75 * Double(key.step) + (key.lit ? 0.5 : 0)
            let opacity = key.lit ? 0.9 : (key.likely ? 0.18 : 0.32) + 0.06 * Double(key.step)
            context.stroke(path, with: .color(color.opacity(opacity)), lineWidth: width)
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
