import Foundation
import Testing
@testable import AtlasCore

private func publication(_ name: String) throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

private let corpus = ["fastapi-default.full", "atlas.structure", "ripgrep.structure", "taxonomy.structure", "excalidraw.structure",
                      "solo-web.full", "solo-python.full"]

private func whole(_ context: String? = nil) -> ArchitectureSceneRequest {
    ArchitectureSceneRequest(contextID: context, level: .whole)
}

@Test func wholeScenesOfTheCorpusAreValidLaidOutAndDeterministic() throws {
    for name in corpus {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        for context in [nil] + p.contexts.map(\.id) {
            let scene = projection.scene(whole(context))
            do {
                _ = try SceneValidator.validate(scene.input)
                _ = try NativeSceneLayout.layout(scene.input)
            } catch {
                Issue.record("\(name) \(context ?? "-"): \(error)")
            }
            #expect(scene.input.nodes.count <= 2_000)
            #expect(scene.cards.isEmpty && scene.edges.isEmpty)
            #expect(ArchitectureProjection(p).scene(whole(context)).canonicalJSON() == scene.canonicalJSON(), "\(name)")
            let groups = scene.frames.filter { $0.role == .group }
            // MZ3: a system is a group of two frames or more, or a single frame of its own.
            let systems = scene.frames.filter { $0.groupNodeID == nil }
            #expect(!systems.isEmpty, "\(name) has systems")
            let groupIDs = Set(groups.map(\.nodeID))
            for frame in scene.frames where frame.role != .group {
                if let group = frame.groupNodeID { #expect(groupIDs.contains(group)) }
                else { #expect(frame.role == .entity && frame.members.first == frame.entityID, "\(name): a one-frame system stands for itself") }
                #expect(frame.sizeBin == SceneBinTable.frameBin(files: frame.files))
            }
            for group in groups {
                let inside = scene.frames.filter { $0.groupNodeID == group.nodeID }
                #expect(inside.count >= 2 && group.files == inside.reduce(0) { $0 + $1.files }, "\(name): no group holds a single frame")
            }
        }
    }
}

@Test func wholeScenesUseTheFileCountsTheyAreGiven() throws {
    let p = try publication("solo-web.full")
    let projection = ArchitectureProjection(p)
    // Every entity holds 3 files itself.
    let counts = Dictionary(uniqueKeysWithValues: p.entities.map { ($0.id, 3) })
    let scene = projection.scene(whole(), fileCounts: counts)
    let systems = scene.frames.filter { $0.groupNodeID == nil } // MZ3: groups and one-frame systems
    let drawn = systems.reduce(0) { $0 + $1.files }
    #expect(drawn > 0 && drawn <= 3 * p.entities.count && drawn % 3 == 0)
    // A larger count, a larger frame.
    let bigger = projection.scene(whole(), fileCounts: counts.mapValues { $0 * 100 })
    let sizes = { (s: ArchitectureScene) in s.frames.compactMap(\.sizeBin).map { SceneBinTable.size($0).width } }
    #expect(zip(sizes(scene), sizes(bigger)).allSatisfy { $0 <= $1 })
    #expect(sizes(scene) != sizes(bigger))
}

@Test func otherScenesHaveNoWholeFields() throws {
    let projection = ArchitectureProjection(try publication("solo-web.full"))
    let overview = projection.scene(ArchitectureSceneRequest())
    let text = String(decoding: overview.canonicalJSON(), as: UTF8.self)
    #expect(!text.contains("\"level\"") && !text.contains("\"frames\"") && overview.frames.isEmpty)
    #expect(projection.openingFocus(whole()) == nil, "the whole map opens on itself")
}

@Test func frameBinsHoldPowersOfFourFiles() {
    #expect(SceneBinTable.frameBin(files: 0) == .f0 && SceneBinTable.frameBin(files: 1) == .f0)
    #expect(SceneBinTable.frameBin(files: 2) == .f1 && SceneBinTable.frameBin(files: 4) == .f1)
    #expect(SceneBinTable.frameBin(files: 5) == .f2 && SceneBinTable.frameBin(files: 4_096) == .f6)
    #expect(SceneBinTable.frameBin(files: 4_097) == .f7 && SceneBinTable.frameBin(files: 10_000_000) == .f9)
    let sizes = SceneSizeBin.frames.map(SceneBinTable.size)
    #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0.width <= $1.width && $0.height <= $1.height })
    // At F6 and above the file area holds 4^k tiles of 24 pt.
    for (k, bin) in SceneSizeBin.frames.enumerated() where k >= 6 {
        let size = SceneBinTable.size(bin)
        #expect(size.width * (size.height - SceneBinTable.frameTitleBand) >= pow(4, Double(k)) * 24 * 24 * 0.99)
    }
    #expect(!SceneSizeBin.version1Cases.contains(.f0))
}

@Test func wholeScenesPackIntoValidGeometryOfAScreenLikeShape() throws {
    // LM7a review: layered ELK stacked every group in one tall column.
    for name in corpus {
        let p = try publication(name)
        let scene = ArchitectureProjection(p).scene(whole())
        let geometry = try WholeSceneLayout.layout(scene.input)
        #expect(try WholeSceneLayout.layout(scene.input) == geometry, "deterministic")
        let groups = scene.frames.filter { $0.role == .group }
        if groups.count >= 4 {
            let ratio = geometry.width / geometry.height
            #expect(ratio > 0.5 && ratio < 4, "\(name): \(geometry.width) × \(geometry.height)")
        }
        // Frames lie inside their groups.
        let byID = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
        for frame in scene.frames where frame.role != .group {
            guard let group = frame.groupNodeID else { continue } // MZ3: a one-frame system is a root
            let (f, g) = (byID[frame.nodeID]!, byID[group]!)
            #expect(f.x >= g.x && f.y >= g.y && f.x + f.width <= g.x + g.width && f.y + f.height <= g.y + g.height)
        }
    }
}

@Test func wholeSceneTitlesAreToldApart() throws {
    for name in corpus {
        let scene = ArchitectureProjection(try publication(name)).scene(whole())
        let groups = scene.frames.filter { $0.role == .group }, systems = scene.frames.filter { $0.groupNodeID == nil }
        #expect(Set(systems.map(\.title)).count == systems.count, "\(name) system titles")
        for group in groups {
            let inside = scene.frames.filter { $0.groupNodeID == group.nodeID }
            #expect(Set(inside.map(\.title)).count == inside.count, "\(name) frames of \(group.title)")
        }
    }
}

@Test func aFocusDoesNotNarrowTheWholeMap() throws {
    for name in corpus {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        let plain = projection.scene(whole())
        for entity in p.entities.prefix(20) {
            let focused = projection.scene(ArchitectureSceneRequest(focus: entity.id, level: .whole))
            #expect(focused.canonicalJSON() == plain.canonicalJSON(), "\(name) focused on \(entity.id)")
        }
    }
}

@Test func thePackingRefusesScenesThatAreNotWhole() throws {
    // A focus scene has ports and edges; the packing throws rather than draw it.
    let projection = ArchitectureProjection(try publication("fastapi-default.full"))
    let overview = projection.scene(ArchitectureSceneRequest())
    for card in overview.cards {
        let focus = projection.scene(ArchitectureSceneRequest(focus: card.entityID))
        if !focus.input.edges.isEmpty || focus.input.nodes.contains(where: { $0.kind == .port }) {
            #expect(throws: (any Error).self) { try WholeSceneLayout.layout(focus.input) }
            return
        }
    }
}

@Test func tileGridsFitTheirFilesAndHitBackToThem() {
    // Full bins and odd counts, square and wide frames.
    let frames = [SceneRect(x: 10, y: 20, width: 160, height: 88), SceneRect(x: 0, y: 0, width: 240, height: 178),
                  SceneRect(x: 5, y: 5, width: 1280, height: 843), SceneRect(x: 0, y: 0, width: 160, height: 64)]
    for frame in frames {
        for count in [1, 2, 3, 7, 16, 63, 64, 65, 255, 256, 1_000, 4_096, 65_536] {
            let grid = ArchitectureTileGrid(frame: frame, count: count)
            #expect(grid.side > 0 && grid.side <= ArchitectureTileGrid.maximumSide)
            #expect(Double(grid.columns) * grid.side <= grid.content.width + 1e-9, "\(frame) \(count): columns fit")
            #expect(Double(grid.rows) * grid.side <= grid.content.height + 1e-9, "\(frame) \(count): rows fit")
            #expect(grid.columns * grid.rows >= count && grid.columns <= count)
            for i in Set([0, count / 2, count - 1]) {
                let cell = grid.cell(i)
                #expect(grid.index(atX: cell.x + cell.width / 2, y: cell.y + cell.height / 2) == i)
                #expect(cell.x >= grid.content.x && cell.maxX <= grid.content.maxX + 1e-9 && cell.maxY <= grid.content.maxY + 1e-9)
            }
            // Past the last tile, left of the area, below it: nothing.
            let last = grid.cell(count - 1)
            if count % grid.columns != 0 { #expect(grid.index(atX: last.maxX + grid.side / 2, y: last.y + 1) == nil) }
            #expect(grid.index(atX: grid.content.x - 1, y: grid.content.y + 1) == nil)
            #expect(grid.index(atX: grid.content.x + 1, y: grid.content.y + Double(grid.rows) * grid.side + 1) == nil)
            let occupied = grid.occupied
            let area = (occupied.full.map { $0.width * $0.height } ?? 0) + (occupied.last.map { $0.width * $0.height } ?? 0)
            #expect(abs(area - Double(count) * grid.side * grid.side) < 1e-6)
        }
    }
    // A full bin at the largest tile: a frame bin's area holds its 4^k tiles at 24 pt, less what
    // the title band and inset take: the pitch shrinks rather than overflow (LM7a's note).
    let bin = SceneBinTable.frameSize(3)
    let full = ArchitectureTileGrid(frame: SceneRect(x: 0, y: 0, width: bin.width, height: bin.height), count: 64)
    #expect(full.side <= 24 && Double(full.rows) * full.side <= full.content.height + 1e-9)
    // Nothing to tile.
    #expect(ArchitectureTileGrid(frame: SceneRect(x: 0, y: 0, width: 100, height: 100), count: 0).columns == 0)
    let span = ArchitectureTileGrid(frame: SceneRect(x: 0, y: 0, width: 400, height: 400), count: 100)
    let visible = span.span(SceneRect(x: span.content.x + span.side * 2.5, y: span.content.y, width: span.side * 2, height: span.side))
    #expect(visible.columns == 2..<5 && visible.rows == 0..<1)
    #expect(span.span(SceneRect(x: 10_000, y: 0, width: 5, height: 5)).columns.isEmpty)
}

@Test func wholeScenesPlaceEachOwnersFilesInOneFrameAndTileThem() throws {
    for name in corpus {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        // Counts for every entity that has files, as a code graph would give them.
        var counts: [String: Int] = [:]
        for (k, entity) in p.entities.sorted(by: { $0.id < $1.id }).enumerated() where [.sourceGroup, .application, .library, .component].contains(entity.kind) {
            counts[entity.id] = 1 + k % 7
        }
        let scene = projection.scene(whole(), fileCounts: counts)
        let frames = Dictionary(scene.frames.map { ($0.nodeID, $0) }, uniquingKeysWith: { a, _ in a })
        var held: [String: Int] = [:]
        for (owner, node) in scene.frameByOwner {
            let frame = try #require(frames[node], "\(name): \(owner) placed in a frame of the scene")
            #expect(frame.role != .group, "\(name): files go in frames, not groups")
            held[node, default: 0] += counts[owner] ?? 0
        }
        for frame in scene.frames where frame.role != .group && frame.files > 0 {
            #expect(held[frame.nodeID] == frame.files, "\(name): \(frame.title) holds what its owners have")
        }
        // Tiles: a set in owner order, every placed file in its frame's grid.
        let owners = counts.keys.sorted()
        var runs: [JSONValue] = [], files: [JSONValue] = []
        var at = 0
        for (k, owner) in owners.enumerated() {
            runs.append(.array([.number(Double(k)), .number(Double(at)), .number(Double(counts[owner]!))]))
            for i in 0..<counts[owner]! { files.append(.array([.number(0), .string("f\(at + i)"), .number(-1), .number(1), .number(-1)])) }
            at += counts[owner]!
        }
        let page = try WholeMapFiles(.object(["status": .string("complete"), "generation": .number(1), "revision": .number(3),
            "files_total": .number(Double(at)), "first": .number(0), "owners": .array(owners.map(JSONValue.string)),
            "folders": .array([.string("src")]), "languages": .array([]), "runs": .array(runs), "files": .array(files),
            "next_cursor": .null]))
        let set = try #require(WholeMapFileSet(page))
        let geometry = try WholeSceneLayout.layout(scene.input)
        let tiles = WholeMapTiles(scene: scene, geometry: geometry, files: set)
        let placed = scene.frameByOwner.keys.reduce(0) { $0 + (counts[$1] ?? 0) }
        #expect(tiles.frames.values.reduce(0) { $0 + $1.files.count } == placed && tiles.unplaced == at - placed, "\(name)")
        for frame in tiles.frames.values {
            #expect(frame.grid.count == frame.files.count && frames[frame.nodeID]?.files == frame.files.count)
            #expect(frame.files == frame.files.sorted(), "a frame's files keep the set's order")
            let first = Int(frame.files[0])
            #expect(tiles.tile(ofFile: first)! == (frame.nodeID, 0))
            // LM8d: every file's tile, by the owner runs, is where the frame holds it.
            for (tile, file) in frame.files.enumerated() {
                let found = tiles.tile(ofFile: Int(file))
                #expect(found?.frame == frame.nodeID && found?.tile == tile)
            }
            let owners = try #require(tiles.owners[frame.nodeID])
            #expect(owners.reduce(0) { $0 + (counts[$1] ?? 0) } == frame.files.count, "a frame's owners hold its files")
        }
        // Files nobody places have no tile.
        if tiles.unplaced > 0 {
            let placedFiles = Set(tiles.frames.values.flatMap(\.files).map(Int.init))
            let stray = try #require((0..<at).first { !placedFiles.contains($0) })
            #expect(tiles.tile(ofFile: stray) == nil)
        }
        #expect(tiles.tile(ofFile: at) == nil && tiles.tile(ofFile: -1) == nil)
        #expect(set.index(ofPath: "src/f0") == 0 && set.index(ofPath: "src/nope") == nil && set.index(ofPath: "f0") == nil)
        // LM9a: the locator finds what the linear search finds.
        let locator = WholeMapPathLocator(set)
        for probe in [0, at / 2, at - 1] {
            #expect(locator.index(of: set.path(of: probe), in: set) == probe)
        }
        #expect(locator.index(of: "src/nope", in: set) == nil && locator.index(of: "elsewhere/f0", in: set) == nil)
    }
}

@Test func tilesKnowTheirFolderRuns() throws {
    let p = try publication("atlas.structure")
    let projection = ArchitectureProjection(p)
    let owner = try #require(projection.scene(whole()).frames.first { $0.role == .entity }?.entityID)
    // One owner's 9 files in three folders, the middle one split by name order across a run.
    let folders = ["a", "a/b", "c"]
    let rows: [(Int, String)] = [(0, "x"), (0, "y"), (1, "p"), (1, "q"), (1, "r"), (2, "m"), (2, "n"), (2, "o"), (2, "z")]
    let page = try WholeMapFiles(.object(["status": .string("complete"), "generation": .number(1), "revision": .number(1),
        "files_total": .number(9), "first": .number(0), "owners": .array([.string(owner)]),
        "folders": .array(folders.map(JSONValue.string)), "languages": .array([]),
        "runs": .array([.array([.number(0), .number(0), .number(9)])]),
        "files": .array(rows.map { .array([.number(Double($0.0)), .string($0.1), .number(-1), .number(1), .number(-1)]) }),
        "next_cursor": .null]))
    let set = try #require(WholeMapFileSet(page))
    let scene = projection.scene(whole(), fileCounts: [owner: 9])
    let tiles = WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input), files: set)
    let node = try #require(scene.frameByOwner[owner])
    let frame = try #require(tiles.frames[node])
    #expect(frame.folders == [.init(folder: 0, first: 0, count: 2, parity: 0), .init(folder: 1, first: 2, count: 3, parity: 1),
                              .init(folder: 2, first: 5, count: 4, parity: 0)])
    #expect(Array(frame.folders(overlapping: 3..<6).map(\.folder)) == [1, 2])
    #expect(Array(frame.folders(overlapping: 0..<1).map(\.folder)) == [0])
    #expect(frame.folders(overlapping: 9..<12).isEmpty && frame.folders(overlapping: 4..<4).isEmpty)
    #expect(set.folderName(1) == "b" && set.folderName(0) == "a")
}

@Test func agentsFindTheTilesOfTheFilesTheyTouch() throws {
    // LM9b: a touched path's tile, and the tiles touched live, by frame.
    let p = try publication("atlas.structure")
    let projection = ArchitectureProjection(p)
    let owner = try #require(projection.scene(whole()).frames.first { $0.role == .entity }?.entityID)
    let folders = ["a", "a/b"]
    let rows: [(Int, String)] = [(0, "x"), (0, "y"), (1, "p"), (1, "q")]
    let page = try WholeMapFiles(.object(["status": .string("complete"), "generation": .number(1), "revision": .number(1),
        "files_total": .number(4), "first": .number(0), "owners": .array([.string(owner)]),
        "folders": .array(folders.map(JSONValue.string)), "languages": .array([]),
        "runs": .array([.array([.number(0), .number(0), .number(4)])]),
        "files": .array(rows.map { .array([.number(Double($0.0)), .string($0.1), .number(-1), .number(1), .number(-1)]) }),
        "next_cursor": .null]))
    let set = try #require(WholeMapFileSet(page))
    let scene = projection.scene(whole(), fileCounts: [owner: 4])
    let tiles = WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input), files: set)
    let locator = WholeMapPathLocator(set)
    let node = try #require(scene.frameByOwner[owner])
    let frame = try #require(tiles.frames[node])
    let place = try #require(tiles.place(ofPath: "a/b/q", in: set, locator: locator))
    #expect(place.frame == node && place.tile == 3 && place.file == 3 && place.rect == frame.grid.rect(3))
    #expect(tiles.place(ofPath: "a/b/nope", in: set, locator: locator) == nil)
    #expect(tiles.place(ofPath: "elsewhere/x", in: set, locator: locator) == nil)
    // Live touches only, a tile once per session, sessions in order.
    let now: Int64 = 1_000_000
    let touch = { (path: String, at: Int64) in ArchitectureTouch(path: Array(path.utf8), seq: at, at: at, kind: .edit) }
    let live = tiles.liveTiles([
        "t2": [touch("a/x", now - 100), touch("a/x", now - 50), touch("a/b/p", now - ArchitectureTouch.liveWindow - 1)],
        "t1": [touch("a/y", now), touch("a/b/nope", now)],
        "t3": [touch("a/b/q", now - ArchitectureTouch.liveWindow - 10)],
    ], now: now, in: set, locator: locator)
    #expect(live == [node: [.init(tile: 1, session: "t1"), .init(tile: 0, session: "t2")]])
    #expect(tiles.liveTiles([:], now: now, in: set, locator: locator).isEmpty)
}

/// P1.13f: the canvas's per-pass lookups, built once with the laid-out scene,
/// are what it used to build on every pass.
@Test func aLaidOutSceneBuildsTheCanvasLookupsOnce() throws {
    for name in ["atlas.structure"] {
        let projection = ArchitectureProjection(try publication(name))
        for request in [whole(), ArchitectureSceneRequest()] {
            let scene = projection.scene(request)
            let geometry = request.level == .whole ? try WholeSceneLayout.layout(scene.input) : try NativeSceneLayout.layout(scene.input)
            let laidOut = ArchitectureLaidOutScene(scene: scene, geometry: geometry)
            let kinds = Dictionary(scene.input.nodes.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
            #expect(laidOut.kindByNode == kinds)
            #expect(laidOut.frameByNode == Dictionary(scene.frames.map { ($0.nodeID, $0) }, uniquingKeysWith: { a, _ in a }))
            #expect(laidOut.edgeByID == Dictionary(scene.edges.map { ($0.edgeID, $0) }, uniquingKeysWith: { a, _ in a }))
            #expect(laidOut.groupNodes.map { geometry.nodes[$0].id } == geometry.nodes.filter { kinds[$0.id] == .group }.map(\.id))
            if request.level == .whole { #expect(!laidOut.groupNodes.isEmpty && !laidOut.frameByNode.isEmpty) }
        }
    }
}

// MS7: the whole map's connected layout.
private func groupsInput(_ count: Int) -> SceneLayoutInput {
    var nodes: [SceneNode] = []
    for g in 0..<count {
        let frame = "f\(g)"
        nodes.append(SceneNode(id: frame, kind: .card, sizeBin: .f3))
        nodes.append(SceneNode(id: "g\(g)", kind: .group, children: [frame]))
    }
    return SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: nodes, edges: []).canonicalized()
}
private func center(_ geometry: SceneGeometry, _ id: String) -> (Double, Double) {
    let r = geometry.nodes.first { $0.id == id }!.frame
    return (r.x + r.width / 2, r.y + r.height / 2)
}
private func distance(_ geometry: SceneGeometry, _ a: String, _ b: String) -> Double {
    let (x, y) = center(geometry, a), (u, v) = center(geometry, b)
    return ((x - u) * (x - u) + (y - v) * (y - v)).squareRoot()
}
private func symmetric(_ pairs: [(String, String, Int)]) -> [String: [String: Int]] {
    var w: [String: [String: Int]] = [:]
    for (a, b, n) in pairs { w[a, default: [:]][b] = n; w[b, default: [:]][a] = n }
    return w
}

@Test func connectedGroupsArePlacedSideBySide() throws {
    let input = groupsInput(12)
    // f3 and f9 are joined heavily; with no weights they aren't neighbours.
    let plain = try WholeSceneLayout.layout(input)
    let weights = symmetric([("f3", "f9", 50), ("f9", "f0", 1)])
    let (geometry, order) = try WholeSceneLayout.layout(input, weights: weights, anchor: nil)
    let pitch = distance(plain, "f0", "f1")
    #expect(distance(geometry, "g3", "g9") <= pitch * 1.01, "neighbours")
    #expect(distance(plain, "g3", "g9") > pitch * 1.01, "they weren't before")
    #expect(try WholeSceneLayout.layout(input, weights: weights, anchor: nil).geometry == geometry, "deterministic")
    #expect(order.roots.count == 12)
}

@Test func noWeightsLaysOutExactlyAsBefore() throws {
    let input = groupsInput(9)
    #expect(try WholeSceneLayout.layout(input, weights: [:], anchor: nil).geometry == WholeSceneLayout.layout(input))
}

@Test func anAnchoredOrderIsKeptWhileItIsAboutAsGood() throws {
    let input = groupsInput(10)
    // MZ4: weights of 100 (1 against 10 was a tenth of them, no longer small once the
    // skyline's four columns put f7 and f8 two rows apart).
    let first = try WholeSceneLayout.layout(input, weights: symmetric([("f1", "f2", 100), ("f5", "f6", 100)]), anchor: nil)
    // A small change in the weights keeps the order (no jump)...
    let nudged = try WholeSceneLayout.layout(input, weights: symmetric([("f1", "f2", 100), ("f5", "f6", 100), ("f7", "f8", 1)]),
                                             anchor: first.order)
    #expect(nudged.order == first.order)
    #expect(nudged.geometry == first.geometry)
    // ...a large one moves it.
    let moved = try WholeSceneLayout.layout(input, weights: symmetric([("f0", "f9", 100), ("f3", "f7", 100)]), anchor: first.order)
    #expect(moved.order != first.order)
    let plain = try WholeSceneLayout.layout(input)
    #expect(distance(moved.geometry, "g0", "g9") <= distance(plain, "f0", "f1") * 1.01, "g0 and g9 now neighbours")
    // MS7 review: a new file set laid out before its summary (no weights) keeps the order.
    let unweighted = try WholeSceneLayout.layout(input, weights: [:], anchor: first.order)
    #expect(unweighted.geometry == first.geometry && unweighted.order == first.order)
}

@Test func aConnectedLayoutOfTheLargestWholeMapTakesMilliseconds() throws {
    // MS7: 995 groups of one frame each (1,990 nodes, the whole map's most),
    // each joined to five others.
    let input = groupsInput(995)
    var pairs: [(String, String, Int)] = []
    for g in 0..<995 { for k in 1...5 { pairs.append(("f\(g)", "f\((g * 7 + k * 131) % 995)", k)) } }
    let weights = symmetric(pairs.filter { $0.0 != $0.1 })
    let start = Date()
    let (_, order) = try WholeSceneLayout.layout(input, weights: weights, anchor: nil)
    let first = Date().timeIntervalSince(start)
    let again = Date()
    _ = try WholeSceneLayout.layout(input, weights: weights, anchor: order)
    let second = Date().timeIntervalSince(again)
    print("MS7 layout of 1,990 nodes: \(Int(first * 1000)) ms, anchored \(Int(second * 1000)) ms")
    #expect(first < 2 && second < 2)
}

/// UI1: a bundle gives way only to the file lines drawn between its two frames.
@Test func fileLinesReplaceOnlyTheBundlesTheyStandFor() throws {
    let projection = ArchitectureProjection(try publication("atlas.structure"))
    let owners = Array(projection.scene(whole()).frames.filter { $0.role == .entity }.map(\.entityID).sorted().prefix(3))
    try #require(owners.count == 3)
    let page = try WholeMapFiles(.object(["status": .string("complete"), "generation": .number(1), "revision": .number(1),
        "files_total": .number(6), "first": .number(0), "owners": .array(owners.map(JSONValue.string)),
        "folders": .array([.string("a")]), "languages": .array([]),
        "runs": .array((0..<3).map { .array([.number(Double($0)), .number(Double(2 * $0)), .number(2)]) }),
        "files": .array((0..<6).map { .array([.number(0), .string("f\($0)"), .number(-1), .number(1), .number(-1)]) }),
        "next_cursor": .null]))
    let set = try #require(WholeMapFileSet(page))
    let scene = projection.scene(whole(), fileCounts: Dictionary(uniqueKeysWithValues: owners.map { ($0, 2) }))
    let tiles = WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input), files: set)
    let f = try owners.map { try #require(scene.frameByOwner[$0]) }
    try #require(Set(f).count == 3)
    func edges(_ list: [(Int, Int)], truncated: Bool) throws -> WholeMapEdges {
        try WholeMapEdges(.object(["revision": .number(1), "truncated": .bool(truncated),
            "edges": .array(list.map { .array([.number(Double($0.0)), .number(Double($0.1)), .number(1), .string("exact")]) })]))
    }
    let all: (String) -> Bool = { _ in true }
    // Two frames asked: their bundle gives way, a bundle to the third stays.
    let two = WholeMapEdgeCoverage(tiles: tiles, owners: [owners[0], owners[1]], edges: try edges([(0, 2)], truncated: false))
    #expect(two.frames == [f[0], f[1]])
    #expect(two.replaces(f[0], f[1], drawn: all) && two.replaces(f[1], f[0], drawn: all))
    #expect(!two.replaces(f[0], f[2], drawn: all), "a frame not asked keeps its bundles")
    #expect(!two.replaces(f[0], f[1], drawn: { $0 != f[1] }), "lines too small to draw keep the bundle")
    // A complete reply with no edge between two frames: nothing to draw, nothing lost.
    let three = WholeMapEdgeCoverage(tiles: tiles, owners: owners, edges: try edges([(0, 2)], truncated: false))
    #expect(three.replaces(f[1], f[2], drawn: all))
    // A reply cut at its limit stands only for the pairs it holds.
    let cut = WholeMapEdgeCoverage(tiles: tiles, owners: owners, edges: try edges([(0, 2), (3, 2)], truncated: true))
    #expect(cut.truncated && cut.replaces(f[0], f[1], drawn: all) && !cut.replaces(f[1], f[2], drawn: all))
    // Asked at 10 pt, kept down to 7 pt, drawn from 6 pt.
    #expect(WholeMapEdgeCoverage.wants(pitch: 10, covered: false) && !WholeMapEdgeCoverage.wants(pitch: 8, covered: false))
    #expect(WholeMapEdgeCoverage.wants(pitch: 7, covered: true) && !WholeMapEdgeCoverage.wants(pitch: 6.9, covered: true))
    #expect(WholeMapEdgeCoverage.drawAt < WholeMapEdgeCoverage.keepAt)
    // LM8c's hover details, now in Core.
    #expect(set.details(of: 3)?.name == "f3" && set.details(of: 6) == nil)
}

/// UI2: a tile is marked only for a listed task, and its hover says who changed it.
@Test func onlyListedTasksMarkTilesAndTheHoverSaysWho() throws {
    let p = try publication("atlas.structure")
    let projection = ArchitectureProjection(p)
    let owner = try #require(projection.scene(whole()).frames.first { $0.role == .entity }?.entityID)
    let page = try WholeMapFiles(.object(["status": .string("complete"), "generation": .number(1), "revision": .number(1),
        "files_total": .number(3), "first": .number(0), "owners": .array([.string(owner)]),
        "folders": .array([.string("a")]), "languages": .array([]),
        "runs": .array([.array([.number(0), .number(0), .number(3)])]),
        "files": .array((0..<3).map { .array([.number(0), .string("f\($0)"), .number(-1), .number(1), .number(-1)]) }),
        "next_cursor": .null]))
    let set = try #require(WholeMapFileSet(page))
    let scene = projection.scene(whole(), fileCounts: [owner: 3])
    let tiles = WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input), files: set)
    let node = try #require(scene.frameByOwner[owner])
    func session(_ id: String, _ files: [(String, String)]) -> JSONValue {
        .object(["session": .string(id), "live": .bool(true), "revision": .number(1), "truncated": .bool(false),
                 "files": .array(files.map { .array([.string($0.0), .string($0.1)]) })])
    }
    let live = try WholeMapLive(.object(["status": .string("complete"), "revision": .number(1), "sessions": .array([
        session("listed", [("a/f0", "modified"), ("a/f1", "deleted")]),
        session("archived", [("a/f0", "modified"), ("a/f2", "modified")]),
    ])]))
    let locator = WholeMapPathLocator(set)
    let shown = live.marks(tiles: tiles, set: set, locator: locator, listed: ["listed"])
    #expect(shown.marks[node]?.map(\.session) == ["listed", "listed"], "an archived task marks nothing")
    #expect(shown.shared.isEmpty, "nor shares a tile")
    let both = live.marks(tiles: tiles, set: set, locator: locator, listed: ["listed", "archived"])
    #expect(both.shared == [node: [0]])
    #expect(live.marks(tiles: tiles, set: set, locator: locator, listed: []).marks.isEmpty)
    // The hover's lines.
    #expect(WholeMapMarkText.lines(changedBy: ["Agent 1"], deletedBy: [], selected: false) == ["Changed by Agent 1"])
    #expect(WholeMapMarkText.lines(changedBy: ["Agent 1", "Agent 3"], deletedBy: [], selected: true)
            == ["Changed by Agent 1 and Agent 3 (both changed it)", "Selected"])
    #expect(WholeMapMarkText.lines(changedBy: ["Agent 1"], deletedBy: ["Agent 2"], selected: false)
            == ["Changed by Agent 1", "Deleted by Agent 2", "Two tasks changed this file"])
    #expect(WholeMapMarkText.lines(changedBy: [], deletedBy: [], selected: false).isEmpty)
    #expect(WholeMapMarkText.lines(changedBy: ["Agent 1", "Agent 2", "Agent 3"], deletedBy: [], selected: false)
            == ["Changed by Agent 1, Agent 2, and Agent 3 (each changed it)"])
    #expect(WholeMapMarkText.lines(changedBy: ["Agent 1"], deletedBy: ["Agent 2", "Agent 3"], selected: false).last
            == "Several tasks changed this file")
    #expect(WholeMapMarkText.communityHues.allSatisfy { $0 < 0.06 || $0 > 0.22 }, "no tint reads as yellow")
    // Community tints stay apart from amber, ember and red (hue distance on the circle).
    for (meaning, hue) in [("amber", 0.10), ("ember", 0.065), ("red", 0.0)] {
        for tint in WholeMapMarkText.communityHues {
            let distance = min(abs(tint - hue), 1 - abs(tint - hue))
            #expect(distance >= 0.04, "\(tint) is too near \(meaning)")
        }
    }
    #expect(Set(WholeMapMarkText.communityHues).count == 12)
}

/// MZ3: a frame is as big as its files need: whole 24 pt tiles, about 1.6 wide to 1
/// tall, at least five columns; its tiles fill it at full size, and a whole map laid
/// out with these sizes places every frame at its own.
@Test func framesAreTheSizeOfTheirFiles() throws {
    for files in [0, 1, 3, 5, 7, 40, 117, 229, 1_229, 30_000] {
        let size = WholeFrameSize.size(files: files)
        let frame = SceneRect(x: 0, y: 0, width: size.width, height: size.height)
        let grid = ArchitectureTileGrid(frame: frame, count: files)
        let n = max(1, files), columns = WholeFrameSize.columns(files: n)
        #expect(columns >= 5 && size.width == Double(columns) * 24 + 8, "\(files): \(columns) columns")
        if files > 0 {
            #expect(grid.side == 24 && grid.columns <= columns, "\(files) files: tiles at full size")
            let used = Double(files) * 24 * 24, area = grid.content.width * grid.content.height
            if files >= 40 { #expect(used / area > 0.85, "\(files) files fill their frame: \(used / area)") }
        }
        let ratio = size.width / (size.height - SceneBinTable.frameTitleBand)
        if files >= 40 { #expect(ratio > 1.2 && ratio < 2.4, "\(files) files: \(ratio)") }
    }
    let p = try publication("excalidraw.structure")
    let counts = Dictionary(uniqueKeysWithValues: p.entities.enumerated().map { ($1.id, 1 + ($0 * 37) % 400) })
    let scene = ArchitectureProjection(p).scene(whole(), fileCounts: counts)
    let geometry = try WholeSceneLayout.layout(scene.input, weights: [:], anchor: nil, sizes: scene.wholeSizes).geometry
    let byID = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
    for frame in scene.frames where frame.role != .group {
        let expected = WholeFrameSize.size(files: frame.files)
        #expect(byID[frame.nodeID]?.width == expected.width && byID[frame.nodeID]?.height == expected.height)
    }
    #expect(throws: (any Error).self) {
        // A size the validator wasn't told about is refused.
        let wrong = geometry
        try SceneValidator.validate(wrong, for: scene.input)
    }
}

/// MZ4 review: under an anchor, one frame growing a row of tiles moves few others: the
/// widths placed at are kept while about as good.
@Test func aFrameGrowingARowMovesFewOthers() throws {
    var moved: [Int] = []
    for seed in 0..<40 {
        var nodes: [SceneNode] = [], sizes: [String: GraphSize] = [:]
        var files: [String: Int] = [:]
        let groups = 8 + seed % 20
        for g in 0..<groups {
            let frames = (0..<(1 + (g * 7 + seed) % 4)).map { "f\(g)-\($0)" }
            for (k, frame) in frames.enumerated() {
                files[frame] = 5 + ((g * 31 + k * 17 + seed * 13) % 300)
                nodes.append(SceneNode(id: frame, kind: .card, sizeBin: SceneBinTable.frameBin(files: files[frame]!)))
            }
            nodes.append(SceneNode(id: "g\(g)", kind: .group, children: frames))
        }
        for (id, n) in files { sizes[id] = WholeFrameSize.size(files: n) }
        let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: nodes, edges: []).canonicalized()
        var weights: [String: [String: Int]] = [:]
        for g in 0..<(groups - 1) { weights["f\(g)-0", default: [:]]["f\(g + 1)-0"] = 3; weights["f\(g + 1)-0", default: [:]]["f\(g)-0"] = 3 }
        let first = try WholeSceneLayout.layout(input, weights: weights, anchor: nil, sizes: sizes)
        // One frame gains a row of tiles.
        let grown = "f\(seed % groups)-0"
        let size = sizes[grown]!
        sizes[grown] = GraphSize(width: size.width, height: size.height + SceneBinTable.frameTile)
        let second = try WholeSceneLayout.layout(input, weights: weights, anchor: first.order, sizes: sizes)
        let before = Dictionary(uniqueKeysWithValues: first.geometry.nodes.map { ($0.id, $0.frame) })
        let others = second.geometry.nodes.filter { $0.id.hasPrefix("f") && $0.id != grown }
        let shifted = others.filter { node in before[node.id].map { abs($0.x - node.frame.x) > 0.5 || abs($0.y - node.frame.y) > 0.5 } ?? true }
        moved.append(100 * shifted.count / max(others.count, 1))
    }
    let mean = moved.reduce(0, +) / moved.count, most = moved.filter { $0 > 50 }.count
    print("MZ4 a frame grows a row under an anchor: \(mean) % of the other frames move on average; more than half in \(most) of 40")
    #expect(mean <= 12 && most <= 3, "\(moved)")
}

/// MZ5: a system's level follows its size on screen, entered at each threshold and
/// left only below 85 % of it.
@Test func levelsFollowTheSizeOnScreenWithoutFlipping() {
    #expect(WholeMapLevel.of(side: 20, pitch: 2, previous: nil) == .far)
    // MZ5 review: a small system whose tiles show is drawn with them (they can be pointed at).
    #expect(WholeMapLevel.of(side: 20, pitch: 8, previous: nil) == .files && WholeMapLevel.of(side: 20, pitch: 4, previous: nil) == .frames)
    #expect(WholeMapLevel.of(side: 40, pitch: 2, previous: nil) == .systems)
    #expect(WholeMapLevel.of(side: 40, pitch: 4, previous: nil) == .frames)
    #expect(WholeMapLevel.of(side: 40, pitch: 8, previous: nil) == .files)
    // Zooming out: kept down to 85 % of the threshold.
    #expect(WholeMapLevel.of(side: 25, pitch: 8, previous: .files) == .files)
    #expect(WholeMapLevel.of(side: 23, pitch: 2, previous: .systems) == .far)
    #expect(WholeMapLevel.of(side: 40, pitch: 5.2, previous: .files) == .files)
    #expect(WholeMapLevel.of(side: 40, pitch: 5, previous: .files) == .frames)
    #expect(WholeMapLevel.of(side: 40, pitch: 2.6, previous: .frames) == .frames)
    // Zooming in: entered only at the threshold.
    #expect(WholeMapLevel.of(side: 25, pitch: 2.9, previous: .far) == .far)
    #expect(WholeMapLevel.of(side: 40, pitch: 5.5, previous: .frames) == .frames)
    #expect(WholeMapLevel.corner(12, width: 40, height: 20) == 3 && WholeMapLevel.corner(12, width: 400, height: 200) == 12)
}

/// MZ5a: the whole map's floors give the room wherever tiles can be pointed at; zoomed
/// out further, boxes are inset by what their gap lacks, give at most a quarter of
/// themselves, and a frame or system that can't have its room is one block.
@Test func roomIsMadeOnScreen() throws {
    #expect(WholeMapRoom.inset(gap: 16, scale: 0.25, target: 8, side: 100) == 2)
    #expect(WholeMapRoom.inset(gap: 16, scale: 1, target: 8, side: 100) == 0, "room enough already")
    #expect(WholeMapRoom.inset(gap: 16, scale: 0.01, target: 8, side: 10) == 2.5, "at most a quarter")
    let floors = WholeMapRoom.Gaps(frames: WholeSceneLayout.frameGap, systems: WholeSceneLayout.groupGap)
    // Tiles of 6 pt are a quarter of 24: the floors give 8, 16 and 8 there, nothing inset.
    let pickable = 6.0 / SceneBinTable.frameTile
    let atPick = WholeMapRoom.insets(gaps: floors, scale: pickable)
    #expect(atPick.system == 0 && atPick.frame == 0 && WholeMapRoom.systemFits(gaps: floors, scale: pickable))
    // Further out: inset, keeping the padding from the system's drawn edge.
    let out = WholeMapRoom.insets(gaps: floors, scale: 0.15)
    #expect(out.system > 0 && WholeSceneLayout.padding * 0.15 - out.system + out.frame >= 8)
    #expect(WholeMapRoom.frameFits(gaps: floors, scale: 0.15, frameSide: 100) && !WholeMapRoom.frameFits(gaps: floors, scale: 0.15, frameSide: 8))
    #expect(!WholeMapRoom.systemFits(gaps: floors, scale: 0.05), "too far out to keep the gap: blocks")
    let rect = SceneRect(x: 0, y: 0, width: 100, height: 40)
    #expect(WholeMapRoom.reach(GraphPoint(x: 100, y: 20), rect, inset: 3) == GraphPoint(x: 97, y: 20))
    #expect(WholeMapRoom.reach(GraphPoint(x: 50, y: 0), rect, inset: 3) == GraphPoint(x: 50, y: 3))
    let p = try publication("excalidraw.structure")
    let scene = ArchitectureProjection(p).scene(whole())
    let laid = ArchitectureLaidOutScene(scene: scene, geometry: try WholeSceneLayout.layout(scene.input, weights: [:], anchor: nil, sizes: scene.wholeSizes).geometry)
    #expect(laid.wholeGaps.systems >= 64 && (laid.wholeGaps.frames.isInfinite || laid.wholeGaps.frames >= 32))
    #expect(laid.room(laid.scene.frames.first { $0.role != .group }!.nodeID, scale: 4) == 0, "close in, no inset")
}

/// MZ6: names never overlap, the important ones win, and cut names keep four characters.
@Test func namesArePlacedWithoutOverlapMostImportantFirst() {
    var placer = WholeMapLabelPlacer()
    let first = placer.place(x: 0, y: 0, width: 100, height: 14)
    let overlapping = placer.place(x: 50, y: 5, width: 100, height: 14)
    let close = placer.place(x: 101, y: 0, width: 40, height: 14)
    let beside = placer.place(x: 104, y: 0, width: 40, height: 14), far = placer.place(x: 0, y: 300, width: 500, height: 14)
    #expect(first && !overlapping && !close, "an overlap, or one within the margin, isn't placed")
    #expect(beside && far && placer.count == 3)
    #expect(WholeMapLabelPriority.system(files: 1) > WholeMapLabelPriority.frame(files: 100_000)
            && WholeMapLabelPriority.frame(files: 1) > WholeMapLabelPriority.folder(files: 100_000)
            && WholeMapLabelPriority.folder(files: 1) > WholeMapLabelPriority.file)
    let fits = { (s: String) in s.count <= 8 }
    #expect(WholeMapLabelText.fitted("Atlas", middle: false, fits: fits) == "Atlas")
    #expect(WholeMapLabelText.fitted("AtlasTerminal", middle: false, fits: fits) == "AtlasTe…")
    #expect(WholeMapLabelText.fitted("WorkspaceCanvasView.swift", middle: true, fits: fits) == "Work…ift")
    #expect(WholeMapLabelText.fitted("AtlasTerminal", middle: false, fits: { $0.count <= 4 }) == nil, "fewer than four characters: none")
}
