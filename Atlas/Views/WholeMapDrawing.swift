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
    /// MZ8: the lines from the files importing the one pointed at (its own imports are `accent`).
    var importer = Color(red: 0.45, green: 0.74, blue: 0.9)
    /// PL18: the opacity behind a backed name, asked once per draw (solid under Reduce
    /// Transparency in the app).
    var labelBacking: () -> Double = { 0.85 }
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
    /// MZ8: the lines of the file pointed at or selected (`fileLineTile`, its tile).
    var fileLines: [WholeMapFileLine] = []
    var fileLineTile: (frame: String, tile: Int)?
    /// AL1: the lines of the files agents stand on, each from its tile: drawn as a
    /// pointed-at file's are, a step quieter, and further back while one is pointed at.
    var agentLines: [WholeMapAgentFileLines] = []
    /// LM9a, CO4b, LM9b: the tasks' changed files, the files two changed, the tiles
    /// agents work on now; each by frame.
    var marks: [String: [LiveMark]]?
    var shared: [String: Set<Int>]?
    var glowing: [String: [WholeMapTiles.LiveTile]] = [:]
    /// The selected entity of this project and the selected file's tile.
    var selectedEntity: String?
    var selectedTile: (frame: String, tile: Int)?
    /// MS10: each owner's community rank, when the lens is on.
    var communityRanks: [String: Int]?
    /// N2: what frames still waiting for their tiles say.
    var waiting: String?
    /// A task's agent slot (its colour).
    var slot: (String) -> Int?
    /// MZ5: each system's level as last drawn (`WholeMapLevel`'s hysteresis); none, no memory.
    var levels: WholeMapLevelMemory? = nil

    func world(_ point: GraphPoint) -> GraphPoint { GraphPoint(x: point.x + origin.x, y: point.y + origin.y) }
    func world(_ rect: SceneRect) -> GraphRect {
        GraphRect(origin: world(GraphPoint(x: rect.x, y: rect.y)), size: GraphSize(width: rect.width, height: rect.height))
    }
}

/// AL1: one agent's file and its lines (`WholeMapDrawInput.agentLines`).
struct WholeMapAgentFileLines {
    let from: (frame: String, tile: Int)
    let lines: [WholeMapFileLine]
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
    /// The changed-file marks drawn (unclipped), in view points.
    var marks: [CGRect] = []
    /// How long the pass took (render_map's report).
    var drawMilliseconds = 0.0
}

/// MZ5: each system's level as last drawn, by node id, so a zoom resting on a
/// threshold doesn't flip it (the canvas keeps one per project).
final class WholeMapLevelMemory {
    var levels: [String: WholeMapLevel] = [:]
    /// MZ7: the lines last drawn (scene points) and what each stands for.
    var lines: [WholeMapRoutes.Key: [GraphPoint]] = [:]
    var bundles: [WholeMapRoutes.Key: WholeMapBundle] = [:]
}

/// MZ5: the canvas's level memories, one per project (a reference: drawing updates them
/// without invalidating the view).
final class WholeMapLevelMemories {
    private var memories: [String: WholeMapLevelMemory] = [:]
    /// MZ6 review: a glide's names are found by drawing its end into nothing; what that
    /// pass learns (levels) is put back after, so it never decides the next frame.
    func snapshot() -> [String: [String: WholeMapLevel]] { memories.mapValues(\.levels) }
    func restore(_ saved: [String: [String: WholeMapLevel]]) { for (project, memory) in memories { memory.levels = saved[project] ?? [:] } }
    func memory(_ project: String) -> WholeMapLevelMemory {
        if let memory = memories[project] { return memory }
        let memory = WholeMapLevelMemory()
        memories[project] = memory
        return memory
    }
}

/// LM8c: a name a tile or folder band could show: its text and where. MZ6: also a
/// system's or frame's title; `rect` is the room it may take (cut to fit it), and
/// `priority` decides which win (`WholeMapLabelPriority`).
struct WholeMapTileLabel {
    let text: String
    var rect: CGRect
    let weight: Font.Weight
    let kind: WholeMapDrawLog.TextKind
    var size = 10.0
    var priority = WholeMapLabelPriority.file
    var owner: String? = nil
    /// A count drawn after the title ("1,229 files") when there is room.
    var detail: String? = nil
    /// On a chip of its own (over tiles); else on the box's own band.
    var backed = true
    /// Centred in `rect`; else from its leading edge.
    var centered = false
    /// Cut in the middle (a file's name); else at the end.
    var middle = false
    /// MZ6 review: where a band title goes on a chip instead when its band is taken.
    var chip: CGRect? = nil
}

/// MZ6 review: text widths measured once and kept across passes (a reference the canvas
/// holds): placing names measures each try, and panning redraws every frame.
final class WholeMapTextWidths {
    private struct Key: Hashable { let text: String; let size: Double; let weight: Font.Weight }
    private var widths: [Key: Double] = [:]
    func width(_ text: String, size: Double, weight: Font.Weight, measure: () -> Double) -> Double {
        let key = Key(text: text, size: size, weight: weight)
        if let known = widths[key] { return known }
        if widths.count > 20_000 { widths.removeAll(keepingCapacity: true) }
        let measured = measure()
        widths[key] = measured
        return measured
    }
}

/// MZ6: the names placed for a camera move's end (`move`, its id), drawn through the move.
/// A reference, so drawing fills it without invalidating the view.
final class WholeMapGlideText {
    var move: UUID?
    var placed: [WholeMapPlacedLabel] = []
    /// The most drawn on each frame of a glide: as many as at rest, so none vanishes.
    static let most = WholeMapLabelPriority.budget
}

/// MZ6: a name as placed: what is drawn, where (view points).
struct WholeMapPlacedLabel {
    let text: String
    let rect: CGRect
    let size: Double
    let weight: Font.Weight
    let muted: Bool
    let backed: Bool
    let kind: WholeMapDrawLog.TextKind
    let owner: String?
    /// The text's inset from the chip's leading edge.
    var inset = 0.0
}

enum WholeMapDrawing {
    /// A project's panel: the rounded area behind its scene (`frame` in view points).
    /// MZ5: outlined only when the map shows several projects (one project's panel is
    /// a fill: depth by fill, not by nested lines).
    static func drawPanel(_ rect: CGRect, outlined: Bool = true, palette: WholeMapPalette, log: WholeMapDrawLog?, context: inout GraphicsContext) {
        context.fill(Path(roundedRect: rect, cornerRadius: 16), with: .color(palette.panel.opacity(0.22)))
        if outlined { context.stroke(Path(roundedRect: rect, cornerRadius: 16), with: .color(palette.line), lineWidth: 1) }
        log?.boxes.append(.init(kind: .panel, id: "panel", parent: nil, rect: rect, stroked: outlined, lineWidth: 1))
    }

    /// MZ5: a block's fill by how many files it holds for its area (a frame full of
    /// tiles is the strongest).
    static func density(files: Int, width: Double, height: Double) -> Double {
        let tile = SceneBinTable.frameTile
        return 0.3 + 0.45 * min(1, Double(files) * tile * tile / max(width * height, 1))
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
        /// MZ5a: a box as drawn: inset by its room on every side (never past a third of it).
        func inset(_ rect: CGRect, _ by: Double) -> CGRect {
            rect.insetBy(dx: min(by, rect.width / 3), dy: min(by, rect.height / 3))
        }
        let showsFrames = laidOut.systemShowsFrames(scale: viewport.scale)
        // MZ5: each system's level, from its size on screen and its tiles' (hysteresis in `levels`).
        var framesOf: [String: [String]] = [:]
        for frame in laidOut.scene.frames where frame.role != .group { framesOf[frame.groupNodeID ?? frame.nodeID, default: []].append(frame.nodeID) }
        func level(_ system: String, _ rect: CGRect) -> WholeMapLevel {
            let pitch = (framesOf[system] ?? []).compactMap { input.tiles?.frames[$0]?.grid.side }.max().map { $0 * viewport.scale } ?? 0
            let found = WholeMapLevel.of(side: Double(min(rect.width, rect.height)), pitch: pitch, previous: input.levels?.levels[system])
            input.levels?.levels[system] = found
            return found
        }
        var levelOf: [String: WholeMapLevel] = [:]
        // The groups (the overview's systems) under their frames: a fill, outlined only when selected.
        for index in laidOut.groupNodes {
            let node = laidOut.geometry.nodes[index]
            let laidGroup = viewRect(node.frame)
            // Off screen: nothing to draw (LM7b review: the whole map has hundreds of groups).
            guard laidGroup.intersects(view) else { continue }
            var found = level(node.id, laidGroup)
            // MZ5a: a system that can't keep its gap while showing its frames is one block (its
            // tiles are then far under 6 pt: the floors give the room from there up).
            if found < .files, found > .far, !showsFrames { found = .far }
            levelOf[node.id] = found
            // MZ5a: inset by its room on every side; a block, with nothing inside, may give more.
            let groupInset = found == .far
                ? WholeMapRoom.inset(gap: laidOut.wholeGaps.systems, scale: viewport.scale, target: WholeMapRoom.systemGap,
                                     side: Double(min(laidGroup.width, laidGroup.height)), most: WholeMapRoom.mostFar)
                : laidOut.room(node.id, scale: viewport.scale)
            let groupRect = inset(laidGroup, groupInset)
            // Its entity selected too (Find, the navigator).
            let selected = input.selectedEntity != nil && frameByNode[node.id]?.entityID == input.selectedEntity
            let corner = WholeMapLevel.corner(12, width: groupRect.width, height: groupRect.height)
            // Far: one plain block, filled by how many files it holds.
            let tone = found == .far ? palette.muted.opacity(density(files: frameByNode[node.id]?.files ?? 0, width: node.frame.width, height: node.frame.height))
                : palette.panel.opacity(0.45)
            context.fill(Path(roundedRect: groupRect, cornerRadius: corner), with: .color(tone))
            if selected { context.stroke(Path(roundedRect: groupRect, cornerRadius: corner), with: .color(palette.accent), lineWidth: 2) }
            log?.boxes.append(.init(kind: .group, id: node.id, parent: nil, rect: groupRect, stroked: selected, lineWidth: selected ? 2 : 0))
            // LM7b: its title. MZ6: a candidate, placed with every name by priority.
            if !moving, let frame = frameByNode[node.id],
               let label = title(frame.title, files: frame.files, in: groupRect, band: (SceneBinTable.groupHeader - groupInset / viewport.scale) * viewport.scale,
                                 size: 12, weight: .semibold, priority: WholeMapLabelPriority.system(files: frame.files), owner: node.id) {
                labels.append(label)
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
            var ownBlock = false
            let laidRect = viewRect(rect)
            guard laidRect.intersects(view) else { continue }
            // MZ5: a frame draws at its system's level (a one-frame system is its own). MZ5a: a
            // frame that can't have its room at the frames or systems level merges into its system.
            var found = frame.groupNodeID.flatMap { levelOf[$0] } ?? level(frame.nodeID, laidRect)
            let root = frame.groupNodeID == nil
            if !root, found < .files, found > .far, !laidOut.frameFits(frame.nodeID, scale: viewport.scale) { found = .far; ownBlock = true }
            if root, found < .files, found > .far, !showsFrames { found = .far }
            if root { levelOf[frame.nodeID] = found } // MZ7: a one-frame system's level, for its lines
            let frameInset = (found == .far && (ownBlock || root))
                ? WholeMapRoom.inset(gap: root ? laidOut.wholeGaps.systems : laidOut.wholeGaps.frames, scale: viewport.scale,
                                     target: root ? WholeMapRoom.systemGap : WholeMapRoom.frameGap, side: Double(min(laidRect.width, laidRect.height)),
                                     least: root ? 0 : WholeMapRoom.insets(gaps: laidOut.wholeGaps, scale: viewport.scale).frame, most: WholeMapRoom.mostFar)
                : laidOut.room(frame.nodeID, scale: viewport.scale)
            let frameRect = inset(laidRect, frameInset)
            // Its tiles stay where they are, their fills clipped to the frame as drawn (MZ5a review:
            // never what agents did, the selection or a shared file).
            let clip: CGRect? = frameInset > 0 ? frameRect : nil
            // MZ6: its title (a one-frame system's as a system's, MZ3), placed with every name.
            func appendTitle() {
                guard !moving else { return }
                let priority = root ? WholeMapLabelPriority.system(files: frame.files) : WholeMapLabelPriority.frame(files: frame.files)
                if let label = title(frame.title, files: frame.files, in: frameRect, band: SceneBinTable.frameTitleBand * viewport.scale - frameInset,
                                     size: root ? 12 : 11, weight: root ? .semibold : .medium, priority: priority, owner: frame.nodeID) {
                    labels.append(label)
                }
            }
            let selected = frame.role == .entity && input.selectedEntity != nil && frame.entityID == input.selectedEntity
            let sharedTiles = input.shared?[frame.nodeID]
            let corner = WholeMapLevel.corner(min(6, 6 * viewport.scale * 2), width: frameRect.width, height: frameRect.height)
            // Far, inside a far system, or (MZ5a) a frame too small for its room: its system's
            // fill stands for it (rule 3); only what agents did shows, and (MZ5 review) its
            // selection and shared-file outline, whatever its size.
            if found == .far && !root {
                if selected || sharedTiles != nil {
                    let style = selected ? StrokeStyle(lineWidth: 2) : StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                    context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(selected ? palette.accent : palette.amber), style: style)
                    log?.boxes.append(.init(kind: .frame, id: frame.nodeID, parent: frame.groupNodeID, rect: frameRect, stroked: true,
                                            lineWidth: style.lineWidth))
                }
                if let tiles = input.tiles?.frames[frame.nodeID] {
                    drawTiles(tiles, input: input, viewport: viewport, view: view, displayScale: displayScale, shown: false,
                              selected: input.selectedTile?.frame == frame.nodeID ? input.selectedTile?.tile : nil,
                              marks: input.marks?[frame.nodeID], shared: sharedTiles, live: input.glowing[frame.nodeID],
                              palette: palette, labels: &labels, log: log, clip: clip, context: &context)
                }
                continue
            }
            let tone = found == .far ? palette.muted.opacity(density(files: frame.files, width: rect.width, height: rect.height))
                : found == .systems ? palette.panel.opacity(frame.files > 0 ? 0.95 : 0.5) : palette.panel.opacity(frame.files > 0 ? 0.75 : 0.35)
            context.fill(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(tone))
            // MZ3: a one-frame system's box is tinted by what it holds.
            if let rank = communityRanks?[frame.entityID] ?? frame.members.lazy.compactMap({ communityRanks?[$0] }).first {
                context.fill(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(palette.community(rank).opacity(0.35)))
            }
            // CO4b: a frame holding a file two tasks changed is outlined in amber, dashed (a
            // selection is solid). MZ5: otherwise a hairline only at Frames and Files, on a box
            // of `WholeMapLevel.outlineSide` or more.
            let hairline = found >= .frames && min(frameRect.width, frameRect.height) >= WholeMapLevel.outlineSide
            if selected {
                context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(palette.accent), lineWidth: 2)
            } else if sharedTiles != nil {
                context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(palette.amber),
                               style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            } else if hairline {
                context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(palette.line), lineWidth: 1)
            }
            log?.boxes.append(.init(kind: .frame, id: frame.nodeID, parent: frame.groupNodeID, rect: frameRect,
                                    stroked: selected || sharedTiles != nil || hairline, lineWidth: selected ? 2 : sharedTiles == nil ? 1 : 1.5))
            // LM8b: its files as tiles (MZ5: none on a far block, but what agents did shows).
            if let tiles = input.tiles?.frames[frame.nodeID] {
                drawTiles(tiles, input: input, viewport: viewport, view: view, displayScale: displayScale, shown: found != .far,
                          selected: input.selectedTile?.frame == frame.nodeID ? input.selectedTile?.tile : nil,
                          marks: input.marks?[frame.nodeID], shared: sharedTiles, live: input.glowing[frame.nodeID],
                          palette: palette, labels: &labels, log: log, clip: clip, context: &context)
                appendTitle()
            } else {
                appendTitle()
                if let waiting {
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
        }
        let point = { (p: GraphPoint) -> CGPoint in let v = viewport.viewPoint(from: input.world(p)); return CGPoint(x: v.x, y: v.y) }
        // MS6: the lines between boxes (MZ7: at the level the boxes are drawn).
        let tiles = input.tiles
        if let set = input.bundles {
            let selectedFrames = Set(laidOut.scene.frames.filter { frame in
                frame.role != .group && input.selectedEntity != nil && frame.entityID == input.selectedEntity
            }.map(\.nodeID))
            // MZ7: a pair of frames whose systems both show their frames draws its own line; where
            // a system is one block, the line between the two systems stands for its frames'.
            func system(_ node: String) -> String { frameByNode[node]?.groupNodeID ?? node }
            func far(_ node: String) -> Bool { levelOf[node] == .far }
            let frameBundles = set.bundles.filter { !far(system($0.a)) && !far(system($0.b)) }
            let systemBundles = set.systems.filter { far($0.a) || far($0.b) }
            // MZ7: a line between boxes is always drawn (file lines no longer replace it: they
            // didn't, where theirs were out of view or not asked; MZ8 draws a file's own).
            var lines = WholeMapLines.polylines(frameBundles, routes: input.routes, pending: input.routesPending, frames: laidOut.frames)
            for (key, points) in WholeMapLines.polylines(systemBundles, routes: input.routes, pending: input.routesPending, frames: laidOut.frames)
            where lines[key] == nil { lines[key] = points }
            // MZ5a: each end reaches its box as drawn (inset by its room).
            for (key, points) in lines where points.count >= 2 {
                guard let ra = laidOut.frames[key.a], let rb = laidOut.frames[key.b] else { continue }
                var moved = points
                moved[0] = WholeMapRoom.reach(points[0], ra, inset: laidOut.room(key.a, scale: viewport.scale) / viewport.scale)
                moved[moved.count - 1] = WholeMapRoom.reach(points[points.count - 1], rb, inset: laidOut.room(key.b, scale: viewport.scale) / viewport.scale)
                lines[key] = moved
            }
            // MZ7 review: a frame pointed at or selected lights its system's lines too (they
            // stand for its own while its system is one block, or the other end is).
            let hovered = input.hoveredFrames.union(input.hoveredFrames.map(system))
            let lighting = WholeMapLines.lit(lines: lines, hovered: hovered, selected: selectedFrames.union(selectedFrames.map(system)))
            let drawnBundles = frameBundles + systemBundles.filter { b in !frameBundles.contains { $0.a == b.a && $0.b == b.b } }
            WholeMapTileDrawing.drawBundles(drawnBundles, lines: lines, lit: lighting.lit, dimOthers: lighting.dim,
                                            color: palette.accent, likelyColor: palette.text, point: point, log: log, context: &context)
            // MZ7: what was drawn, for pointing at a line (`wholeLineHit`) and its card.
            input.levels?.lines = lines
            input.levels?.bundles = Dictionary(drawnBundles.map { (WholeMapRoutes.Key($0.a, $0.b), $0) }, uniquingKeysWith: { a, _ in a })
        }
        // MZ8: the lines of the file pointed at or selected, over everything but names.
        // AL1: under them, those of the files agents stand on.
        let farNode = { (node: String) -> String? in levelOf[frameByNode[node]?.groupNodeID ?? node] == .far ? frameByNode[node]?.groupNodeID ?? node : nil }
        let pointing = input.fileLineTile != nil && !input.fileLines.isEmpty
        if let tiles {
            for agent in input.agentLines where !agent.lines.isEmpty {
                WholeMapTileDrawing.drawFileLines(agent.lines, from: agent.from, tiles: tiles, boxes: laidOut.frames, scale: viewport.scale,
                                                  far: farNode, routes: input.routes, point: point, view: view, palette: palette,
                                                  strength: pointing ? WholeMapTileDrawing.agentStrengthBehind : WholeMapTileDrawing.agentStrength,
                                                  log: log, context: &context)
            }
        }
        if let tiles, let from = input.fileLineTile, pointing {
            WholeMapTileDrawing.drawFileLines(input.fileLines, from: from, tiles: tiles, boxes: laidOut.frames, scale: viewport.scale,
                                              far: farNode, routes: input.routes, point: point, view: view, palette: palette, log: log, context: &context)
        }
    }

    /// LM8b: a frame's files as tiles, by size on screen. Under 3 pt its occupied
    /// rows are one faint fill. From 3 pt each row in view is one strip (its gap
    /// left out, the last row only as long as its files), clipped, unantialiased
    /// on whole device pixels, to the columns in view less their gaps: the gaps
    /// show the frame itself, and the cost follows the rows and columns on screen,
    /// never the number of files. The selected file is outlined.
    /// MZ5: `shown` false (a far block): no tiles, only what agents did and the selection.
    static func drawTiles(_ frame: WholeMapTiles.Frame, input: WholeMapDrawInput, viewport: WorkspaceViewport, view: CGRect,
                          displayScale: Double, shown: Bool = true, selected: Int?, marks: [LiveMark]?, shared: Set<Int>?,
                          live: [WholeMapTiles.LiveTile]?, palette: WholeMapPalette, labels: inout [WholeMapTileLabel],
                          log: WholeMapDrawLog?, clip: CGRect? = nil, context: inout GraphicsContext) {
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
        if shown {
            var fills = context
            if let clip { fills.clip(to: Path(clip)) }
            let drawn = WholeMapTileDrawing.draw(frame, left: left, top: top, pixels: pixels, gap: grid.gap * viewport.scale,
                                                 view: view, displayScale: displayScale, muted: palette.muted, context: &fills)
            switch drawn {
            case .offscreen: return
            case .filled: break
            case .tiles(let rows, let columns):
                tileLabels(frame, files: input.files, left: left, top: top, pixels: pixels, rows: rows, columns: columns, into: &labels)
            }
            if let log { logTiles(frame, input: input, viewport: viewport, flat: drawn == .filled, log: log) }
        }
        // A far block's fill stands for its files (rule 3 counts them drawn).
        if !shown, let log { logTiles(frame, input: input, viewport: viewport, flat: true, log: log) }
        if !shown, (marks ?? []).isEmpty, (shared ?? []).isEmpty, (live ?? []).isEmpty, selected == nil { return }
        // LM9a: the files the tasks changed, in their agent's colour, big enough to
        // see at any zoom (a deleted file dashed, EM1: an added one outlined over a
        // faint fill): one path per task and kind, filled once (LM9a review). Tasks
        // draw in a fixed order, so a file two tasks changed keeps one colour on top.
        if let marks, !marks.isEmpty {
            var paths: [String: (filled: Path, outlined: Path, added: Path)] = [:]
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
                switch mark.change {
                case .deleted: paths[mark.session, default: (Path(), Path(), Path())].outlined.addRect(rect.insetBy(dx: 0.75, dy: 0.75))
                case .added: paths[mark.session, default: (Path(), Path(), Path())].added.addRect(rect.insetBy(dx: 0.75, dy: 0.75))
                case .modified: paths[mark.session, default: (Path(), Path(), Path())].filled.addRect(rect)
                }
                if let log, context.clipBoundingRect.contains(CGPoint(x: rect.midX, y: rect.midY)) { log.marks.append(rect) }
            }
            for session in paths.keys.sorted() {
                guard let pair = paths[session] else { continue }
                let color = palette.agent(input.slot(session))
                context.fill(pair.filled, with: .color(color.opacity(0.9)))
                context.stroke(pair.outlined, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                context.fill(pair.added, with: .color(color.opacity(0.3)))
                context.stroke(pair.added, with: .color(color), lineWidth: 1.5)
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

    /// MZ0: a frame's occupied tile area as drawn, for the report.
    static func logTiles(_ frame: WholeMapTiles.Frame, input: WholeMapDrawInput, viewport: WorkspaceViewport, flat: Bool, log: WholeMapDrawLog) {
        let grid = frame.grid, occupied = grid.occupied
        let rects = [occupied.full, occupied.last].compactMap { $0 }.map { r -> CGRect in
            let world = input.world(r), o = viewport.viewPoint(from: world.origin)
            return CGRect(x: o.x, y: o.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
        }
        log.tileAreas.append(.init(frame: frame.nodeID, rects: rects, pitch: grid.side * viewport.scale,
                                   gap: flat ? 0 : grid.gap * viewport.scale, flat: flat))
    }

    /// MZ6: a box's title, if it has room: in its band when the band is
    /// `WholeMapLabelPriority.band` points or more on screen (4 pt from its edges, its
    /// count after it when there is room); else centred on the box on a chip, when the
    /// box holds one; else none.
    static func title(_ text: String, files: Int, in box: CGRect, band: Double, size: Double, weight: Font.Weight,
                      priority: Double, owner: String) -> WholeMapTileLabel? {
        let count = files == 1 ? "1 file" : "\(files.formatted()) files"
        // MZ6 review: on a chip, centred on the box, when the box holds the chip 4 pt clear.
        let line = size * 1.3
        // A 10 pt chip (rule 1's least) when the box is too low for `size` (`place` steps down).
        let chip: CGRect? = box.width >= 48 && box.height >= 10 * 1.3 + 2 + 8 ? box.insetBy(dx: 6, dy: 4) : nil
        // In its band when the band holds the text 4 pt clear of the box's edge and of what is below.
        if band >= WholeMapLabelPriority.band, band - 8 >= line, box.width >= 48 {
            return WholeMapTileLabel(text: text, rect: CGRect(x: box.minX + 8, y: box.minY + 4, width: box.width - 16, height: band - 8),
                                     weight: weight, kind: .title, size: size, priority: priority, owner: owner, detail: count,
                                     backed: false, centered: false, chip: chip)
        }
        guard let chip else { return nil }
        return WholeMapTileLabel(text: text, rect: chip, weight: weight, kind: .title, size: size,
                                 priority: priority, owner: owner, backed: true, centered: true)
    }

    /// LM8c: names on tiles. MZ6: folder names from 12 pt tiles, at the folder's first
    /// tile in view, as long as the folder runs on that row; from 40 pt, file names cut
    /// in the middle; each on a chip over the tiles.
    static let folderNames = 12.0, fileNames = 40.0
    static func tileLabels(_ frame: WholeMapTiles.Frame, files: WholeMapFileSet?, left: Double, top: Double, pixels: Double,
                           rows: Range<Int>, columns: Range<Int>, into labels: inout [WholeMapTileLabel]) {
        guard let files, pixels >= folderNames, !rows.isEmpty, !columns.isEmpty else { return }
        let grid = frame.grid, face = pixels * 0.82
        if pixels >= fileNames {
            for row in rows {
                for column in columns {
                    let tile = row * grid.columns + column
                    guard tile < grid.count else { continue }
                    labels.append(WholeMapTileLabel(text: files.files[Int(frame.files[tile])].name,
                                                    rect: CGRect(x: left + Double(column) * pixels + 3, y: top + Double(row) * pixels + 3,
                                                                 width: face - 6, height: min(16, face - 6)),
                                                    weight: .regular, kind: .file, middle: true))
                }
            }
            return
        }
        let first = rows.lowerBound * grid.columns, last = min(grid.count, rows.upperBound * grid.columns)
        guard first < last else { return }
        for run in frame.folders(overlapping: first..<last) {
            // Its first tile in view.
            var tile = max(run.first, first)
            if tile % grid.columns < columns.lowerBound { tile += columns.lowerBound - tile % grid.columns }
            if tile % grid.columns >= columns.upperBound { tile = (tile / grid.columns + 1) * grid.columns + columns.lowerBound }
            guard tile < run.first + run.count, tile < grid.count, rows.contains(tile / grid.columns) else { continue }
            let row = tile / grid.columns, column = tile % grid.columns
            let end = min(run.first + run.count, (row + 1) * grid.columns, row * grid.columns + columns.upperBound)
            // A folder of one or two tiles in this row gets no name: its chip would cover them.
            guard Double(end - tile) * pixels >= 48 else { continue }
            let name = files.folderName(run.folder)
            let line = min(face, 16)
            labels.append(WholeMapTileLabel(text: name.isEmpty ? "/" : name,
                                            rect: CGRect(x: left + Double(column) * pixels + 2, y: top + Double(row) * pixels + (face - line) / 2,
                                                         width: Double(end - tile) * pixels - 4, height: line),
                                            weight: .medium, kind: .folder, priority: WholeMapLabelPriority.folder(files: run.count)))
        }
    }

    /// MZ6: places the offered names, most important first (at most
    /// `WholeMapLabelPriority.budget`), each cut to its room or left out, none over
    /// another (`WholeMapLabelPlacer`).
    /// Among names of one priority, those nearest `center` (the middle of the view) go
    /// first; at most twice the budget are tried (each try measures text).
    /// `view`: names outside it aren't tried (MZ6 review: they took the tries of names in view).
    static func place(_ labels: [WholeMapTileLabel], view: CGRect? = nil, widths: WholeMapTextWidths? = nil,
                      context: inout GraphicsContext) -> [WholeMapPlacedLabel] {
        let center = view.map { CGPoint(x: $0.midX, y: $0.midY) }
        var placer = WholeMapLabelPlacer()
        var placed: [WholeMapPlacedLabel] = []
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40)
        func distance(_ l: WholeMapTileLabel) -> Double {
            guard let center else { return 0 }
            let dx = l.rect.midX - center.x, dy = l.rect.midY - center.y
            return dx * dx + dy * dy
        }
        let order = labels.indices.sorted { a, b in
            labels[a].priority != labels[b].priority ? labels[a].priority > labels[b].priority
                : distance(labels[a]) != distance(labels[b]) ? distance(labels[a]) < distance(labels[b]) : a < b
        }
        var tries = 0
        for index in order where view.map({ labels[index].rect.intersects($0) }) ?? true {
            guard placed.count < WholeMapLabelPriority.budget, tries < 2 * WholeMapLabelPriority.budget else { break }
            tries += 1
            var label = labels[index]
            func width(_ text: String) -> Double {
                let font = Font.system(size: label.size, weight: label.weight)
                if let widths {
                    return widths.width(text, size: label.size, weight: label.weight) { Double(context.resolve(Text(text).font(font)).measure(in: unbounded).width) }
                }
                return Double(context.resolve(Text(text).font(font)).measure(in: unbounded).width)
            }
            // A band title whose band is taken goes on its chip instead (MZ6 review).
            func fallBack() -> Bool {
                guard let chip = label.chip, !label.backed else { return false }
                label = WholeMapTileLabel(text: label.text, rect: chip, weight: label.weight, kind: label.kind, size: label.size,
                                          priority: label.priority, owner: label.owner, backed: true, centered: true)
                return true
            }
            // A title's chip has 4 pt each side; a name's on its tile 2.
            let pad = label.backed ? (label.kind == .title ? 8.0 : 4.0) : 0
            let room = Double(label.rect.width) - pad
            guard room > 0 else { continue }
            var fitted = WholeMapLabelText.fitted(label.text, middle: label.middle, fits: { width($0) <= room })
            // MZ6 review: a title that can't show four characters at its size, or is too tall for
            // its chip, tries rule 1's least, 10 pt.
            if label.kind == .title, label.size > 10, fitted == nil || Double(label.rect.height) < label.size * 1.3 + (label.backed ? 2 : 0) - 0.01 {
                label.size = 10
                fitted = WholeMapLabelText.fitted(label.text, middle: label.middle, fits: { width($0) <= room })
            }
            guard let text = fitted else { continue }
            let w = width(text), h = label.size * 1.3
            let chipW = w + pad, chipH = h + (label.backed ? 2 : 0)
            guard Double(label.rect.height) >= chipH - 0.01 || label.kind == .folder || label.kind == .file else { continue }
            var x = label.centered ? Double(label.rect.midX) - chipW / 2 : Double(label.rect.minX)
            var y = Double(label.rect.midY) - chipH / 2
            if !placer.place(x: x, y: y, width: chipW, height: chipH) {
                guard fallBack(), let cut = WholeMapLabelText.fitted(label.text, middle: false, fits: { width($0) <= Double(label.rect.width) - 8 }) else { continue }
                let cw = width(cut) + 8, ch = label.size * 1.3 + 2
                guard Double(label.rect.height) >= ch - 0.01 else { continue } // 4 pt clear of its box (rule 7)
                x = Double(label.rect.midX) - cw / 2; y = Double(label.rect.midY) - ch / 2
                guard placer.place(x: x, y: y, width: cw, height: ch) else { continue }
                placed.append(WholeMapPlacedLabel(text: cut, rect: CGRect(x: x, y: y, width: cw, height: ch), size: label.size,
                                                  weight: label.weight, muted: false, backed: true, kind: label.kind, owner: label.owner, inset: 4))
                continue
            }
            placed.append(WholeMapPlacedLabel(text: text, rect: CGRect(x: x, y: y, width: chipW, height: chipH), size: label.size,
                                              weight: label.weight, muted: false, backed: label.backed, kind: label.kind, owner: label.owner,
                                              inset: pad / 2))
            // A title's count after it, when its band has room for both.
            if let detail = label.detail, text == label.text {
                let dw = width(detail), dx = Double(label.rect.maxX) - dw
                if dx >= x + w + 16, placer.place(x: dx, y: y, width: dw, height: h) {
                    placed.append(WholeMapPlacedLabel(text: detail, rect: CGRect(x: dx, y: y, width: dw, height: h), size: label.size - 1,
                                                      weight: .regular, muted: true, backed: false, kind: .count, owner: label.owner))
                }
            }
        }
        return placed
    }

    /// MZ6: draws placed names, through `map` (a glide draws the names placed for its end
    /// where the camera is now; at rest, as placed).
    /// `scale`: a glide draws the names placed for its end at the camera's scale now over
    /// its end's (MZ6 review), so their layout, free of overlaps, carries through the move.
    static func drawPlaced(_ placed: [WholeMapPlacedLabel], map: (CGRect) -> CGRect = { $0 }, scale: Double = 1, palette: WholeMapPalette,
                           log: WholeMapDrawLog?, context: inout GraphicsContext) {
        // PL18: solid under Reduce Transparency (read once per draw).
        let backing = palette.background.opacity(palette.labelBacking())
        for label in placed {
            let rect = map(label.rect)
            if label.backed {
                context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(backing))
            }
            let text = Text(label.text).font(.system(size: label.size * scale, weight: label.weight)).foregroundColor(label.muted ? palette.muted : palette.text)
            context.draw(text, at: CGPoint(x: rect.minX + label.inset * scale, y: rect.midY), anchor: .leading)
            log?.texts.append(.init(kind: label.kind, owner: label.owner, rect: rect, size: label.size * scale, text: label.text, backed: label.backed))
        }
    }

    /// Places and draws the offered names at rest.
    static func drawLabels(_ labels: [WholeMapTileLabel], view: CGRect, widths: WholeMapTextWidths? = nil, palette: WholeMapPalette,
                           log: WholeMapDrawLog?, context: inout GraphicsContext) {
        drawPlaced(place(labels, view: view, widths: widths, context: &context), palette: palette, log: log, context: &context)
    }

}
