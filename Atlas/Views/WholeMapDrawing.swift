import AtlasCore
import SwiftUI

/// MZ0: the whole map's drawing, from one plain input (no store, no theme), so
/// `scripts/render_map.swift` draws exactly what the canvas draws and measures it.
/// The canvas builds a `WholeMapDrawInput` per project and calls `draw`; the names
/// it offers are laid out once for the whole canvas by `drawLabels`.
struct WholeMapPalette {
    var background: Color
    var panel: Color
    var line: Color
    var text: Color
    var muted: Color
    var accent: Color
    var amber: Color
    /// An agent's colour by its slot (nil: no agent).
    var agent: (Int?) -> Color
    /// A community's colour by its rank (MS10).
    var community: (Int) -> Color
}

/// Everything one project's whole map draws, in its scene's coordinates.
struct WholeMapDrawInput {
    var laidOut: ArchitectureLaidOutScene
    /// Where the scene's origin is in the world (the block's scene origin).
    var origin: GraphPoint
    var tiles: WholeMapTiles?
    var files: WholeMapFileSet?
    var bundles: WholeMapBundleSet?
    var routes: [WholeMapRoutes.Key: [GraphPoint]]?
    /// MZ1: new routes are being made (a bundle without one waits).
    var routesPending = false
    /// MZ2: the frames under the pointer (a frame, or a system's frames): their lines
    /// light up and the rest step back.
    var hoveredFrames: Set<String> = []
    /// LM8d: the file lines among the frames in view, whether they answer an older
    /// request, and what they stand for.
    var edges: WholeMapEdges?
    var edgesStale = false
    var coverage: WholeMapEdgeCoverage?
    /// LM9a, CO4b, LM9b: the tasks' changed files, the files two changed, the tiles
    /// agents work on now; each by frame.
    var marks: [String: [LiveMark]]?
    var shared: [String: Set<Int>]?
    var glowing: [String: [WholeMapTiles.LiveTile]] = [:]
    /// The selected entity of this project, the selected file's tile, and the tile
    /// whose lines stand out (hovered, else selected).
    var selectedEntity: String?
    var selectedTile: (frame: String, tile: Int)?
    var highlightedTile: (frame: String, tile: Int)?
    /// MS10: each owner's community rank, when the lens is on.
    var communityRanks: [String: Int]?
    /// N2: what frames still waiting for their tiles say.
    var waiting: String?
    /// A task's agent slot (its colour).
    var slot: (String) -> Int?

    func world(_ point: GraphPoint) -> GraphPoint { GraphPoint(x: point.x + origin.x, y: point.y + origin.y) }
    func world(_ rect: SceneRect) -> GraphRect {
        GraphRect(origin: world(GraphPoint(x: rect.x, y: rect.y)), size: GraphSize(width: rect.width, height: rect.height))
    }
}

/// MZ0: what one drawing pass drew, in view points, for `render_map`'s report. The
/// canvas passes none.
final class WholeMapDrawLog {
    enum BoxKind: String { case panel, group, frame }
    struct Box { let kind: BoxKind; let id: String; let parent: String?; let rect: CGRect; let stroked: Bool; let lineWidth: Double }
    enum TextKind: String { case title, count, folder, file, waiting }
    struct Text {
        let kind: TextKind; let owner: String?; let rect: CGRect; let size: Double; let text: String
        /// Drawn on a backing of its own (none yet).
        let backed: Bool
    }
    enum LineKind: String { case bundle, file }
    struct Line { let kind: LineKind; let points: [CGPoint]; let width: Double; let opacity: Double; let likely: Bool; let pair: String }
    struct TileArea { let frame: String; let rects: [CGRect]; let pitch: Double; let gap: Double; let flat: Bool }
    var boxes: [Box] = []
    var texts: [Text] = []
    var lines: [Line] = []
    var tileAreas: [TileArea] = []
}

/// LM8c: a name a tile or folder band could show: its text and where.
struct WholeMapTileLabel { let text: String; let rect: CGRect; let weight: Font.Weight; let kind: WholeMapDrawLog.TextKind }

enum WholeMapDrawing {
    /// A project's panel: the rounded area behind its scene (`frame` in view points).
    static func drawPanel(_ rect: CGRect, palette: WholeMapPalette, log: WholeMapDrawLog?, context: inout GraphicsContext) {
        context.fill(Path(roundedRect: rect, cornerRadius: 16), with: .color(palette.panel.opacity(0.22)))
        context.stroke(Path(roundedRect: rect, cornerRadius: 16), with: .color(palette.line), lineWidth: 1)
        log?.boxes.append(.init(kind: .panel, id: "panel", parent: nil, rect: rect, stroked: true, lineWidth: 1))
    }

    /// The whole map of one project: its groups, frames, tiles and their marks, the
    /// bundles between frames and the file lines among the frames in view. Names
    /// tiles and folder bands could show go to `labels` (`drawLabels` places them).
    static func draw(_ input: WholeMapDrawInput, viewport: WorkspaceViewport, view: CGRect, displayScale: Double, moving: Bool,
                     palette: WholeMapPalette, labels: inout [WholeMapTileLabel], log: WholeMapDrawLog?,
                     context: inout GraphicsContext) {
        let laidOut = input.laidOut
        let frameByNode = laidOut.frameByNode
        func viewRect(_ rect: SceneRect) -> CGRect {
            let world = input.world(rect), origin = viewport.viewPoint(from: world.origin)
            return CGRect(x: origin.x, y: origin.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
        }
        // The groups (the overview's systems) under their frames.
        for index in laidOut.groupNodes {
            let node = laidOut.geometry.nodes[index]
            let groupRect = viewRect(node.frame)
            // Off screen: nothing to draw (LM7b review: the whole map has hundreds of groups).
            guard groupRect.intersects(view) else { continue }
            // Its entity selected too (Find, the navigator).
            let selected = input.selectedEntity != nil && frameByNode[node.id]?.entityID == input.selectedEntity
            context.fill(Path(roundedRect: groupRect, cornerRadius: 12), with: .color(palette.panel.opacity(0.45)))
            context.stroke(Path(roundedRect: groupRect, cornerRadius: 12), with: .color(selected ? palette.accent : palette.line), lineWidth: selected ? 2 : 1)
            log?.boxes.append(.init(kind: .group, id: node.id, parent: nil, rect: groupRect, stroked: true, lineWidth: selected ? 2 : 1))
            // LM7b: its title, at a readable size while its header fits.
            if !moving, let frame = frameByNode[node.id] {
                WholeMapTileDrawing.drawFrameTitle(frame.title, files: frame.files, in: groupRect, header: SceneBinTable.groupHeader * viewport.scale,
                                                   size: 12, weight: .semibold, text: palette.text, muted: palette.muted,
                                                   owner: node.id, log: log, context: &context)
            }
        }
        // MS10: frames tinted by their community, when the lens is on.
        let communityRanks = input.communityRanks
        // N2: inside frames still waiting for their tiles, what the map is doing.
        let waiting = moving ? nil : input.waiting.map { context.resolve(Text($0).font(.system(size: 11)).foregroundColor(palette.muted)) }
        let waitingSize = waiting?.measure(in: CGSize(width: 400, height: 40)) ?? .zero
        // LM7b: the frames that hold files, over their groups.
        for frame in laidOut.scene.frames where frame.role != .group {
            guard let rect = laidOut.frames[frame.nodeID] else { continue }
            let frameRect = viewRect(rect)
            guard frameRect.intersects(view) else { continue }
            let selected = frame.role == .entity && input.selectedEntity != nil && frame.entityID == input.selectedEntity
            let corner = min(6, 6 * viewport.scale * 2)
            context.fill(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(palette.panel.opacity(frame.files > 0 ? 0.75 : 0.35)))
            // MZ3: a one-frame system's box is tinted by what it holds.
            if let rank = communityRanks?[frame.entityID] ?? frame.members.lazy.compactMap({ communityRanks?[$0] }).first {
                context.fill(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(palette.community(rank).opacity(0.35)))
            }
            // CO4b: a frame holding a file two tasks changed is outlined in amber,
            // dashed (a selection is solid).
            let sharedTiles = input.shared?[frame.nodeID]
            if selected || sharedTiles == nil {
                context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(selected ? palette.accent : palette.line),
                               lineWidth: selected ? 2 : 1)
            } else {
                context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(palette.amber),
                               style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            }
            log?.boxes.append(.init(kind: .frame, id: frame.nodeID, parent: frame.groupNodeID, rect: frameRect, stroked: true,
                                    lineWidth: selected ? 2 : sharedTiles == nil ? 1 : 1.5))
            if !moving {
                // MZ3: a one-frame system (no group) is titled as a system.
                let system = frame.groupNodeID == nil
                WholeMapTileDrawing.drawFrameTitle(frame.title, files: frame.files, in: frameRect, header: SceneBinTable.frameTitleBand * viewport.scale,
                                                   size: system ? 12 : 11, weight: system ? .semibold : .medium, text: palette.text, muted: palette.muted,
                                                   owner: frame.nodeID, log: log, context: &context)
            }
            // LM8b: its files as tiles.
            if let tiles = input.tiles?.frames[frame.nodeID] {
                drawTiles(tiles, input: input, viewport: viewport, view: view, displayScale: displayScale,
                          selected: input.selectedTile?.frame == frame.nodeID ? input.selectedTile?.tile : nil,
                          marks: input.marks?[frame.nodeID], shared: sharedTiles, live: input.glowing[frame.nodeID],
                          palette: palette, labels: &labels, log: log, context: &context)
            } else if let waiting {
                let band = SceneBinTable.frameTitleBand * viewport.scale
                let content = CGRect(x: frameRect.minX, y: frameRect.minY + band, width: frameRect.width, height: frameRect.height - band)
                if content.width >= waitingSize.width + 12, content.height >= waitingSize.height + 6 {
                    context.draw(waiting, at: CGPoint(x: content.midX, y: content.midY), anchor: .center)
                    log?.texts.append(.init(kind: .waiting, owner: frame.nodeID,
                                            rect: CGRect(x: content.midX - waitingSize.width / 2, y: content.midY - waitingSize.height / 2,
                                                         width: waitingSize.width, height: waitingSize.height),
                                            size: 11, text: input.waiting ?? "", backed: false))
                }
            }
        }
        let point = { (p: GraphPoint) -> CGPoint in let v = viewport.viewPoint(from: input.world(p)); return CGPoint(x: v.x, y: v.y) }
        // MS6: the bundles between frames; UI1: each gives way only to the file
        // lines drawn between its two frames, so no connection goes dark.
        let tiles = input.tiles
        let drawn = { (frame: String) in (tiles?.frames[frame]?.grid.side ?? 0) * viewport.scale >= WholeMapEdgeCoverage.drawAt }
        if let set = input.bundles {
            let selectedFrames = Set(laidOut.scene.frames.filter { frame in
                frame.role != .group && input.selectedEntity != nil && frame.entityID == input.selectedEntity
            }.map(\.nodeID))
            let coverage = input.coverage
            let lines = WholeMapLines.polylines(set.bundles, routes: input.routes, pending: input.routesPending, frames: laidOut.frames,
                                                replaced: { coverage?.replaces($0, $1, drawn: drawn) ?? false })
            let lighting = WholeMapLines.lit(lines: lines, hovered: input.hoveredFrames, selected: selectedFrames)
            WholeMapTileDrawing.drawBundles(set, lines: lines, lit: lighting.lit, dimOthers: lighting.dim,
                                            color: palette.accent, likelyColor: palette.text, point: point, log: log, context: &context)
        }
        // LM8d: file-to-file edges among the frames in view, over the tiles.
        if let tiles, let found = input.edges {
            WholeMapTileDrawing.drawFileEdges(found, tiles: tiles, highlighted: input.highlightedTile, drawn: drawn, point: point,
                                              view: view, color: palette.accent, stale: input.edgesStale, routes: input.routes,
                                              log: log, context: &context)
        }
    }

    /// LM8b: a frame's files as tiles, by size on screen. Under 3 pt its occupied
    /// rows are one faint fill. From 3 pt each row in view is one strip (its gap
    /// left out, the last row only as long as its files), clipped, unantialiased
    /// on whole device pixels, to the columns in view less their gaps: the gaps
    /// show the frame itself, and the cost follows the rows and columns on screen,
    /// never the number of files. The selected file is outlined.
    static func drawTiles(_ frame: WholeMapTiles.Frame, input: WholeMapDrawInput, viewport: WorkspaceViewport, view: CGRect,
                          displayScale: Double, selected: Int?, marks: [LiveMark]?, shared: Set<Int>?,
                          live: [WholeMapTiles.LiveTile]?, palette: WholeMapPalette, labels: inout [WholeMapTileLabel],
                          log: WholeMapDrawLog?, context: inout GraphicsContext) {
        let grid = frame.grid
        guard grid.columns > 0, grid.count > 0 else { return }
        let pixels = grid.side * viewport.scale
        let content = input.world(grid.content)
        let origin = viewport.viewPoint(from: content.origin)
        let left = origin.x, top = origin.y
        func cellRect(_ tile: Int) -> (at: GraphPoint, width: Double) {
            let cell = input.world(grid.rect(tile))
            return (viewport.viewPoint(from: cell.origin), cell.size.width * viewport.scale)
        }
        // LM11: the tiles themselves, as the render probe draws them.
        let drawn = WholeMapTileDrawing.draw(frame, left: left, top: top, pixels: pixels, gap: grid.gap * viewport.scale,
                                             view: view, displayScale: displayScale, muted: palette.muted, context: &context)
        switch drawn {
        case .offscreen: return
        case .filled: break
        case .tiles(let rows, let columns):
            tileLabels(frame, files: input.files, left: left, top: top, pixels: pixels, rows: rows, columns: columns, into: &labels)
        }
        if let log {
            let occupied = grid.occupied
            let rects = [occupied.full, occupied.last].compactMap { $0 }.map { r -> CGRect in
                let world = input.world(r), o = viewport.viewPoint(from: world.origin)
                return CGRect(x: o.x, y: o.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
            }
            if case .filled = drawn { log.tileAreas.append(.init(frame: frame.nodeID, rects: rects, pitch: pixels, gap: 0, flat: true)) }
            else { log.tileAreas.append(.init(frame: frame.nodeID, rects: rects, pitch: pixels, gap: grid.gap * viewport.scale, flat: false)) }
        }
        // LM9a: the files the tasks changed, in their agent's colour, big enough to
        // see at any zoom (a deleted file outlined): one path per task and kind,
        // filled once (LM9a review). Tasks draw in a fixed order, so a file two
        // tasks changed keeps one colour on top.
        if let marks, !marks.isEmpty {
            var paths: [String: (filled: Path, outlined: Path)] = [:]
            // UI8: only the marks on the rows in view (they are sorted by tile).
            let reach = 2 + Int((4 / max(pixels, 0.01)).rounded(.up))
            let firstRow = max(0, Int(((view.minY - top) / max(pixels, 0.01)).rounded(.down)) - reach)
            let lastRow = min(grid.rows, max(0, Int(((view.maxY - top) / max(pixels, 0.01)).rounded(.up)) + reach))
            let visible = WholeMapLive.marks(marks, tiles: (firstRow * grid.columns)..<max(firstRow * grid.columns, lastRow * grid.columns))
            for mark in visible where mark.tile < grid.count {
                let (at, width) = cellRect(mark.tile)
                let side = max(4, width)
                let rect = CGRect(x: at.x + width / 2 - side / 2, y: at.y + width / 2 - side / 2, width: side, height: side)
                guard rect.intersects(view) else { continue }
                if mark.change == .deleted {
                    paths[mark.session, default: (Path(), Path())].outlined.addRect(rect.insetBy(dx: 0.75, dy: 0.75))
                } else {
                    paths[mark.session, default: (Path(), Path())].filled.addRect(rect)
                }
            }
            for session in paths.keys.sorted() {
                guard let pair = paths[session] else { continue }
                let color = palette.agent(input.slot(session))
                context.fill(pair.filled, with: .color(color.opacity(0.9)))
                context.stroke(pair.outlined, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            }
        }
        // CO4b: a file two tasks changed, ringed in amber around its marks, dashed
        // over a dark halo as its frame is.
        if let shared, !shared.isEmpty {
            var outlines = Path()
            for tile in shared where tile < grid.count {
                let (at, width) = cellRect(tile)
                // N3: the selected file's ring stays outside its square.
                let side = tile == selected ? max(6, width) + 6 : max(4, width) + 4
                let rect = CGRect(x: at.x + width / 2 - side / 2, y: at.y + width / 2 - side / 2, width: side, height: side)
                if rect.intersects(view) { outlines.addRect(rect) }
            }
            context.stroke(outlines, with: .color(palette.background.opacity(0.85)), lineWidth: 3)
            context.stroke(outlines, with: .color(palette.amber), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
        }
        // LM9b: the tile an agent is working on now glows in its colour, a soft
        // ring around a bright one, at least 8 pt wide.
        for item in live ?? [] where item.tile < grid.count {
            let (at, width) = cellRect(item.tile)
            let side = max(8, width)
            let rect = CGRect(x: at.x + width / 2 - side / 2, y: at.y + width / 2 - side / 2, width: side, height: side)
            guard rect.insetBy(dx: -6, dy: -6).intersects(view) else { continue }
            let color = palette.agent(input.slot(item.session))
            context.stroke(Path(roundedRect: rect.insetBy(dx: -3, dy: -3), cornerRadius: 3), with: .color(color.opacity(0.35)), lineWidth: 5)
            context.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(color), lineWidth: 2)
        }
        if let selected, selected < grid.count {
            let (at, width) = cellRect(selected)
            let side = max(6, width)
            let center = CGPoint(x: at.x + width / 2, y: at.y + width / 2)
            context.stroke(Path(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)),
                           with: .color(palette.accent), lineWidth: 2)
        }
    }

    /// LM8c: folder names where each folder band starts once tiles are 14 pt, and
    /// from 56 pt file names in their tiles. Every frame offers the names that
    /// start on screen (LM8c review); `drawLabels` lays out the ones nearest
    /// the middle of the view.
    static let labelBudget = 120
    static func tileLabels(_ frame: WholeMapTiles.Frame, files: WholeMapFileSet?, left: Double, top: Double, pixels: Double,
                           rows: Range<Int>, columns: Range<Int>, into labels: inout [WholeMapTileLabel]) {
        guard let files, pixels >= 14, !rows.isEmpty, !columns.isEmpty else { return }
        let grid = frame.grid
        if pixels >= 56 {
            for row in rows {
                for column in columns {
                    let tile = row * grid.columns + column
                    guard tile < grid.count else { continue }
                    labels.append(WholeMapTileLabel(text: files.files[Int(frame.files[tile])].name,
                                                    rect: CGRect(x: left + Double(column) * pixels + 4, y: top + Double(row) * pixels + 4,
                                                                 width: pixels * 0.88 - 8, height: min(14, pixels * 0.88 - 8)),
                                                    weight: .regular, kind: .file))
                }
            }
            return
        }
        // Folder names where a band starts on screen, on its first row, when it is wide enough.
        let first = rows.lowerBound * grid.columns, last = min(grid.count, rows.upperBound * grid.columns)
        guard first < last else { return }
        for run in frame.folders(overlapping: first..<last) {
            let row = run.first / grid.columns, column = run.first % grid.columns
            guard rows.contains(row), columns.contains(column) else { continue }
            let width = Double(min(grid.columns - column, run.count)) * pixels
            guard width >= 72 else { continue }
            let name = files.folderName(run.folder)
            let line = min(pixels * 0.88, 14)
            labels.append(WholeMapTileLabel(text: name.isEmpty ? "/" : name,
                                            rect: CGRect(x: left + Double(column) * pixels + 3, y: top + Double(row) * pixels + (pixels * 0.88 - line) / 2,
                                                         width: width - 6, height: line),
                                            weight: .medium, kind: .folder))
        }
    }

    /// Lays out at most `labelBudget` of the offered names, nearest `center`
    /// first: each is a text layout (about 36 µs, measured), one line, clipped.
    static func drawLabels(_ labels: [WholeMapTileLabel], center: CGPoint, palette: WholeMapPalette, log: WholeMapDrawLog?,
                           context: inout GraphicsContext) {
        guard !labels.isEmpty else { return }
        func distance(_ label: WholeMapTileLabel) -> Double {
            let dx = label.rect.midX - center.x, dy = label.rect.midY - center.y
            return dx * dx + dy * dy
        }
        let chosen = labels.count <= Self.labelBudget ? labels
            : Array(labels.map { (distance($0), $0) }.sorted { $0.0 < $1.0 }.prefix(Self.labelBudget).map(\.1))
        for label in chosen {
            var clipped = context
            clipped.clip(to: Path(label.rect))
            let text = clipped.resolve(Text(label.text).font(.system(size: 10, weight: label.weight)).foregroundColor(palette.text))
            clipped.draw(text, at: CGPoint(x: label.rect.minX, y: label.rect.midY), anchor: .leading)
            if let log {
                let size = text.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40))
                let drawn = CGRect(x: label.rect.minX, y: label.rect.midY - size.height / 2, width: size.width, height: size.height)
                    .intersection(label.rect)
                log.texts.append(.init(kind: label.kind, owner: nil, rect: drawn, size: 10, text: label.text, backed: false))
            }
        }
    }
}
