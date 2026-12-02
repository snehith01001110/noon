import AtlasCore
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MZ0: a project's whole map drawn off screen with the canvas's own drawing
// (`WholeMapDrawing`, `WholeMapTileDrawing`), laid out as the app lays it out, at
// the standard zooms, checked against docs/ARCHITECTURE.md's "The map at any zoom".
// Screenshots and app automation are denied here; this is how the map is seen.
//
// Each dump (scripts/dump_map.py) gives PNGs at each zoom and a report of what was
// drawn there, measured from the drawing's own log: boxes, text, lines, tiles, and
// the sprint's rules. `--check` exits 1 when an enforced gate fails; a rule becomes
// enforced (`enforced` below) in the ticket that makes it hold.
//
// Usage: render-map <dump dir>... --out DIR [--width 1200] [--height 800] [--agents N] [--check]
//        [--site fx,fy,k]
// `--site` draws one picture per dump instead (<name>/site.png, for the website): the
// map at k times fit, centred at (fx, fy) of the map's block, with no file pointed at
// and the agents' tokens as the canvas draws them on a tile (its mark, with a soft
// glow while working). No report or gates.

/// The sprint's gates that `--check` enforces; each ticket adds its own.
private let enforced: Set<String> = ["rule5", "mz3_fill", "mz3_box_in_box", "rule6", "mz4_shape", "mz5_strokes", "mz5_hidden_tiles", "rule3_files",
                                     "rule7_boxes", "rule7_tiles", "mz5a_blocks_at_fit", "mz5a_marks", "rule7_titles", "rule1", "rule2", "rule4", "mz6_named", "mz6_draw_ms",
                                     "rule3_lines", "mz9_tokens", "rule7"]

private func hex(_ v: UInt32) -> Color {
    Color(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
}
/// AtlasTheme's colours (Atlas/Views/AtlasTheme.swift), which this script can't import.
private let palette = WholeMapPalette(
    background: hex(0x0f0e0c), panel: hex(0x181511), line: hex(0xebdbb2).opacity(0.16), text: hex(0xebdbb2),
    muted: hex(0xa89984), accent: hex(0xd8a657), amber: hex(0xd8a657),
    agent: { slot in slot.map { hex(AgentPalette.colors[(max(1, $0) - 1) % AgentPalette.colors.count]) } ?? hex(0xa89984) },
    community: { rank in
        let hues = WholeMapMarkText.communityHues
        return Color(hue: hues[rank % hues.count], saturation: 0.55, brightness: 0.85)
    })

// MARK: Loading

struct Dump {
    let name: String
    let laidOut: ArchitectureLaidOutScene
    let tiles: WholeMapTiles
    let files: WholeMapFileSet
    let bundles: WholeMapBundleSet?
    let routes: WholeMapRoutes?
    let summary: WholeMapEdgeSummary?
    /// The top hub's file lines (the dump's `file_edges.json`, its imports and its
    /// importers), as a `project.map.edges` reply cut at its limit would hold them (so
    /// a bundle gives way only to a pair it holds), and the hub's tile.
    let fileLines: WholeMapFileEdges?
    let hub: (frame: String, tile: Int)?
    /// EM1: the dump's `live.json` (a `project.map.live` reply), its tasks all listed: their
    /// added files are tiles (`WholeMapFileSet.adding`), and every file they touched is marked.
    var live: (marks: [String: [LiveMark]], shared: [String: Set<Int>], sessions: [String])? = nil
    /// Where the scene sits in the world: below its header, as the canvas's block puts it.
    let origin = GraphPoint(x: 0, y: ArchitectureMapPacking.header)
    var block: GraphRect {
        GraphRect(origin: GraphPoint(x: 0, y: 0), size: GraphSize(width: max(laidOut.geometry.width, 360),
                                                                   height: laidOut.geometry.height + ArchitectureMapPacking.header))
    }
}

func load(_ dir: URL) throws -> Dump {
    let publication = try ArchitecturePublication.decode(Data(contentsOf: dir.appendingPathComponent("publication.json")))
    let pages = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: dir.appendingPathComponent("files.json")))
    var read: WholeMapFileSet?
    for page in pages {
        let decoded = try WholeMapFiles(page)
        if read == nil { read = WholeMapFileSet(decoded) } else if !read!.append(decoded) { throw RuntimeFailure("a page didn't continue the set") }
    }
    guard let base = read, base.complete else { throw RuntimeFailure("\(dir.lastPathComponent): incomplete file pages") }
    let projection = ArchitectureProjection(publication)
    // EM1: as ArchitectureMapController.relayout adds the listed tasks' files (here, every task's).
    var liveReply: WholeMapLive?
    if let data = try? Data(contentsOf: dir.appendingPathComponent("live.json")) {
        liveReply = try WholeMapLive(JSONDecoder().decode(JSONValue.self, from: data))
    }
    let listed = Set(liveReply?.sessions.map(\.session) ?? []), ownership = ArchitectureOwnershipIndex(publication)
    let set = base.adding(liveReply?.addedPaths(listed: listed) ?? []) { ownership.owner(of: Array($0.utf8))?.id }
    // As ArchitectureMapController.relayout lays out a whole map.
    let scene = projection.scene(ArchitectureSceneRequest(contextID: nil, level: .whole), fileCounts: set.counts)
    var summary: WholeMapEdgeSummary?
    if let data = try? Data(contentsOf: dir.appendingPathComponent("summary.json")) {
        summary = try WholeMapEdgeSummary(JSONDecoder().decode(JSONValue.self, from: data))
    }
    let weights = summary?.frameWeights(frameByOwner: scene.frameByOwner) ?? [:]
    let (geometry, _) = try WholeSceneLayout.layout(scene.input, weights: weights, anchor: nil, sizes: scene.wholeSizes)
    let laidOut = ArchitectureLaidOutScene(scene: scene, geometry: geometry)
    let tiles = WholeMapTiles(scene: scene, geometry: geometry, files: set)
    // As rebuildBundles and rerouteBundles make them.
    let bundles = summary.map { WholeMapBundleSet($0, frameByOwner: scene.frameByOwner) }
    let obstacles = Dictionary(scene.frames.filter { $0.role != .group }.compactMap { f in laidOut.frames[f.nodeID].map { (f.nodeID, $0) } },
                               uniquingKeysWith: { a, _ in a })
    let routes = bundles.map { WholeMapRouting.route($0.bundles, obstacles: obstacles,
                                                    cell: WholeMapRouting.cell(width: geometry.width, height: geometry.height)) }
    // MZ8: the hub's own `project.map.file_edges` reply, as the canvas draws it when the hub is pointed at.
    var fileLines: WholeMapFileEdges?, hub: (frame: String, tile: Int)?
    if let data = try? Data(contentsOf: dir.appendingPathComponent("file_edges.json")) {
        let edges = try WholeMapFileEdges(JSONDecoder().decode(JSONValue.self, from: data))
        if let source = WholeMapPathLocator(set).index(of: edges.path, in: set) { hub = tiles.tile(ofFile: source); fileLines = edges }
    }
    var dump = Dump(name: dir.lastPathComponent, laidOut: laidOut, tiles: tiles, files: set, bundles: bundles, routes: routes, summary: summary,
                    fileLines: fileLines, hub: hub)
    if let liveReply {
        let found = liveReply.marks(tiles: tiles, set: set, locator: WholeMapPathLocator(set), listed: listed)
        dump.live = (found.marks, found.shared, liveReply.sessions.map(\.session))
        print("\(dump.name): \(set.baseCount) files in the folder, \(set.addedCount) added by tasks, \(tiles.unplaced) unplaced")
    }
    return dump
}

// MARK: Drawing

/// MZ7: the lines a view draws, as the canvas picks them when the camera rests (the
/// heaviest with an end among the frames and systems in view), routed as the controller
/// routes them (frames between frames, systems between systems).
func viewLines(_ dump: Dump, _ v: WorkspaceViewport, view: CGSize) -> (set: WholeMapBundleSet, routes: WholeMapRoutes)? {
    guard let summary = dump.summary else { return nil }
    let laidOut = dump.laidOut
    let visible = SceneRect(x: v.x - dump.origin.x, y: v.y - dump.origin.y, width: view.width / v.scale, height: view.height / v.scale)
    let inView = Set(laidOut.frames.filter { $0.value.intersects(visible) }.keys)
    let set = WholeMapBundleSet(summary, frameByOwner: laidOut.scene.frameByOwner, systemOf: laidOut.scene.wholeSystemByFrame, inView: inView)
    let cell = WholeMapRouting.cell(width: laidOut.geometry.width, height: laidOut.geometry.height)
    let frames = Dictionary(laidOut.scene.frames.filter { $0.role != .group }.compactMap { f in laidOut.frames[f.nodeID].map { (f.nodeID, $0) } },
                            uniquingKeysWith: { a, _ in a })
    let systems = Dictionary(laidOut.scene.frames.filter { $0.groupNodeID == nil }.compactMap { f in laidOut.frames[f.nodeID].map { (f.nodeID, $0) } },
                             uniquingKeysWith: { a, _ in a })
    let a = WholeMapRouting.route(set.bundles, obstacles: frames, cell: cell), b = WholeMapRouting.route(set.systems, obstacles: systems, cell: cell)
    return (set, WholeMapRoutes(routes: a.routes.merging(b.routes, uniquingKeysWith: { x, _ in x }), unrouted: a.unrouted + b.unrouted))
}

/// `end`: a glide frame's camera target (its names are placed there and drawn moving).
struct Zoom { let name: String; let viewport: WorkspaceViewport; let moving: Bool; var end: WorkspaceViewport? = nil }

/// Fit as the canvas fits one project (its block, 24 pt of padding, at most 2), half
/// and twice that, then the largest frame's tiles at 1, 2, 4, 8, 12, 24 and 48 pt, and a
/// glide from 12 pt tiles toward 24, drawn at 12 (the move's start, where its end's
/// names are squeezed most).
func zooms(_ dump: Dump, view: CGSize) -> [Zoom] {
    let size = GraphSize(width: view.width, height: view.height), middle = GraphPoint(x: view.width / 2, y: view.height / 2)
    var fit = WorkspaceViewport.fitting(dump.block, in: size, padding: 24)
    fit = fit.zoom(to: min(2, fit.scale), anchoredAt: middle) // MZ10: as the canvas, up to 200 %
    var out = [Zoom(name: "fit", viewport: fit, moving: false),
               Zoom(name: "fit-half", viewport: fit.zoom(to: fit.scale / 2, anchoredAt: middle), moving: false),
               Zoom(name: "fit-twice", viewport: fit.zoom(to: fit.scale * 2, anchoredAt: middle), moving: false)]
    if let largest = dump.tiles.frames.values.max(by: { ($0.grid.count, $1.nodeID) < ($1.grid.count, $0.nodeID) }) {
        let c = largest.grid.content
        let at = GraphPoint(x: c.x + Double(min(largest.grid.columns, largest.grid.count)) * largest.grid.side / 2 + dump.origin.x,
                            y: c.y + Double(largest.grid.rows) * largest.grid.side / 2 + dump.origin.y)
        // MZ5 review: 1 and 2 pt tiles show the far and systems levels.
        for pitch in [1.0, 2, 4, 8, 12, 24, 48] {
            let scale = pitch / largest.grid.side
            let v = WorkspaceViewport(x: at.x - view.width / 2 / scale, y: at.y - view.height / 2 / scale, scale: scale)
            out.append(Zoom(name: "tiles-\(Int(pitch))", viewport: v, moving: false))
            // After tiles-24, its end, whose names at rest it must keep (rule 4).
            if pitch == 24, let start = out.first(where: { $0.name == "tiles-12" }) {
                out.append(Zoom(name: "glide", viewport: start.viewport, moving: true, end: v))
            }
            // MZ6 re-review: Fit from close in, drawn at its start (its names, placed at fit, the largest).
            if pitch == 48 { out.append(Zoom(name: "glide-out", viewport: v, moving: true, end: fit)) }
        }
    }
    return out
}

/// Made-up agents for `--agents`: one on the first file of each of the largest frames,
/// sized as the canvas sizes a token (`ArchitectureTokenPlacement.height` times the zoom).
func agents(_ dump: Dump, count: Int, site: Bool = false) -> [(frame: String, rect: SceneRect)] {
    let frames = dump.tiles.frames.values.filter { $0.grid.count > 0 }.sorted { ($0.grid.count, $1.nodeID) > ($1.grid.count, $0.nodeID) }
    return frames.prefix(count).map { ($0.nodeID, $0.grid.rect(site ? siteTile($0.grid) : 0)) }
}

/// `--site`: an agent stands inside its frame, up and to the right (clear of the corner its
/// folder's name takes and of the title in its middle), on the first of the files it changed.
func siteTile(_ grid: ArchitectureTileGrid) -> Int {
    let columns = max(1, min(grid.columns, grid.count)), rows = max(1, (grid.count + columns - 1) / columns)
    return min(grid.count - 1, (rows / 4) * columns + columns * 3 / 4)
}

@MainActor func render(_ dump: Dump, _ zoom: Zoom, view: CGSize, agentCount: Int, widths: WholeMapTextWidths, to url: URL?,
                       site: Bool = false) -> WholeMapDrawLog {
    let log = WholeMapDrawLog()
    let v = zoom.viewport
    let rect = CGRect(origin: .zero, size: view)
    let lines = viewLines(dump, v, view: view)
    var input = WholeMapDrawInput(laidOut: dump.laidOut, origin: dump.origin, tiles: dump.tiles, files: dump.files,
                                  bundles: lines?.set ?? dump.bundles, routes: lines?.routes.routes ?? dump.routes?.routes, slot: { _ in 1 })
    // MZ5a review: with --agents, each made-up agent changed the last file (an edge tile) of
    // one of the largest frames: its mark must show at every zoom (`marks_missing`).
    // `--site`: each agent's changes in its own colour, as the canvas colours a task's
    // marks by its slot (`WorkspaceCanvasView+WholeMap`).
    if site { input.slot = { Int($0.dropFirst("agent-".count)).map { $0 + 1 } } }
    // EM1: the dump's own tasks, each in its colour.
    if let live = dump.live, agentCount == 0 {
        input.marks = live.marks; input.shared = live.shared
        input.slot = { id in live.sessions.firstIndex(of: id).map { $0 + 1 } }
    }
    if agentCount > 0 {
        var marks: [String: [LiveMark]] = [:]
        for (k, token) in agents(dump, count: agentCount).enumerated() {
            guard let frame = dump.tiles.frames[token.frame] else { continue }
            if site {
                // The agent's own changes: its tile and a few beside and below it.
                let t = siteTile(frame.grid), c = max(1, min(frame.grid.columns, frame.grid.count))
                marks[token.frame] = [t, t + 1, t + c, t + 2 * c + 1].filter { $0 < frame.grid.count }
                    .map { LiveMark(tile: $0, session: "agent-\(k)", change: .modified) }
            } else {
                marks[token.frame] = [LiveMark(tile: frame.grid.count - 1, session: "agent-\(k)", change: .modified)]
            }
        }
        input.marks = marks
    }
    // MZ8: the hub pointed at, wherever its tile can be (`ArchitectureMapController.pickableTile`).
    if !site, let lines = dump.fileLines, let hub = dump.hub, (dump.tiles.frames[hub.frame]?.grid.side ?? 0) * v.scale >= 6 {
        input.fileLines = WholeMapLines.fileLines(lines, tiles: dump.tiles, set: dump.files, locator: WholeMapPathLocator(dump.files)).lines
        input.fileLineTile = hub
    }
    let tokens = agents(dump, count: agentCount, site: site)
    let canvas = Canvas { context, _ in
        let started = DispatchTime.now().uptimeNanoseconds
        defer { log.drawMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000 }
        var context = context
        context.fill(Path(rect), with: .color(palette.background))
        let frame = dump.block
        let topLeft = v.viewPoint(from: GraphPoint(x: frame.minX - 16, y: frame.minY - 8))
        WholeMapDrawing.drawPanel(CGRect(x: topLeft.x, y: topLeft.y, width: (frame.size.width + 32) * v.scale, height: (frame.size.height + 24) * v.scale),
                                  outlined: false, palette: palette, log: log, context: &context)
        var labels: [WholeMapTileLabel] = []
        WholeMapDrawing.draw(input, viewport: v, view: rect, displayScale: 2, moving: zoom.moving, palette: palette,
                             labels: &labels, log: log, context: &context)
        if !zoom.moving {
            WholeMapDrawing.drawLabels(labels, view: rect, widths: widths, palette: palette,
                                       log: log, context: &context)
        } else if let end = zoom.end {
            // MZ6: as the canvas draws a glide (`drawGlideText`): the names placed for the move's
            // end, moved and scaled with the camera.
            var scratch = context, found: [WholeMapTileLabel] = []
            scratch.clip(to: Path(CGRect.zero))
            WholeMapDrawing.draw(input, viewport: end, view: rect, displayScale: 2, moving: false, palette: palette, labels: &found, log: nil, context: &scratch)
            let placed = Array(WholeMapDrawing.place(found, view: rect, widths: widths, context: &scratch)
                .prefix(WholeMapGlideText.most))
            let k = min(1, v.scale / end.scale)
            WholeMapDrawing.drawPlaced(placed, map: { r in
                let p = v.viewPoint(from: end.worldPoint(from: GraphPoint(x: r.minX, y: r.minY)))
                return CGRect(x: p.x, y: p.y, width: r.width * k, height: r.height * k)
            }, scale: k, palette: palette, log: log, context: &context)
        }
        // Tokens as the canvas places them (`tokenPlaces`): an agent on a tile is always its
        // mark, `ArchitectureTokenPlacement.dot` points on its tile's middle (several close
        // together side by side, then "+N"), drawn as `AgentMapMark` draws it: the agent's
        // colour in a cream border with a dark hairline. A glide frame: laid out for its end
        // (MZ9 review), kept at its size on screen. `--site`: a working agent's glow.
        let laid = zoom.end ?? v
        let compact = ArchitectureTokenPlacement.compact(tokens.enumerated().map { k, token in
            ArchitectureTokenPlacement.Mark(sessionID: "token:\(k)", slot: k + 1, at: laid.viewPoint(from: GraphPoint(
                x: token.rect.x + token.rect.width / 2 + dump.origin.x, y: token.rect.y + token.rect.height / 2 + dump.origin.y)))
        })
        for k in tokens.indices {
            guard let dot = compact.dots["token:\(k)"] else { continue }
            let middle = v.viewPoint(from: laid.worldPoint(from: dot.center))
            let rect = CGRect(x: middle.x - dot.size.width / 2, y: middle.y - dot.size.height / 2, width: dot.size.width, height: dot.size.height)
            let color = palette.agent(k + 1)
            if site { context.stroke(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(color.opacity(0.35)), lineWidth: 3) }
            context.fill(Path(ellipseIn: rect), with: .color(palette.background.opacity(0.94)))
            context.fill(Path(ellipseIn: rect.insetBy(dx: 1, dy: 1)), with: .color(palette.text))
            context.fill(Path(ellipseIn: rect.insetBy(dx: 3, dy: 3)), with: .color(color))
            log.boxes.append(.init(kind: .frame, id: "token:\(k)", parent: "token", rect: rect, stroked: true, lineWidth: 2))
        }
    }.frame(width: view.width, height: view.height)
    // MZ6 review: timed as a pan's frame is (the widths measured on the frame before).
    let warm = ImageRenderer(content: canvas)
    _ = warm.cgImage
    // MZ12 review: a tile zoom is timed over five more passes, the median kept (one pass
    // pre-empted on a busy Mac isn't the drawing's cost).
    var times: [Double] = []
    for _ in 0..<(zoom.name.hasPrefix("tiles-") ? 5 : 0) {
        _ = ImageRenderer(content: canvas).cgImage
        times.append(log.drawMilliseconds)
    }
    log.boxes = []; log.texts = []; log.lines = []; log.tileAreas = []; log.marks = []
    let renderer = ImageRenderer(content: canvas)
    renderer.scale = 2
    if let url {
        if let image = renderer.cgImage, let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    } else {
        _ = renderer.cgImage
    }
    if !times.isEmpty { log.drawMilliseconds = times.sorted()[times.count / 2] }
    return log
}

// MARK: Measuring

func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

/// The Chebyshev gap between two rects (0 when they touch or overlap).
func gap(_ a: CGRect, _ b: CGRect) -> Double {
    max(0, max(a.minX - b.maxX, b.minX - a.maxX), max(a.minY - b.maxY, b.minY - a.maxY))
}
func overlaps(_ a: CGRect, _ b: CGRect, by least: Double = 2) -> Bool {
    let i = a.intersection(b)
    return !i.isNull && i.width * i.height > least
}

/// One zoom's numbers and its rules' values.
func measure(_ dump: Dump, _ zoom: Zoom, _ log: WholeMapDrawLog, rest: WholeMapDrawLog?, view: CGSize, agentCount: Int) -> [String: Any] {
    let screen = CGRect(origin: .zero, size: view)
    let v = zoom.viewport
    let expectedMarks: [CGRect] = agents(dump, count: agentCount).compactMap { token in
        guard let frame = dump.tiles.frames[token.frame] else { return nil }
        let r = frame.grid.rect(frame.grid.count - 1)
        let p = v.viewPoint(from: GraphPoint(x: r.x + dump.origin.x, y: r.y + dump.origin.y))
        let rect = CGRect(x: p.x, y: p.y, width: r.width * v.scale, height: r.height * v.scale)
        return screen.insetBy(dx: 8, dy: 8).contains(rect) ? rect : nil
    }
    let inView = { (r: CGRect) in r.intersects(screen) }
    let boxes = log.boxes.filter { inView($0.rect) && !$0.id.hasPrefix("token:") }
    let groups = boxes.filter { $0.kind == .group }, frames = boxes.filter { $0.kind == .frame }
    let texts = log.texts.filter { inView($0.rect) && !$0.rect.isNull && $0.rect.width > 0 }
    let tileRects = log.tileAreas.flatMap { area in area.rects.map { (area.frame, $0) } }
    // Rule 1: text 10 pt or more, showing at least four characters (or all of a shorter one).
    // A glide's names are scaled with the camera for the move (MZ6 review), so rule 1's size
    // holds at its end, which is checked at rest.
    // And no name drawn larger than a title (MZ6 re-review: a zoom-out glide blew them up).
    let small = zoom.moving ? texts.filter { $0.size > 12.01 }.count : texts.filter { $0.size < 10 }.count
    // MZ6: every system (a group, or a one-frame system) of 56 × 23 pt or more on screen is named
    // (the ticket's 18 pt can't hold a 10 pt chip, rule 1, 4 pt clear of its edges, rule 7).
    let named = Set(texts.filter { $0.kind == .title }.compactMap(\.owner))
    let unnamed = log.boxes.filter { b in b.parent == nil && b.kind != .panel && !b.id.hasPrefix("token:") && screen.contains(b.rect)
        && b.rect.width >= 56 && b.rect.height >= 23 && !named.contains(b.id) }.count
    // MZ6: every text is placed whole or cut with an ellipsis: a cut one shows four characters at least.
    let cut = texts.filter { t in t.text.contains("…") && t.text.replacingOccurrences(of: "…", with: "").count < 4 }.count
    // Rule 2: text over tiles, or over other text, without a backing.
    let overTiles = texts.filter { t in !t.backed && tileRects.contains { overlaps(t.rect, $0.1) } }.count
    var overText = 0
    for i in texts.indices { for j in texts.indices where j > i && overlaps(texts[i].rect, texts[j].rect) { overText += 1 } }
    // Rule 3: a frame in view with files but neither tiles nor a fill.
    let areas = Set(log.tileAreas.map(\.frame))
    let filesByNode = Dictionary(dump.laidOut.scene.frames.map { ($0.nodeID, $0.files) }, uniquingKeysWith: { a, _ in a })
    let lost = frames.filter { screen.contains($0.rect) && (filesByNode[$0.id] ?? 0) > 0 && !areas.contains($0.id)
        && dump.tiles.frames[$0.id] != nil }.count
    // Rule 4: names at rest at a glide's end missing from its frame.
    let vanished = rest.map { r in
        let shown = Set(log.texts.map { $0.text })
        return Set(r.texts.filter { inView($0.rect) }.map(\.text)).subtracting(shown).count
    }
    // Rule 5: lines between boxes at rest.
    let bundles = log.lines.filter { $0.kind == .bundle && $0.points.contains(where: screen.contains) }
    let faint = bundles.filter { $0.width < 1 || $0.opacity < 0.45 }.count
    // Rule 3, connections: pairs of frames the map's lines stand for (the drawn set)
    // with neither a line between them nor file lines drawn between their tiles. Those
    // past the drawn set are counted in the header ("+N weaker connections").
    let linked = Set(log.lines.filter { $0.kind == .bundle }.map(\.pair))
        .union(log.lines.filter { $0.kind == .file }.map(\.pair).flatMap { pair -> [String] in
            let ends = pair.split(separator: "|").map(String.init)
            return ends.count == 2 ? [ends[0] + "|" + ends[1], ends[1] + "|" + ends[0]] : []
        })
    // MZ7: a pair is drawn at its frames' level or, where a system is one block, at its
    // systems' (the pair of their systems drawn); pairs inside one block are counted inside it.
    // MZ7 review: each end as the box drawn for it (its frame, else its system's block).
    let onScreen = Set(frames.map(\.id)).union(groups.map(\.id))
    func system(_ node: String) -> String { dump.laidOut.frameByNode[node]?.groupNodeID ?? node }
    let viewSet = viewLines(dump, zoom.viewport, view: view)?.set ?? dump.bundles
    let frameIDs = Set(frames.map(\.id))
    func drawnBox(_ node: String) -> String { frameIDs.contains(node) ? node : system(node) }
    let unaccounted = viewSet?.bundles.filter { b in
        guard onScreen.contains(drawnBox(b.a)) || onScreen.contains(drawnBox(b.b)), drawnBox(b.a) != drawnBox(b.b) else { return false }
        let (sa, sb) = (system(b.a), system(b.b))
        return !linked.contains(b.a + "|" + b.b) && !linked.contains(sa + "|" + sb) && !linked.contains(sb + "|" + sa)
    }.count ?? 0
    // Rule 7: room on screen.
    func least(_ boxes: [WholeMapDrawLog.Box], sameParent: Bool) -> Double? {
        var best: Double?
        for i in boxes.indices { for j in boxes.indices where j > i && (!sameParent || boxes[i].parent == boxes[j].parent) {
            let g = gap(boxes[i].rect, boxes[j].rect)
            best = min(best ?? g, g)
        } }
        return best
    }
    let byID = Dictionary(log.boxes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let padding = frames.compactMap { f -> Double? in
        guard let parent = f.parent, let g = byID[parent] else { return nil }
        return min(f.rect.minX - g.rect.minX, g.rect.maxX - f.rect.maxX, f.rect.minY - g.rect.minY, g.rect.maxY - f.rect.maxY)
    }.min()
    let titles = texts.filter { $0.kind == .title || $0.kind == .count }
    let clearance = titles.compactMap { t -> Double? in
        guard let owner = t.owner, let box = byID[owner] else { return nil }
        var room = min(t.rect.minY - box.rect.minY, t.rect.minX - box.rect.minX, box.rect.maxX - t.rect.maxX)
        // A title on its own chip may lie over the tiles (rule 2); one in its band keeps 4 pt above them.
        if !t.backed, let below = tileRects.filter({ $0.0 == owner }).map({ $0.1.minY - t.rect.maxY }).min() { room = min(room, below) }
        return room
    }.min()
    let tileGap = log.tileAreas.filter { !$0.flat && $0.pitch >= 12 }.map(\.gap).min()
    let frameGap = least(frames, sameParent: true), groupGap = least(groups, sameParent: false)
    func short(_ pairs: [(Double?, Double)]) -> Int { pairs.filter { value, floor in value.map { $0 < floor - 0.01 } ?? false }.count }
    // MZ5a: boxes (gaps between frames and systems, padding), tiles (gap) and titles (clearance) apart.
    let crowdedBoxes = short([(frameGap, 8), (groupGap, 16), (padding, 8)]), crowdedTiles = short([(tileGap, 2)])
    // A glide scales its end's names, clearance and all (MZ6 review): checked at the end, at rest.
    let crowdedTitles = zoom.moving ? 0 : short([(clearance, 4)]), crowded = crowdedBoxes + crowdedTiles + crowdedTitles
    // Rule 6, at fit: the share of the pane the project's panel covers.
    let panel = log.boxes.first { $0.kind == .panel }?.rect.intersection(screen) ?? .zero
    let coverage = panel.isNull ? 0 : Double(panel.width * panel.height) / Double(view.width * view.height)
    // MZ5: strokes under 12 pt, and how deep strokes nest.
    let stroked = boxes.filter(\.stroked)
    let tinyStrokes = stroked.filter { min($0.rect.width, $0.rect.height) < 12 }.count
    let nesting = Set(stroked.map(\.kind)).count
    // MZ9: tokens.
    let tokenHeight = agentCount > 0 ? log.boxes.filter { $0.id.hasPrefix("token:") }.map { Double($0.rect.height) }.min() : nil
    // MZ9 review: no agent's mark covers another's.
    let tokenBoxes = log.boxes.filter { $0.id.hasPrefix("token:") }.map(\.rect)
    var tokensOverlapping = 0
    for i in tokenBoxes.indices { for j in tokenBoxes.indices where j > i && overlaps(tokenBoxes[i], tokenBoxes[j]) { tokensOverlapping += 1 } }
    let pitches = log.tileAreas.map(\.pitch)
    var row: [String: Any] = [
        "zoom": zoom.name, "scale": round2(zoom.viewport.scale * 1000) / 1000, "draw_ms": round2(log.drawMilliseconds),
        "groups_drawn": groups.count, "frames_drawn": frames.count,
        "smallest_frame": frames.map { round1(Double(min($0.rect.width, $0.rect.height))) }.min() ?? 0,
        "frames_as_fill": log.tileAreas.filter(\.flat).count, "frames_with_tiles": log.tileAreas.filter { !$0.flat }.count,
        "tile_pitch": round1(pitches.max() ?? 0),
        "titles_drawn": titles.filter { $0.kind == .title }.count,
        "folder_names": texts.filter { $0.kind == .folder }.count, "file_names": texts.filter { $0.kind == .file }.count,
        "lines_between_boxes": bundles.count,
        "line_least_width": round2(bundles.map(\.width).min() ?? 0), "line_least_opacity": round2(bundles.map(\.opacity).min() ?? 0),
        "file_lines": log.lines.filter { $0.kind == .file }.count,
        "rule1_text_too_small_or_cut": small + cut,
        "rule2_text_over_tiles": overTiles, "rule2_text_over_text": overText, "systems_unnamed": unnamed,
        "rule3_frames_lost": lost, "rule3_pairs_unaccounted": unaccounted,
        "rule5_faint_lines": faint,
        "rule7_crowded": crowded, "rule7_boxes": crowdedBoxes, "rule7_tiles": crowdedTiles, "rule7_titles": crowdedTitles,
        "gap_frames": frameGap.map(round1) ?? NSNull(), "gap_systems": groupGap.map(round1) ?? NSNull(),
        "padding": padding.map(round1) ?? NSNull(), "title_clearance": clearance.map(round1) ?? NSNull(),
        "tile_gap": tileGap.map(round2) ?? NSNull(),
        "strokes_under_12pt": tinyStrokes, "stroke_nesting": nesting,
        // MZ5a review: the made-up agents' marks whose tiles are in view but weren't drawn.
        "marks_missing": expectedMarks.filter { m in !log.marks.contains { $0.intersects(m) } }.count,
        // MZ5 review: tiles big enough to point at (6 pt) drawn as a plain fill.
        "hidden_pickable_tiles": log.tileAreas.filter { $0.flat && $0.pitch >= WholeMapLevel.tilesPickable }.count,
    ]
    if let vanished { row["rule4_names_vanished"] = vanished }
    if zoom.name == "fit" { row["rule6_coverage"] = round2(coverage) }
    if let tokenHeight { row["token_least_height"] = round1(tokenHeight); row["tokens_overlapping"] = tokensOverlapping }
    return row
}

/// The layout's own numbers (no zoom).
func layoutNumbers(_ dump: Dump) -> [String: Any] {
    let scene = dump.laidOut.scene, frames = dump.laidOut.frames
    let inner = scene.frames.filter { $0.role != .group }, groups = scene.frames.filter { $0.role == .group }
    var perGroup: [String: Int] = [:]
    for f in inner { perGroup[f.groupNodeID ?? "", default: 0] += 1 }
    var area = 0.0, used = 0.0, groupArea = 0.0
    for frame in dump.tiles.frames.values {
        area += frame.grid.content.width * frame.grid.content.height
        used += Double(frame.grid.count) * frame.grid.side * frame.grid.side
    }
    for g in groups { if let r = frames[g.nodeID] { groupArea += r.width * r.height } }
    for f in inner where f.groupNodeID == nil { if let r = frames[f.nodeID] { groupArea += r.width * r.height } }
    let w = dump.laidOut.geometry.width, h = dump.laidOut.geometry.height
    var out: [String: Any] = [
        "files": dump.files.files.count, "systems": groups.count + inner.filter { $0.groupNodeID == nil }.count, "frames": inner.count,
        "systems_holding_one_frame": perGroup.filter { $0.key != "" && $0.value == 1 }.count,
        "map_size": [round1(w), round1(h)], "shape": round2(w / max(h, 1)),
        "tiles_share_of_file_areas": round2(used / max(area, 1)),
        "tiles_share_of_map": round2(used / max(w * h, 1)),
        "systems_share_of_map": round2(groupArea / max(w * h, 1)),
    ]
    if let b = dump.bundles {
        // MZ4: how far apart connected frames sit: the weighted Manhattan distance between
        // their centres, over the map's own size (the square root of its area).
        var weighted = 0.0, total = 0.0
        for bundle in b.bundles {
            guard let ra = frames[bundle.a], let rb = frames[bundle.b] else { continue }
            weighted += Double(bundle.total) * (abs(ra.x + ra.width / 2 - rb.x - rb.width / 2) + abs(ra.y + ra.height / 2 - rb.y - rb.height / 2))
            total += Double(bundle.total)
        }
        out["connected_spread"] = round2(weighted / max(total, 1) / max((w * h).squareRoot(), 1))
        out["lines_drawn"] = b.bundles.count; out["lines_left_out"] = b.hidden
        out["lines_mostly_likely"] = b.bundles.filter(\.dashed).count
        out["lines_unrouted"] = dump.routes?.unrouted ?? 0
    }
    return out
}

/// The sprint's gates: name → (failures, enforced?). A gate absent from a map holds.
func gates(_ rows: [[String: Any]], layout: [String: Any]) -> [String: Int] {
    func sum(_ key: String) -> Int { rows.compactMap { $0[key] as? Int }.reduce(0, +) }
    // MZ5a: room is required where the map can be zoomed (MZ10: down to half of fit).
    let fit = rows.first { $0["zoom"] as? String == "fit" }?["scale"] as? Double ?? 0
    func reachable(_ key: String) -> Int {
        rows.filter { ($0["scale"] as? Double ?? 0) >= fit * 0.5 * 0.99 }.compactMap { $0[key] as? Int }.reduce(0, +)
    }
    var out = [
        "rule1": sum("rule1_text_too_small_or_cut"),
        "rule2": sum("rule2_text_over_tiles") + sum("rule2_text_over_text"),
        "rule3_files": sum("rule3_frames_lost"), "rule3_lines": sum("rule3_pairs_unaccounted"),
        "rule4": sum("rule4_names_vanished"),
        // Every system of 56 x 23 pt or more named, at fit (the ticket) and at every zoom at rest.
        "mz6_named": rows.filter { !($0["zoom"] as? String ?? "").hasPrefix("glide") }.compactMap { $0["systems_unnamed"] as? Int }.reduce(0, +),
        // MZ6 review: a pass at file names' zoom within the probe's 8 ms (a pan's frame).
        // MZ12 review: as the tile probe (LM11), the median pass fails past 24 ms; past the 8 ms
        // budget it is reported (mz6_draw_ms_over_budget), not enforced.
        "mz6_draw_ms": rows.filter { ($0["zoom"] as? String ?? "").hasPrefix("tiles-") && ($0["draw_ms"] as? Double ?? 0) > 24 }.count,
        "mz6_draw_ms_over_budget": rows.filter { ($0["zoom"] as? String ?? "").hasPrefix("tiles-") && ($0["draw_ms"] as? Double ?? 0) > 8 }.count,
        "rule5": sum("rule5_faint_lines"),
        "rule7": reachable("rule7_crowded"), "rule7_boxes": reachable("rule7_boxes"), "rule7_tiles": reachable("rule7_tiles"),
        "rule7_titles": reachable("rule7_titles"),
        "mz5_strokes": sum("strokes_under_12pt") + rows.filter { ($0["stroke_nesting"] as? Int ?? 0) > 2 }.count,
        "mz5_hidden_tiles": sum("hidden_pickable_tiles"), "mz5a_marks": sum("marks_missing"),
        "mz3_fill": (layout["tiles_share_of_file_areas"] as? Double ?? 0) < 0.85 ? 1 : 0,
        "mz3_box_in_box": layout["systems_holding_one_frame"] as? Int ?? 0,
        "mz4_shape": abs((layout["shape"] as? Double ?? 0) / 1.6 - 1) > 0.15 ? 1 : 0,
        "mz4_systems_share": (layout["systems_share_of_map"] as? Double ?? 0) < 0.75 ? 1 : 0,
        "mz4_tiles_share": (layout["tiles_share_of_map"] as? Double ?? 0) < 0.30 ? 1 : 0,
    ]
    if let fit = rows.first(where: { $0["zoom"] as? String == "fit" }), let coverage = fit["rule6_coverage"] as? Double {
        out["rule6"] = coverage < 0.70 ? 1 : 0
    }
    // MZ5a review: at fit, no box is drawn as a plain block while its tiles would show (3 pt).
    if let fit = rows.first(where: { $0["zoom"] as? String == "fit" }), (fit["tile_pitch"] as? Double ?? 0) >= WholeMapLevel.tilesShown {
        out["mz5a_blocks_at_fit"] = fit["frames_as_fill"] as? Int ?? 0
    }
    let tokens = rows.compactMap { $0["token_least_height"] as? Double }
    if !tokens.isEmpty { out["mz9_tokens"] = tokens.filter { $0 < 12 }.count + sum("tokens_overlapping") }
    return out
}

@main struct RenderMap {
    @MainActor static func main() throws {
        var args = Array(CommandLine.arguments.dropFirst())
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            defer { args.removeSubrange(i...(i + 1)) }
            return args[i + 1]
        }
        let check = args.contains("--check")
        args.removeAll { $0 == "--check" }
        guard let out = option("--out").map(URL.init(fileURLWithPath:)) else {
            FileHandle.standardError.write(Data("usage: render-map <dump dir>... --out DIR [--width W] [--height H] [--agents N] [--check]\n".utf8)); exit(2)
        }
        let view = CGSize(width: Double(option("--width") ?? "") ?? 1200, height: Double(option("--height") ?? "") ?? 800)
        let agentCount = Int(option("--agents") ?? "") ?? 0
        let site = option("--site").map { $0.split(separator: ",").compactMap { Double($0) } }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if let site {
            guard site.count == 3, site[2] > 0 else { FileHandle.standardError.write(Data("--site takes fx,fy,k\n".utf8)); exit(2) }
            for path in args {
                let dump = try load(URL(fileURLWithPath: path))
                let folder = out.appendingPathComponent(dump.name)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let size = GraphSize(width: view.width, height: view.height)
                let fit = WorkspaceViewport.fitting(dump.block, in: size, padding: 24)
                let scale = fit.scale * site[2], b = dump.block
                let centre = GraphPoint(x: b.origin.x + b.size.width * site[0], y: b.origin.y + b.size.height * site[1])
                let v = WorkspaceViewport(x: centre.x - view.width / 2 / scale, y: centre.y - view.height / 2 / scale, scale: scale)
                _ = render(dump, Zoom(name: "site", viewport: v, moving: false), view: view, agentCount: agentCount,
                           widths: WholeMapTextWidths(), to: folder.appendingPathComponent("site.png"), site: true)
            }
            return
        }
        var maps: [String: Any] = [:]
        var failed: [String] = []
        for path in args {
            let dump = try load(URL(fileURLWithPath: path))
            let folder = out.appendingPathComponent(dump.name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var rows: [[String: Any]] = []
            var restLogs: [String: WholeMapDrawLog] = [:]
            let widths = WholeMapTextWidths()
            for zoom in zooms(dump, view: view) {
                let log = render(dump, zoom, view: view, agentCount: agentCount, widths: widths, to: folder.appendingPathComponent("\(zoom.name).png"))
                if zoom.name == "tiles-24" { restLogs["glide"] = log }
                if zoom.name == "fit" { restLogs["glide-out"] = log }
                rows.append(measure(dump, zoom, log, rest: zoom.moving ? restLogs[zoom.name] : nil, view: view, agentCount: agentCount))
            }
            let layout = layoutNumbers(dump)
            let found = gates(rows, layout: layout)
            for (gate, failures) in found where failures > 0 && enforced.contains(gate) { failed.append("\(dump.name): \(gate) (\(failures))") }
            maps[dump.name] = ["layout": layout, "zooms": rows, "gates": found]
        }
        let report: [String: Any] = ["view": [view.width, view.height], "agents": agentCount, "enforced": enforced.sorted(),
                                     "failed": failed, "maps": maps]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: out.appendingPathComponent("report.json"))
        print(String(decoding: data, as: UTF8.self))
        if check, !failed.isEmpty {
            FileHandle.standardError.write(Data("FAIL: \(failed.joined(separator: "; "))\n".utf8))
            exit(1)
        }
    }
}
