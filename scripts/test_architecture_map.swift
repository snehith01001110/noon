import AtlasCore
import Combine
import Foundation

// SM08.2 fixtures for the app's ArchitectureMapController: navigation changes the
// scene and Back restores it; packing keeps sidebar order with header-only blocks;
// hits become selections; Find spans projects; reveal enters the containing focus;
// retain forgets removed projects; a failing layout keeps the previous scene.

struct FixtureFailure: Error, CustomStringConvertible { let description: String }
func check(_ condition: Bool, _ message: String) throws { if !condition { throw FixtureFailure(description: message) } }

/// Lays out natively, or fails on demand.
final class SwitchableEngine: SceneLayoutEngine, @unchecked Sendable {
    let identity = SceneEngineIdentity(id: "test.switchable", version: "1")
    var failing = false
    func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry {
        if failing { throw FixtureFailure(description: "engine down") }
        var geometry = try NativeSceneLayout.layout(input)
        geometry.viewKey.engineID = identity.id
        geometry.viewKey.engineVersion = identity.version
        return geometry
    }
}

@main
struct ArchitectureMapFixtures {
    @MainActor static func main() async throws {
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
        func publication(_ name: String) throws -> ArchitecturePublication {
            try ArchitecturePublication.decode(Data(contentsOf: fixtures.appendingPathComponent(name + ".json")))
        }
        let fastapi = try publication("fastapi-default.full"), atlas = try publication("atlas.structure")
        let engine = SwitchableEngine()
        // MS8: these checks start on the structure; nothing is stored.
        let map = ArchitectureMapController(layouts: ArchitectureSceneLayouts(engine: engine, store: nil))
        map.storedLevel = { _ in .standard }
        map.storeLevel = { _, _ in }
        map.storedLens = { _ in false }
        map.storeLens = { _, _ in }
        map.update(publications: ["p-fastapi": fastapi, "p-atlas": atlas])
        await map.settle()

        // MS8: a project opens on the whole map, unless the user chose the
        // structure for it; one that opened before the runtime said it has a
        // whole map switches once it does; the choice is remembered.
        do {
            var stored: [String: ArchitectureSceneLevel] = ["p-atlas": .standard]
            let opening = ArchitectureMapController(layouts: ArchitectureSceneLayouts(engine: engine, store: nil))
            opening.storedLevel = { stored[$0] }
            opening.storeLevel = { stored[$0] = $1 }
            opening.update(publications: ["p-fastapi": fastapi, "p-atlas": atlas])
            await opening.settle()
            try check(opening.navigation["p-fastapi"]?.level == .standard, "no whole map before the runtime has one")
            opening.setWholeMapAvailable(true)
            await opening.settle()
            try check(opening.navigation["p-fastapi"]?.level == .whole, "then the whole map, once")
            try check(opening.navigation["p-atlas"]?.level == .standard, "the stored choice wins")
            opening.chooseLevel(projectID: "p-fastapi", .standard)
            try check(stored["p-fastapi"] == .standard && opening.navigation["p-fastapi"]?.level == .standard, "a choice is stored")
            let again = ArchitectureMapController(layouts: ArchitectureSceneLayouts(engine: engine, store: nil))
            again.storedLevel = { stored[$0] }
            again.storeLevel = { stored[$0] = $1 }
            again.setWholeMapAvailable(true)
            again.update(publications: ["p-fastapi": fastapi, "p-atlas": atlas])
            await again.settle()
            try check(again.navigation["p-fastapi"]?.level == .standard, "remembered on the next launch")
            try check(opening.takeDefaulted() == ["p-fastapi"] && opening.takeDefaulted().isEmpty,
                      "the first default is reported once (its camera is dropped)")
            stored = [:]
            let fresh = ArchitectureMapController(layouts: ArchitectureSceneLayouts(engine: engine, store: nil))
            fresh.storedLevel = { stored[$0] }
            fresh.storeLevel = { stored[$0] = $1 }
            fresh.setWholeMapAvailable(true)
            fresh.update(publications: ["p-fastapi": fastapi])
            await fresh.settle()
            try check(fresh.navigation["p-fastapi"]?.level == .whole && fresh.laidOut["p-fastapi"]?.scene.frames.isEmpty == false,
                      "a new project opens on the whole map, laid out")
            try check(stored["p-fastapi"] == .whole && fresh.takeDefaulted() == ["p-fastapi"], "stored on the first default")
            let later = ArchitectureMapController(layouts: ArchitectureSceneLayouts(engine: engine, store: nil))
            later.storedLevel = { stored[$0] }
            later.storeLevel = { stored[$0] = $1 }
            later.setWholeMapAvailable(true)
            later.update(publications: ["p-fastapi": fastapi])
            await later.settle()
            try check(later.navigation["p-fastapi"]?.level == .whole && later.takeDefaulted().isEmpty, "not a default again: the camera stays")
            // MS8 review: whole-map reads only for the projects on the canvas.
            later.isShown = { $0 == "p-other" }
            later.shownChanged()
            try check(later.wholeFileRequests.isEmpty, "a project off the canvas reads nothing")
            later.isShown = { _ in true }
            later.shownChanged()
            try check(later.wholeFileRequests.count == 1, "it reads once on the canvas")
        }

        // Overview first, across the whole repository with all connections.
        var overview = try requireScene(map, "p-fastapi")
        try check(overview.scene.request.focus == nil && overview.scene.cards.count >= 6, "FastAPI opens on every system, across contexts")
        try check(map.request("p-fastapi")?.contextID == ArchitectureSceneRequest.initialOverview(fastapi).contextID, "initial context")

        try check(map.request("p-fastapi")?.lens == .all && map.request("p-fastapi")?.contextID == nil,
                  "the headerless filters cannot hide connections or build contexts")
        // Keep the existing context-specific controller probes explicit.
        let fixtureContext = fastapi.contexts.first { $0.isDefault }?.id
        map.setContext(projectID: "p-fastapi", fixtureContext)
        await map.settle()
        overview = try requireScene(map, "p-fastapi")

        // The outline (the new-task sheet's systems) is built with the layout.
        let outline = try unwrap(map.outlineRows["p-fastapi"], "outline rows")
        try check(outline.contains { map.projection("p-fastapi")?.entities[$0.entityID]?.name == "backend" }, "the outline lists the overview's systems")
        func all(_ rows: [ArchitectureOutlineRow]) -> [ArchitectureOutlineRow] { rows.flatMap { [$0] + all($0.children ?? []) } }
        try check(all(outline).allSatisfy { map.projection("p-fastapi")?.entities[$0.entityID] != nil }, "every outline row names an entity")
        try check(Set(all(outline).map(\.id)).count == all(outline).count, "outline row IDs are unique")

        // Navigation: enter, Back, lens.
        let backend = try unwrap(overview.scene.cards.first { map.projection("p-fastapi")?.entities[$0.entityID]?.name == "backend" }, "backend card")
        map.enter(projectID: "p-fastapi", entityID: backend.entityID)
        await map.settle()
        try check(try requireScene(map, "p-fastapi").scene.group?.entityID == backend.entityID, "entering shows the focus scene")
        map.back(projectID: "p-fastapi")
        await map.settle()
        try check(try requireScene(map, "p-fastapi").scene.request.focus == nil, "Back returns to the overview")
        map.setLens(projectID: "p-fastapi", .dependency)
        await map.settle()
        try check(try requireScene(map, "p-fastapi").scene.edges.allSatisfy { $0.family == .startsAfter }, "the dependency lens")
        map.setLens(projectID: "p-fastapi", .interaction)
        await map.settle()

        // Packing: sidebar order, header-only for collapsed and missing projects.
        let blocks = map.blocks(order: ["p-atlas", "p-missing", "p-fastapi"], collapsed: ["p-atlas"])
        try check(blocks.map(\.projectID) == ["p-atlas", "p-missing", "p-fastapi"], "blocks follow the given order")
        try check(blocks[0].laidOut == nil && blocks[1].laidOut == nil && blocks[2].laidOut != nil, "collapsed and unmapped projects are header-only")
        try check(blocks[0].frame.maxY < blocks[1].frame.minY && blocks[1].frame.maxY < blocks[2].frame.minY, "blocks stack without overlap")

        // A hit on a card becomes its entity's selection; empty space is nothing.
        let block = blocks[2], scene = try unwrap(block.laidOut, "laid out")
        let db = try unwrap(scene.scene.cards.first { $0.title == "db" }, "db card")
        let frame = try unwrap(scene.geometry.nodes.first { $0.id == db.nodeID }?.frame, "db frame")
        let center = block.world(GraphPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2))
        let hit = try unwrap(map.hit(center, in: blocks, tolerance: 6), "card hit")
        try check(hit.projectID == "p-fastapi" && map.selection(for: hit.hit, projectID: hit.projectID) == .entity(projectID: "p-fastapi", entityID: db.entityID),
                  "a card click selects its entity")
        try check(map.hit(GraphPoint(x: -10_000, y: -10_000), in: blocks, tolerance: 6) == nil, "empty space hits nothing")

        // SM09: the overlay of the current scene puts a change on its owning card.
        let atlasScene = try requireScene(map, "p-atlas")
        let core = try unwrap(atlas.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library }, "AtlasCore")
        let overlay = try unwrap(map.overlay(projectID: "p-atlas", sessions: [ArchitectureOverlaySession(
            sessionID: "s1", changedFiles: [Array("Core/Sources/AtlasCore/ArchitectureMap.swift".utf8)])], now: 0), "overlay")
        let coreNode = try unwrap(atlasScene.scene.cards.first { $0.entityID == core.id }?.nodeID, "AtlasCore card")
        try check(overlay.badges[coreNode]?.changedFiles == 1 && overlay.badges[coreNode]?.sessions == ["s1"], "a change badges its owning card")
        try check(map.overlay(projectID: "p-unknown", sessions: [], now: 0) == nil, "no overlay without a scene")

        // Find spans projects in the given order.
        let found = map.find("atlas", order: ["p-atlas", "p-fastapi"])
        try check(found.first?.projectID == "p-atlas", "Find lists the first project's matches first")
        try check(!map.find("DATABASE_URL", order: ["p-atlas", "p-fastapi"]).isEmpty, "Find reaches relation labels")

        // Reveal: an entity inside a card enters that card's focus scene.
        let frontendBuild = try unwrap(fastapi.entities.first { $0.name == "frontend-build" }, "frontend-build")
        map.reveal(projectID: "p-fastapi", entityID: frontendBuild.id)
        await map.settle()
        try check(map.request("p-fastapi")?.focus == backend.entityID, "revealing a part enters its system")
        map.home(projectID: "p-fastapi")
        await map.settle()

        // A failing layout keeps the previous scene and reports why.
        let before = try requireScene(map, "p-fastapi")
        engine.failing = true
        map.setContext(projectID: "p-fastapi", nil)
        await map.settle()
        try check(map.laidOut["p-fastapi"] == before && map.layoutErrors["p-fastapi"] != nil, "a failed layout keeps the previous scene")
        engine.failing = false
        map.setContext(projectID: "p-fastapi", fixtureContext)
        await map.settle()
        try check(map.layoutErrors["p-fastapi"] == nil, "a later layout clears the error")

        // A new publication keeps the path; a removed project is forgotten.
        map.enter(projectID: "p-fastapi", entityID: backend.entityID)
        map.update(publications: ["p-fastapi": fastapi, "p-atlas": atlas])
        await map.settle()
        try check(map.request("p-fastapi")?.focus == backend.entityID, "an unchanged publication keeps navigation")
        try await fileCards(map, atlas: atlas, fixtures: fixtures)
        try await wholeMap(map, fastapi: fastapi, atlas: atlas)
        try await wholeFiles(map)
        try await wholeTiles(map, atlas: atlas, atlasFull: try publication("atlas.full"), fastapi: fastapi)
        try await wholeLoad(map, atlas: atlas, atlasFull: try publication("atlas.full"))
        try await tilePlaces(map, atlas: atlas)
        map.retain(projectIDs: ["p-fastapi"])
        try check(map.laidOut["p-atlas"] == nil && map.navigation["p-atlas"] == nil && map.projection("p-atlas") == nil
                  && map.outlineRows["p-atlas"] == nil, "a removed project is forgotten")
        try check(map.fileGrids["p-atlas"] == nil && map.folderFiles["p-atlas"] == nil, "a removed project's file cards are forgotten")
        print("PASS SM08.2/SM09 map controller: outline, navigation, packing, hits, overlay, Find, reveal, layout failure and retention")
        try fallbackLog()
    }

    /// P0.16: a layout fallback is logged at once, then at most a line a minute with
    /// the count between; nothing before the log is connected.
    static func fallbackLog() throws {
        final class Lines: @unchecked Sendable { var items: [String] = [] }
        let lines = Lines(), log = LayoutFallbackLog()
        struct Down: Error, CustomStringConvertible { var description: String { "the helper is down" } }
        let start = Date(timeIntervalSince1970: 1_000_000)
        log.report(Down(), now: start)
        try check(lines.items.isEmpty, "a line before the log was connected")
        log.connect { lines.items.append($0) }
        log.report(Down(), now: start)
        for second in 1...5 { log.report(Down(), now: start + Double(second)) }
        log.report(Down(), now: start + 61)
        try check(lines.items == ["Map layout used the basic engine: the helper is down",
                                  "Map layout used the basic engine: the helper is down (5 more since the last line)"],
                  "fallback lines: \(lines.items)")
        print("PASS P0.16 layout fallbacks are logged, at most a line a minute")
    }

    /// FC1: a folder with files and no systems inside opens onto file cards: the box grows
    /// for them, its first page is asked for once, the reply becomes cards that hit-test to
    /// `.file` selections, the overflow selects the folder, Back drops them and opening
    /// again (or a new publication) reads again, and a failure can be retried.
    @MainActor static func fileCards(_ map: ArchitectureMapController, atlas: ArchitecturePublication, fixtures: URL) async throws {
        var wants = 0
        map.onFolderFilesWant = { wants += 1 }
        var gridPublications = 0
        let counter = map.$fileGrids.dropFirst().sink { _ in gridPublications += 1 }
        defer { counter.cancel() }
        map.home(projectID: "p-atlas")
        await map.settle()
        func leafCard() -> ArchitectureCard? {
            map.laidOut["p-atlas"]?.scene.cards.first { card in
                card.previews.isEmpty && card.hidden.isEmpty && map.projection("p-atlas")?.entities[card.entityID].map(ArchitectureFileGrid.opensToFiles) == true
            }
        }
        if leafCard() == nil, let repository = map.laidOut["p-atlas"]?.scene.cards.first(where: { $0.kind == .repository }) {
            map.open(projectID: "p-atlas", entityID: repository.entityID)
            await map.settle()
        }
        let leaf = try unwrap(leafCard(), "a leaf folder card")
        let entity = try unwrap(atlas.entities.first { $0.id == leaf.entityID }, "leaf entity")
        try check(!map.canOpen(leaf, projectID: "p-atlas"), "without the runtime's file listing a leaf folder doesn't open")
        map.setFolderFilesAvailable(true)
        try check(map.canOpen(leaf, projectID: "p-atlas") && map.canOpen(projectID: "p-atlas", entityID: leaf.entityID), "a leaf folder opens")
        try check(wants == 0 && map.folderFileRequests.isEmpty, "nothing is read before a folder opens")
        let parent = map.request("p-atlas")

        map.open(projectID: "p-atlas", entityID: leaf.entityID)
        await map.settle()
        let scene = try requireScene(map, "p-atlas")
        try check(scene.scene.group?.entityID == leaf.entityID && scene.scene.cards.isEmpty, "the folder opens on its box alone")
        try check(map.openFolder("p-atlas")?.id == leaf.entityID, "the open folder is known")
        let box = try unwrap(scene.frames[leaf.nodeID], "the folder's box")
        let needed = ArchitectureFileGrid.groupSize(fileCount: Int(entity.fileCount ?? 0))
        try check(box.width >= needed.width && box.height >= needed.height, "the box grows for its files: \(box) for \(needed)")
        let request = EntityFilesRequest(projectID: "p-atlas", publicationID: atlas.publicationID, entityID: leaf.entityID)
        try check(wants == 1 && map.folderFileRequests == [request], "its first page is asked for once: \(wants) \(map.folderFileRequests)")
        try check(map.fileGrids["p-atlas"] == nil, "no cards before the files arrive")

        // The reply: the files become cards inside the box, sorted by name.
        let names = ["zeta.swift", "Alpha.md", "beta.json"]
        let prefix = entity.ownedPaths.first.map { $0.hasSuffix("/") || $0.isEmpty ? $0 : $0 + "/" } ?? ""
        let files = names.map { name -> String in
            let path = prefix + name
            return "{\"id\": \"\(Data(path.utf8).base64EncodedString())\", \"path\": \"\(path)\", \"kind\": \"file\", \"source\": \(name.hasSuffix(".swift"))}"
        }
        let json = "{\"publication_id\": \"\(atlas.publicationID)\", \"entity_id\": \"\(leaf.entityID)\", \"files\": [\(files.joined(separator: ","))], \"next_cursor\": null}"
        let page = try JSONDecoder().decode(ArchitectureEntityFiles.self, from: Data(json.utf8))
        let published = gridPublications
        map.applyFolderFiles(page, for: request)
        let grid = try unwrap(map.fileGrids["p-atlas"], "file cards")
        try check(grid.cells.map(\.file.name) == ["Alpha.md", "beta.json", "zeta.swift"] && grid.frame == box, "cards in name order in the box")
        try check(map.folderFileRequests.isEmpty && gridPublications == published + 1, "one reply, one set of cards, nothing more asked")
        map.applyFolderFiles(page, for: request)
        try check(gridPublications == published + 1, "a late repeat of the reply changes nothing")

        // Hits: a card selects its file, the box's title row selects nothing here (the
        // folder's own hit), and the overflow card selects the folder.
        let blocks = map.blocks(order: ["p-atlas"])
        let block = try unwrap(blocks.first, "block")
        let cell = grid.cells[2]
        let center = block.world(GraphPoint(x: cell.rect.x + cell.rect.width / 2, y: cell.rect.y + cell.rect.height / 2))
        let hit = try unwrap(map.fileHit(center, in: blocks), "file card hit")
        try check(map.selection(forFile: hit) == .file(projectID: "p-atlas", entityID: leaf.entityID, path: cell.file.rawPath),
                  "a click on a file card selects that file")
        try check(map.fileHit(block.world(GraphPoint(x: box.x + 4, y: box.y + 4)), in: blocks) == nil, "the box's title row is no file")
        try check(map.selection(forFile: ("p-atlas", leaf.entityID, .overflow)) == .entity(projectID: "p-atlas", entityID: leaf.entityID),
                  "the overflow card selects the folder")
        let started = Date()
        for _ in 0..<1000 { _ = map.fileHit(center, in: blocks) }
        let perHit = Date().timeIntervalSince(started) / 1000
        try check(perHit < 0.001, "a pointer move's file hit test is cheap: \(perHit * 1e6) µs")

        // Back: the scene above, no cards, nothing wanted. Opening again reads again.
        map.back(projectID: "p-atlas")
        await map.settle()
        try check(map.request("p-atlas") == parent && map.fileGrids["p-atlas"] == nil && map.folderFiles["p-atlas"] == nil
                  && map.folderFileRequests.isEmpty, "Back returns to the scene above and drops the cards")
        map.open(projectID: "p-atlas", entityID: leaf.entityID)
        await map.settle()
        try check(wants == 2 && map.folderFileRequests == [request], "opening again reads the files again")

        // A failed page says why and stops; Try Again asks once more.
        map.failFolderFiles(code: "stale_publication", detail: "changed", for: request)
        try check(map.folderFiles["p-atlas"]?.error == EntityFilesText.mapChanged && map.folderFileRequests.isEmpty, "a failure stops asking")
        map.retryFolderFiles("p-atlas")
        try check(wants == 3 && map.folderFileRequests == [request], "Try Again asks again")
        map.applyFolderFiles(page, for: request)
        try check(map.fileGrids["p-atlas"]?.cells.count == 3, "the retried page becomes cards")

        // A new publication of the project reads the open folder's files again.
        let full = try ArchitecturePublication.decode(Data(contentsOf: fixtures.appendingPathComponent("atlas.full.json")))
        var reread = false
        if full.entities.contains(where: { $0.id == leaf.entityID }) {
            let before = wants
            map.update(publications: ["p-atlas": full])
            await map.settle()
            if map.openFolder("p-atlas")?.id == leaf.entityID {
                let again = EntityFilesRequest(projectID: "p-atlas", publicationID: full.publicationID, entityID: leaf.entityID)
                try check(wants == before + 1 && map.folderFileRequests == [again] && map.fileGrids["p-atlas"] == nil,
                          "a new publication reads the files again: \(wants) \(map.folderFileRequests)")
                reread = true
                map.update(publications: ["p-atlas": atlas])
                await map.settle()
                map.applyFolderFiles(page, for: request)
            }
        }
        try check(map.fileGrids["p-atlas"]?.cells.count == 3, "back on the first publication, its cards")
        print("FC1: a new publication re-read checked: \(reread)")

        // Losing the runtime's support closes the cards.
        let wanted = wants
        map.setFolderFilesAvailable(false)
        try check(map.fileGrids["p-atlas"] == nil && map.folderFiles["p-atlas"] == nil && !map.canOpen(leaf, projectID: "p-atlas"),
                  "without support no cards and no opening")
        map.setFolderFilesAvailable(true)
        try check(wants == wanted + 1 && map.folderFileRequests == [request], "support back: the open folder reads its files")
        print("PASS FC1 file cards: a leaf folder opens, its box grows, one read per opening, cards hit-test to files, Back, retry, support")

    }

    /// LM7b: the whole map in the controller.
    @MainActor static func wholeMap(_ map: ArchitectureMapController, fastapi: ArchitecturePublication,
                                    atlas: ArchitecturePublication) async throws {
        // LM7b: the whole map. The toggle shows it, packed (no helper), with frames.
        map.home(projectID: "p-atlas")
        await map.settle()
        map.setLevel(projectID: "p-atlas", .whole)
        await map.settle()
        var whole = try requireScene(map, "p-atlas")
        try check(whole.scene.request.level == .whole && !whole.scene.frames.isEmpty, "the whole map has frames")
        try check(whole.geometry.viewKey.engineID == WholeSceneLayout.engineIdentity.id, "packed by the whole map's engine")
        let frameLeaf = try unwrap(whole.scene.frames.first { $0.role == .entity }, "a frame of a child entity")
        // A hit on a frame selects its entity; drilling is a camera step on the same scene.
        try check(map.selection(for: .card(frameLeaf.nodeID), projectID: "p-atlas") == .entity(projectID: "p-atlas", entityID: frameLeaf.entityID),
                  "a frame selects its entity")
        // Each entity has one node: a group's own and more frames claim none (the overlay inverts it).
        let claimed = whole.entityByNode
        try check(Set(claimed.values).count == claimed.count, "one node per entity")
        try check(whole.scene.frames.allSatisfy { ($0.role == .own || $0.role == .more) == (claimed[$0.nodeID] == nil) },
                  "own and more frames claim no entity")
        // The whole map's outline: groups with their frames.
        let groups = whole.scene.frames.filter { $0.role == .group }
        try check(map.outlineRows["p-atlas"]?.count == groups.count && !groups.isEmpty, "the outline lists the groups")
        try check(Set((map.outlineRows["p-atlas"] ?? []).map(\.entityID)) == Set(groups.map(\.entityID)), "each outline group row names its group")
        // A selection only highlights; Open drills to the entity's frame, never a scene.
        let stackBefore = map.navigation["p-atlas"]!.current
        let relayoutsBefore = map.relayouts["p-atlas"] ?? 0
        try check(!map.reveal(projectID: "p-atlas", entityID: frameLeaf.entityID), "reveal never moves the whole map")
        try check(map.canOpen(projectID: "p-atlas", entityID: frameLeaf.entityID), "a frame's entity can be opened")
        map.open(projectID: "p-atlas", entityID: frameLeaf.entityID)
        try check(map.navigation["p-atlas"]?.frames == [frameLeaf.groupNodeID!, frameLeaf.nodeID]
                  && map.navigation["p-atlas"]?.current == stackBefore, "Open drills by frame, no scene pushed")
        map.enter(projectID: "p-atlas", entityID: frameLeaf.groupNodeID.flatMap { g in whole.scene.frames.first { $0.nodeID == g }?.entityID } ?? "")
        try check(map.navigation["p-atlas"]?.current == stackBefore, "enter never pushes a scene on the whole map")
        map.home(projectID: "p-atlas")
        map.enterFrame(projectID: "p-atlas", nodeID: frameLeaf.nodeID)
        await map.settle()
        try check(map.relayouts["p-atlas"] ?? 0 == relayoutsBefore, "frame steps start no relayout")
        let path = try unwrap(map.navigation["p-atlas"], "a path")
        try check(path.frames == [frameLeaf.groupNodeID!, frameLeaf.nodeID] && path.canGoBack, "the frame path: its group, then it")
        try check(try requireScene(map, "p-atlas").scene == whole.scene, "the same scene")
        try check(map.currentFrame(projectID: "p-atlas")?.rect == whole.geometry.nodes.first { $0.id == frameLeaf.nodeID }?.frame,
                  "the camera's frame is laid out")
        // Back pops the frame, then the group, before any scene; each is a step.
        let beforeBack = map.frameStep.serial
        map.back(projectID: "p-atlas")
        try check(map.frameStep == .init(projectID: "p-atlas", serial: beforeBack + 1), "Back is a frame step")
        try check(map.navigation["p-atlas"]?.frames == [frameLeaf.groupNodeID!], "Back: the group")
        map.back(projectID: "p-atlas")
        try check(map.navigation["p-atlas"]?.frames == [] && map.navigation["p-atlas"]?.canGoBack == false, "Back: the whole map")
        // A new map keeps an entered frame it still has and drops one it lost.
        map.enterFrame(projectID: "p-atlas", nodeID: frameLeaf.nodeID)
        let steps = map.frameStep.serial
        map.enterFrame(projectID: "p-atlas", nodeID: frameLeaf.nodeID)
        try check(map.frameStep == .init(projectID: "p-atlas", serial: steps + 1), "the frame it is on is aimed at again")
        // A relayout of the same map (another lens) keeps the frame and takes no step.
        let relayoutsNow = map.relayouts["p-atlas"] ?? 0
        map.setLens(projectID: "p-atlas", .dependency)
        await map.settle()
        try check((map.relayouts["p-atlas"] ?? 0) > relayoutsNow && map.navigation["p-atlas"]?.currentFrame == frameLeaf.nodeID,
                  "a relayout keeps the frame")
        map.setLens(projectID: "p-atlas", .interaction)
        await map.settle()
        map.update(publications: ["p-fastapi": fastapi, "p-atlas": fastapi])
        await map.settle()
        let kept = Set(try requireScene(map, "p-atlas").scene.frames.map(\.nodeID))
        try check(map.frameStep.serial == steps + 1, "a new map dropping a frame is no step")
        try check(!kept.contains(frameLeaf.nodeID) && (map.navigation["p-atlas"]?.frames ?? []).allSatisfy(kept.contains)
                  && map.navigation["p-atlas"]?.currentFrame != frameLeaf.nodeID, "a new map drops frames it lost")
        map.update(publications: ["p-fastapi": fastapi, "p-atlas": atlas])
        await map.settle()
        map.home(projectID: "p-atlas")
        // A lens keeps the whole map; the toggle returns to the systems map.
        map.setLens(projectID: "p-atlas", .dependency)
        await map.settle()
        whole = try requireScene(map, "p-atlas")
        try check(whole.scene.request.level == .whole && whole.scene.request.lens == .dependency, "a lens keeps the whole map")
        map.setLevel(projectID: "p-atlas", .standard)
        await map.settle()
        try check(try requireScene(map, "p-atlas").scene.frames.isEmpty && map.navigation["p-atlas"]?.level == .standard,
                  "back to the systems map")
        print("PASS LM7b whole map: packed with frames, one node per entity, an outline, Open drills by frame without relayout, Back pops frames, a new map drops lost frames, a lens keeps it, the toggle returns")
    }

    /// A page of code graph files: `runs` are (owner index or -1, count), files named in order.
    static func wholePage(status: String = "complete", generation: Int = 1, revision: Int = 5, total: Int, first: Int,
                          owners: [String], runs: [(Int, Int)], next: String?) throws -> WholeMapFiles {
        var at = first
        var runRows: [JSONValue] = []
        for (owner, count) in runs {
            runRows.append(.array([.number(Double(owner)), .number(Double(at)), .number(Double(count))])); at += count
        }
        let files: [JSONValue] = (first..<at).map { .array([.number(0), .string("f\($0).swift"), .number(-1), .number(1), .number(-1)]) }
        return try WholeMapFiles(.object([
            "status": .string(status), "generation": .number(Double(generation)), "revision": .number(Double(revision)),
            "files_total": .number(Double(total)), "first": .number(Double(first)), "owners": .array(owners.map(JSONValue.string)),
            "folders": .array([.string("src")]), "languages": .array([]), "runs": .array(runRows), "files": .array(files),
            "next_cursor": next.map(JSONValue.string) ?? .null]))
    }

    /// N2: what the whole map says while it waits for its tiles (queued, indexing,
    /// paused, reading, laid out), kept while the activity feed fails, and why it
    /// has none (a failed base, a failed read, no files); nothing off the whole map.
    @MainActor static func wholeLoad(_ map: ArchitectureMapController, atlas: ArchitecturePublication,
                                     atlasFull: ArchitecturePublication) async throws {
        let id = "p-atlas"
        map.retain(projectIDs: ["p-fastapi"])
        map.wholeRetryDelay = { _ in .seconds(3600) }
        map.setWholeMapAvailable(true)
        map.adoptCodeGraph([id: CodeGraphStatus(state: "queued", generation: 1)])
        map.update(publications: ["p-atlas": atlas])
        await map.settle()
        map.setLevel(projectID: id, .standard)
        await map.settle()
        try check(map.wholeLoadModel.loads[id] == nil && map.wholeLoadKinds[id] == nil, "the systems map says nothing")
        map.setLevel(projectID: id, .whole)
        await map.settle()
        try check(map.wholeLoadModel.loads[id] == .waiting && map.wholeLoadKinds[id]?.placeholder == "Indexing files…"
                  && map.wholeFileRequests.isEmpty, "a queued base: waiting, nothing read")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "building", generation: 1, filesDone: 1200, filesTotal: 31435)])
        try check(map.wholeLoadModel.loads[id] == .indexing(done: 1200, total: 31435, paused: false)
                  && map.wholeLoadModel.loads[id]?.message == "Indexing 1,200 of 31,435 files…" && map.wholeLoadKinds[id] == .indexing,
                  "a building base: its progress, \(map.wholeLoadModel.loads[id]?.message ?? "nil")")
        let kindsBefore = map.wholeLoadKinds
        map.adoptCodeGraph([id: CodeGraphStatus(state: "building", generation: 1, filesDone: 2400, filesTotal: 31435)])
        try check(map.wholeLoadModel.loads[id] == .indexing(done: 2400, total: 31435, paused: false) && map.wholeLoadKinds == kindsBefore,
                  "progress moves the line only")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "paused", generation: 1, filesDone: 2400, filesTotal: 31435)])
        try check(map.wholeLoadModel.loads[id]?.message == "Indexing paused while a map is made: 2,400 of 31,435 files", "a paused base says so")
        // The activity feed failing (or the child recycled) keeps the line, never an error.
        map.adoptCodeGraph(nil)
        try check(map.wholeLoadModel.loads[id] == .indexing(done: 2400, total: 31435, paused: true), "no statuses: the last line stays")
        // Finished: read, then laid out as tiles, "Reading" until they're drawn.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 1, filesDone: 5, filesTotal: 5)])
        let first = try unwrap(map.wholeFileRequests.first, "a finished base is read")
        try check(map.wholeLoadModel.loads[id] == .reading(total: 5) && map.wholeLoadModel.loads[id]?.message == "Reading 5 files…"
                  && map.wholeLoadKinds[id]?.placeholder == "Reading files…", "reading its files")
        let owners = Array(try requireScene(map, id).scene.frames.filter { $0.role == .entity }.prefix(2).map(\.entityID))
        map.applyWholeFiles(try wholePage(total: 5, first: 0, owners: [owners[0]], runs: [(0, 3)], next: "5:3"), for: first)
        try check(map.wholeLoadModel.loads[id] == .reading(total: 5), "still reading between pages")
        map.applyWholeFiles(try wholePage(total: 5, first: 3, owners: [owners[0], owners[1]], runs: [(0, 1), (1, 1)], next: nil),
                            for: WholeMapFilesRequest(projectID: id, cursor: "5:3", attempt: first.attempt))
        try check(map.wholeLoadModel.loads[id] == .reading(total: 5) && map.wholeLoadKinds[id] == .reading,
                  "a set read but not laid out yet still reads (no flash)")
        await map.settle()
        try check(map.tiles[id] != nil && map.wholeLoadModel.loads[id] == nil && map.wholeLoadKinds[id] == nil, "the tiles end the line")
        // A rebuild while tiles are shown says nothing; a failed one says so, over the last files.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "building", generation: 2, filesDone: 1, filesTotal: 5)])
        try check(map.wholeLoadModel.loads[id] == nil, "a rebuild under tiles: nothing")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "failed", generation: 2, reason: "disk full")])
        let failed = try unwrap(map.wholeLoadModel.loads[id], "a failed base is said")
        try check(failed == .failed(reason: "disk full", tilesShown: true) && failed.warns
                  && failed.message == "Couldn’t index this project’s files: disk full. Showing the files last indexed.", failed.message)

        // A read that failed: said, then read again.
        map.retain(projectIDs: ["p-fastapi"])
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 3, filesTotal: 5)])
        map.update(publications: ["p-atlas": atlas])
        await map.settle()
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let busy = try unwrap(map.wholeFileRequests.first, "a read for generation 3")
        map.failWholeFiles(code: "busy", detail: "The task service is busy.", for: busy)
        try check(map.wholeLoadModel.loads[id] == .readFailed(detail: "The task service is busy.")
                  && map.wholeLoadKinds[id]?.placeholder == "Files not read", "a failed read: said, in the frames too")
        // A code graph with no files: said, Structure offered (the line's button), "No files" in the frames.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 4, filesTotal: 0)])
        let empty = try unwrap(map.wholeFileRequests.first, "a read for generation 4")
        map.applyWholeFiles(try wholePage(total: 0, first: 0, owners: [], runs: [], next: nil), for: empty)
        await map.settle()
        try check(map.wholeLoadModel.loads[id] == .empty && map.wholeLoadKinds[id] == .empty && map.wholeLoadKinds[id]?.placeholder == "No files",
                  "no files: said once laid out, \(String(describing: map.wholeLoadModel.loads[id]))")
        // No code graph at all for a finished status: nothing to show either.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 5)])
        let none = try unwrap(map.wholeFileRequests.first, "a read for generation 5")
        map.applyWholeFiles(try WholeMapFiles(.object(["status": .string("none")])), for: none)
        await map.settle()
        try check(map.wholeLoadModel.loads[id] == .empty, "no code graph: nothing to show")
        // N2 review: a stale finished status whose read finds a base under way waits, never "no files".
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 51)])
        let stale = try unwrap(map.wholeFileRequests.first, "a read for generation 51")
        map.applyWholeFiles(try wholePage(status: "building", total: 1, first: 0, owners: [], runs: [], next: nil), for: stale)
        try check(map.wholeLoadModel.loads[id] == .waiting, "a base under way: waiting, \(String(describing: map.wholeLoadModel.loads[id]))")
        try check(WholeMapLoad.indexing(done: 0, total: 0, paused: true).message == "Indexing paused while a map is made"
                  && WholeMapLoad.indexing(done: 0, total: 0, paused: false).message == "Indexing files…", "no count yet")
        // A base the indexer gave up on, with no tiles.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "failed", generation: 6, reason: "indexer_stopped")])
        try check(map.wholeLoadModel.loads[id] == .failed(reason: "indexer_stopped", tilesShown: false)
                  && map.wholeLoadModel.loads[id]?.message.contains("starts again when Noon reopens") == true, "the indexer stopped")
        // Off the whole map, or off the canvas, nothing is said; a removed project goes.
        map.setLevel(projectID: id, .standard)
        await map.settle()
        try check(map.wholeLoadModel.loads[id] == nil && map.wholeLoadKinds[id] == nil, "the systems map: nothing")
        map.setLevel(projectID: id, .whole)
        await map.settle()
        try check(map.wholeLoadModel.loads[id] != nil, "back on the whole map: said again")
        map.isShown = { $0 != id }
        map.shownChanged()
        try check(map.wholeLoadModel.loads[id] == nil, "not on the canvas: nothing")
        map.isShown = { _ in true }
        map.shownChanged()
        // N2 review: no status and the map has folders and packages only (this
        // fixture): no code graph comes until a complete map, so none is promised.
        map.retain(projectIDs: ["p-fastapi"])
        map.adoptCodeGraph([:])
        map.update(publications: ["p-atlas": atlas])
        await map.settle()
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let once = try unwrap(map.wholeFileRequests.first, "no status: read once")
        map.applyWholeFiles(try WholeMapFiles(.object(["status": .string("none")])), for: once)
        await map.settle()
        try check(map.wholeLoadModel.loads[id] == .noBase && map.wholeLoadKinds[id]?.placeholder == "No files yet",
                  "a structure-only map: no files until a complete map, \(String(describing: map.wholeLoadModel.loads[id]))")
        // A complete map with no status yet: its indexing is to come.
        map.update(publications: ["p-atlas": atlasFull])
        await map.settle()
        try check(map.wholeLoadModel.loads[id] == .waiting, "a complete map: waiting, \(String(describing: map.wholeLoadModel.loads[id]))")
        map.retain(projectIDs: ["p-fastapi"])
        try check(map.wholeLoadModel.loads[id] == nil && map.wholeLoadKinds[id] == nil, "a removed project's line goes")
        print("PASS N2 whole-map load: queued, indexing with its progress, paused, kept without statuses, reading until the tiles, a failed base (over tiles too), a failed read, no files, a base under way, a structure-only map; nothing off the whole map")
    }

    /// N3: where an agent on a tile stands, said as its system (and, in a frame
    /// that isn't one system's own, what in it holds the file); a community named
    /// after its largest system by files.
    @MainActor static func tilePlaces(_ map: ArchitectureMapController, atlas: ArchitecturePublication) async throws {
        let id = "p-atlas"
        map.retain(projectIDs: ["p-fastapi"])
        map.setWholeMapAvailable(true)
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 20)])
        map.update(publications: ["p-atlas": atlas])
        await map.settle()
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let before = try requireScene(map, id).scene
        let entities = before.frames.filter { $0.role == .entity }
        let group = try unwrap(before.frames.first { frame in frame.role == .group && entities.contains { $0.groupNodeID == frame.nodeID } },
                               "a group with child systems")
        let children = entities.filter { $0.groupNodeID == group.nodeID }
        let more = before.frames.first { $0.role == .more && $0.groupNodeID == group.nodeID }
        // Files: 1 in the first child, 3 in the group itself (its own frame), 1 in a folded child.
        var owners = [children[0].entityID, group.entityID]
        var runs = [(0, 1), (1, 3)]
        if let folded = more?.members.first { owners.append(folded); runs.append((2, 1)) }
        let total = runs.reduce(0) { $0 + $1.1 }
        let request = try unwrap(map.wholeFileRequests.first, "a read")
        map.applyWholeFiles(try wholePage(total: total, first: 0, owners: owners, runs: runs, next: nil), for: request)
        await map.settle()
        let scene = try requireScene(map, id).scene
        let names = map.projection(id)?.entities
        let child = try unwrap(scene.frames.first { $0.entityID == children[0].entityID && $0.role == .entity }, "the child's frame")
        try check(map.tilePlace(projectID: id, frameNode: child.nodeID, file: 0) == child.title, "a system's own frame: its title")
        let own = try unwrap(scene.frames.first { $0.role == .own && $0.entityID == group.entityID }, "the group's own files")
        let groupName = try unwrap(names?[group.entityID]?.name, "the group's name")
        try check(own.title == "Files in \(groupName)" && map.tilePlace(projectID: id, frameNode: own.nodeID, file: 1) == "\(groupName) › src",
                  "the group's own files: the group and the folder, \(map.tilePlace(projectID: id, frameNode: own.nodeID, file: 1) ?? "nil")")
        if let more, let folded = more.members.first, let moreNow = scene.frames.first(where: { $0.nodeID == more.nodeID }) {
            let foldedName = try unwrap(names?[folded]?.name, "the folded system's name")
            try check(map.tilePlace(projectID: id, frameNode: moreNow.nodeID, file: 4) == "\(groupName) › \(foldedName)",
                      "a folded system: the group and the system")
            print("N3: a +N more frame checked")
        }
        try check(map.tilePlace(projectID: id, frameNode: child.nodeID, file: 99) == nil, "a file past the set: nothing")
        // The legend: the largest system by files, not the first with a title.
        let json = try JSONDecoder().decode(JSONValue.self, from: Data("""
            {"revision": 1, "status": "complete", "communities": [{"rank": 0, "owners": ["\(child.entityID)", "\(group.entityID)"],
             "files": 4, "hubs": []}, {"rank": 1, "owners": ["nobody"], "files": 0, "hubs": []}]}
            """.utf8))
        let found = try WholeMapCommunities(json)
        try check(map.communityName(projectID: id, found.communities[0]) == group.title, "named after its largest system")
        try check(map.communityName(projectID: id, found.communities[1]) == "1 system", "no frame: how many systems")
        print("PASS N3 tile places and community names: a system's title, the group and the folder or folded system, the largest system")
    }

    /// LM8a: the whole map reads the code graph's files page by page and is sized by them.
    @MainActor static func wholeFiles(_ map: ArchitectureMapController) async throws {
        let id = "p-atlas"
        var wants = 0
        map.onWholeFilesWant = { wants += 1 }
        // Retries after a failure wait an hour here, except where they are checked.
        map.wholeRetryDelay = { _ in .seconds(3600) }
        map.setLevel(projectID: id, .standard)
        await map.settle()
        map.setWholeMapAvailable(true)
        try check(map.wholeFileRequests.isEmpty, "nothing is read for the systems map")
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let first = WholeMapFilesRequest(projectID: id, cursor: nil, attempt: 1)
        try check(map.wholeFileRequests == [first] && wants == 1, "the whole map asks for its first page")
        let scene = try requireScene(map, id).scene
        let entities = scene.frames.filter { $0.role == .entity }.prefix(2).map(\.entityID)
        try check(entities.count == 2, "two frames of child entities")
        // Two pages: a run split across them, then the set sizes the frames.
        map.applyWholeFiles(try wholePage(total: 5, first: 0, owners: [entities[0]], runs: [(0, 3)], next: "5:3"), for: first)
        let second = WholeMapFilesRequest(projectID: id, cursor: "5:3", attempt: 1)
        try check(map.wholeFileRequests == [second] && wants == 2, "the next page is asked for")
        let before = map.relayouts[id] ?? 0
        map.applyWholeFiles(try wholePage(total: 5, first: 3, owners: [entities[0], entities[1]], runs: [(0, 1), (1, 1)], next: nil),
                            for: second)
        await map.settle()
        try check(map.wholeFileRequests.isEmpty && map.wholeFiles[id]?.shown?.counts == [entities[0]: 4, entities[1]: 1],
                  "a complete set is shown")
        let sized = try requireScene(map, id).scene.frames
        try check((map.relayouts[id] ?? 0) == before + 1
                  && sized.first { $0.entityID == entities[0] && $0.role == .entity }?.files == 4
                  && sized.first { $0.entityID == entities[1] && $0.role == .entity }?.files == 1,
                  "the whole map is sized by the code graph's files")
        // A late or repeated reply is dropped.
        map.applyWholeFiles(try wholePage(total: 5, first: 3, owners: [entities[0]], runs: [(0, 2)], next: nil), for: second)
        try check(map.wholeFiles[id]?.shown?.counts[entities[0]] == 4, "a reply nobody waits for is dropped")

        // A build in progress keeps the set; a finished one reads again.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "building", generation: 2)])
        try check(map.wholeFileRequests.isEmpty, "nothing is read while the code graph builds")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 2)])
        let again = WholeMapFilesRequest(projectID: id, cursor: nil, attempt: 2)
        try check(map.wholeFileRequests == [again], "a finished build reads the files again")
        map.applyWholeFiles(try wholePage(status: "building", total: 1, first: 0, owners: [entities[1]], runs: [(0, 1)], next: nil),
                            for: again)
        try check(map.wholeFileRequests.isEmpty && map.wholeFiles[id]?.shown?.counts[entities[0]] == 4,
                  "a base caught building keeps the last set")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 2)])
        try check(map.wholeFileRequests.isEmpty, "the same status reads nothing more")
        // The same set read again lays nothing out.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 3)])
        let third = WholeMapFilesRequest(projectID: id, cursor: nil, attempt: 3)
        let layoutsNow = map.relayouts[id] ?? 0
        map.applyWholeFiles(try wholePage(total: 5, first: 0, owners: [entities[0]], runs: [(0, 3)], next: "5:3"), for: third)
        map.applyWholeFiles(try wholePage(total: 5, first: 3, owners: [entities[0], entities[1]], runs: [(0, 1), (1, 1)], next: nil),
                            for: WholeMapFilesRequest(projectID: id, cursor: "5:3", attempt: 3))
        await map.settle()
        try check((map.relayouts[id] ?? 0) == layoutsNow, "an unchanged set lays nothing out")

        // The base moved under the pages: start over, three times at most.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 4)])
        for attempt in 4...6 {
            let request = WholeMapFilesRequest(projectID: id, cursor: nil, attempt: attempt)
            try check(map.wholeFileRequests == [request], "attempt \(attempt) asks for the first page")
            map.applyWholeFiles(try wholePage(revision: 6, total: 5, first: 0, owners: [entities[0]], runs: [(0, 3)], next: "6:3"),
                                for: request)
            map.failWholeFiles(code: "invalid_cursor", detail: "moved", for: WholeMapFilesRequest(projectID: id, cursor: "6:3", attempt: attempt))
        }
        let request = WholeMapFilesRequest(projectID: id, cursor: nil, attempt: 7)
        try check(map.wholeFileRequests == [request], "a third restart")
        map.applyWholeFiles(try wholePage(revision: 6, total: 5, first: 0, owners: [entities[0]], runs: [(0, 3)], next: "6:3"), for: request)
        map.failWholeFiles(code: "invalid_cursor", detail: "moved", for: WholeMapFilesRequest(projectID: id, cursor: "6:3", attempt: 7))
        try check(map.wholeFileRequests.isEmpty && map.wholeFiles[id]?.failure != nil && map.wholeFiles[id]?.shown != nil,
                  "after three restarts the read fails and the last set stays")

        // Any other failure (the runtime busy, a timeout) is read again after a backoff,
        // under the same status; coming back to the whole map reads again at once.
        var delays: [Int] = []
        map.wholeRetryDelay = { n in delays.append(n); return .milliseconds(30) }
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 40)])
        let busy = try unwrap(map.wholeFileRequests.first, "a read for generation 40")
        map.failWholeFiles(code: "busy", detail: "busy", for: busy)
        try check(map.wholeFileRequests.isEmpty && map.wholeFiles[id]?.failure == "busy", "a busy runtime: no read at once")
        try await until("the read is made again after the backoff") { !map.wholeFileRequests.isEmpty }
        let retried = map.wholeFileRequests[0]
        try check(retried.attempt > busy.attempt && retried.cursor == nil, "a new read from the first page")
        map.failWholeFiles(code: "local_timeout", detail: "timed out", for: retried)
        try await until("the second retry") { !map.wholeFileRequests.isEmpty }
        try check(delays == [1, 2], "the backoff grows with each failure in a row: \(delays)")
        map.wholeRetryDelay = { _ in .seconds(3600) }
        let thirdRetry = map.wholeFileRequests[0]
        map.failWholeFiles(code: "busy", detail: "busy", for: thirdRetry)
        map.setLevel(projectID: id, .standard)
        await map.settle()
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let returned = try unwrap(map.wholeFileRequests.first, "coming back after a failure reads at once")
        map.applyWholeFiles(try wholePage(total: 5, first: 0, owners: [entities[0]], runs: [(0, 3)], next: "5:3"), for: returned)
        map.applyWholeFiles(try wholePage(total: 5, first: 3, owners: [entities[0], entities[1]], runs: [(0, 1), (1, 1)], next: nil),
                            for: WholeMapFilesRequest(projectID: id, cursor: "5:3", attempt: returned.attempt))
        try check(map.wholeFiles[id]?.failure == nil && map.wholeFiles[id]?.failures == 0, "a set read clears the failures")
        // Statuses missing for a while (the activity feed failing) read nothing again.
        let failedStatus = map.codeGraph
        map.adoptCodeGraph(nil)
        try check(map.wholeFileRequests.isEmpty, "no statuses: the set read stays")
        map.adoptCodeGraph(failedStatus)
        try check(map.wholeFileRequests.isEmpty, "the same status back: nothing read")
        // A build finishing while a read runs is read right after it.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 6)])
        let running = try unwrap(map.wholeFileRequests.first, "a read for generation 6")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 7)])
        try check(map.wholeFileRequests == [running], "one read at a time")
        map.applyWholeFiles(try wholePage(total: 5, first: 0, owners: [entities[0]], runs: [(0, 3)], next: "5:3"), for: running)
        let runningNext = WholeMapFilesRequest(projectID: id, cursor: "5:3", attempt: running.attempt)
        map.applyWholeFiles(try wholePage(total: 5, first: 3, owners: [entities[0], entities[1]], runs: [(0, 1), (1, 1)], next: nil),
                            for: runningNext)
        try check(map.wholeFileRequests == [WholeMapFilesRequest(projectID: id, cursor: nil, attempt: running.attempt + 1)],
                  "the build that finished meanwhile is read next")
        // Leaving mid-read stops it; coming back reads again.
        map.setLevel(projectID: id, .standard)
        await map.settle()
        try check(map.wholeFileRequests.isEmpty, "leaving stops the read")
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let resumed = try unwrap(map.wholeFileRequests.first, "coming back reads again")
        map.applyWholeFiles(try wholePage(total: 5, first: 0, owners: [entities[0]], runs: [(0, 3)], next: "5:3"), for: resumed)
        map.applyWholeFiles(try wholePage(total: 5, first: 3, owners: [entities[0], entities[1]], runs: [(0, 1), (1, 1)], next: nil),
                            for: WholeMapFilesRequest(projectID: id, cursor: "5:3", attempt: resumed.attempt))
        await map.settle()
        try check(map.wholeFileRequests.isEmpty, "read once more, then done")
        // Leaving the whole map keeps the set; coming back with the same status reads nothing.
        map.setLevel(projectID: id, .standard)
        await map.settle()
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let back = try requireScene(map, id).scene.frames.first { $0.entityID == entities[0] && $0.role == .entity }?.files
        try check(map.wholeFileRequests.isEmpty && back == 4, "coming back shows the last set without a read")
        // No code graph: the publication's counts again.
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 5)])
        let fifth = try unwrap(map.wholeFileRequests.first, "a read after a new build")
        map.applyWholeFiles(try WholeMapFiles(.object(["status": .string("none")])), for: fifth)
        await map.settle()
        let unsized = try requireScene(map, id).scene.frames.first { $0.entityID == entities[0] && $0.role == .entity }?.files
        try check(map.wholeFiles[id]?.shown == nil && unsized != 4, "no code graph: sized by the publication again")
        map.retain(projectIDs: ["p-fastapi"])
        try check(map.wholeFiles[id] == nil, "a removed project's files go")
        print("PASS LM8a whole-map files: read page by page while shown, sized by them, again after a finished build, kept while building, restarted when the base moves, dropped with the project")
    }

    @MainActor static func until(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !condition() {
            if ContinuousClock.now > deadline { throw FixtureFailure(description: message) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// LM8b: a read set becomes tiles in the frames it sized; tiles big enough hit
    /// back to their files, select them, and the selected file finds its tile.
    @MainActor static func wholeTiles(_ map: ArchitectureMapController, atlas: ArchitecturePublication,
                                      atlasFull: ArchitecturePublication, fastapi: ArchitecturePublication) async throws {
        let id = "p-atlas"
        map.update(publications: ["p-atlas": atlas])
        await map.settle()
        map.setWholeMapAvailable(true)
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 10)])
        map.setLevel(projectID: id, .whole)
        await map.settle()
        try check(map.tiles[id] == nil, "no tiles before a set is read")
        let scene = try requireScene(map, id).scene
        let owners = Array(scene.frames.filter { $0.role == .entity }.prefix(3).map(\.entityID))
        let request = try unwrap(map.wholeFileRequests.first, "a read")
        // 40 + 300 + 7 files, and 5 nobody owns.
        map.applyWholeFiles(try wholePage(total: 352, first: 0, owners: owners, runs: [(0, 40), (1, 300), (2, 7), (-1, 5)], next: nil),
                            for: request)
        await map.settle()
        let tiles = try unwrap(map.tiles[id], "tiles once the set sized the map")
        let set0 = try unwrap(map.tileFiles[id], "the set the tiles index")
        try check(tiles.frames.values.reduce(0) { $0 + $1.files.count } == 347 && tiles.unplaced == 5, "every owned file is a tile")
        let laidOut = try requireScene(map, id)
        for owner in owners {
            let node = try unwrap(laidOut.scene.frameByOwner[owner], "\(owner) has a frame")
            let frame = try unwrap(tiles.frames[node], "its tiles")
            try check(frame.grid.count == laidOut.scene.frames.first { $0.nodeID == node }?.files, "a frame's tiles are its files")
            let rect = try unwrap(laidOut.frames[node], "laid out")
            try check(frame.grid.content.x >= rect.x && frame.grid.content.maxX <= rect.maxX + 1e-9
                      && Double(frame.grid.rows) * frame.grid.side <= rect.height - SceneBinTable.frameTitleBand, "tiles inside their frame")
        }
        // MS9 review: a selected frame's connections count every owner it holds.
        for owner in owners {
            let node = try unwrap(laidOut.scene.frameByOwner[owner], "placed")
            let frame = try unwrap(laidOut.scene.frames.first { $0.nodeID == node }, "its frame")
            try check(laidOut.scene.wholeOwners(forEntity: frame.entityID).contains(owner), "the frame's entity holds \(owner)")
            if let group = frame.groupNodeID, let groupFrame = laidOut.scene.frames.first(where: { $0.nodeID == group }) {
                try check(laidOut.scene.wholeOwners(forEntity: groupFrame.entityID).contains(owner), "its group holds it too")
                try check(laidOut.scene.wholeSystemByOwner[owner] == group, "its system is its group")
            }
        }
        // A tile's centre, big enough on screen, picks its file; too small, nothing.
        let node = laidOut.scene.frameByOwner[owners[1]]!
        let frame = tiles.frames[node]!
        let blocks = map.blocks(order: [id])
        let block = try unwrap(blocks.first, "a block")
        let cell = frame.grid.cell(17)
        let center = block.world(GraphPoint(x: cell.x + cell.width / 2, y: cell.y + cell.height / 2))
        let scale = ArchitectureMapController.pickableTile / frame.grid.side
        let hit = try unwrap(map.tileHit(center, in: blocks, scale: scale), "a tile hit")
        try check(hit.frame == node && hit.file == Int(frame.files[17]), "the hit is that tile's file")
        try check(map.tileHit(center, in: blocks, scale: scale * 0.9) == nil, "a tile too small to pick")
        guard case .file(let project, let entity, let path)? = map.selection(forTile: hit) else { throw FixtureFailure(description: "a file selection") }
        try check(project == id && entity == owners[1] && String(decoding: path, as: UTF8.self) == "src/f\(hit.file).swift",
                  "the tile selects its file under its owner")
        // LM8c: the hover label names the tile's file and folder.
        let details = try unwrap(map.tileDetails(projectID: id, file: hit.file), "a tile's details")
        try check(details.name == "f\(hit.file).swift" && details.folder == "src" && !details.detail.isEmpty, "the hover label: \(details)")
        try check(map.tileDetails(projectID: id, file: 10_000) == nil && map.tileDetails(projectID: "p-none", file: 0) == nil,
                  "no details past the set")
        let bands = try unwrap(map.tiles[id]?.frames[node]?.folders, "folder runs")
        try check(bands.count == 1 && bands[0].count == frame.files.count, "one folder: one band")
        let selected = try unwrap(map.selectedTile(projectID: id, path: path), "the selected file's tile")
        try check(selected.frame == node && selected.tile == 17, "the selected file finds its tile")
        try check(map.selectedTile(projectID: id, path: Array("src/none.swift".utf8)) == nil, "a file not in the set has none")
        // A new map relays out the same set: the selected file's tile follows the new
        // tiles, never the last answer (LM8b review). The other tier places these
        // owners alike; a map without them places none.
        for other in [atlasFull, fastapi] {
            map.update(publications: ["p-atlas": other])
            await map.settle()
            let now = map.tiles[id]
            let fresh = now?.tile(ofFile: hit.file)
            let asked = map.selectedTile(projectID: id, path: path)
            try check(asked?.frame == fresh?.frame && asked?.tile == fresh?.tile, "the selected tile is the new tiles' one")
        }
        try check(map.selectedTile(projectID: id, path: path) == nil, "a map without the owners has no tile for it")
        map.update(publications: ["p-atlas": atlas])
        await map.settle()
        // The title band is no tile.
        let band = block.world(GraphPoint(x: frame.grid.content.x + 1, y: frame.grid.content.y - 2))
        try check(map.tileHit(band, in: blocks, scale: 10) == nil, "the title band is no tile")
        // LM8d: the edges among the frames in view: one request for their owners.
        var edgeWants = 0
        map.onWholeEdgesWant = { edgeWants += 1 }
        map.wantEdges(projectID: id, frames: [node])
        let edgeRequest = try unwrap(map.wholeEdgeRequests.first, "an edges request")
        try check(edgeRequest.owners == [owners[1]] && edgeRequest.revision == 5 && edgeWants == 1, "the frame's owners at the set's revision")
        map.wantEdges(projectID: id, frames: [node])
        try check(map.wholeEdgeRequests == [edgeRequest] && edgeWants == 1, "the same frames ask once")
        let edgesJSON: JSONValue = .object(["revision": .number(5), "truncated": .bool(false), "edges": .array([
            .array([.number(Double(frame.files[0])), .number(Double(frame.files[1])), .number(1), .string("exact")])])])
        map.applyWholeEdges(try WholeMapEdges(.object(["revision": .number(4), "truncated": .bool(false), "edges": .array([])])), for: edgeRequest)
        try check(map.wholeEdges[id]?.edges == nil, "edges of another revision are dropped")
        map.wantEdges(projectID: id, frames: [node])
        let second = try unwrap(map.wholeEdgeRequests.first, "asked again")
        map.applyWholeEdges(try WholeMapEdges(edgesJSON), for: second)
        try check(map.wholeEdges[id]?.edges?.edges.count == 1 && map.wholeEdgeRequests.isEmpty, "the edges are kept")
        // UI1: the reply stands for its frame only; a frame not asked keeps its bundles.
        let coverage = try unwrap(map.wholeEdges[id]?.coverage, "what the lines stand for")
        try check(coverage.frames == [node] && !coverage.replaces(node, laidOut.scene.frameByOwner[owners[0]]!, drawn: { _ in true }), "a bundle to a frame not asked stays")
        let ends = try unwrap(map.wholeEdges[id]?.edges?.edges.first, "an edge")
        try check(tiles.tile(ofFile: ends.source)! == (node, 0) && tiles.tile(ofFile: ends.target)! == (node, 1), "its ends are tiles")
        map.wantEdges(projectID: id, frames: [node])
        try check(map.wholeEdgeRequests.isEmpty, "answered edges aren't asked again")
        // Two frames: their owners together; a failure asks again on the next want; none drop them.
        let other = laidOut.scene.frameByOwner[owners[0]]!
        map.wantEdges(projectID: id, frames: [node, other])
        let both = try unwrap(map.wholeEdgeRequests.first, "two frames")
        try check(both.owners == [owners[0], owners[1]].sorted(), "both frames' owners")
        map.failWholeEdges(code: "busy", for: both)
        map.wantEdges(projectID: id, frames: [node, other])
        let retried = try unwrap(map.wholeEdgeRequests.first, "a failure asks again")
        map.failWholeEdges(code: "invalid_cursor", for: retried)
        try check(map.wholeEdges[id]?.failed == false, "a moved base waits for the files")
        // UI10: a failure is asked again after a backoff, with no want (the camera still).
        let retryDelay = map.wholeRetryDelay
        map.wholeRetryDelay = { _ in .milliseconds(20) }
        map.wantEdges(projectID: id, frames: [node, other])
        let failing = try unwrap(map.wholeEdgeRequests.first, "asked once more")
        let wantsBefore = edgeWants
        map.failWholeEdges(code: "busy", for: failing)
        try check(map.wholeEdges[id]?.failed == true && map.wholeEdges[id]?.failures == 1, "the failure is counted")
        for _ in 0..<100 where map.wholeEdgeRequests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let again = try unwrap(map.wholeEdgeRequests.first, "a failure is retried by itself")
        try check(again.owners == failing.owners && again.attempt > failing.attempt && edgeWants == wantsBefore + 1, "the same owners, asked again")
        map.wholeRetryDelay = retryDelay
        map.failWholeEdges(code: "invalid_cursor", for: again)
        map.wantEdges(projectID: id, frames: [])
        try check(map.wholeEdges[id]?.edges == nil && map.wholeEdgeRequests.isEmpty, "no frames, no edges")
        try check(map.wholeEdges[id]?.coverage == nil, "no frames, no coverage")
        // LM9a: the tasks' overlays mark their changed tiles; read once, then on each change.
        var liveWants = 0
        map.onWholeLiveWant = { liveWants += 1 }
        map.setListedSessions(["task-a", "task-b"]) // UI2: only listed tasks are marked (Core tests the rest).
        map.setWholeLiveAvailable(true)
        let firstLive = try unwrap(map.wholeLiveRequests.first, "the overlays are read")
        try check(liveWants == 1, "one read")
        let changed = set0.path(of: Int(frame.files[3]))
        let deleted = set0.path(of: Int(frame.files[5]))
        let liveJSON: JSONValue = .object(["status": .string("complete"), "revision": .number(1), "sessions": .array([
            .object(["session": .string("task-a"), "live": .bool(true), "revision": .number(2), "truncated": .bool(false),
                     "files": .array([.array([.string(changed), .string("modified")]), .array([.string(deleted), .string("deleted")]),
                                      .array([.string("src/brand-new.swift"), .string("added")])])])])])
        map.applyWholeLive(try WholeMapLive(liveJSON), for: firstLive)
        await map.settleMarks()
        let marks = try unwrap(map.liveMarks[id]?[node], "marks on the frame")
        try check(marks == [LiveMark(tile: 3, session: "task-a", change: .modified), LiveMark(tile: 5, session: "task-a", change: .deleted)],
                  "the changed and deleted files' tiles, no tile for an added file: \(marks)")
        try check(map.wholeLiveRequests.isEmpty, "nothing more to read")
        try check(map.sharedTiles[id] == nil, "one task shares no tile")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 10, overlays: 1)])
        let secondLive = try unwrap(map.wholeLiveRequests.first, "an overlay change reads again")
        try check(map.wholeFileRequests.isEmpty, "an overlay change never reads the files again")
        // CO4b: two tasks changed one file: its tile is shared, the frame's too.
        let otherPath = set0.path(of: Int(frame.files[4]))
        map.applyWholeLive(try WholeMapLive(.object(["status": .string("complete"), "revision": .number(1), "sessions": .array([
            .object(["session": .string("task-a"), "live": .bool(true), "revision": .number(3), "truncated": .bool(false),
                     "files": .array([.array([.string(changed), .string("modified")])])]),
            .object(["session": .string("task-b"), "live": .bool(true), "revision": .number(1), "truncated": .bool(false),
                     "files": .array([.array([.string(changed), .string("deleted")]), .array([.string(otherPath), .string("modified")])])])])])),
                           for: secondLive)
        await map.settleMarks()
        try check(map.liveMarks[id]?[node]?.count == 3 && map.sharedTiles[id] == [node: [3]],
                  "a tile two tasks marked is shared: \(String(describing: map.sharedTiles[id]))")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 10, overlays: 3)])
        let thirdLive = try unwrap(map.wholeLiveRequests.first, "and read again")
        map.applyWholeLive(try WholeMapLive(.object(["status": .string("complete"), "revision": .number(1), "sessions": .array([])])),
                           for: thirdLive)
        await map.settleMarks()
        try check(map.liveMarks[id] == nil && map.sharedTiles[id] == nil, "no overlays, no marks, nothing shared")
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 10, overlays: 3)])
        try check(map.wholeLiveRequests.isEmpty, "the same count reads nothing")
        // Leaving before the reply: coming back reads again (LM9a review).
        map.adoptCodeGraph([id: CodeGraphStatus(state: "complete", generation: 10, overlays: 2)])
        let abandoned = try unwrap(map.wholeLiveRequests.first, "a read for count 2")
        map.setLevel(projectID: id, .standard)
        await map.settle()
        map.applyWholeLive(try WholeMapLive(liveJSON), for: abandoned)
        map.setLevel(projectID: id, .whole)
        await map.settle()
        let again = try unwrap(map.wholeLiveRequests.first, "coming back reads what was never read")
        // A failure reads again after a backoff.
        map.wholeLiveRetryDelay = { _ in .milliseconds(30) }
        map.failWholeLive(for: again)
        try check(map.wholeLiveRequests.isEmpty, "not at once")
        try await until("the overlays are read again after a failure") { !map.wholeLiveRequests.isEmpty }
        let retriedLive = map.wholeLiveRequests[0]
        map.applyWholeLive(try WholeMapLive(liveJSON), for: retriedLive)
        await map.settleMarks()
        try check(map.liveMarks[id]?[node]?.count == 2 && map.wholeLiveRequests.isEmpty, "read, and marked again")
        // MS10: the community lens asks for the communities of the shown set, once;
        // a reply colours by owner; a failure isn't asked again; it is remembered.
        var lenses: [String: Bool] = [:]
        map.storedLens = { lenses[$0] ?? false }
        map.storeLens = { lenses[$0] = $1 }
        let revision = try unwrap(map.tileFiles[id]?.revision, "the shown set's revision")
        try check(map.communityRequests.isEmpty, "nothing asked while the lens is off")
        map.setCommunityLens(projectID: id, true)
        try check(lenses[id] == true, "the choice is stored")
        let asked = try unwrap(map.communityRequests.first, "the communities asked for")
        try check(asked.revision == revision && map.communityRequests.count == 1, "for the shown set")
        map.wantCommunities(id)
        try check(map.communityRequests == [asked], "once")
        // MS10 review: a failure is retried with backoff, not the lens's end.
        map.wholeRetryDelay = { _ in .milliseconds(30) }
        map.failCommunities(code: "failed", for: asked)
        try check(map.communityRequests.isEmpty, "not at once")
        try await until("the communities are asked again after a failure") { !map.communityRequests.isEmpty }
        let communityRetry = map.communityRequests[0]
        try check(communityRetry != asked && communityRetry.revision == revision, "a new request for the same set")
        // A runtime without the method stops it until the lens is chosen again.
        map.failCommunities(code: "unsupported", for: communityRetry)
        map.wantCommunities(id)
        try check(map.communityRequests.isEmpty, "unsupported: not asked again")
        map.setCommunityLens(projectID: id, false)
        map.setCommunityLens(projectID: id, true)
        let chosen = try unwrap(map.communityRequests.first, "chosen again: asked again")
        let found = try WholeMapCommunities(.object(["revision": .number(Double(revision)), "status": .string("complete"),
            "communities": .array([.object(["rank": .number(0), "owners": .array([.string(owners[0]), .string(owners[1])]),
                                             "files": .number(20), "hubs": .array([])])])]))
        map.applyCommunities(found, for: chosen)
        try check(map.communities[id]?.rankByOwner[owners[1]] == 0 && map.communityRequests.isEmpty, "coloured by owner, nothing more asked")
        map.setCommunityLens(projectID: id, false)
        try check(lenses[id] == false && !map.communityLens.contains(id), "off, and stored")

        // The systems map has no tiles.
        map.setLevel(projectID: id, .standard)
        await map.settle()
        try check(map.tiles[id] == nil, "no tiles off the whole map")
        print("PASS LM8b tiles: every owned file a tile in its owner's frame, inside it; a big enough tile picks and selects its file, the selected file finds its tile; LM9a: the tasks' changed tiles marked, read on each overlay change only; none off the whole map")
    }

    @MainActor static func requireScene(_ map: ArchitectureMapController, _ project: String) throws -> ArchitectureLaidOutScene {
        try unwrap(map.laidOut[project], "no laid-out scene for \(project)")
    }

    static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw FixtureFailure(description: message) }
        return value
    }
}
