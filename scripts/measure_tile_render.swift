import AtlasCore
import CoreGraphics
import Foundation
import SwiftUI

// LM11: the whole map's tile layer drawn off screen, as the canvas draws it
// (`WholeMapTileDrawing`, shared with `WorkspaceCanvasView`). It draws a
// corpus publication's whole scene holding 10,000 and 100,000 files, at four
// zooms: fit, and the largest frame at a 4, 12 and 32 pt tile pitch. Each is
// drawn into one 1440 × 900 pt, 2× bitmap 40 times after 5 warm-ups. A JSON
// report goes to stdout, and the exit status is 1 when a p95 exceeds the
// budget (8 ms, the plan's per-frame budget; build with -O).
//
// Frames' rectangles, titles, labels, marks and tokens aren't drawn: this is
// the tile layer, the part that grows with the files.
//
// Usage: measure-tile-render <fixtures/Architecture dir> [budget ms]

private let view = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let displayScale = 2.0
private let muted = Color(.sRGB, red: 0xa8 / 255, green: 0x99 / 255, blue: 0x84 / 255)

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
    return WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input), files: set)
}

private struct Zoom { let name: String; let viewport: WorkspaceViewport }

/// Fit, then the largest frame centred at a 4, 12 and 32 pt pitch.
private func zooms(_ tiles: WholeMapTiles) -> [Zoom] {
    let frames = tiles.frames.values.filter { $0.grid.count > 0 }
    let minX = frames.map(\.grid.content.x).min() ?? 0, minY = frames.map(\.grid.content.y).min() ?? 0
    let maxX = frames.map(\.grid.content.maxX).max() ?? 1, maxY = frames.map(\.grid.content.maxY).max() ?? 1
    let fit = 0.95 * min(view.width / (maxX - minX), view.height / (maxY - minY))
    var out = [Zoom(name: "fit", viewport: WorkspaceViewport(x: (minX + maxX) / 2 - view.width / 2 / fit,
                                                              y: (minY + maxY) / 2 - view.height / 2 / fit, scale: fit))]
    if let largest = frames.max(by: { $0.grid.count < $1.grid.count }) {
        let c = largest.grid.content
        for pitch in [4.0, 12, 32] {
            let scale = pitch / largest.grid.side
            out.append(Zoom(name: "pitch \(Int(pitch))", viewport: WorkspaceViewport(
                x: c.x + c.width / 2 - view.width / 2 / scale, y: c.y + c.height / 2 - view.height / 2 / scale, scale: scale)))
        }
    }
    return out
}

/// What a pass drew, and how long the canvas's closure took (building the
/// paths and issuing the fills, the part on the main actor in the app).
private final class Counts: @unchecked Sendable { var calls = 0, drawn = 0, tiles = 0, closure = 0.0 }

private struct Measured { let p50: Double; let p95: Double; let closureP95: Double; let drawn: Int; let tiles: Int }

private func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count) * p).rounded(.up)) - 1))]
}

/// Each run renders a new canvas (an `ImageRenderer` replays a canvas it drew
/// before), so a run's time includes the renderer's setup: it errs high.
@MainActor private func measure(_ tiles: WholeMapTiles, _ zoom: Zoom) -> Measured {
    let frames = tiles.frames.values.sorted { $0.nodeID < $1.nodeID }
    let v = zoom.viewport
    let width = Int(view.width * displayScale), height = Int(view.height * displayScale)
    guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("no bitmap") }
    var times: [Double] = [], closures: [Double] = []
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
                case .offscreen: break
                case .filled: counts.drawn += 1; counts.tiles += grid.count
                case .tiles(let rows, let columns): counts.drawn += 1; counts.tiles += rows.count * columns.count
                }
            }
            counts.closure = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }.frame(width: view.width, height: view.height)
        bitmap.clear(CGRect(x: 0, y: 0, width: width, height: height))
        let start = DispatchTime.now().uptimeNanoseconds
        ImageRenderer(content: canvas).render(rasterizationScale: displayScale) { _, draw in draw(bitmap) }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        if counts.calls != 1 { FileHandle.standardError.write(Data("\(zoom.name): the canvas drew \(counts.calls) times\n".utf8)) }
        if run >= 5 { times.append(ms); closures.append(counts.closure) }
        last = counts
    }
    return Measured(p50: percentile(times, 0.5), p95: percentile(times, 0.95), closureP95: percentile(closures, 0.95),
                    drawn: last.drawn, tiles: last.tiles)
}

@main struct TileRenderProbe {
    @MainActor static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else { FileHandle.standardError.write(Data("usage: measure-tile-render <dir> [ms]\n".utf8)); exit(2) }
        let budget = arguments.count >= 3 ? Double(arguments[2]) ?? 8 : 8
        let url = URL(fileURLWithPath: arguments[1]).appendingPathComponent("excalidraw.structure.json")
        let publication = try ArchitecturePublication.decode(Data(contentsOf: url))
        var rows: [[String: Any]] = []
        var over = false
        for total in [10_000, 100_000] {
            let tiles = try map(total: total, publication: publication)
            let placed = tiles.frames.values.reduce(0) { $0 + $1.grid.count }
            for zoom in zooms(tiles) {
                let result = measure(tiles, zoom)
                over = over || result.p95 > budget
                rows.append(["files": total, "placed": placed, "frames": tiles.frames.count, "zoom": zoom.name,
                             "frames_drawn": result.drawn, "tile_cells_in_view": result.tiles,
                             "p50_ms": (result.p50 * 100).rounded() / 100, "p95_ms": (result.p95 * 100).rounded() / 100,
                             "closure_p95_ms": (result.closureP95 * 100).rounded() / 100])
            }
        }
        let report: [String: Any] = ["budget_ms": budget, "view": [view.width, view.height], "scale": displayScale,
                                     "over_budget": over, "runs": rows]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        exit(over ? 1 : 0)
    }
}
