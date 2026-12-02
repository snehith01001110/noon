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
        // MZ7: as the camera rests, the lines drawn are the heaviest with an end in view;
        // routes kept for the layout stay, so a line back in view needs no new route.
        let frameOf = try requireScene(map, id).scene.frameByOwner
        let f0 = try unwrap(frameOf[owners[0]], "owner 0's frame"), f2 = try unwrap(frameOf[owners[2]], "owner 2's frame")
        map.wantBundles(projectID: id, inView: [f0])
        try check(map.bundles[id]?.bundles.count == 1 && map.bundles[id]?.bundles.first.map { $0.a == f0 || $0.b == f0 } == true,
                  "only the line with an end in view")
        try check(map.bundleRoutes[id]?.routes[WholeMapRoutes.Key(first.bundles[0].a, first.bundles[0].b)] != nil
                  || map.bundleRoutes[id]?.pending == false, "its route kept")
        let routing = map.bundles[id]
        map.wantBundles(projectID: id, inView: [f0])
        try check(map.bundles[id] == routing, "resting again on the same view changes nothing")
        try await routed()
        let before = try unwrap(map.bundleRoutes[id]?.routes, "the one line's route")
        map.wantBundles(projectID: id, inView: [f0, f2])
        try check(map.bundles[id]?.bundles.count == 2, "both lines with both ends' frames in view")
        try await routed()
        // MZ7 review: a line still drawn keeps its route when the view's set changes.
        for (key, route) in before { try check(map.bundleRoutes[id]?.routes[key] == route, "the line still drawn keeps its route") }
        try check(!(map.bundles[id]?.systems.isEmpty ?? true) || Set(owners.compactMap { frameOf[$0] }).count < 2,
                  "lines between systems folded too")
        map.wantBundles(projectID: id, inView: Set(try requireScene(map, id).frames.keys))
        try await routed()
        try check(map.bundles[id]?.bundles == first.bundles, "the whole view draws what it did")
        // MZ8: a file's lines are of one file set: a new one asks again (below).
        let pointed = try unwrap(map.tileFiles[id]?.path(of: 0), "a file")
        map.wantFileLines(projectID: id, path: pointed)
        let lineAsk = try unwrap(map.fileLineRequests.first { $0.projectID == id }, "its lines are asked")
        map.applyFileLines(try WholeMapFileEdges(.object(["revision": .number(11), "path": .string(pointed), "imports": .array([]),
            "imported_by": .array([]), "imports_count": .number(0), "imported_by_count": .number(0), "truncated": .bool(false)])), for: lineAsk)
        try check(map.fileLines[id]?.shownFor == lineAsk, "shown for revision 11")
        // A new file set: the lines stay, routed, until its own summary comes.
        let layouts = map.relayouts[id] ?? 0
        try await read(12, generation: 52)
        try check((map.relayouts[id] ?? 0) == layouts + 1, "the new set is laid out")
        try check(map.bundles[id] == first, "the last summary's lines stay while the new one is asked")
        try check(map.bundleRoutes[id]?.routes.count == 2, "and their routes, the layout unchanged")
        let reasked = try unwrap(map.fileLineRequests.first { $0.projectID == id }, "a new file set asks for the file's lines again")
        try check(reasked.revision == 12 && reasked.path == pointed && map.fileLines[id]?.edges == nil, "at its revision; the old lines go")
        map.wantFileLines(projectID: id, path: nil)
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
        let ends = WholeMapLines.borderToBorder(SceneRect(x: 0, y: 0, width: 100, height: 100), SceneRect(x: 200, y: 0, width: 100, height: 100))
        try check(ends.map { $0.0 == GraphPoint(x: 100, y: 50) && $0.1 == GraphPoint(x: 200, y: 50) } == true, "border to border: \(String(describing: ends))")
        try check(WholeMapLines.borderToBorder(SceneRect(x: 0, y: 0, width: 100, height: 100), SceneRect(x: 90, y: 0, width: 60, height: 100)) == nil,
                  "overlapping frames: no line")
        print("PASS MZ1 lines: kept through a new file set and a summary that barely moved (no layout), routes kept for an unchanged layout, border to border without a route; MZ7: chosen among the frames in view, folded by system; MZ8: a new file set asks for a file's lines again")
    }

    /// MZ3: a system holding a single frame is that frame: it selects and opens as the
    /// system, holds its files at full size, and its files are placed, marked and
    /// shared as any frame's.
    @MainActor static func oneFrameSystems(_ map: ArchitectureMapController) async throws {
        let id = "p-atlas"
        // EM1: the last case's task added a file, another system's: unlisted, it isn't drawn.
        map.setListedSessions([])
        map.setLevel(projectID: id, .whole)
        await map.settle()
        // A system's child: once only it holds files, the system holds a single frame, its.
        let before = try unwrap(map.projection(id), "the projection").scene(ArchitectureSceneRequest(contextID: nil, level: .whole), fileCounts: nil)
        let child = try unwrap(before.frames.first { $0.role == .entity && $0.groupNodeID != nil }, "a system's child frame")
        let owner = child.entityID, systemNode = try unwrap(child.groupNodeID, "its system")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 61)])
        let request = try unwrap(map.wholeFileRequests.first, "its files are read")
        map.applyWholeFiles(try wholePage(revision: 21, total: 30, first: 0, owners: [owner], runs: [(0, 30)], next: nil), for: request)
        await map.settle()
        let scene = try requireScene(map, id).scene
        let root = try unwrap(scene.frames.first { $0.nodeID == systemNode }, "the system")
        try check(root.groupNodeID == nil && root.role == .entity && root.members.contains(owner), "one frame, its own, holding the child")
        try check(!scene.frames.contains { $0.groupNodeID == root.nodeID }, "it holds no frames")
        try check(scene.entityByNode[root.nodeID] == root.entityID && root.members.first == root.entityID, "it stands for its system")
        try check(scene.frameByOwner[owner] == root.nodeID, "the child's files are in it")
        let laidOut = try requireScene(map, id)
        let tiles = try unwrap(map.tiles[id]?.frames[root.nodeID], "its tiles")
        let rect = try unwrap(laidOut.frames[root.nodeID], "laid out")
        let size = WholeFrameSize.size(files: 30)
        try check(tiles.grid.count == 30 && tiles.grid.side == 24 && rect.width == size.width && rect.height == size.height,
                  "sized to its 30 files, tiles at full size")
        try check(map.selection(for: .card(root.nodeID), projectID: id) == .entity(projectID: id, entityID: root.entityID), "it selects the system")
        try check(map.frameNode(projectID: id, entityID: root.entityID) == root.nodeID, "the system's frame is it")
        map.open(projectID: id, entityID: root.entityID)
        try check(map.navigation[id]?.frames == [root.nodeID], "opening it is one step")
        map.back(projectID: id)
        try check(map.navigation[id]?.frames == [], "and Back returns")
        try check(map.tilePlace(projectID: id, frameNode: root.nodeID, file: 0) == root.title, "an agent on it is in the system")
        try check(map.tileDetails(projectID: id, file: 0)?.name == "f0.swift", "its tiles name their files")
        let set = try unwrap(map.tileFiles[id], "the set")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 61, overlays: 40)])
        let live = try unwrap(map.wholeLiveRequests.first, "the overlays are read")
        map.applyWholeLive(try WholeMapLive(.object(["status": .string("complete"), "revision": .number(1), "sessions": .array([
            .object(["session": .string("task-a"), "live": .bool(true), "revision": .number(1), "truncated": .bool(false),
                     "files": .array([.array([.string(set.path(of: 0)), .string("modified")])])]),
            .object(["session": .string("task-b"), "live": .bool(true), "revision": .number(1), "truncated": .bool(false),
                     "files": .array([.array([.string(set.path(of: 0)), .string("modified")])])])])])), for: live)
        map.setListedSessions(["task-a", "task-b"])
        await map.settle(); await map.settleMarks()
        try check(map.liveMarks[id]?[root.nodeID]?.count == 2 && map.sharedTiles[id] == [root.nodeID: [0]], "marked and shared on it")
        // MZ3 review: what it holds is found through it (drilling, the communities' names).
        for member in root.members { try check(map.frameNode(projectID: id, entityID: member) == root.nodeID, "\(member) is found in it") }
        let community = try WholeMapCommunities(.object(["revision": .number(21), "status": .string("complete"), "communities": .array([
            .object(["rank": .number(0), "owners": .array([.string(owner)]), "files": .number(30), "hubs": .array([])])])]))
        try check(map.communityName(projectID: id, community.communities[0]) == root.title, "a community of its files is named for it")
        // MZ5a: wherever tiles can be pointed at (6 pt), the whole map's floors give the
        // room and nothing is inset; zoomed out further, frames are inset but not moved.
        let blocks = map.blocks(groups: [("", [id])], aspect: 1.6).blocks
        let block = try unwrap(blocks.first { $0.projectID == id }, "a block")
        let pickable = ArchitectureMapController.pickableTile / tiles.grid.side
        try check(laidOut.room(root.nodeID, scale: pickable) == 0 && laidOut.systemShowsFrames(scale: pickable), "no inset where tiles can be pointed at")
        try check(laidOut.room(root.nodeID, scale: 0.12) > 0, "an inset zoomed out")
        let last = tiles.grid.count - 1, cell = tiles.grid.cell(last)
        let hit = try unwrap(map.tileHit(block.world(GraphPoint(x: cell.x + 2, y: cell.y + 2)), in: blocks, scale: pickable), "a tile")
        try check(hit.frame == root.nodeID && hit.file == Int(tiles.files[last]), "the tile drawn is the one found")
        try check(WholeMapRoom.reach(GraphPoint(x: rect.x, y: rect.y + 10), rect, inset: 3).x == rect.x + 3, "a line reaches the box as drawn")
        // MZ10 review: a map still being laid out holds no saved camera to a range.
        let header = map.blocks(groups: [("", ["p-unlaid"])], aspect: 1.6).blocks
        try check(!header.isEmpty && header.allSatisfy { $0.laidOut == nil } && !map.laidOutForZoomRange(header, collapsed: []),
                  "a header-only block isn't ready for the range")
        try check(!map.laidOutForZoomRange([block] + header, collapsed: []), "nor a scope with one project still coming")
        try check(map.laidOutForZoomRange([block], collapsed: []), "a laid-out whole map with its tiles is")
        try check(map.laidOutForZoomRange([block] + header, collapsed: ["p-unlaid"]), "a collapsed project doesn't hold it back")
        // MZ10: a restored camera zoomed far out lands in the range (half of fit) about the
        // view's middle; the range reaches 64 pt tiles.
        let view = GraphSize(width: 1200, height: 800)
        let fit = WorkspaceViewport.fitting(block.frame, in: view, padding: 24)
        let smallest = map.tiles[id]?.frames.values.map(\.grid.side).filter { $0 > 0 }.min()
        let range = WorkspaceViewport.zoomRange(fit: min(2, fit.scale), smallestTile: smallest)
        let restored = WorkspaceViewport(x: -1e6, y: -1e6, scale: 1e-6).clamped(to: range, anchoredAt: GraphPoint(x: 600, y: 400))
        try check(range.contains(restored.scale) && restored.scale == range.lowerBound, "a far-out camera lands at half of fit: \(restored.scale)")
        try check(smallest.map { range.upperBound * $0 >= 64 - 1e-9 } ?? false, "zoom reaches 64 pt tiles")
        print("PASS MZ3 one-frame systems: one box standing for its system, sized to its files, selected, opened and backed out of, its files placed, named, marked and shared; MZ10: a restored far-out camera lands in range")
    }

    /// MZ8: a file's own lines: asked once for the file pointed at, a reply for another file
    /// or revision ignored, kept replies drawn at once, a failure retried, an older runtime
    /// asked nothing (called from the tiles' case, with its file set and frame).
    @MainActor static func fileLines(_ map: ArchitectureMapController, id: String, set set0: WholeMapFileSet,
                                     frame: WholeMapTiles.Frame, node: String, owner: String) async throws {
            // MZ8: a file's own lines: the file pointed at (or selected) is asked once.
            var lineWants = 0
            map.onFileLinesWant = { lineWants += 1 }
            let pointed = set0.path(of: Int(frame.files[0])), imported = set0.path(of: Int(frame.files[1]))
            map.wantFileLines(projectID: id, path: pointed)
            let lineRequest = try unwrap(map.fileLineRequests.first, "a file-lines request")
            try check(lineRequest.path == pointed && lineRequest.revision == 5 && lineWants == 1, "the file at the set's revision")
            map.wantFileLines(projectID: id, path: pointed)
            try check(map.fileLineRequests == [lineRequest] && lineWants == 1, "resting on it again asks once")
            func reply(_ path: String, revision: Int = 5) throws -> WholeMapFileEdges {
                try WholeMapFileEdges(.object(["revision": .number(Double(revision)), "path": .string(path),
                    "imports": .array([.array([.string(imported), .string(owner), .string("exact")])]),
                    "imported_by": .array([.array([.string(set0.path(of: Int(frame.files[2]))), .string(owner), .string("likely")])]),
                    "imports_count": .number(1), "imported_by_count": .number(1), "truncated": .bool(false)]))
            }
            // A reply for another file, or another revision, is never drawn.
            map.applyFileLines(try reply(imported), for: lineRequest)
            try check(map.fileLines[id]?.edges == nil && map.drawnFileLines(id) == nil, "a reply for another file is ignored")
            map.wantFileLines(projectID: id, path: imported)
            map.wantFileLines(projectID: id, path: pointed)
            let lineAgain = try unwrap(map.fileLineRequests.first, "asked again")
            try check(lineAgain.attempt > lineRequest.attempt, "a new request")
            map.applyFileLines(try reply(pointed, revision: 4), for: lineAgain)
            try check(map.fileLines[id]?.edges == nil, "a reply of another revision is ignored")
            map.wantFileLines(projectID: id, path: nil)
            map.wantFileLines(projectID: id, path: pointed)
            let third = try unwrap(map.fileLineRequests.first, "asked for the file once more")
            map.applyFileLines(try reply(pointed), for: third)
            let drawnLines = try unwrap(map.drawnFileLines(id), "its lines")
            try check(drawnLines.from == (node, 0) && drawnLines.more == 0, "from its tile, all drawn")
            try check(drawnLines.lines == [WholeMapFileLine(frame: node, tile: 1, imports: true, likely: false),
                                           WholeMapFileLine(frame: node, tile: 2, imports: false, likely: true)], "to the tiles it imports and that import it")
            map.wantFileLines(projectID: id, path: pointed)
            try check(map.fileLineRequests.isEmpty && map.drawnFileLines(id) != nil, "shown lines aren't asked again")
            // Pointing elsewhere drops them at once; nothing pointed at, nothing asked.
            map.wantFileLines(projectID: id, path: imported)
            try check(map.drawnFileLines(id) == nil, "another file's lines are never drawn for it")
            map.wantFileLines(projectID: id, path: nil)
            try check(map.fileLineRequests.isEmpty && map.fileLines[id]?.edges == nil, "nothing pointed at, nothing asked")
            // MZ8 review: a file pointed at again (the selected one when a hover ends) is drawn
            // at once from its kept reply, with no request.
            map.wantFileLines(projectID: id, path: pointed)
            try check(map.fileLineRequests.isEmpty && map.drawnFileLines(id)?.lines.count == 2, "kept lines drawn again at once")
            // A failure is asked again after a backoff while the file is still wanted.
            let thirdFile = set0.path(of: Int(frame.files[3]))
            let retryDelay = map.wholeRetryDelay
            map.wholeRetryDelay = { _ in .milliseconds(20) }
            map.wantFileLines(projectID: id, path: thirdFile)
            let failing = try unwrap(map.fileLineRequests.first, "a third file asked")
            map.failFileLines(code: "busy", for: failing)
            try check(map.fileLineRequests.isEmpty && map.fileLines[id]?.path == thirdFile, "still wanted after a failure")
            for _ in 0..<100 where map.fileLineRequests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            let retriedLines = try unwrap(map.fileLineRequests.first, "a failure is asked again by itself")
            try check(retriedLines.path == thirdFile && retriedLines.attempt > failing.attempt, "the same file, asked again")
            map.wholeRetryDelay = retryDelay
            // A runtime that can't answer (no `map_file_edges_v1`) is never asked again.
            let unsupported = retriedLines
            map.failFileLines(code: "unsupported", for: unsupported)
            let wantsThen = lineWants
            map.wantFileLines(projectID: id, path: imported)
            map.wantFileLines(projectID: id, path: thirdFile)
            try check(map.fileLineRequests.isEmpty && lineWants == wantsThen && map.drawnFileLines(id) == nil, "an older runtime is asked nothing")
            map.fileLines[id] = nil
    }

    /// AL1: the files agents stand on: each asked once, several at once beside the
    /// pointer's, a reply drawn from its tile, the pointer's own file left to the pointer,
    /// a file read for the pointer shown at once, one left dropped, a failure retried,
    /// an older runtime asked nothing.
    @MainActor static func agentFileLines(_ map: ArchitectureMapController, id: String, set set0: WholeMapFileSet,
                                          frame: WholeMapTiles.Frame, node: String, owner: String) async throws {
        var wants = 0
        map.onFileLinesWant = { wants += 1 }
        let a = set0.path(of: Int(frame.files[0])), b = set0.path(of: Int(frame.files[1])), c = set0.path(of: Int(frame.files[2]))
        func reply(_ path: String, revision: Int = 5) throws -> WholeMapFileEdges {
            try WholeMapFileEdges(.object(["revision": .number(Double(revision)), "path": .string(path),
                "imports": .array([.array([.string(c), .string(owner), .string("exact")])]), "imported_by": .array([]),
                "imports_count": .number(1), "imported_by_count": .number(0), "truncated": .bool(false)]))
        }
        map.wantAgentFileLines(projectID: id, paths: [a, b])
        let asked = map.fileLineRequests
        try check(Set(asked.map(\.path)) == [a, b] && asked.allSatisfy { $0.revision == 5 } && wants == 1, "each agent's file asked once: \(asked)")
        map.wantAgentFileLines(projectID: id, paths: [a, b])
        try check(map.fileLineRequests == asked && wants == 1, "standing still asks nothing more")
        let forA = try unwrap(asked.first { $0.path == a }, "a's request")
        map.applyAgentFileLines(try reply(b), for: forA)
        try check(map.drawnAgentFileLines(id).isEmpty, "a reply for another file is ignored")
        map.applyFileLines(try reply(a, revision: 4), for: forA)
        try check(map.drawnAgentFileLines(id).isEmpty, "a reply of another revision is ignored")
        map.wantAgentFileLines(projectID: id, paths: [b])
        map.wantAgentFileLines(projectID: id, paths: [a, b])
        let again = try unwrap(map.fileLineRequests.first { $0.path == a }, "a asked again")
        map.applyFileLines(try reply(a), for: again) // through the coordinator's way in
        let drawn = map.drawnAgentFileLines(id)
        try check(drawn.count == 1 && drawn[0].from == (node, 0)
                  && drawn[0].lines == [WholeMapFileLine(frame: node, tile: 2, imports: true, likely: false)], "a's lines from its tile")
        // The pointer on the same file draws it as its own; the agent's copy steps aside.
        map.wantFileLines(projectID: id, path: a)
        let pointer = try unwrap(map.fileLines[id]?.requested, "the pointer asks for its file")
        map.applyFileLines(try reply(a), for: pointer)
        try check(map.drawnFileLines(id) != nil && map.drawnAgentFileLines(id).isEmpty, "the pointer's file is drawn once, as the pointer's")
        map.wantFileLines(projectID: id, path: nil)
        try check(map.drawnAgentFileLines(id).count == 1, "and the agent's again once the pointer leaves")
        // A file the pointer read is shown at once when an agent stands on it.
        map.wantAgentFileLines(projectID: id, paths: [])
        try check(map.agentFileLines[id] == nil && map.drawnAgentFileLines(id).isEmpty, "no agents, nothing kept or drawn")
        map.wantAgentFileLines(projectID: id, paths: [a])
        try check(map.drawnAgentFileLines(id).count == 1 && !map.fileLineRequests.contains { $0.path == a }, "a file read before is drawn with no request")
        // A failure is asked again after a backoff while an agent still stands there.
        let retryDelay = map.wholeRetryDelay
        map.wholeRetryDelay = { _ in .milliseconds(20) }
        map.wantAgentFileLines(projectID: id, paths: [a, c])
        let failing = try unwrap(map.fileLineRequests.first { $0.path == c }, "c asked")
        map.failFileLines(code: "busy", for: failing)
        try check(!map.fileLineRequests.contains { $0.path == c }, "not asked straight away")
        map.wantAgentFileLines(projectID: id, paths: [a, b, c])
        try check(!map.fileLineRequests.contains { $0.path == c }, "another agent moving doesn't skip its backoff")
        for _ in 0..<100 where !map.fileLineRequests.contains(where: { $0.path == c }) { try await Task.sleep(for: .milliseconds(5)) }
        let retried = try unwrap(map.fileLineRequests.first { $0.path == c }, "a failure is asked again by itself")
        try check(retried.attempt > failing.attempt, "the same file, asked again")
        map.wholeRetryDelay = retryDelay
        map.failFileLines(code: "unsupported", for: retried)
        map.wantAgentFileLines(projectID: id, paths: [a])
        map.wantAgentFileLines(projectID: id, paths: [a, c])
        try check(!map.fileLineRequests.contains { $0.path == c }, "an older runtime is asked nothing for it")
        map.agentFileLines[id] = nil; map.fileLines[id] = nil
        print("PASS AL1 agents' files: each asked once, drawn from its tile, the pointer's own left to it, read files shown at once, retried, never asked of an older runtime")
    }
}
