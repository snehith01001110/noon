import AtlasCore
import CoreGraphics
import Foundation
import SwiftUI

// LM11: the whole map's tile layer drawn off screen, as the canvas draws it
// (`WholeMapTileDrawing`, shared with `WorkspaceCanvasView`). It draws a
// corpus publication's whole scene holding 10,000 and 100,000 files, at four
// zooms: fit, and the largest frame's tiles at a 4, 12 and 32 pt pitch (at
// least 2, 6 and 16 times fit). Each is drawn into a 1440 × 900 pt bitmap at
// 2× (its transform scaled, as a Retina layer's is) 40 times after 5
// warm-ups, at user-interactive QoS, as the app's main thread runs.
//
// A JSON report goes to stdout (and stderr on a failure or a warning). The
// exit status is 1 when a case draws nothing (no frames, tile cells or lit
// pixels: the probe would be measuring nothing), or when its p95, the best of
// three measurements, exceeds the ceiling: three times the budget, a real
// regression (a per-file loop) and not a busy machine (LM11 review: one busy
// process per core already pushes the p95 past 8 ms). Over the budget (8 ms,
// the plan's per-frame budget; built -O) it warns. `--strict` fails at the
// budget itself, for an acceptance run on an idle Mac.
//
// Usage: measure-tile-render <fixtures/Architecture dir> [budget ms] [--strict]
//
// Frames' titles are drawn (UI8); rectangles, labels, marks and tokens aren't: this is
// the tile layer, the part that grows with the files.


private let view = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let displayScale = 2.0
private let muted = Color(.sRGB, red: 0xa8 / 255, green: 0x99 / 255, blue: 0x84 / 255)
/// MZ8: the colours a file's lines are drawn in.
@MainActor private var linePalette: WholeMapPalette { WholeMapPalette(background: .black, panel: muted, line: muted, text: muted, muted: muted, accent: muted, amber: muted,
                                          agent: { _ in muted }, community: { _ in muted }) }

/// A whole scene holding `total` files, spread over the publication's owners
/// unevenly (some large, most small) in folders of about 40.
private func map(total: Int, publication: ArchitecturePublication) throws -> WholeMapTiles {
    let projection = ArchitectureProjection(publication)
    let owners = publication.entities.sorted { $0.id < $1.id }
        .filter { [.sourceGroup, .application, .library, .component].contains($0.kind) }.map(\.id)
    let weights = owners.indices.map { Double(($0 % 7 + 1) * ($0 % 7 + 1)) }
    let sum = weights.reduce(0, +)
    var counts: [String: Int] = [:]
    var given = 0
    for (k, owner) in owners.enumerated() {
        let n = k == owners.count - 1 ? total - given : max(1, Int(Double(total) * weights[k] / sum))
        counts[owner] = n; given += n
    }
    let scene = projection.scene(ArchitectureSceneRequest(contextID: nil, level: .whole), fileCounts: counts)
    var runs: [JSONValue] = [], files: [JSONValue] = [], folders: [JSONValue] = []
    var at = 0
    let sorted = counts.keys.sorted()
    for (k, owner) in sorted.enumerated() {
        let n = counts[owner]!
        runs.append(.array([.number(Double(k)), .number(Double(at)), .number(Double(n))]))
        for i in 0..<n {
            if i % 40 == 0 { folders.append(.string("o\(k)/d\(i / 40)")) }
            files.append(.array([.number(Double(folders.count - 1)), .string("f\(i)"), .number(-1), .number(1), .number(-1)]))
        }
        at += n
    }
    let page = try WholeMapFiles(.object(["status": .string("complete"), "generation": .number(1), "revision": .number(1),
        "files_total": .number(Double(at)), "first": .number(0), "owners": .array(sorted.map(JSONValue.string)),
        "folders": .array(folders), "languages": .array([]), "runs": .array(runs), "files": .array(files),
        "next_cursor": .null]))
    guard let set = WholeMapFileSet(page) else { throw RuntimeFailure("the file set didn't decode") }
    return WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input, weights: [:], anchor: nil, sizes: scene.wholeSizes).geometry, files: set)
}

private struct Zoom { let name: String; let viewport: WorkspaceViewport }

/// Fit, then the middle of the largest frame's tiles (not its whole file area,
/// which a frame of few files fills only at the top) at a 4, 12 and 32 pt
/// pitch, each at least 2, 6 and 16 times fit.
private func zooms(_ tiles: WholeMapTiles) -> [Zoom] {
    let frames = tiles.frames.values.filter { $0.grid.count > 0 }
    let minX = frames.map(\.grid.content.x).min() ?? 0, minY = frames.map(\.grid.content.y).min() ?? 0
    let maxX = frames.map(\.grid.content.maxX).max() ?? 1, maxY = frames.map(\.grid.content.maxY).max() ?? 1
    let fit = 0.95 * min(view.width / (maxX - minX), view.height / (maxY - minY))
    var out = [Zoom(name: "fit", viewport: WorkspaceViewport(x: (minX + maxX) / 2 - view.width / 2 / fit,
                                                              y: (minY + maxY) / 2 - view.height / 2 / fit, scale: fit))]
    if let largest = frames.max(by: { $0.grid.count < $1.grid.count }) {
        let grid = largest.grid
        let middle = GraphPoint(x: grid.content.x + Double(min(grid.columns, grid.count)) * grid.side / 2,
                                y: grid.content.y + Double(grid.rows) * grid.side / 2)
        for (pitch, least) in [(4.0, 2.0), (12, 6), (32, 16)] {
            let scale = max(pitch / grid.side, fit * least)
            out.append(Zoom(name: "pitch \(Int((scale * grid.side).rounded()))", viewport: WorkspaceViewport(
                x: middle.x - view.width / 2 / scale, y: middle.y - view.height / 2 / scale, scale: scale)))
        }
    }
    return out
}

/// What a pass drew, and how long the canvas's closure took (building the
/// paths and issuing the fills, the part on the main actor in the app).
private final class Counts: @unchecked Sendable { var calls = 0, drawn = 0, tiles = 0, closure = 0.0 }

private struct Measured {
    let p50: Double, p95: Double, closureP95: Double, drawn: Int, tiles: Int, litPixels: Int, oncePerRun: Bool
}

private func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count) * p).rounded(.up)) - 1))]
}

/// Each run renders a new canvas (an `ImageRenderer` replays a canvas it drew
/// before), so a run's time includes the renderer's setup: it errs high.
/// MS6: the canvas's most bundles among the frames (`WholeMapBundleSet.limit`), heaviest
/// between frames far apart, for the fit case.
private func bundles(_ tiles: WholeMapTiles) throws -> WholeMapBundleSet {
    let ids = tiles.frames.keys.sorted()
    var pairs: [JSONValue] = []
    for k in 0..<min(4 * WholeMapBundleSet.limit, ids.count * (ids.count - 1) / 2) {
        let a = k % ids.count, b = (k * 7 + 1 + k / ids.count) % ids.count
        guard a != b else { continue }
        pairs.append(.array([.number(Double(a)), .number(Double(b)), .number(Double(4 * WholeMapBundleSet.limit - k)), .number(Double(k % 3))]))
    }
    let summary = try WholeMapEdgeSummary(.object(["revision": .number(1), "owners": .array(ids.map(JSONValue.string)),
        "pairs": .array(pairs), "totals": .object(["exact": .number(1), "likely": .number(1)]),
        "unresolved": .object([:]), "truncated": .bool(false)]))
    return WholeMapBundleSet(summary, frameByOwner: Dictionary(uniqueKeysWithValues: ids.map { ($0, $0) }))
}

/// MZ8: a file pointed at in the largest frame, with its 200 lines (`WholeMapLines.fileLimit`)
/// to tiles across the map, both ways, half likely.
private func fileLines(_ tiles: WholeMapTiles) -> (lines: [WholeMapFileLine], from: (frame: String, tile: Int)) {
    let largest = tiles.frames.values.max { $0.grid.count < $1.grid.count }!
    let frames = tiles.frames.values.filter { $0.grid.count > 0 }.sorted { $0.nodeID < $1.nodeID }
    let lines = (0..<WholeMapLines.fileLimit).map { k in
        let frame = frames[(k * 7) % frames.count]
        return WholeMapFileLine(frame: frame.nodeID, tile: (k * 13) % frame.grid.count, imports: k % 2 == 0, likely: k % 4 >= 2)
    }
    return (lines, (largest.nodeID, 0))
}

@MainActor private func measure(_ tiles: WholeMapTiles, _ zoom: Zoom, bundles: WholeMapBundleSet? = nil,
                                lines: (lines: [WholeMapFileLine], from: (frame: String, tile: Int))? = nil) -> Measured {
    let frames = tiles.frames.values.sorted { $0.nodeID < $1.nodeID }
    let v = zoom.viewport
    let width = Int(view.width * displayScale), height = Int(view.height * displayScale)
    guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("no bitmap") }
    // LM11 review: the renderer draws in the context's user space, so the 2×
    // is the context's transform (without it the canvas filled a quarter).
    bitmap.scaleBy(x: displayScale, y: displayScale)
    // UI11b: the bundles along their routes, made once (as the app does, off the frame).
    let routes = bundles.map { set in
        WholeMapRouting.route(set.bundles, obstacles: Dictionary(uniqueKeysWithValues: frames.map { ($0.nodeID, $0.grid.content) }),
                              cell: WholeMapRouting.cell(width: frames.map(\.grid.content.maxX).max() ?? 1, height: frames.map(\.grid.content.maxY).max() ?? 1)).routes
    }
    var times: [Double] = [], closures: [Double] = []
    var oncePerRun = true
    var last = Counts()
    for run in 0..<45 {
        let counts = Counts()
        let canvas = Canvas { context, _ in
            let start = DispatchTime.now().uptimeNanoseconds
            var context = context
            counts.calls += 1
            for frame in frames {
                let grid = frame.grid
                let left = (grid.content.x - v.x) * v.scale, top = (grid.content.y - v.y) * v.scale
                switch WholeMapTileDrawing.draw(frame, left: left, top: top, pixels: grid.side * v.scale, gap: grid.gap * v.scale,
                                                view: view, displayScale: displayScale, muted: muted, context: &context) {
                case .offscreen: continue
                case .filled: counts.drawn += 1; counts.tiles += grid.count
                case .tiles(let rows, let columns): counts.drawn += 1; counts.tiles += rows.count * columns.count
                }
                // UI8: each frame's title and count, as the map draws them at rest.
                let band = 18 * v.scale
                WholeMapTileDrawing.drawFrameTitle(frame.nodeID, files: grid.count,
                                                   in: CGRect(x: left, y: top - band, width: grid.content.width * v.scale,
                                                              height: grid.content.height * v.scale + band),
                                                   header: band, size: 11, weight: .medium, text: muted, muted: muted, context: &context)
            }
            if let bundles {
                // MZ2: the lines as the canvas draws them (routes, else border to border).
                let rects = Dictionary(uniqueKeysWithValues: frames.map { ($0.nodeID, $0.grid.content) })
                let drawn = WholeMapLines.polylines(bundles.bundles, routes: routes, pending: false, frames: rects)
                WholeMapTileDrawing.drawBundles(bundles.bundles, lines: drawn, lit: [], color: muted, likelyColor: muted,
                                                point: { CGPoint(x: ($0.x - v.x) * v.scale, y: ($0.y - v.y) * v.scale) }, context: &context)
            }
            if let lines {
                let rects = Dictionary(uniqueKeysWithValues: frames.map { ($0.nodeID, $0.grid.content) })
                WholeMapTileDrawing.drawFileLines(lines.lines, from: lines.from, tiles: tiles, boxes: rects, scale: v.scale, far: { _ in nil },
                                                  routes: routes, point: { CGPoint(x: ($0.x - v.x) * v.scale, y: ($0.y - v.y) * v.scale) },
                                                  view: view, palette: linePalette, context: &context)
            }
            counts.closure = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }.frame(width: view.width, height: view.height)
        bitmap.clear(CGRect(x: 0, y: 0, width: view.width, height: view.height))
        let start = DispatchTime.now().uptimeNanoseconds
        ImageRenderer(content: canvas).render(rasterizationScale: displayScale) { _, draw in draw(bitmap) }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        if counts.calls != 1 { oncePerRun = false }
        if run >= 5 { times.append(ms); closures.append(counts.closure) }
        last = counts
    }
    // The last run's pixels: some must be lit.
    var lit = 0
    if let data = bitmap.data {
        let bytes = data.bindMemory(to: UInt8.self, capacity: bitmap.bytesPerRow * height)
        for row in 0..<height {
            for column in 0..<width where bytes[row * bitmap.bytesPerRow + column * 4 + 3] != 0 { lit += 1 }
        }
    }
    return Measured(p50: percentile(times, 0.5), p95: percentile(times, 0.95), closureP95: percentile(closures, 0.95),
                    drawn: last.drawn, tiles: last.tiles, litPixels: lit, oncePerRun: oncePerRun)
}

@main struct TileRenderProbe {
    @MainActor static func main() throws {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            FileHandle.standardError.write(Data("usage: measure-tile-render <dir> [budget ms] [--strict]\n".utf8)); exit(2)
        }
        let strict = arguments.contains("--strict")
        let numbers = arguments.dropFirst(2).compactMap(Double.init)
        let budget = numbers.first ?? 8, ceiling = strict ? budget : 3 * budget
        let url = URL(fileURLWithPath: arguments[1]).appendingPathComponent("excalidraw.structure.json")
        let publication = try ArchitecturePublication.decode(Data(contentsOf: url))
        var rows: [[String: Any]] = []
        var over = false, failed = false
        // FU3 (LM11's review): which cases went over or drew nothing, for the line that says so.
        var named: [String] = []
        for total in [10_000, 100_000] {
            let tiles = try map(total: total, publication: publication)
            let placed = tiles.frames.values.reduce(0) { $0 + $1.grid.count }
            for (index, zoom) in zooms(tiles).enumerated() {
                // Over budget: measured again, up to three times, the best kept.
                // MS6: fit with the canvas's 400 bundles over the tiles.
                // MZ8: the 12 pt pitch with the bundles and a pointed file's 200 lines together.
                let lines = zoom.name == "fit" || index == 2 ? try bundles(tiles) : nil
                let edges = index == 2 ? fileLines(tiles) : nil
                var result = measure(tiles, zoom, bundles: lines, lines: edges), attempts = 1
                while result.p95 > budget, attempts < 3 {
                    let again = measure(tiles, zoom, bundles: lines, lines: edges)
                    if again.p95 < result.p95 { result = again }
                    attempts += 1
                }
                let empty = result.drawn == 0 || result.tiles == 0 || result.litPixels == 0 || !result.oncePerRun
                over = over || result.p95 > budget
                failed = failed || empty || result.p95 > ceiling
                if empty { named.append("\(total) files at \(zoom.name): drew nothing") }
                else if result.p95 > budget { named.append("\(total) files at \(zoom.name): p95 \((result.p95 * 100).rounded() / 100) ms") }
                rows.append(["files": total, "placed": placed, "frames": tiles.frames.count, "zoom": zoom.name,
                             "bundles": lines?.bundles.count ?? 0, "file_lines": edges?.lines.count ?? 0,
                             "frames_drawn": result.drawn, "tile_cells_in_view": result.tiles, "lit_pixels": result.litPixels,
                             "drew_once_a_run": result.oncePerRun, "attempts": attempts,
                             "p50_ms": (result.p50 * 100).rounded() / 100, "p95_ms": (result.p95 * 100).rounded() / 100,
                             "closure_p95_ms": (result.closureP95 * 100).rounded() / 100])
            }
        }
        let report: [String: Any] = ["budget_ms": budget, "ceiling_ms": ceiling, "strict": strict,
                                     "view": [view.width, view.height], "scale": displayScale,
                                     "over_budget": over, "failed": failed, "runs": rows]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        if failed || over {
            var load = [Double](repeating: 0, count: 3)
            let loaded = getloadavg(&load, 3) == 3 ? String(format: "load %.2f %.2f %.2f", load[0], load[1], load[2]) : "load unknown"
            let verdict = failed ? "FAIL (ceiling \(ceiling) ms)" : "WARNING: over the \(budget) ms budget (a busy machine, or a regression)"
            let note = "\(verdict); \(named.joined(separator: "; ")); \(loaded)"
            FileHandle.standardError.write(Data("\(note)\n".utf8) + data + Data("\n".utf8))
        }
        exit(failed ? 1 : 0)
    }
}
