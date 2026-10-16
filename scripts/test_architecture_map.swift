import AtlasCore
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
        let map = ArchitectureMapController(layouts: ArchitectureSceneLayouts(engine: engine, store: nil))
        map.update(publications: ["p-fastapi": fastapi, "p-atlas": atlas])
        await map.settle()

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

        // The outline is built with the layout, and every row selects an entity.
        let outline = try unwrap(map.outlineRows["p-fastapi"], "outline rows")
        try check(outline.contains { row in map.outlineTarget(row.id).flatMap { map.projection("p-fastapi")?.entities[$0.entityID]?.name } == "backend" }, "the outline lists the overview's systems")
        func all(_ rows: [ArchitectureOutlineRow]) -> [ArchitectureOutlineRow] { rows.flatMap { [$0] + all($0.children ?? []) } }
        try check(all(outline).allSatisfy { map.outlineTarget($0.id)?.projectID == "p-fastapi" }, "every outline row maps to an entity")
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
        map.retain(projectIDs: ["p-fastapi"])
        try check(map.laidOut["p-atlas"] == nil && map.navigation["p-atlas"] == nil && map.projection("p-atlas") == nil
                  && map.outlineRows["p-atlas"] == nil, "a removed project is forgotten")
        print("PASS SM08.2/SM09 map controller: outline, navigation, packing, hits, overlay, Find, reveal, layout failure and retention")
    }

    @MainActor static func requireScene(_ map: ArchitectureMapController, _ project: String) throws -> ArchitectureLaidOutScene {
        try unwrap(map.laidOut[project], "no laid-out scene for \(project)")
    }

    static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw FixtureFailure(description: message) }
        return value
    }
}
