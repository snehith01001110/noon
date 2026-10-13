import Foundation
import Testing
@testable import AtlasCore

private func publication(_ name: String) throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

private func names(_ scene: ArchitectureScene, _ projection: ArchitectureProjection) -> [String: String] {
    var out = [String: String]()
    for card in scene.cards { out[card.nodeID] = projection.entities[card.entityID]?.name }
    for port in scene.ports { out[port.nodeID] = projection.entities[port.entityID]?.name }
    if let group = scene.group { out[group.nodeID] = projection.entities[group.entityID]?.name }
    return out
}

/// Every scene a publication offers: the overview in each context and lens, and the
/// focus scene of every card.
private func allScenes(_ projection: ArchitectureProjection) -> [ArchitectureScene] {
    var scenes: [ArchitectureScene] = []
    for context in [nil] + projection.publication.contexts.map(\.id) {
        for lens in ArchitectureLens.allCases {
            let overview = projection.scene(ArchitectureSceneRequest(contextID: context, lens: lens))
            scenes.append(overview)
            for card in overview.cards {
                scenes.append(projection.scene(ArchitectureSceneRequest(focus: card.entityID, contextID: context, lens: lens)))
            }
        }
    }
    return scenes
}

@Test func labelBinsFollowMeasuredTwelvePointText() {
    #expect(ArchitectureLabelMetrics.bin("routes /api") == .l80)
    #expect(ArchitectureLabelMetrics.bin("routes /") == .l80)
    #expect(ArchitectureLabelMetrics.bin("SMTP_HOST") == .l120)
    #expect(ArchitectureLabelMetrics.bin("DATABASE_URL") == .l120)
    #expect(ArchitectureLabelMetrics.bin("PLAYWRIGHT_BASE_URL") == .l160)
}

@Test func fastAPIOverviewHasSixCardsAndTheOracleEdges() throws {
    let p = try publication("fastapi-default.full")
    let projection = ArchitectureProjection(p)
    let request = ArchitectureSceneRequest.initialOverview(p)
    #expect(request.contextID != nil, "the one default Compose context")
    let scene = projection.scene(request)
    let n = names(scene, projection)
    #expect(Set(scene.cards.map(\.title)) == ["proxy", "db", "adminer", "backend", "mailpit", "playwright"])
    #expect(scene.input.options == SceneLayoutOptions(profile: .overview, direction: .down))
    _ = try SceneValidator.validate(scene.input)
    let db = try #require(scene.cards.first { $0.title == "db" })
    #expect(db.sizeBin == .datastore && db.basis.hasPrefix("Datastore"))
    let proxy = try #require(scene.cards.first { $0.title == "proxy" })
    #expect(proxy.markers.map(\.name) == ["8090:8080", "80:80"], "published ports are markers, not cards, in byte order")
    #expect(try #require(scene.cards.first { $0.title == "backend" }).previews.map(\.name) == ["frontend-build"])
    let edges = Set(scene.edges.map { "\(n[$0.sourceNode]!) \($0.family.rawValue) \(n[$0.targetNode]!)" })
    #expect(edges == [
        "proxy routes backend", "proxy routes adminer", "backend configured_endpoint db", "backend configured_endpoint mailpit",
        "playwright configured_endpoint backend", "playwright configured_endpoint mailpit",
    ])
    let playwright = try #require(scene.edges.first { n[$0.sourceNode] == "playwright" && n[$0.targetNode] == "backend" })
    #expect(playwright.members.count == 2 && playwright.label == "PLAYWRIGHT_BASE_URL, VITE_API_URL" && playwright.dashed)
    #expect(scene.edges.first { n[$0.targetNode] == "db" }?.label == "DATABASE_URL")
    // Aggregation loses nothing: every lens relation is an edge member or counted as internal.
    let lens = Set(ArchitectureLens.interaction.families)
    let inScope = p.relations.filter { lens.contains($0.family) && ($0.contextID == nil || $0.contextID == request.contextID) }
    #expect(scene.edges.flatMap(\.members).count + scene.internalRelations == inScope.count)
    #expect(Set(scene.edges.flatMap(\.members)).count == scene.edges.flatMap(\.members).count)
    // The dependency lens shows ordering instead.
    let dependency = projection.scene(ArchitectureSceneRequest(contextID: request.contextID, lens: .dependency))
    #expect(dependency.edges.allSatisfy { $0.family == .startsAfter && !$0.dashed } && dependency.edges.count == 4)
}

@Test func focusScenesUseBoundaryPortsAndKeepRegistrationInside() throws {
    let p = try publication("fastapi-default.full")
    let projection = ArchitectureProjection(p)
    let context = ArchitectureSceneRequest.initialOverview(p).contextID
    let backend = try #require(p.entities.first { $0.name == "backend" && $0.kind == .application })
    let scene = projection.scene(ArchitectureSceneRequest(focus: backend.id, contextID: context))
    _ = try SceneValidator.validate(scene.input)
    let n = names(scene, projection)
    #expect(scene.group?.entityID == backend.id && scene.breadcrumbs == [backend.id])
    #expect(scene.group?.markers.map(\.name) == ["8000:8000"])
    #expect(Set(scene.ports.map { "\(n[$0.nodeID]!) \($0.side.rawValue)" }) == ["proxy west", "playwright west", "db east", "mailpit east"])
    let group = scene.input.nodes.first { $0.id == backend.id }!
    #expect(group.kind == .group && group.ports.count == 4)
    for edge in scene.edges {
        // Every edge touching the focus passes through one of its ports.
        if edge.sourceNode == backend.id { #expect(edge.sourcePort != nil) }
        if edge.targetNode == backend.id { #expect(edge.targetPort != nil) }
    }
    // A package's registration tree stays inside its focus scene.
    let app = try #require(p.entities.first { $0.name == "app" && $0.kind == .application })
    let inside = projection.scene(ArchitectureSceneRequest(focus: app.id))
    _ = try SceneValidator.validate(inside.input)
    let m = names(inside, projection)
    let registrations = inside.edges.filter { $0.family == .registers }.map { "\(m[$0.sourceNode]!) → \(m[$0.targetNode]!)" }
    #expect(Set(registrations).count == 6 && registrations.contains("app.main:app → app.api.main:api_router"))
    #expect(inside.edges.first { m[$0.targetNode] == "app.api.routes.private:router" }?.conditions.first?.kind == .environmentEquals,
            "conditional registration keeps its condition")
}

@Test func scenePayloadsIgnoreTheProjectAndRepeatExactly() throws {
    let p = try publication("fastapi-default.full")
    let other = ArchitecturePublication(
        schema: p.schema, schemaVersion: p.schemaVersion, projectID: "11111111-2222-4333-8444-555555555555", generation: 99,
        tier: p.tier, profile: p.profile, inputFingerprint: p.inputFingerprint, semanticRevision: p.semanticRevision,
        publicationID: p.publicationID, adapters: p.adapters, entities: p.entities, relations: p.relations, evidence: p.evidence,
        contexts: p.contexts, coverage: p.coverage, occurrences: p.occurrences)
    let a = allScenes(ArchitectureProjection(p)), b = allScenes(ArchitectureProjection(other))
    #expect(a.count == b.count && a.count > 10)
    for (x, y) in zip(a, b) {
        #expect(x.canonicalJSON() == y.canonicalJSON())
        #expect(x.input.canonicalJSON() == y.input.canonicalJSON())
    }
}

@Test func everySceneOfTheCorpusPublicationsIsValidLayoutInput() throws {
    for name in ["fastapi-default.full", "atlas.structure", "ripgrep.structure", "taxonomy.structure", "excalidraw.structure"] {
        let projection = ArchitectureProjection(try publication(name))
        for scene in allScenes(projection) {
            do { _ = try SceneValidator.validate(scene.input) } catch {
                Issue.record("\(name) \(scene.request): \(error)")
            }
            // Every drawn item names canonical records.
            for card in scene.cards { #expect(projection.entities[card.entityID] != nil) }
            for edge in scene.edges { #expect(!edge.members.isEmpty) }
            #expect(Set(scene.cards.map(\.title)).count == scene.cards.count, "titles are disambiguated")
        }
    }
}

@Test func atlasOverviewShowsItsSwiftAndRustSystems() throws {
    let p = try publication("atlas.structure")
    let projection = ArchitectureProjection(p)
    let overview = projection.scene(ArchitectureSceneRequest())
    let titles = Set(overview.cards.map(\.title))
    for expected in ["atlas", "AtlasCore", "AtlasTerminal", "SwiftTerm", "SwiftCompilerEvidence", "atlas-runtime", "iso-code"] {
        #expect(titles.contains(expected), "\(expected)")
    }
    // The Cargo binary is a preview of its package, not a card of its own.
    let runtime = try #require(overview.cards.first { $0.title == "atlas-runtime" })
    #expect(runtime.previews.contains { $0.kind == .application && $0.name == "atlas-runtime" })
    let dependency = projection.scene(ArchitectureSceneRequest(lens: .dependency))
    let n = names(dependency, projection)
    let edges = Set(dependency.edges.map { "\(n[$0.sourceNode]!) → \(n[$0.targetNode]!)" })
    for expected in ["atlas → AtlasCore", "atlas → AtlasTerminal", "AtlasTerminal → AtlasCore", "AtlasTerminal → SwiftTerm", "atlas-runtime → iso-code"] {
        #expect(edges.contains(expected), "\(expected)")
    }
}

@Test func outlineEnumeratesEverythingInScopeOnce() throws {
    for name in ["fastapi-default.full", "atlas.structure", "excalidraw.structure"] {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        for context in [nil] + p.contexts.map(\.id) {
            let request = ArchitectureSceneRequest(contextID: context)
            let ids = projection.outline(request).entityIDs
            #expect(Set(ids).count == ids.count, "\(name): no entity twice")
            #expect(Set(ids) == projection.scope(context).members, "\(name): every entity in scope")
        }
    }
}

@Test func ownershipIndexMatchesThePublicationOwner() throws {
    for name in ["atlas.structure", "excalidraw.structure", "ripgrep.structure"] {
        let p = try publication(name)
        let index = ArchitectureOwnershipIndex(p)
        var probes: [[UInt8]] = [Array("README.md".utf8), Array("nowhere/at/all.txt".utf8)]
        for entity in p.entities {
            for path in entity.ownedPaths {
                let raw = try ArchitectureText.decodePath(path, allowRoot: true)
                probes.append(raw)
                probes.append(raw + Array("/deeper/file.swift".utf8))
                probes.append(raw + Array("x".utf8))
            }
        }
        for probe in probes {
            #expect(index.owner(of: probe)?.id == p.owner(of: probe)?.id, "\(name) \(String(decoding: probe, as: UTF8.self))")
        }
    }
}

@Test func largePublicationsStayWithinTheSceneLimits() throws {
    // 1,200 libraries in a chain: cards and edges are capped and the rest listed.
    let repository = ArchitectureEntity(id: "structure:root", kind: .repository, name: "big", adapter: "structure", ownedPaths: [""], proof: [],
                                        evidenceCount: 0, contextID: nil, detail: nil, reference: nil, technology: nil, unresolved: nil, legacyAreaKey: nil)
    var entities = [repository], relations: [ArchitectureRelation] = []
    for i in 0..<1_200 {
        entities.append(ArchitectureEntity(id: String(format: "npm:p%04d", i), kind: .library, name: "p\(i)", adapter: "npm", ownedPaths: [],
                                           proof: [], evidenceCount: 0, contextID: nil, detail: nil, reference: nil, technology: nil,
                                           unresolved: nil, legacyAreaKey: nil))
        if i > 0 {
            relations.append(ArchitectureRelation(id: String(format: "relation:%04d", i), family: .references, source: String(format: "npm:p%04d", i),
                                                  target: String(format: "npm:p%04d", i - 1), adapter: "npm", proof: [], evidenceCount: 0,
                                                  contextID: nil, label: nil, protocol: nil, conditions: []))
        }
    }
    let p = ArchitecturePublication(
        schema: ArchitecturePublication.schema, schemaVersion: 1, projectID: "", generation: 0, tier: .structure,
        profile: ArchitectureVersioned(id: "default", version: 1), inputFingerprint: "", semanticRevision: "", publicationID: "",
        adapters: [], entities: entities, relations: relations, evidence: [], contexts: [], coverage: [], occurrences: [])
    let projection = ArchitectureProjection(p)
    let started = Date()
    let scene = projection.scene(ArchitectureSceneRequest(lens: .dependency))
    #expect(Date().timeIntervalSince(started) < 5)
    #expect(scene.cards.count == ArchitectureScene.maxCards && scene.omittedCards.count == 700)
    _ = try SceneValidator.validate(scene.input)
    #expect(projection.outline(ArchitectureSceneRequest()).entityIDs.count == entities.count, "omitted cards stay in the outline")
}
