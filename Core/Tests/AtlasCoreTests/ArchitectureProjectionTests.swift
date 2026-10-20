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
            if let opening = projection.openingFocus(overview.request), !overview.cards.contains(where: { $0.entityID == opening }) {
                scenes.append(projection.scene(ArchitectureSceneRequest(focus: opening, contextID: context, lens: lens)))
            }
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
    var request = ArchitectureSceneRequest(contextID: try #require(p.contexts.first { $0.isDefault }).id)
    #expect(request.lens == .all, "the map opens on every connection")
    request.lens = .interaction
    let scene = projection.scene(request)
    let n = names(scene, projection)
    // AM2: the repository's card, last, holds the folder whose package is outside the context.
    #expect(Set(scene.cards.map(\.title)) == ["proxy", "db", "adminer", "backend", "mailpit", "playwright", "full-stack-fastapi-template"])
    #expect(scene.cards.last?.kind == .repository && scene.cards.last?.previews.map(\.name) == ["backend"])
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
    #expect(scene.edges.flatMap(\.members).count + scene.internalRelations + scene.externalRelations.count == inScope.count)
    // SM14.3: the frontend package's calls start outside the Compose context, so
    // the overview lists them instead of drawing them.
    let calls = Set(p.relations.filter { $0.family == .calls }.map(\.id))
    #expect(calls.count == 5 && calls.isSubset(of: Set(scene.externalRelations)))
    #expect(Set(scene.edges.flatMap(\.members)).count == scene.edges.flatMap(\.members).count)
    // The dependency lens shows ordering instead.
    let dependency = projection.scene(ArchitectureSceneRequest(contextID: request.contextID, lens: .dependency))
    #expect(dependency.edges.allSatisfy { $0.family == .startsAfter && !$0.dashed } && dependency.edges.count == 4)
}

@Test func focusScenesUseBoundaryPortsAndKeepRegistrationInside() throws {
    let p = try publication("fastapi-default.full")
    let projection = ArchitectureProjection(p)
    let context = try #require(p.contexts.first { $0.isDefault }).id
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
    for name in ["fastapi-default.full", "atlas.structure", "ripgrep.structure", "taxonomy.structure", "excalidraw.structure",
                 "solo-web.full", "solo-python.full"] {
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

@Test func theRepositoryCardIsNeverOmittedPastMaxCards() throws {
    // 1,200 libraries and the root's own files: the repository's card stays, last,
    // and the libraries share the rest of the budget.
    let repository = ArchitectureEntity(id: "structure:root", kind: .repository, name: "big", adapter: "structure", ownedPaths: [""], proof: [],
                                        evidenceCount: 0, contextID: nil, detail: nil, reference: nil, technology: nil, unresolved: nil, legacyAreaKey: nil)
    let files = ArchitectureEntity(id: "structure:files", kind: .sourceGroup, name: "Project files", adapter: "structure", ownedPaths: [], proof: [],
                                   evidenceCount: 0, contextID: nil, detail: nil, reference: nil, technology: nil, unresolved: nil, legacyAreaKey: "dir:Lg")
    var entities = [repository, files]
    var relations = [ArchitectureRelation(id: "relation:files", family: .contains, source: "structure:root", target: "structure:files", adapter: "structure",
                                          proof: [], evidenceCount: 0, contextID: nil, label: nil, protocol: nil, conditions: [])]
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
    let scene = ArchitectureProjection(p).scene(ArchitectureSceneRequest())
    #expect(scene.cards.count == ArchitectureScene.maxCards && scene.omittedCards.count == 701)
    #expect(scene.cards.last?.entityID == "structure:root" && scene.cards.last?.previews.map(\.name) == ["Project files"])
    #expect(!scene.omittedCards.contains("structure:root"))
    _ = try SceneValidator.validate(scene.input)
}

// MARK: - Loose folders and the repository's card (AM2)

@Test func everyFileHasADrawnHomeOnTheWholeRepositoryOverview() throws {
    let directory = try #require(Bundle.module.url(forResource: "Fixtures/Architecture", withExtension: nil))
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".json") }.sorted()
    var checked = 0
    for file in names {
        let p = try ArchitecturePublication.decode(Data(contentsOf: directory.appendingPathComponent(file)))
        // Publications built from oracle facts have no structure map (only the
        // repository owns paths); the runtime always gives every file a folder.
        guard p.entities.contains(where: { $0.adapter == "structure" && $0.kind == .sourceGroup }) else { continue }
        let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
        let overview = projection.scene(.initialOverview(p))
        var homes = ArchitectureDrawnHomes(overview, projection: projection, ownership: ownership)
        // Each owned path resolves to the entity owning files through it: this covers
        // every owner a file can have.
        for entity in p.entities {
            for path in entity.ownedPaths {
                let raw = try ArchitectureText.decodePath(path, allowRoot: true)
                #expect(homes.node(of: raw) != nil, "\(file): \(String(decoding: raw, as: UTF8.self)) has a drawn home")
            }
        }
        checked += 1
    }
    #expect(checked >= 12)
}

@Test func looseFoldersImportEdgesAreDrawnOnTheOverview() throws {
    let web = try publication("solo-web.full")
    let projection = ArchitectureProjection(web)
    let scene = projection.scene(ArchitectureSceneRequest(lens: .dependency))
    _ = try SceneValidator.validate(scene.input)
    let n = names(scene, projection)
    let imports = Set(scene.edges.filter { $0.family == .imports }.map { "\(n[$0.sourceNode]!) → \(n[$0.targetNode]!)" })
    #expect(imports.isSuperset(of: ["src/client → src/shared", "worker → src/shared", "test → src/shared", "test → src/client"]), "\(imports)")
}

@Test func theOutlinePlacesTheRepositoryLastWithItsPeripheralFolders() throws {
    let web = try publication("solo-web.full")
    let projection = ArchitectureProjection(web)
    let outline = projection.outline(.initialOverview(web))
    let last = try #require(outline.roots.last)
    #expect(last.kind == .repository && Set(last.children.map(\.name)) == ["Project files", ".github"])
    #expect(outline.roots.dropLast().allSatisfy { $0.kind != .repository })
    let ids = outline.entityIDs
    #expect(Set(ids).count == ids.count && Set(ids) == Set(web.entities.map(\.id)), "everything once")
}

// MARK: - Synthetic publications for the scope and selection rules

private func entity(_ id: String, _ kind: ArchitectureEntityKind, _ name: String? = nil, home: String? = nil) -> ArchitectureEntity {
    ArchitectureEntity(id: id, kind: kind, name: name ?? id, adapter: "test", ownedPaths: kind == .repository ? [""] : [], proof: [],
                       evidenceCount: 0, contextID: home, detail: nil, reference: nil, technology: nil, unresolved: nil, legacyAreaKey: nil)
}

/// A structure folder with its area key (`dir:` and the encoded path), which the
/// projection reads to tell peripheral folders.
private func folder(_ id: String, key: String) -> ArchitectureEntity {
    ArchitectureEntity(id: id, kind: .sourceGroup, name: id, adapter: "structure", ownedPaths: [], proof: [], evidenceCount: 0, contextID: nil,
                       detail: nil, reference: nil, technology: nil, unresolved: nil, legacyAreaKey: key)
}

private func relation(_ family: ArchitectureFamily, _ source: String, _ target: String, context: String? = nil) -> ArchitectureRelation {
    ArchitectureRelation(id: "relation:\(family.rawValue)-\(source)-\(target)", family: family, source: source, target: target, adapter: "test",
                         proof: [], evidenceCount: 0, contextID: context, label: nil, protocol: nil, conditions: [])
}

private func context(_ id: String) -> ArchitectureContext {
    ArchitectureContext(id: id, kind: .compose, name: id, adapter: "test", inputs: [], isDefault: false, profiles: [], parentID: nil, instantiatedBy: nil)
}

private func occurrence(_ entity: String, in context: String, parent: String? = nil) -> ArchitectureOccurrence {
    ArchitectureOccurrence(id: "occurrence:\(entity)-\(context)", entityID: entity, contextID: context, parentEntityID: parent)
}

private func synthetic(_ entities: [ArchitectureEntity], _ relations: [ArchitectureRelation], contexts: [ArchitectureContext] = [],
                       occurrences: [ArchitectureOccurrence] = []) -> ArchitectureProjection {
    ArchitectureProjection(ArchitecturePublication(
        schema: ArchitecturePublication.schema, schemaVersion: 1, projectID: "", generation: 0, tier: .full,
        profile: ArchitectureVersioned(id: "default", version: 1), inputFingerprint: "", semanticRevision: "", publicationID: "",
        adapters: [], entities: [entity("test:repo", .repository)] + entities, relations: relations, evidence: [], contexts: contexts,
        coverage: [], occurrences: occurrences))
}

@Test func nestedFocusShowsSiblingsAsSiblingsNotTheContainer() throws {
    let projection = synthetic(
        [entity("test:pkg", .library), entity("test:router", .component), entity("test:users", .component), entity("test:engine", .component)],
        [relation(.contains, "test:pkg", "test:router"), relation(.contains, "test:router", "test:users"),
         relation(.contains, "test:pkg", "test:engine"), relation(.calls, "test:users", "test:engine")])
    let router = projection.scene(ArchitectureSceneRequest(focus: "test:router"))
    _ = try SceneValidator.validate(router.input)
    #expect(router.breadcrumbs == ["test:pkg", "test:router"])
    #expect(router.ports.map { "\($0.entityID) \($0.side.rawValue)" } == ["test:engine east"], "the sibling, never the container")
    #expect(Set(router.edges.map { "\($0.sourceNode)→\($0.targetNode)" }) == ["test:router→test:engine", "test:users→test:router"])
    let engine = projection.scene(ArchitectureSceneRequest(focus: "test:engine"))
    #expect(engine.ports.map { "\($0.entityID) \($0.side.rawValue)" } == ["test:router west"], "the caller's branch under the common parent")
}

@Test func outOfScopeEndsAreListedNotDropped() throws {
    let projection = synthetic(
        [entity("test:svc", .application, home: "test:ctx"), entity("test:lib", .library), entity("test:far", .library)],
        [relation(.references, "test:svc", "test:lib"), relation(.references, "test:svc", "test:far")],
        contexts: [context("test:ctx"), context("test:other")], occurrences: [occurrence("test:far", in: "test:other")])
    let request = ArchitectureSceneRequest(contextID: "test:ctx", lens: .dependency)
    let overview = projection.scene(request)
    // An unhomed entity with no occurrence is in every scene; one occurring elsewhere is not.
    #expect(Set(overview.cards.map(\.entityID)) == ["test:svc", "test:lib"])
    #expect(overview.edges.count == 1 && overview.externalRelations == ["relation:references-test:svc-test:far"])
    let focus = projection.scene(ArchitectureSceneRequest(focus: "test:svc", contextID: "test:ctx", lens: .dependency))
    #expect(focus.ports.map(\.entityID) == ["test:lib"] && focus.externalRelations == overview.externalRelations, "one rule for both scenes")
    let outline = projection.outline(request)
    let svc = try #require(outline.roots.first { $0.entityID == "test:svc" })
    #expect(Set(svc.relations.map(\.otherID)) == ["test:lib", "test:far"], "the outline still lists it")
}

@Test func scopeAndSelectionFollowTheProtocol() throws {
    let projection = synthetic(
        [entity("test:svc", .application, home: "test:ctx"), entity("test:i80", .ingress, "80:80", home: "test:ctx"),
         entity("test:entry", .ingress, "websecure", home: "test:ctx"), entity("test:s", .application),
         entity("test:c1", .component, "f"), entity("test:c2", .component, "e"), entity("test:c3", .component, "d"),
         entity("test:c4", .component, "c"), entity("test:c5", .component, "b"), entity("test:c6", .component, "a")],
        [relation(.routes, "test:i80", "test:svc"), relation(.routes, "test:entry", "test:svc"), relation(.builds, "test:s", "test:c6")]
            + (1...6).map { relation(.contains, "test:s", "test:c\($0)") },
        contexts: [context("test:ctx"), context("test:empty")],
        occurrences: [occurrence("test:svc", in: "test:ctx"), occurrence("test:i80", in: "test:ctx", parent: "test:svc"),
                      occurrence("test:entry", in: "test:ctx")])
    // A focus with no context uses its home context: the occurrence-parented port is a marker.
    let focus = projection.scene(ArchitectureSceneRequest(focus: "test:svc"))
    #expect(focus.group?.markers.map(\.name) == ["80:80"])
    #expect(focus.ports.map(\.entityID) == ["test:entry"])
    // A parentless ingress is a system card; a parented one stays a marker.
    let overview = projection.scene(ArchitectureSceneRequest(contextID: "test:ctx"))
    #expect(overview.cards.contains { $0.entityID == "test:entry" } && !overview.cards.contains { $0.entityID == "test:i80" })
    #expect(overview.edges.map { "\($0.sourceNode)→\($0.targetNode)" } == ["test:entry→test:svc"])
    // Previews: declared targets of the system, then boundary children, then by ID; never by name.
    let whole = projection.scene(ArchitectureSceneRequest())
    let s = try #require(whole.cards.first { $0.entityID == "test:s" })
    #expect(s.previews.map(\.entityID) == ["test:c6", "test:c1", "test:c2", "test:c3"])
    // Unhomed systems with no occurrence belong to every context; a context with no
    // systems at all shows the repository.
    #expect(projection.scene(ArchitectureSceneRequest(contextID: "test:empty")).cards.map(\.entityID) == ["test:s"])
    let homedOnly = synthetic([entity("test:svc", .application, home: "test:ctx")], [], contexts: [context("test:ctx"), context("test:empty")])
    #expect(homedOnly.scene(ArchitectureSceneRequest(contextID: "test:empty")).cards.map(\.entityID) == ["test:repo"])
}

@Test func longEntityIDsGetBoundedNodeIDs() throws {
    let long = "test:" + String(repeating: "x", count: 3_000)
    let projection = synthetic([entity(long, .library), entity("test:b", .library)], [relation(.references, "test:b", long)])
    let scene = projection.scene(ArchitectureSceneRequest(lens: .dependency))
    _ = try SceneValidator.validate(scene.input)
    let card = try #require(scene.cards.first { $0.entityID == long })
    #expect(card.nodeID.hasPrefix("scene-node:") && card.nodeID.utf8.count < 64)
    #expect(scene.edges.first?.targetNode == card.nodeID)
}

@Test func focusReachesDescendantsUnderOutOfScopeContainers() throws {
    // A service bound to a package that occurs only in another context.
    let package = synthetic(
        [entity("test:backend", .application, home: "test:compose"), entity("test:pkg", .library), entity("test:engine", .component),
         entity("test:db", .datastore, home: "test:compose")],
        [relation(.contains, "test:backend", "test:pkg"), relation(.contains, "test:pkg", "test:engine"), relation(.calls, "test:engine", "test:db")],
        contexts: [context("test:compose"), context("test:python")],
        occurrences: [occurrence("test:pkg", in: "test:python")])
    let overview = package.scene(ArchitectureSceneRequest(contextID: "test:compose"))
    #expect(overview.edges.map { "\($0.sourceNode)→\($0.targetNode)" } == ["test:backend→test:db"])
    let focus = package.scene(ArchitectureSceneRequest(focus: "test:backend"))
    _ = try SceneValidator.validate(focus.input)
    #expect(focus.ports.map(\.entityID) == ["test:db"], "the overview's edge is in the focus scene too")
    #expect(focus.edges.contains { $0.family == .calls && $0.targetNode == "test:db" })
    // A member below an out-of-scope container below a visible child stays inside it.
    let nested = synthetic(
        [entity("test:f", .library), entity("test:k", .component), entity("test:y", .component), entity("test:x", .component),
         entity("test:z", .component)],
        [relation(.contains, "test:f", "test:k"), relation(.contains, "test:k", "test:y"), relation(.contains, "test:y", "test:x"),
         relation(.contains, "test:f", "test:z"), relation(.calls, "test:x", "test:z")],
        contexts: [context("test:ctx"), context("test:other")],
        occurrences: [occurrence("test:y", in: "test:other")])
    let scene = nested.scene(ArchitectureSceneRequest(focus: "test:f", contextID: "test:ctx"))
    _ = try SceneValidator.validate(scene.input)
    #expect(scene.ports.isEmpty && scene.edges.map { "\($0.sourceNode)→\($0.targetNode)" } == ["test:k→test:z"])
}

/// SM10.1–SM11: the runtime's own FastAPI full tier (Compose, Dockerfile stages,
/// Traefik routes, and the FastAPI and settings code level).
@Test func runtimeComposeTierGivesTheSixServiceOverview() throws {
    let p = try publication("fastapi-compose.full")
    let projection = ArchitectureProjection(p)
    var request = ArchitectureSceneRequest(contextID: try #require(p.contexts.first { $0.isDefault }).id)
    request.lens = .interaction
    let compose = p.contexts.filter { $0.kind == .compose }
    #expect(request.contextID == compose.first { $0.isDefault }?.id)
    #expect(Set(compose.map(\.name)) == ["compose.yml + compose.override.yml", "compose.deploy.yml"])
    let scene = projection.scene(request)
    let n = names(scene, projection)
    // AM2: the six services, the loose folders, and the repository's card last.
    #expect(Set(scene.cards.map(\.title)) == ["proxy", "db", "adminer", "backend", "mailpit", "playwright", "scripts", "hooks", "img",
                                              "full-stack-fastapi-template"])
    #expect(scene.cards.last?.kind == .repository)
    _ = try SceneValidator.validate(scene.input)
    let db = try #require(scene.cards.first { $0.title == "db" })
    #expect(db.basis == "Datastore · PostgreSQL" && db.sizeBin == .datastore)
    #expect(try #require(scene.cards.first { $0.title == "proxy" }).markers.map(\.name) == ["8090:8080", "80:80"])
    #expect(try #require(scene.cards.first { $0.title == "mailpit" }).markers.map(\.name) == ["1025:1025", "8025:8025"])
    let edges = Set(scene.edges.map { "\(n[$0.sourceNode]!) \($0.family.rawValue) \(n[$0.targetNode]!)" })
    #expect(edges == [
        "proxy routes backend", "proxy routes adminer",
        "backend configured_endpoint db", "backend configured_endpoint mailpit",
        "playwright configured_endpoint backend", "playwright configured_endpoint mailpit",
    ])
    #expect(scene.edges.first { n[$0.targetNode] == "adminer" }?.label == "routes Host(`adminer.${DOMAIN:-localhost}`)")
    // The packaged build stage is the backend's preview; it is inside the card.
    #expect(try #require(scene.cards.first { $0.title == "backend" }).previews.map(\.name) == ["frontend-build"])
    let backendCard = try #require(scene.cards.first { $0.title == "backend" })
    let focus = projection.scene(ArchitectureSceneRequest(focus: backendCard.entityID, contextID: request.contextID))
    #expect(focus.cards.map(\.title) == ["frontend-build"])
    // The inspector connects the backend to its packaged stage, with the image path.
    let backendDetails = try #require(projection.details(entity: backendCard.entityID, request: request))
    #expect(backendDetails.relations.contains { $0.family == .packages && $0.otherName == "frontend-build" && $0.text.contains("/app/backend/app/frontend") })
    // SM11: the package's registration tree and the served build, from the runtime.
    let package = try #require(p.entities.first { $0.name == "app" && $0.adapter == "python" })
    let inside = projection.scene(ArchitectureSceneRequest(focus: package.id))
    _ = try SceneValidator.validate(inside.input)
    let m = names(inside, projection)
    let registrations = inside.edges.filter { $0.family == .registers }.map { "\(m[$0.sourceNode]!) → \(m[$0.targetNode]!)" }
    #expect(Set(registrations).count == 6 && registrations.contains("app.main:app → app.api.main:api_router"))
    #expect(inside.edges.first { m[$0.targetNode] == "app.api.main:api_router" }?.label?.contains("/api/v1") == true)
    #expect(inside.edges.first { m[$0.targetNode] == "app.api.routes.private:router" }?.conditions.first?.kind == .environmentEquals)
    let app = try #require(p.entities.first { $0.name == "app.main:app" })
    let appDetails = try #require(projection.details(entity: app.id, request: ArchitectureSceneRequest()))
    #expect(appDetails.relations.contains { $0.family == .serves && $0.otherName == "frontend-build" })
    let playwright = try #require(scene.edges.first { n[$0.sourceNode] == "playwright" && n[$0.targetNode] == "backend" })
    #expect(playwright.members.count == 2 && playwright.label == "PLAYWRIGHT_BASE_URL, VITE_API_URL")
    let dependency = projection.scene(ArchitectureSceneRequest(contextID: request.contextID, lens: .dependency))
    #expect(dependency.edges.allSatisfy { $0.family == .startsAfter } && dependency.edges.count == 4)
    // The deploy file is its own context: four image-less applications, no arrows.
    let deploy = try #require(compose.first { !$0.isDefault })
    let deployScene = projection.scene(ArchitectureSceneRequest(contextID: deploy.id))
    let deploySystems = deployScene.cards.filter { $0.kind != .sourceGroup && $0.kind != .repository }
    #expect(Set(deploySystems.map(\.title)) == ["proxy", "db", "adminer", "backend"])
    #expect(Set(deployScene.cards.filter { $0.kind == .sourceGroup }.map(\.title)) == ["scripts", "hooks", "img"])
    #expect(deployScene.cards.last?.kind == .repository)
    #expect(deploySystems.allSatisfy { $0.kind == .application } && deployScene.edges.isEmpty)
    // The inspector shows the catalog basis, or the reference the catalog lacks.
    let dbDetails = try #require(projection.details(entity: db.entityID, request: request))
    #expect(dbDetails.identity == ["PostgreSQL, matched by image repository postgres"])
    let backend = try #require(scene.cards.first { $0.title == "backend" })
    #expect(try #require(projection.details(entity: backend.entityID, request: request)).identity
        == ["Reference backend:latest (not in the technology catalog)"])
}

/// SM14.4: the dependency lens draws the frontend's imports between its source
/// groups, from the runtime's own resolution, and loses none of them.
@Test func dependencyLensDrawsTheFrontendImports() throws {
    let p = try publication("fastapi-compose.full")
    let projection = ArchitectureProjection(p)
    #expect(p.relations.contains { $0.family == .imports && $0.adapter == "web_imports" })
    let src = try #require(p.entities.first { $0.kind == .sourceGroup && $0.name == "frontend/src" })
    let request = ArchitectureSceneRequest(focus: src.id, lens: .dependency)
    let scene = projection.scene(request)
    _ = try SceneValidator.validate(scene.input)
    let n = names(scene, projection)
    let edges = Set(scene.edges.filter { $0.family == .imports }.map { "\(n[$0.sourceNode]!) → \(n[$0.targetNode]!)" })
    #expect(edges.isSuperset(of: ["routes → hooks", "routes → client", "hooks → client", "components → lib"]))
    // Every import between two different children is a member of their edge.
    let cards = Set(scene.cards.map(\.entityID))
    let card = { (id: String) in ([id] + projection.ancestors(of: id, request: request)).first { cards.contains($0) } }
    var checked = 0
    for r in p.relations where r.family == .imports {
        guard let s = card(r.source), let t = card(r.target), s != t else { continue }
        checked += 1
        #expect(scene.edges.contains { $0.members.contains(r.id) && n[$0.sourceNode] == projection.entities[s]?.name
            && n[$0.targetNode] == projection.entities[t]?.name }, "\(r.id)")
    }
    #expect(checked >= 20)
}

/// SM15: the app's launch of its bundled runtime, from the runtime's own Atlas
/// full tier, drawn in the interaction overview to the binary's package card.
@Test func atlasOverviewDrawsTheRuntimeLaunch() throws {
    let p = try publication("atlas.full")
    let launch = try #require(p.relations.first { $0.family == .launches })
    #expect(p.entities.first { $0.id == launch.target }?.name == "atlas-runtime")
    #expect(launch.evidenceCount >= 6, "the lookup, the call, the initializer and the run, at least")
    let projection = ArchitectureProjection(p)
    let overview = projection.scene(ArchitectureSceneRequest())
    _ = try SceneValidator.validate(overview.input)
    let n = names(overview, projection)
    let edges = overview.edges.map { "\(n[$0.sourceNode]!) \($0.family.rawValue) \(n[$0.targetNode]!)" }
    #expect(edges.contains("atlas launches atlas-runtime"), "\(edges)")
    // The phase that embeds the runtime stays unresolved, with its reason.
    let phase = try #require(p.entities.first { $0.kind == .buildStep })
    #expect(p.coverage.contains { $0.notes.contains { $0.code == "scripted_build_unresolved" && $0.subjectID == phase.id } })
}

/// SM16.1: The explicit deployment context shows what `skaffold run` deploys: the
/// Kustomization of the first Skaffold config, with its workloads and the
/// configured endpoints Service selectors resolve.
@Test func boutiqueDeploymentContextShowsTheSkaffoldKustomization() throws {
    let p = try publication("online-boutique.full")
    let projection = ArchitectureProjection(p)
    let context = try #require(p.contexts.first { $0.isDefault })
    let request = ArchitectureSceneRequest(contextID: context.id)
    #expect(context.kind == .kustomize && context.parentID != nil)
    let scene = projection.scene(request)
    _ = try SceneValidator.validate(scene.input)
    let titles = Set(scene.cards.map(\.title))
    #expect(titles.isSuperset(of: ["frontend", "productcatalogservice", "checkoutservice", "redis-cart"]))
    #expect(!titles.contains("loadgenerator"), "the loadgenerator is not in the Kustomization")
    #expect(try #require(scene.cards.first { $0.title == "frontend" }).markers.map(\.name) == ["frontend-external:80"])
    let n = names(scene, projection)
    let edges = Set(scene.edges.map { "\(n[$0.sourceNode]!) → \(n[$0.targetNode]!)" })
    #expect(edges.contains("frontend → productcatalogservice") && edges.contains("cartservice → redis-cart"))
    let endpoints = scene.edges.filter { $0.family == .configuredEndpoint }
    #expect(endpoints.flatMap(\.members).count == 15)
    // SM16.2: the Go gRPC calls, drawn to the server workloads that register
    // the interfaces, labelled with the methods.
    let calls = scene.edges.filter { $0.family == .calls }
    let drawn = Set(calls.map { "\(n[$0.sourceNode]!) → \(n[$0.targetNode]!) \($0.label ?? "")" })
    #expect(drawn.contains("frontend → productcatalogservice calls GetProduct, ListProducts"), "\(drawn)")
    #expect(drawn.contains("checkoutservice → shippingservice calls GetQuote, ShipOrder"))
    #expect(calls.flatMap(\.members).count == 5)
}

// SM19: a single-package repository opens on its inside, and previews rank by meaning.
// AM2: loose folders are cards of their own, so a lone package beside them doesn't.

@Test func aLoneSystemBesideLooseFoldersStaysOnItsOverview() throws {
    let web = try publication("solo-web.full")
    let projection = ArchitectureProjection(web)
    let overview = ArchitectureSceneRequest.initialOverview(web)
    // The root package.json is tooling only and owns just itself, so the folders sit
    // outside it: they are cards beside the package, and the repository's card holds
    // the root's files and dot-folders.
    let scene = projection.scene(overview)
    #expect(scene.cards.map(\.title) == ["solo-web", "scripts", "src/client", "src/shared", "worker", "test", "solo-web · repository"])
    #expect(scene.cards.last?.kind == .repository && scene.cards.last?.previews.map(\.name) == ["Project files", ".github"])
    #expect(scene.cards.first { $0.title == "solo-web" }?.previews.count == 4, "the package keeps its scripts")
    #expect(projection.openingFocus(overview) == nil)
    let repository = try #require(web.entities.first { $0.kind == .repository }).id
    // MR1: opening the repository's card shows what it holds, not the cards beside it.
    let inside = projection.scene(ArchitectureSceneRequest(focus: repository, lens: .dependency))
    #expect(Set(inside.cards.map(\.title)) == ["Project files", ".github"], "the repository's inside is its card's members")
    #expect(Set(inside.group?.previews.map(\.name) ?? []) == ["Project files", ".github"])
    _ = try SceneValidator.validate(inside.input)
    let outline = projection.outline(ArchitectureSceneRequest(focus: repository))
    #expect(outline.entityIDs.count == 3 && outline.entityIDs.contains(repository), "the repository's outline lists it and its members")
    // A package that gathers the folders opens on its own inside.
    let python = try publication("solo-python.full")
    let pythonFocus = try #require(ArchitectureProjection(python).openingFocus(.initialOverview(python)))
    #expect(python.entities.first { $0.id == pythonFocus }?.kind == .application)
    // Richer overviews open as they are.
    for name in ["fastapi-default.full", "atlas.full", "atlas.structure", "online-boutique.full"] {
        let p = try publication(name)
        #expect(ArchitectureProjection(p).openingFocus(.initialOverview(p)) == nil, "\(name)")
    }
}

@Test func previewsRankFoldersBySourceFilesAndPeripheralFoldersLast() throws {
    let python = try publication("solo-python.full")
    let projection = ArchitectureProjection(python)
    let card = try #require(projection.scene(.initialOverview(python)).cards.first)
    #expect(card.previews.map(\.name) == ["src/solo_python", "tests", "export", "upload"])
    let hidden = card.hidden.compactMap { projection.entities[$0]?.name }
    #expect(Set(hidden) == ["supabase/migrations", "deploy", "Project files", ".github", "assets", "docs"], "hidden keep canonical order")
    #expect(card.hidden == card.hidden.sorted(by: SceneOrder.precedes))
    // Inside the web repository, the inspector lists what its card holds (MR1).
    let web = try publication("solo-web.full")
    let webProjection = ArchitectureProjection(web)
    let repository = try #require(web.entities.first { $0.kind == .repository })
    let details = try #require(webProjection.details(entity: repository.id, request: ArchitectureSceneRequest(focus: repository.id)))
    #expect(details.children.map(\.name) == ["Project files", ".github"])
    // On the overview, the repository's card (AM2) holds only what no other card shows.
    let onOverview = try #require(webProjection.details(entity: repository.id, request: .initialOverview(web)))
    #expect(onOverview.children.map(\.name) == ["Project files", ".github"])
    // The basis line counts files.
    let source = try #require(python.entities.first { $0.name == "src/solo_python" })
    #expect(projection.basis(source) == "Folder · 20 source files")
    let migrations = try #require(python.entities.first { $0.name == "supabase/migrations" })
    #expect(projection.basis(migrations) == "Folder · 5 files")
    // Publications from before the counts keep the old rank and basis.
    let ripgrep = try publication("ripgrep.structure")
    let group = try #require(ripgrep.entities.first { $0.kind == .sourceGroup })
    #expect(group.fileCount == nil && ArchitectureProjection(ripgrep).basis(group) == "Folder · source folders")
}

@Test func anInsideWithOneCardOpensThatCardsInside() throws {
    // An Xcode target whose one synchronized folder holds every source folder.
    func group(_ id: String, sources: UInt64) -> ArchitectureEntity {
        var e = entity(id, .sourceGroup); e.fileCount = sources; e.sourceFileCount = sources; return e
    }
    let target = entity("test:app", .application)
    // The root's own files ("Project files", key `dir:Lg`) sit on the repository's card.
    let root = folder("test:g.root", key: "dir:Lg")
    let projection = synthetic([target, group("test:g.app", sources: 90), group("test:g.views", sources: 40), group("test:g.models", sources: 50), root],
                               [relation(.contains, "test:app", "test:g.app"), relation(.contains, "test:g.app", "test:g.views"),
                                relation(.contains, "test:g.app", "test:g.models"), relation(.contains, "test:repo", "test:g.root")])
    #expect(projection.scene(ArchitectureSceneRequest()).cards.map(\.entityID) == ["test:app", "test:repo"])
    #expect(projection.openingFocus(ArchitectureSceneRequest()) == "test:g.app")
    // A chain that ends in one card or none stays on the overview.
    let thin = synthetic([target, group("test:g.app", sources: 9), group("test:g.only", sources: 9)],
                         [relation(.contains, "test:app", "test:g.app"), relation(.contains, "test:g.app", "test:g.only")])
    #expect(thin.openingFocus(ArchitectureSceneRequest()) == nil)
    // Opening the target by hand goes to the same folder (SM23); a card with
    // nothing deeper opens as itself.
    #expect(projection.enterTarget("test:app", request: ArchitectureSceneRequest()) == "test:g.app")
    #expect(projection.enterTarget("test:g.views", request: ArchitectureSceneRequest()) == "test:g.views")
    #expect(thin.enterTarget("test:app", request: ArchitectureSceneRequest()) == "test:app", "a one-card chain to a leaf stays")
}

@Test func aWrapperAroundAnXcodeProjectIsNoCardSoTheTargetStillOpensInside() throws {
    // pixel-pane as the runtime publishes it: `PixelPane/PixelPane.xcodeproj`, the
    // target's synchronized folder `PixelPane/PixelPane` (four folders), root files.
    // The wrapper keeps the project bundle's files and no folder of its own.
    let pixel = try publication("pixel-wrapper.full")
    let runtime = ArchitectureProjection(pixel)
    let overview = runtime.scene(.initialOverview(pixel))
    #expect(overview.cards.map(\.kind) == [.application, .repository])
    #expect(Set(overview.cards.last?.previews.map(\.name) ?? []) == ["Project files", "PixelPane"])
    let pixelTarget = try #require(pixel.entities.first { $0.kind == .application })
    #expect(runtime.openingFocus(.initialOverview(pixel)) == pixelTarget.id)
    #expect(ArchitectureMapNavigation(runtime).stack.count == 2)
    var homes = ArchitectureDrawnHomes(overview, projection: runtime, ownership: ArchitectureOwnershipIndex(pixel))
    #expect(homes.node(of: Array("PixelPane/PixelPane.xcodeproj/project.pbxproj".utf8)) == overview.cards.last?.nodeID)
    // The same rule from counts: a wrapper whose files all lie in a peripheral folder.
    func counted(_ e: ArchitectureEntity, _ files: UInt64, sources: UInt64 = 0) -> ArchitectureEntity {
        var e = e; e.fileCount = files; e.sourceFileCount = sources; return e
    }
    let target = entity("test:app", .application)
    let entities = [
        target,
        counted(folder("test:g.wrapper", key: "dir:UGl4ZWxQYW5l"), 2, sources: 1),
        counted(folder("test:g.bundle", key: "dir:UGl4ZWxQYW5lL1BpeGVsUGFuZS54Y29kZXByb2o"), 2, sources: 1),
        counted(entity("test:g.app", .sourceGroup), 36, sources: 36),
        counted(entity("test:g.views", .sourceGroup), 18, sources: 18),
        counted(entity("test:g.models", .sourceGroup), 18, sources: 18),
        counted(folder("test:g.root", key: "dir:Lg"), 1),
    ]
    let relations = [relation(.contains, "test:repo", "test:g.wrapper"), relation(.contains, "test:g.wrapper", "test:g.bundle"),
                     relation(.contains, "test:app", "test:g.app"), relation(.contains, "test:g.app", "test:g.views"),
                     relation(.contains, "test:g.app", "test:g.models"), relation(.contains, "test:repo", "test:g.root")]
    let projection = synthetic(entities, relations)
    #expect(projection.scene(ArchitectureSceneRequest()).cards.map(\.entityID) == ["test:app", "test:repo"])
    #expect(projection.overviewCards(projection.scope(nil)).members == ["test:g.root", "test:g.wrapper"])
    #expect(projection.openingFocus(ArchitectureSceneRequest()) == "test:g.app")
    // A root-level project whose synchronized folder is nested: the wrapper holds no file.
    let empty = synthetic([target, counted(folder("test:g.wrapper", key: "dir:UGl4ZWxQYW5l"), 0)] + entities.dropFirst(3),
                          relations.filter { $0.target != "test:g.bundle" })
    #expect(empty.openingFocus(ArchitectureSceneRequest()) == "test:g.app")
    // Without counts (publications before SM19) a folder is never thin.
    let old = synthetic([target, folder("test:g.wrapper", key: "dir:UGl4ZWxQYW5l"), entity("test:g.app", .sourceGroup)],
                        [relation(.contains, "test:repo", "test:g.wrapper"), relation(.contains, "test:app", "test:g.app")])
    #expect(old.scene(ArchitectureSceneRequest()).cards.map(\.entityID).contains("test:g.wrapper"))
}

@Test func theRepositoryInsideKeepsFoldersWhosePackageIsInAnotherContext() throws {
    // npm workspaces whose Compose file declares only a database: the first view is
    // the Compose context, where the packages (npm context only) are out of scope.
    func group(_ id: String, sources: UInt64) -> ArchitectureEntity {
        var e = entity(id, .sourceGroup); e.fileCount = sources; e.sourceFileCount = sources; return e
    }
    let compose = ArchitectureContext(id: "test:compose", kind: .compose, name: "compose.yml", adapter: "test", inputs: [], isDefault: true,
                                      profiles: [], parentID: nil, instantiatedBy: nil)
    let npm = ArchitectureContext(id: "test:npm", kind: .npm, name: "npm", adapter: "test", inputs: [], isDefault: false,
                                  profiles: [], parentID: nil, instantiatedBy: nil)
    let projection = synthetic(
        [entity("test:api", .application), entity("test:web", .application), entity("test:db", .datastore, home: "test:compose"),
         group("test:g.api", sources: 30), group("test:g.api.routes", sources: 20), group("test:g.web", sources: 40),
         folder("test:g.docs", key: "dir:ZG9jcw"), group("test:g.scripts", sources: 3)],
        [relation(.contains, "test:api", "test:g.api"), relation(.contains, "test:g.api", "test:g.api.routes"),
         relation(.contains, "test:web", "test:g.web"), relation(.contains, "test:repo", "test:g.docs"),
         relation(.contains, "test:repo", "test:g.scripts")],
        contexts: [compose, npm],
        occurrences: [occurrence("test:api", in: "test:npm"), occurrence("test:web", in: "test:npm"), occurrence("test:db", in: "test:compose")])
    let overview = ArchitectureSceneRequest(contextID: "test:compose")
    // AM2: the loose folder is a card; the repository's card holds `docs` and the
    // folders whose packages are outside the context.
    let scene = projection.scene(overview)
    #expect(scene.cards.map(\.entityID) == ["test:db", "test:g.scripts", "test:repo"])
    #expect(projection.overviewCards(projection.scope("test:compose")).members == ["test:g.api", "test:g.docs", "test:g.web"])
    #expect(projection.openingFocus(overview) == nil)
    // MR1: inside, the repository shows those members; the database and the loose
    // folder, cards beside it on the overview, aren't repeated.
    let inside = projection.scene(ArchitectureSceneRequest(focus: "test:repo", contextID: "test:compose"))
    #expect(inside.cards.map(\.entityID) == ["test:g.api", "test:g.docs", "test:g.web"])
    #expect(inside.cards.first { $0.entityID == "test:g.api" }?.previews.map(\.entityID) == ["test:g.api.routes"])
    _ = try SceneValidator.validate(inside.input)
    let outline = Set(projection.outline(ArchitectureSceneRequest(focus: "test:repo", contextID: "test:compose")).entityIDs)
    #expect(outline.isSuperset(of: ["test:g.api", "test:g.api.routes", "test:g.web", "test:g.docs"]))
    #expect(outline.isDisjoint(with: ["test:db", "test:g.scripts"]))
}

@Test func openingTheRepositoryCardShowsWhatItHoldsAndPortsTheRest() throws {
    // MR1: the repository's inside is its overview card's members, so a card that
    // previews five folders opens on those folders, never on the systems drawn
    // beside it; a system a member relates to is a port of the group. With no
    // repository card (every root file is some package's), the inside is everything
    // the repository holds, as before.
    for name in ["atlas.full", "atlas.structure", "solo-web.full", "fastapi-default.full", "online-boutique.full", "solo-python.full"] {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        let overview = projection.scene(.initialOverview(p))
        let repository = try #require(p.entities.first { $0.kind == .repository }).id
        let inside = projection.scene(ArchitectureSceneRequest(focus: repository))
        _ = try SceneValidator.validate(inside.input)
        let shown = Set(inside.cards.map(\.entityID))
        let beside = Set(overview.cards.map(\.entityID)).subtracting([repository])
        if let card = overview.cards.first(where: { $0.kind == .repository }) {
            #expect(shown == Set(card.previews.map(\.entityID) + card.hidden), "\(name): the inside is the card's members")
            #expect(shown.isDisjoint(with: beside), "\(name): nothing beside the card is repeated inside it")
            // No fixture relates a held member to a card beside the repository on
            // the whole-repository scope; `aHeldMembersConnectionToACardBesideTheRepositoryIsAPort` covers ports.
            let details = try #require(projection.details(entity: repository, request: ArchitectureSceneRequest(focus: repository)))
            #expect(Set(details.children.map(\.entityID)) == shown, "\(name): the inspector lists the same members")
        } else {
            #expect(shown == Set(projection.heldByRepository(repository, projection.scope(nil))), "\(name): with no card, everything")
        }
    }
}

@Test func aHeldMembersConnectionToACardBesideTheRepositoryIsAPort() throws {
    // MR1 (review): `docs` is held by the repository's card; `src` and `tools` are
    // loose folders and `pkg` and `svc` parentless systems, all cards beside it on
    // the overview. Inside the repository, each of them a held member relates to
    // is a port, whether it is a system or a loose folder, so no connection the
    // overview draws from the card vanishes when the card is opened; a relation
    // between two cards beside it isn't the repository's to draw.
    func group(_ id: String, sources: UInt64) -> ArchitectureEntity {
        var e = entity(id, .sourceGroup); e.fileCount = sources; e.sourceFileCount = sources; return e
    }
    let projection = synthetic(
        [folder("test:g.docs", key: "dir:ZG9jcw"), group("test:g.src", sources: 30), group("test:g.tools", sources: 5),
         entity("test:pkg", .library), group("test:g.pkg", sources: 20), entity("test:svc", .application)],
        [relation(.contains, "test:repo", "test:g.docs"), relation(.contains, "test:repo", "test:g.src"),
         relation(.contains, "test:repo", "test:g.tools"), relation(.contains, "test:pkg", "test:g.pkg"),
         relation(.imports, "test:g.docs", "test:g.src"), relation(.imports, "test:g.docs", "test:g.pkg"),
         relation(.calls, "test:svc", "test:g.docs"), relation(.imports, "test:g.src", "test:g.tools")])
    let overview = projection.scene(.initialOverview(projection.publication))
    #expect(overview.cards.map(\.entityID) == ["test:g.src", "test:g.tools", "test:pkg", "test:svc", "test:repo"])
    #expect(Set(overview.edges.map { "\($0.sourceNode)>\($0.targetNode)" }) == ["test:repo>test:g.src", "test:repo>test:pkg", "test:svc>test:repo", "test:g.src>test:g.tools"])
    let inside = projection.scene(ArchitectureSceneRequest(focus: "test:repo"))
    _ = try SceneValidator.validate(inside.input)
    #expect(inside.cards.map(\.entityID) == ["test:g.docs"])
    #expect(inside.ports.map(\.entityID) == ["test:g.src", "test:pkg", "test:svc"])
    #expect(Set(inside.edges.flatMap(\.members)) == ["relation:imports-test:g.docs-test:g.src", "relation:imports-test:g.docs-test:g.pkg", "relation:calls-test:svc-test:g.docs"])
    #expect(inside.internalRelations == 0, "a relation between two cards beside the repository isn't inside it")
    // The view's connection count sees them: one interaction and two dependencies.
    let counts = ArchitectureConnectionCounts(inside)
    #expect(counts.interactions == 1 && counts.dependencies == 2)
}

@Test func aChosenWorkspaceContextOpensOnItsPackage() throws {
    // FastAPI's uv workspace holds the Python package `app`; the frontend's folders
    // are in that scope too (their npm package isn't), but they aren't this
    // context's loose code, so the view opens on `app`, not the repository.
    let p = try publication("fastapi-default.full")
    let projection = ArchitectureProjection(p)
    let workspace = try #require(p.contexts.first { $0.kind == .python })
    var navigation = ArchitectureMapNavigation(projection)
    navigation.setContext(workspace.id, opening: projection)
    let opened = try #require(navigation.current.focus.flatMap { projection.entities[$0] })
    #expect(opened.kind == .application && opened.name == "app")
}

// SM20: one connections view, the lens a filter with counts.

@Test func allDrawsBothFamiliesAndTheCountsMatchTheRecords() throws {
    for name in ["fastapi-compose.full", "fastapi-default.full", "online-boutique.full", "atlas.full", "solo-web.full", "solo-python.full"] {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        // Every context's overview, its opening view, and every focus scene in it.
        var requests: [ArchitectureSceneRequest] = []
        for context in [nil] + p.contexts.map(\.id) {
            let overview = ArchitectureSceneRequest(contextID: context)
            requests.append(overview)
            for entity in p.entities where !projection.sceneChildren(entity.id, projection.scope(context)).isEmpty {
                requests.append(ArchitectureSceneRequest(focus: entity.id, contextID: context))
            }
        }
        for request in requests {
            var each = request
            each.lens = .interaction
            let interactions = projection.scene(each)
            each.lens = .dependency
            let dependencies = projection.scene(each)
            let all = projection.scene(request)
            #expect(request.lens == .all)
            // All draws exactly the union of the two filters' edges.
            #expect(Set(all.edges.map(\.edgeID)) == Set(interactions.edges.map(\.edgeID)).union(dependencies.edges.map(\.edgeID)), "\(name) \(request)")
            // Every drawn arrow is counted, once, under the filter that draws it.
            let counts = projection.connectionCounts(request)
            #expect(counts.count(.all) == Set(all.edges.flatMap(\.members)).count, "\(name) \(request)")
            #expect(counts.interactions == Set(interactions.edges.flatMap(\.members)).count, "\(name) \(request)")
            #expect(counts.dependencies == Set(dependencies.edges.flatMap(\.members)).count, "\(name) \(request)")
            #expect(counts == projection.connectionCounts(each), "the counts don't depend on the filter")
            #expect(dependencies.edges.allSatisfy(\.isDependency) && interactions.edges.allSatisfy { !$0.isDependency })
            for lens in ArchitectureLens.allCases where counts.count(lens) == 0 {
                var empty = request
                empty.lens = lens
                #expect(projection.scene(empty).edges.isEmpty, "a zero count means nothing drawn: \(name) \(request)")
            }
        }
    }
    // FastAPI's uv workspace opens on `app`, whose routers' registrations are drawn
    // with interactions and counted with them, never as dependencies.
    let fastapi = try publication("fastapi-default.full")
    let projection = ArchitectureProjection(fastapi)
    let workspace = fastapi.contexts.first { $0.kind == .python }?.id
    let opening = try #require(projection.openingFocus(ArchitectureSceneRequest(contextID: workspace)))
    let app = ArchitectureSceneRequest(focus: opening, contextID: workspace)
    let registrations = projection.scene(app).edges.filter { $0.family == .registers }
    #expect(!registrations.isEmpty && projection.connectionCounts(app).interactions >= Set(registrations.flatMap(\.members)).count)
    var dependencyFilter = app
    dependencyFilter.lens = .dependency
    #expect(!projection.scene(dependencyFilter).edges.contains { $0.family == .registers })
    // FastAPI's whole Compose view: 12 interactions and 51 dependencies are records, not guesses.
    let compose = try publication("fastapi-compose.full")
    let counts = ArchitectureProjection(compose).connectionCounts(ArchitectureSceneRequest())
    #expect(counts.interactions > 0 && counts.dependencies > 0)
    // A view without connections says so in both kinds.
    let python = try publication("solo-python.full")
    let inside = ArchitectureSceneRequest(focus: ArchitectureProjection(python).openingFocus(.initialOverview(python)))
    #expect(ArchitectureProjection(python).connectionCounts(inside) == ArchitectureConnectionCounts(interactions: 0, dependencies: 0))
}

@Test func projectsAlwaysOpenOnAllConnectionsAcrossTheWholeRepository() throws {
    for name in ["fastapi-default.full", "fastapi-compose.full", "online-boutique.full", "atlas.structure"] {
        let p = try publication(name)
        let request = ArchitectureSceneRequest.initialOverview(p)
        #expect(request.contextID == nil, "\(name) must not silently select its default build or deployment context")
        #expect(request.lens == .all)
        let projection = ArchitectureProjection(p)
        let scene = projection.scene(request)
        _ = try SceneValidator.validate(scene.input)
        #expect(scene.request == request)
    }
}
