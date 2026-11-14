import AtlasCore
import Foundation
import SwiftUI

// MZ1: the whole map's lines between frames, through new file sets, summaries and layouts.
extension ArchitectureMapFixtures {
    /// MZ1: the lines between frames never blink: a new file set keeps the last
    /// summary's lines until its own arrives; a summary that barely moved the counts
    /// lays nothing out again; routes still good for a layout stay drawn.
    @MainActor static func wholeLines(_ map: ArchitectureMapController) async throws {
        let id = "p-atlas"
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let scene = try requireScene(map, id).scene
        let owners = Array(scene.frames.filter { $0.role == .entity }.prefix(3).map(\.entityID))
        func read(_ revision: Int, generation: Int) async throws {
            map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: UInt64(generation))])
            let request = try unwrap(map.wholeFileRequests.first, "the files of revision \(revision) are read")
            map.applyWholeFiles(try wholePage(revision: revision, total: 352, first: 0, owners: owners,
                                              runs: [(0, 40), (1, 300), (2, 7), (-1, 5)], next: nil), for: request)
            await map.settle()
            try check(map.tileFiles[id]?.revision == revision, "revision \(revision) is shown")
        }
        func summary(_ revision: Int, _ weights: (Int, Int)) throws -> WholeMapEdgeSummary {
            try WholeMapEdgeSummary(.object(["revision": .number(Double(revision)), "owners": .array(owners.map(JSONValue.string)),
                "pairs": .array([.array([.number(0), .number(1), .number(Double(weights.0)), .number(0)]),
                                 .array([.number(1), .number(2), .number(Double(weights.1)), .number(0)])]),
                "totals": .object(["exact": .number(Double(weights.0 + weights.1)), "likely": .number(0)]),
                "unresolved": .object([:]), "truncated": .bool(false)]))
        }
        func answer(_ revision: Int, _ weights: (Int, Int)) async throws {
            let asked = try unwrap(map.wholeEdgeSummaryRequests.first { $0.projectID == id && $0.revision == revision },
                                   "the summary of revision \(revision) is asked")
            map.applyEdgeSummary(try summary(revision, weights), for: asked)
            // MZ1 review: between the summary and its layout no line is drawn without a route (it would vanish again).
            if let set = map.bundles[id] {
                let routes = map.bundleRoutes[id]
                try check(routes?.pending == true || set.bundles.allSatisfy { routes?.routes[WholeMapRoutes.Key($0.a, $0.b)] != nil },
                          "no unrouted line drawn while the summary of revision \(revision) is laid out")
            }
            await map.settle()
        }
        func routed() async throws {
            try await until("the lines are routed") { map.bundleRoutes[id].map { !$0.pending } ?? false }
        }
        try await read(11, generation: 51)
        try await answer(11, (40, 10))
        try await routed()
        let first = try unwrap(map.bundles[id], "lines once the summary came")
        try check(first.bundles.count == 2 && map.bundleRoutes[id]?.routes.count == 2, "two lines, both routed")
        // A new file set: the lines stay, routed, until its own summary comes.
        let layouts = map.relayouts[id] ?? 0
        try await read(12, generation: 52)
        try check((map.relayouts[id] ?? 0) == layouts + 1, "the new set is laid out")
        try check(map.bundles[id] == first, "the last summary's lines stay while the new one is asked")
        try check(map.bundleRoutes[id]?.routes.count == 2, "and their routes, the layout unchanged")
        // A summary that barely moved: no layout, the lines' counts follow.
        try await answer(12, (44, 11))
        try check((map.relayouts[id] ?? 0) == layouts + 1, "a few more imports lay nothing out again")
        try check(map.bundles[id]?.bundles.map(\.total).sorted() == [11, 44], "the new counts are drawn")
        try check(map.bundleRoutes[id]?.routes.count == 2, "the routes stay")
        // One that doubles a pair lays the map out again.
        try await read(13, generation: 53)
        try await answer(13, (90, 11))
        try check((map.relayouts[id] ?? 0) == layouts + 3, "a doubled pair lays the map out again")
        try await routed()
        try check(map.bundleRoutes[id]?.routes.count == 2, "routed again")
        // Off the whole map the lines go.
        map.setLevel(projectID: id, .standard)
        await map.settle()
        try check(map.bundles[id] == nil && map.bundleRoutes[id] == nil, "no lines off the whole map")
        // A line with no route is drawn from border to border, never across its frames.
        let ends = WholeMapTileDrawing.borderToBorder(CGPoint(x: 50, y: 50), CGPoint(x: 250, y: 50),
                                                       CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 200, y: 0, width: 100, height: 100))
        try check(ends.map { $0.0 == CGPoint(x: 100, y: 50) && $0.1 == CGPoint(x: 200, y: 50) } == true, "border to border: \(String(describing: ends))")
        try check(WholeMapTileDrawing.borderToBorder(CGPoint(x: 50, y: 50), CGPoint(x: 120, y: 50),
                                                     CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 90, y: 0, width: 60, height: 100)) == nil,
                  "overlapping frames: no line")
        print("PASS MZ1 lines: kept through a new file set and a summary that barely moved (no layout), routes kept for an unchanged layout, border to border without a route")
    }
}
