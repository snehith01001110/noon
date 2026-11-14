import Foundation
import Testing
@testable import AtlasCore

private func fixture(_ name: String) throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

private func read(_ state: String, tierRunning: String? = nil, reason: String? = nil) throws -> ArchitectureRead {
    var job: [String: JSONValue] = ["generation": .number(3), "state": .string(state)]
    if let tierRunning { job["tier_running"] = .string(tierRunning) }
    if let reason { job["reason"] = .string(reason) }
    return try ArchitectureRead(.object(["job": .object(job), "structure": .null, "full": .null]))
}

@Test func mapStatusFollowsTheStatesTable() throws {
    let structure = try fixture("atlas.structure"), full = try fixture("fastapi-default.full")
    #expect(ArchitectureMapStatus.from(read: nil, publication: nil, error: nil) == .loading)
    #expect(ArchitectureMapStatus.from(read: try read("running", tierRunning: "structure"), publication: nil, error: nil) == .loading)
    #expect(ArchitectureMapStatus.from(read: try read("failed", reason: "timeout"), publication: nil, error: nil) == .unavailable("Analysis took too long."))
    #expect(ArchitectureMapStatus.from(read: nil, publication: nil, error: "runtime gone") == .unavailable("runtime gone"))
    #expect(ArchitectureMapStatus.from(read: try read("running", tierRunning: "full"), publication: structure, error: nil) == .mappingConnections)
    #expect(ArchitectureMapStatus.from(read: try read("queued"), publication: full, error: nil) == .updating)
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: structure, error: nil) == .structureOnly)
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: full, error: nil) == .complete)
    // A full map of a repository over the analysis budget says it is partial.
    let tooMany = ArchitectureMapStatus.from(read: try read("failed", reason: "too_many_files"), publication: nil, error: nil)
    #expect(tooMany == .tooManyFiles(showingPrevious: false) && !tooMany.offersRetry)
    #expect(tooMany.message == "This repository is too large to map: it has more than 250,000 files.")
    #expect(ArchitectureMapStatus.from(read: try read("failed", reason: "too_many_files"), publication: full, error: nil)
        == .tooManyFiles(showingPrevious: true))
    // Report the active runtime's limit without suggesting a removed setting.
    let limits: JSONValue = .object([
        "default": .object(["max_files": .number(100_000), "max_kept_file_bytes": .number(1_048_576), "max_kept_bytes": .number(134_217_728)]),
        "everything": .object(["max_files": .number(250_000), "max_kept_file_bytes": .number(8_388_608), "max_kept_bytes": .number(268_435_456)])])
    let withSettings = { (everything: Bool) in
        try ArchitectureRead(.object(["job": .object(["generation": .number(1), "state": .string("failed"), "reason": .string("too_many_files")]),
                                      "settings": .object(["read_everything": .bool(everything), "limits": limits])]))
    }
    #expect(ArchitectureMapStatus.from(read: try withSettings(false), publication: nil, error: nil).message
        == "This repository is too large to map: it has more than 100,000 files.")
    #expect(ArchitectureMapStatus.from(read: try withSettings(true), publication: full, error: nil).message
        == "This repository is too large to map: it has more than 250,000 files. Showing the last map.")
    // P0.12: a runtime that maps past `max_files` names its ceiling.
    let ranked = try ArchitectureRead(.object([
        "job": .object(["generation": .number(1), "state": .string("failed"), "reason": .string("too_many_files")]),
        "settings": .object(["read_everything": .bool(true), "limits": .object([
            "everything": .object(["max_files": .number(250_000), "max_listed": .number(1_000_000),
                                   "max_kept_file_bytes": .number(8_388_608), "max_kept_bytes": .number(536_870_912)])])])]))
    #expect(ArchitectureMapStatus.from(read: ranked, publication: nil, error: nil).message
        == "This repository is too large to map: it has more than 1,000,000 files.")
    // A publication from before SM21 gets a general sentence, never a false cause.
    let over = try fixture("over-budget.full")
    let older = ArchitectureMapStatus.from(read: try read("idle"), publication: over, error: nil)
    #expect(older == .partial(nil) && older.message == "Partial map: some of this repository wasn’t read. See Map coverage (ⓘ).")
    #expect(!older.offersRetry && older.isInformational && older.isPartial && !ArchitectureMapStatus.updating.isInformational)
    // Unread images, fonts and data alone leave the map complete.
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: try fixture("over-budget-assets.full"), error: nil) == .complete)
    // SM21: minified, vendored and generated code doesn't make a map partial, and
    // the status line says which files weren't read, and why.
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: try fixture("partial-none.full"), error: nil) == .complete)
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: try fixture("partial-large-file.full"), error: nil).message
        == "Partial map: 1 file over 1 MiB wasn't read (src/big.js). See Map coverage (ⓘ).")
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: try fixture("partial-over-total.full"), error: nil).message
        == "Partial map: 2 files weren't read because the analysis reads at most 25 MiB in all. See Map coverage (ⓘ).")
    #expect(ArchitectureMapStatus.from(read: try read("failed", reason: "worker_failed"), publication: full, error: nil) == .interrupted)
    // P0.4: any adapter's budget note makes the map partial; the first distinct
    // sentence leads and the rest are counted.
    let adapterBudget = ArchitectureMapStatus.from(read: try read("idle"), publication: try fixture("adapter-budget.full"), error: nil)
    #expect(adapterBudget == .partial("compose.yaml declares more than 16 profiles; the rest are not shown. Also 1 other limit."))
    #expect(adapterBudget.message == "Partial map: compose.yaml declares more than 16 profiles; the rest are not shown. Also 1 other limit. See Map coverage (ⓘ).")
    #expect(adapterBudget.pointsToCoverage && !adapterBudget.offersRetry)
    // P0.5: an adapter that stopped unexpectedly leaves its part out; the map is partial.
    let failed = ArchitectureMapStatus.from(read: try read("idle"), publication: try fixture("adapter-failed.full"), error: nil)
    #expect(failed == .partial("The web import analysis stopped unexpectedly, so its part of the map isn't shown."))
    // A repository with code in a language whose connections aren't mapped says so.
    let unmapped = ArchitectureMapStatus.from(read: try read("idle"), publication: try fixture("unmapped-go.full"), error: nil)
    #expect(unmapped == .connectionsUnmapped("Connections between files in Go aren't mapped yet; the map shows their folders and packages."))
    #expect(unmapped.message == "Connections between files in Go aren't mapped yet; the map shows their folders and packages. See Map coverage (ⓘ).")
    #expect(unmapped.isInformational && unmapped.pointsToCoverage && !unmapped.isPartial && !unmapped.offersRetry)
    // SF1: a first map whose connections failed shows its own folders and packages.
    let slow = ArchitectureMapStatus.from(read: try read("failed", reason: "timeout"), publication: structure, error: nil)
    #expect(slow == .connectionsFailed("timeout") && slow.offersRetry)
    #expect(slow.message == "Mapping connections took too long. Showing folders and packages.")
    #expect(ArchitectureMapStatus.from(read: try read("failed", reason: "worker_failed"), publication: structure, error: nil).message
        == "Couldn’t map connections. The analysis stopped unexpectedly. Showing folders and packages.")
    #expect(ArchitectureMapStatus.from(read: try read("retrying", reason: "repository_changing"), publication: full, error: nil) == .repositoryChanging(retrying: true))
    // Every state without progress offers an action.
    let exhausted = ArchitectureMapStatus.from(read: try read("failed", reason: "repository_changing"), publication: full, error: nil)
    #expect(exhausted == .repositoryChanging(retrying: false) && exhausted.offersRetry)
    let idle = ArchitectureMapStatus.from(read: try read("idle"), publication: nil, error: nil)
    #expect(idle == .notMapped && idle.offersRetry && idle.actionTitle == "Map Project")
    #expect(ArchitectureMapStatus.from(read: try read("running"), publication: full, error: "runtime gone") == .readFailed("runtime gone"))
    #expect(ArchitectureMapStatus.from(read: try read("failed", reason: "worker_failed"), publication: nil, error: nil) == .unavailable("The analysis stopped unexpectedly."))
    #expect(ArchitectureMapStatus.mappingConnections.message == "Structure ready. Mapping supported connections…")
    #expect(ArchitectureMapStatus.structureOnly.message == "Showing folders and packages; connections weren’t mapped.")
    #expect(ArchitectureMapStatus.interrupted.offersRetry && !ArchitectureMapStatus.repositoryChanging(retrying: true).offersRetry)
    #expect(!ArchitectureMapStatus.loading.offersRetry && !ArchitectureMapStatus.updating.offersRetry)
}

@Test func navigationEntersGoesBackAndReconciles() throws {
    let p = try fixture("fastapi-default.full")
    let backend = try #require(p.entities.first { $0.name == "backend" && $0.kind == .application })
    var navigation = ArchitectureMapNavigation(overview: .initialOverview(p))
    navigation.enter(backend.id)
    navigation.enter(backend.id)
    #expect(navigation.stack.count == 2 && navigation.current.focus == backend.id && navigation.current.contextID == nil)
    navigation.setLens(.dependency)
    #expect(navigation.stack.allSatisfy { $0.lens == .dependency } && navigation.canGoBack)
    #expect(navigation.back() && !navigation.back())
    navigation.enter("oracle:gone")
    navigation.reconcile(with: p)
    #expect(navigation.stack.count == 1, "a vanished entity's scene is dropped")
    navigation.setContext("oracle:no-such-context")
    navigation.reconcile(with: p)
    #expect(navigation.current.contextID == ArchitectureSceneRequest.initialOverview(p).contextID, "an unknown context falls back to the initial overview")
}

@Test func aLoneSystemPathOpensInsideUntilTheUserNavigates() throws {
    let python = try fixture("solo-python.full"), fastapi = try fixture("fastapi-default.full")
    let projection = ArchitectureProjection(python)
    let package = try #require(python.entities.first { $0.kind == .application })
    var navigation = ArchitectureMapNavigation(projection)
    #expect(navigation.stack.count == 2 && navigation.current.focus == package.id && navigation.opening, "the package's inside")
    #expect(navigation.stack[0].focus == nil, "Back returns to the one-card overview")
    // While opening, each publication decides again: a richer map opens on its overview.
    navigation.reconcile(with: ArchitectureProjection(fastapi))
    #expect(navigation.stack.count == 1 && navigation.opening)
    navigation.reconcile(with: projection)
    #expect(navigation.current.focus == package.id)
    // Once the user goes back, the overview stays.
    #expect(navigation.back() && !navigation.opening)
    navigation.reconcile(with: projection)
    #expect(navigation.stack.count == 1)
    // Choosing a context starts again from it, inside its only system.
    navigation.setContext(nil, opening: projection)
    #expect(navigation.current.focus == package.id && navigation.opening)
    navigation.setContext(nil)
    #expect(navigation.stack.count == 1 && !navigation.opening)
    // A richer overview opens as it is, and so does a package beside loose folders (AM2).
    #expect(ArchitectureMapNavigation(ArchitectureProjection(fastapi)).stack.count == 1)
    #expect(ArchitectureMapNavigation(ArchitectureProjection(try fixture("solo-web.full"))).stack.count == 1)
}

@Test func inspectorContainsFollowsThePreviewOrder() throws {
    let python = try fixture("solo-python.full")
    let projection = ArchitectureProjection(python)
    let request = ArchitectureSceneRequest.initialOverview(python)
    let card = try #require(projection.scene(request).cards.first)
    let details = try #require(projection.details(entity: card.entityID, request: request))
    #expect(Array(details.children.prefix(card.previews.count)) == card.previews)
    #expect(details.children.suffix(4).map(\.name) == ["Project files", "assets", "docs", ".github"], "peripheral folders last, by their counts")
}

/// Counts layouts; optionally reports itself as the native engine (a fallback).
private final class CountingEngine: SceneLayoutEngine, @unchecked Sendable {
    let identity = SceneEngineIdentity(id: "test.engine", version: "1")
    var calls = 0
    let fallback: Bool
    let environment: String?
    init(fallback: Bool = false, environment: String? = nil) { self.fallback = fallback; self.environment = environment }
    func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry {
        calls += 1
        var geometry = try NativeSceneLayout.layout(input)
        if !fallback {
            geometry.viewKey.engineID = identity.id
            geometry.viewKey.engineVersion = identity.version
            if let environment { geometry.viewKey.engineEnvironment = environment }
        }
        return geometry
    }
}

@Test func layoutsAreCachedByViewKeyAndPersistedOnlyFromThePrimaryEngine() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let project = UUID().uuidString.lowercased()
    let p = try fixture("fastapi-default.full")
    let projection = ArchitectureProjection(p)
    let scene = projection.scene(.initialOverview(p))
    let store = ArchitectureGeometryStore(dataDirectory: directory)
    let engine = CountingEngine()
    let layouts = ArchitectureSceneLayouts(engine: engine, store: store)
    let first = try await layouts.layout(scene, projectID: project)
    _ = try await layouts.layout(scene, projectID: project)
    #expect(engine.calls == 1 && !first.fallback)
    try SceneValidator.validate(first.geometry, for: scene.input)
    // Saves are coalesced (P0.16); the app's shutdown writes what is pending.
    await layouts.flush()
    // A new session reads the presentation document instead of laying out again.
    let reopened = ArchitectureSceneLayouts(engine: engine, store: store)
    let again = try await reopened.layout(scene, projectID: project)
    #expect(engine.calls == 1 && again.geometry == first.geometry)
    #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("architecture-geometry-v1/\(project).json").path))
    // A damaged document is ignored, never trusted.
    try Data("{\"schema\": 7".utf8).write(to: directory.appendingPathComponent("architecture-geometry-v1/\(project).json"))
    _ = try await ArchitectureSceneLayouts(engine: engine, store: store).layout(scene, projectID: project)
    #expect(engine.calls == 2)
    // Fallback geometry lasts for the session only.
    let other = UUID().uuidString.lowercased()
    let fallbackEngine = CountingEngine(fallback: true)
    let fallback = ArchitectureSceneLayouts(engine: fallbackEngine, store: store)
    #expect(try await fallback.layout(scene, projectID: other).fallback)
    _ = try await fallback.layout(scene, projectID: other)
    #expect(fallbackEngine.calls == 1)
    await fallback.flush()
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("architecture-geometry-v1/\(other).json").path))
    // Non-UUID project IDs never become file names.
    #expect(store.url("../escape") == nil)
}

/// A helper that fails while `failing` (P0.16): ELK's stand-in behind the fallback.
private final class FlakyEngine: SceneLayoutEngine, @unchecked Sendable {
    let identity = SceneEngineIdentity(id: "test.engine", version: "1")
    var failing = true
    /// A scene ELK can never finish in time (a deadline every time).
    var slow: String?
    var calls = 0
    func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry {
        calls += 1
        if failing { throw LayoutHelperError.unavailable("the helper is down") }
        if let slow, input.digest == slow { throw LayoutHelperError.deadlineExceeded(milliseconds: 5000) }
        var geometry = try NativeSceneLayout.layout(input)
        geometry.viewKey.engineID = identity.id
        geometry.viewKey.engineVersion = identity.version
        return geometry
    }
}

private final class FallbackReasons: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000_000)
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
    func advance(_ seconds: TimeInterval) { lock.lock(); current += seconds; lock.unlock() }
}

@Test func aFallbackLayoutIsRetriedAndSavesAreCoalesced() async throws {
    // P0.16: a view that fell back was pinned to "Basic layout" for the session; a
    // healthy helper is now tried again after `fallbackRetry`, and any success drops
    // every fallback at once. Rapid relayouts write the document once, not per layout.
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let p = try fixture("fastapi-default.full")
    let projection = ArchitectureProjection(p)
    let overview = projection.scene(.initialOverview(p))
    let card = try #require(overview.cards.first)
    let focus = projection.scene(ArchitectureSceneRequest(focus: card.entityID))
    let (a, b) = (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
    let flaky = FlakyEngine(), clock = TestClock()
    let reasons = FallbackReasons()
    let engine = FallbackSceneLayout(primary: flaky, onFallback: { error in reasons.add("\(error)") })
    let layouts = ArchitectureSceneLayouts(engine: engine, store: ArchitectureGeometryStore(dataDirectory: directory),
                                           fallbackRetry: 10, saveDelay: 60, now: { clock.now() })
    #expect(try await layouts.layout(overview, projectID: a).fallback)
    #expect(reasons.count == 1, "the fallback is reported")
    // The helper recovers: within the retry interval the fallback stands, after it ELK.
    flaky.failing = false
    #expect(try await layouts.layout(overview, projectID: a).fallback)
    #expect(flaky.calls == 1)
    clock.advance(11)
    #expect(try await !layouts.layout(overview, projectID: a).fallback)
    #expect(flaky.calls == 2)
    // Another view that fell back is retried at once after any success.
    flaky.failing = true
    #expect(try await layouts.layout(overview, projectID: b).fallback)
    flaky.failing = false
    #expect(try await !layouts.layout(focus, projectID: a).fallback)
    #expect(try await !layouts.layout(overview, projectID: b).fallback, "every fallback dropped")
    // Three primary layouts in two projects, no write yet; one per project on flush.
    #expect(await layouts.saves == 0)
    await layouts.flush()
    #expect(await layouts.saves == 2)
    await layouts.flush()
    #expect(await layouts.saves == 2, "nothing pending")
    // The review's case: a scene the helper can't finish in time is kept for the
    // session, never retried at full cost, not even after another view's success.
    flaky.slow = focus.input.digest
    let c = UUID().uuidString.lowercased(), e = UUID().uuidString.lowercased()
    #expect(try await layouts.layout(focus, projectID: c).fallback)
    clock.advance(60)
    let before = flaky.calls
    #expect(try await !layouts.layout(overview, projectID: e).fallback, "a fresh ELK layout elsewhere")
    #expect(flaky.calls == before + 1)
    #expect(try await layouts.layout(focus, projectID: c).fallback)
    #expect(flaky.calls == before + 1, "the dense scene isn't asked again")
    // `forget` cancels a pending save; `close` writes what's pending and then nothing.
    flaky.slow = nil
    _ = try await layouts.layout(focus, projectID: c)
    await layouts.forget(projectID: c)
    await layouts.flush()
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("architecture-geometry-v1/\(c).json").path))
    let d = UUID().uuidString.lowercased()
    _ = try await layouts.layout(focus, projectID: d)
    await layouts.close(write: false)
    _ = try await layouts.layout(overview, projectID: d)
    await layouts.flush()
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("architecture-geometry-v1/\(d).json").path),
            "nothing written after close")
}

@Test func packingStacksProjectsAndHitTestingFindsCardsAndEdges() throws {
    // XP3: a tall window stacks them as one column, as before.
    let frames = ArchitectureMapPacking.pack([.init(id: "", blocks: [("a", GraphSize(width: 300, height: 200)), ("b", GraphSize(width: 500, height: 100))])],
                                             aspect: 0.5).frames
    #expect(frames["a"]?.origin == GraphPoint(x: 0, y: 0) && frames["a"]?.size.height == 244)
    #expect(frames["b"]?.origin == GraphPoint(x: 0, y: 244 + GraphMetrics.projectGap))
    let p = try fixture("fastapi-default.full")
    let scene = ArchitectureProjection(p).scene(.initialOverview(p))
    let laidOut = ArchitectureLaidOutScene(scene: scene, geometry: try NativeSceneLayout.layout(scene.input))
    let db = try #require(scene.cards.first { $0.title == "db" })
    let frame = try #require(laidOut.geometry.nodes.first { $0.id == db.nodeID }).frame
    #expect(ArchitectureSceneHitTesting.hit(laidOut, at: GraphPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)) == .card(db.nodeID))
    let route = try #require(laidOut.geometry.edges.first)
    let section = try #require(route.sections.first)
    let middle = GraphPoint(x: (section[0].x + section[1].x) / 2, y: (section[0].y + section[1].y) / 2)
    let hit = ArchitectureSceneHitTesting.hit(laidOut, at: middle)
    #expect(hit == .edge(route.id) || { if case .card = hit { return true }; return false }())
    #expect(ArchitectureSceneHitTesting.hit(laidOut, at: GraphPoint(x: -500, y: -500)) == nil)
}

@Test func findRanksExactPrefixThenSubstring() throws {
    let projection = ArchitectureProjection(try fixture("fastapi-default.full"))
    let results = ArchitectureFind.search("back", in: projection)
    #expect(results.first?.title == "backend", "a prefix outranks a substring")
    #expect(ArchitectureFind.search("db", in: projection).first?.title == "db", "an exact name comes first")
    #expect(ArchitectureFind.search("DATABASE_URL", in: projection).contains { if case .relation = $0.target { return true }; return false })
    #expect(ArchitectureFind.search("   ", in: projection).isEmpty)
    #expect(ArchitectureFind.search("e", in: projection, limit: 5).count == 5)
}

@Test func detailsDescribeEntitiesAndAggregatedEdges() throws {
    let p = try fixture("fastapi-default.full")
    let projection = ArchitectureProjection(p)
    let request = ArchitectureSceneRequest.initialOverview(p)
    let backend = try #require(p.entities.first { $0.name == "backend" && $0.kind == .application })
    let details = try #require(projection.details(entity: backend.id, request: request))
    #expect(details.basis.hasPrefix("Application") && details.contextName != nil)
    #expect(details.children.map(\.name).contains("frontend-build") && details.childCount >= 2)
    #expect(details.relations.contains { $0.family == .configuredEndpoint && $0.otherName == "db" && $0.text == "DATABASE_URL" && $0.outgoing })
    #expect(!details.proof.isEmpty && details.proof.allSatisfy { !$0.path.isEmpty })
    let scene = projection.scene(request)
    let edge = try #require(scene.edges.first { $0.members.count == 2 })
    let edgeDetails = projection.details(edge: edge)
    #expect(edgeDetails.members.count == 2 && edgeDetails.meaning.contains("explicit address"))
    #expect(Set(edgeDetails.members.map(\.text)) == ["PLAYWRIGHT_BASE_URL", "VITE_API_URL"])
    let script = try #require(p.entities.first { $0.unresolved == "scripted_build_unresolved" })
    #expect(projection.details(entity: script.id, request: ArchitectureSceneRequest())?.unresolved?.contains("script") == true)
}

@Test func cachedGeometryIsReusedOnlyOnTheSameEngineEnvironment() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let project = UUID().uuidString.lowercased()
    let p = try fixture("fastapi-default.full")
    let scene = ArchitectureProjection(p).scene(.initialOverview(p))
    let store = ArchitectureGeometryStore(dataDirectory: directory)
    let old = CountingEngine(environment: "jsc=OLD;os=26")
    let first = ArchitectureSceneLayouts(engine: old, store: store, environment: "jsc=OLD;os=26")
    _ = try await first.layout(scene, projectID: project)
    await first.flush()  // saves are coalesced (P0.16)
    // After a JavaScriptCore or macOS update the cached ELK geometry is laid out again.
    let new = CountingEngine(environment: "jsc=NEW;os=27")
    let updated = ArchitectureSceneLayouts(engine: new, store: store, environment: "jsc=NEW;os=27")
    let fresh = try await updated.layout(scene, projectID: project)
    await updated.flush()
    #expect(new.calls == 1 && fresh.geometry.viewKey.engineEnvironment == "jsc=NEW;os=27")
    // On the same environment it is reused.
    let same = CountingEngine(environment: "jsc=NEW;os=27")
    _ = try await ArchitectureSceneLayouts(engine: same, store: store, environment: "jsc=NEW;os=27").layout(scene, projectID: project)
    #expect(same.calls == 0)
    #expect(SceneLayoutEnvironment.current.hasPrefix("jsc=") && SceneLayoutEnvironment.current.contains(";os="))
}

@Test func mapSelectionsReconcileWithProjects() {
    var state = WorkspaceState()
    state.selection = .entity(projectID: "p", entityID: "e")
    state.reconcile(projectIDs: ["p"], sessionIDs: [])
    #expect(state.selection == .entity(projectID: "p", entityID: "e") && state.selection.mapProjectID == "p")
    state.selection = .mapEdge(projectID: "q", edgeID: "x")
    state.reconcile(projectIDs: ["p"], sessionIDs: [])
    #expect(state.selection == .none, "a removed project's map selection is cleared")
}

@Test func mapSelectionsPrefillNewTasks() {
    // SM12: a selected map entity is also preselected as a system.
    #expect(TaskCreationContext.resolve(selection: .entity(projectID: "p", entityID: "e"), canvasScope: .allProjects) == TaskCreationContext(projectID: "p", entityID: "e"))
    #expect(TaskCreationContext.resolve(selection: .mapEdge(projectID: "q", edgeID: "x"), canvasScope: .project("p")) == TaskCreationContext(projectID: "q"))
    #expect(TaskCreationContext.resolve(selection: .file(projectID: "p", entityID: "folder", path: Array("a/b.swift".utf8)), canvasScope: .allProjects)
            == TaskCreationContext(projectID: "p", entityID: "folder"), "a file card scopes a task to its folder (FC1)")
}

@Test func storedGeometryOfProjectsNoLongerInAtlasIsPruned() throws {
    let root = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ArchitectureGeometryStore(dataDirectory: root)
    try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
    let kept = UUID().uuidString.lowercased(), removed = UUID().uuidString.lowercased()
    for name in [kept + ".json", removed + ".json", "notes.txt", "not-a-project.json"] {
        try Data("{}".utf8).write(to: store.directory.appendingPathComponent(name))
    }
    store.prune(keeping: [kept.uppercased()])
    let left = Set(try FileManager.default.contentsOfDirectory(atPath: store.directory.path))
    #expect(left == [kept + ".json", "notes.txt", "not-a-project.json"])
}

@Test func theDefaultTierIsTheNewestFullMap() throws {
    // SF1: the structure tier is published before its run's full tier; a map with
    // connections stays shown until the new one arrives.
    func header(_ tier: String, _ generation: Double) -> JSONValue {
        .object(["publication_id": .string("sha256:\(tier)\(Int(generation))"), "semantic_revision": .string("sha256:r"),
                 "tier": .string(tier), "generation": .number(generation)])
    }
    func read(structure: JSONValue, full: JSONValue) throws -> ArchitectureRead {
        try ArchitectureRead(.object(["job": .object(["generation": .number(2), "state": .string("running"),
                                                      "tier_running": .string("full")]),
                                      "structure": structure, "full": full]))
    }
    #expect(try read(structure: header("structure", 2), full: header("full", 1)).preferred?.generation == 1)
    #expect(try read(structure: header("structure", 2), full: header("full", 2)).preferred?.tier == .full)
    #expect(try read(structure: header("structure", 1), full: .null).preferred?.tier == .structure)
    #expect(try read(structure: .null, full: .null).preferred == nil)
}

@Test func anArchitectureStatusCarriesTheTierItsRunIsOn() throws {
    let decoded = try JSONDecoder().decode([String: ArchitectureJobStatus].self, from: Data("""
        {"a": {"generation": 2, "state": "running", "tier_running": "full"}, "b": {"generation": 1, "state": "idle"}}
        """.utf8))
    #expect(decoded["a"] == ArchitectureJobStatus(generation: 2, state: "running", tierRunning: "full"))
    #expect(decoded["b"] == ArchitectureJobStatus(generation: 1, state: "idle"))
    // A structure tier published mid-run changes the status, so the map is read again.
    #expect(decoded["a"] != ArchitectureJobStatus(generation: 2, state: "running", tierRunning: "structure"))
}

@Test func anUnreadableMapIsFetchedOnceAndSaidPlainly() async throws {
    // P0.6: a publication that fails to decode or validate was downloaded again on
    // every poll (up to 64 MiB every 1.5 s) and shown as a generic system error.
    let snapshots = ArchitectureSnapshots()
    func header(_ id: String) throws -> ArchitectureHeader {
        try ArchitectureHeader(.object(["publication_id": .string(id), "semantic_revision": .string("sha256:r"),
                                        "tier": .string("full"), "generation": .number(1)]))
    }
    let bad = ArchitectureError(.invalidValue, "entities[0].kind has unknown value galaxy")
    var fetches = 0
    var logged: [String] = []
    for _ in 0..<3 {
        try await snapshots.load(projectID: "p", header: try header("sha256:a"),
                                 fetch: { fetches += 1; throw bad }, failed: { logged.append($0.description) })
    }
    #expect(fetches == 1)
    #expect(logged == ["invalid_value: entities[0].kind has unknown value galaxy"])
    #expect(snapshots.failure(projectID: "p", publicationID: "sha256:a") == bad)
    #expect(snapshots.failure(projectID: "p", publicationID: "sha256:b") == nil)
    // Plain words: no map yet, or the last one kept.
    let text = try #require(bad.errorDescription)
    #expect(text == "Noon can’t read this project’s map (invalid_value: entities[0].kind has unknown value galaxy).")
    let plain = "Noon can’t read the map its task service made. If this keeps happening, update Noon, or send its log (Help → Reveal Logs)."
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: nil, error: text).message == "Couldn’t build the map. \(plain)")
    let previous = try fixture("fastapi-default.full")
    #expect(ArchitectureMapStatus.from(read: try read("idle"), publication: previous, error: text).message
            == "Couldn’t refresh the map. \(plain) Showing the last map.")
    // A timeout or a lost connection isn't remembered: the next poll tries again.
    for _ in 0..<2 {
        do {
            try await snapshots.load(projectID: "q", header: try header("sha256:c"),
                                     fetch: { fetches += 1; throw RuntimeFailure("Runtime request timed out") })
            Issue.record("the timeout was swallowed")
        } catch is RuntimeFailure {}
    }
    #expect(fetches == 3)
    #expect(snapshots.failure(projectID: "q", publicationID: "sha256:c") == nil)
    // A new publication is fetched, and a readable one clears the failure.
    try await snapshots.load(projectID: "p", header: try header(previous.publicationID), fetch: { fetches += 1; return previous })
    #expect(fetches == 4)
    #expect(snapshots.publication(projectID: "p", publicationID: previous.publicationID) != nil)
    #expect(snapshots.failure(projectID: "p", publicationID: "sha256:a") == nil)
    // A removed project's failure goes with it.
    try await snapshots.load(projectID: "r", header: try header("sha256:d"), fetch: { throw bad })
    snapshots.retain(projectIDs: ["p"])
    #expect(snapshots.failure(projectID: "r", publicationID: "sha256:d") == nil)
}

@Test func aMapRunSaysWhatItIsDoingAndCanBeCancelled() throws {
    // P0.8: progress rides on the activity statuses; only the job reads the map again.
    let decoded = try JSONDecoder().decode([String: ArchitectureJobStatus].self, from: Data("""
        {"a": {"generation": 4, "state": "running", "tier_running": "structure", "elapsed_ms": 42000,
               "progress": {"phase": "reading", "done": 12345, "total": 250000}},
         "b": {"generation": 2, "state": "queued", "ahead": 1}}
        """.utf8))
    let running = try #require(decoded["a"]), queued = try #require(decoded["b"])
    #expect(running.progress == ArchitectureProgressReport(phase: "reading", done: 12345, total: 250000))
    #expect(running.readKey == ArchitectureJobStatus(generation: 4, state: "running", tierRunning: "structure"))
    #expect(running.readKey == ArchitectureJobStatus(generation: 4, state: "running", tierRunning: "structure", elapsedMs: 1,
                                                     progress: ArchitectureProgressReport(phase: "listing")).readKey)
    let now = Date(timeIntervalSince1970: 1_000_000)
    let run = try #require(ArchitectureRunProgress(status: running, previous: nil, now: now))
    #expect(run.detail(now: now) == "Reading files: 12,345 of 250,000 · 0:42")
    #expect(run.detail(now: now.addingTimeInterval(3600)) == "Reading files: 12,345 of 250,000 · 1:00:42")
    // The start time holds across pages of one run, and a new run starts over.
    let next = ArchitectureJobStatus(generation: 4, state: "running", elapsedMs: 43_900, progress: ArchitectureProgressReport(phase: "structure"))
    let kept = try #require(ArchitectureRunProgress(status: next, previous: run, now: now.addingTimeInterval(2)))
    #expect(kept.startedAt == run.startedAt)
    #expect(kept.detail(now: now.addingTimeInterval(2)) == "Grouping folders and packages · 0:44")
    let newer = ArchitectureJobStatus(generation: 5, state: "running", elapsedMs: 500, progress: ArchitectureProgressReport(phase: "listing"))
    let restarted = try #require(ArchitectureRunProgress(status: newer, previous: run, now: now))
    #expect(restarted.detail(now: now) == "Listing files")
    let connections = ArchitectureJobStatus(generation: 5, state: "running", elapsedMs: 5000, progress: ArchitectureProgressReport(phase: "connections"))
    #expect(ArchitectureRunProgress(status: connections, previous: nil, now: now)?.detail(now: now) == "Mapping connections · 0:05")
    #expect(ArchitectureRunProgress(status: queued, previous: nil, now: now)?.detail(now: now) == "Waiting for 1 other map to finish.")
    #expect(ArchitectureRunProgress(status: ArchitectureJobStatus(generation: 2, state: "queued", ahead: 3), previous: nil, now: now)?
        .detail(now: now) == "Waiting for 3 other maps to finish.")
    #expect(ArchitectureRunProgress(status: ArchitectureJobStatus(generation: 2, state: "queued", ahead: 0), previous: nil, now: now)?
        .detail(now: now) == "Waiting to start.")
    // An older runtime sends no progress: nothing is added.
    #expect(ArchitectureRunProgress(status: ArchitectureJobStatus(generation: 2, state: "running"), previous: nil, now: now)?.detail(now: now) == nil)
    #expect(ArchitectureRunProgress(status: ArchitectureJobStatus(generation: 2, state: "idle"), previous: nil, now: now) == nil)
    // Cancelled: the previous map stays, and mapping again is offered.
    let full = try fixture("fastapi-default.full")
    let kept1 = ArchitectureMapStatus.from(read: try read("idle", reason: "cancelled"), publication: full, error: nil)
    #expect(kept1 == .cancelled(showing: .full) && kept1.offersRetry && kept1.actionTitle == "Map Again")
    #expect(kept1.message == "Map update cancelled. Showing the previous map.")
    let none = ArchitectureMapStatus.from(read: try read("idle", reason: "cancelled"), publication: nil, error: nil)
    #expect(none == .cancelled(showing: nil) && none.message == "Mapping was cancelled.")
    // A first map cancelled while its connections were mapped shows its folders and
    // packages only: there is no previous map (the review's case).
    let first = ArchitectureMapStatus.from(read: try read("idle", reason: "cancelled"), publication: try fixture("atlas.structure"), error: nil)
    #expect(first == .cancelled(showing: .structure))
    #expect(first.message == "Mapping was cancelled. Showing folders and packages; connections weren’t mapped.")
    #expect(ArchitectureMapStatus.from(read: try read("running", tierRunning: "structure"), publication: nil, error: nil).isBusy)
    #expect(!kept1.isBusy)
}

@Test func theWholeMapNavigatesByFramesAndKeepsItsLevel() {
    var path = ArchitectureMapNavigation(overview: ArchitectureSceneRequest(contextID: "c", lens: .interaction))
    path.enterFrame(["g"])
    #expect(path.frames.isEmpty, "frames only on the whole map")
    path.setLevel(.whole)
    #expect(path.level == .whole && path.current.contextID == "c" && path.current.lens == .interaction && !path.canGoBack)
    path.enterFrame(["g", "f"])
    #expect(path.currentFrame == "f" && path.canGoBack)
    path.setLens(.dependency)
    #expect(path.level == .whole && path.frames == ["g", "f"], "a lens keeps the level and the frames")
    #expect(path.back() && path.frames == ["g"])
    path.keepFrames(["x"])
    #expect(path.frames.isEmpty, "a frame the scene lost goes")
    path.enterFrame(["g", "f"])
    path.home()
    #expect(path.frames.isEmpty && path.level == .whole, "home is all of the whole map")
    path.setContext(nil)
    #expect(path.level == .whole && path.current.contextID == nil)
    path.setLevel(.standard)
    #expect(path.level == .standard && path.current.focus == nil && path.frames.isEmpty)
}

@Test func edgeSummariesFoldIntoFrameBundlesHeaviestFirst() throws {
    // MS6: owner pairs fold into frame pairs, both directions together; pairs
    // within a frame, and owners without a frame, are left out.
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"revision": 3, "owners": ["a", "b", "c", "d", "x"],
     "pairs": [[0, 1, 5, 0], [1, 0, 1, 2], [0, 2, 0, 4], [2, 3, 1, 0], [0, 4, 9, 9]],
     "totals": {"exact": 16, "likely": 15}, "unresolved": {"Swift": 12, "Rust": 3}, "truncated": false}
    """#.utf8))
    let summary = try WholeMapEdgeSummary(json)
    let set = WholeMapBundleSet(summary, frameByOwner: ["a": "F1", "b": "F2", "c": "F3", "d": "F3"], limit: 1)
    #expect(set.bundles == [WholeMapBundle(a: "F1", b: "F2", exact: 6, likely: 2)])
    #expect(set.hidden == 1, "F1–F3 is lighter; c–d is within F3; x has no frame")
    #expect(set.legend == "31 connections · 15 likely · 15 imports unresolved (Swift 12, Rust 3)")
    // UI1: what isn't drawn is said apart, so it outlasts the counts.
    #expect(set.notDrawn(fileEdgesCut: false) == ["+1 weaker connection not drawn"])
    #expect(set.notDrawn(fileEdgesCut: true).last == "Strongest 2,000 file connections in view")
    let all = WholeMapBundleSet(summary, frameByOwner: ["a": "F1", "b": "F2", "c": "F3", "d": "F3"])
    #expect(all.bundles.last == WholeMapBundle(a: "F1", b: "F3", exact: 0, likely: 4))
    #expect(all.bundles.last?.dashed == true)
    // A malformed reply is refused.
    #expect(throws: (any Error).self) { try WholeMapEdgeSummary(try JSONDecoder().decode(JSONValue.self, from: Data(#"{"revision": 1, "owners": [], "pairs": [[0, 1, 1, 1]], "totals": {"exact": 0, "likely": 0}, "unresolved": {}, "truncated": false}"#.utf8))) }
}

@Test func linesFoldBySystemAndAreChosenAmongThoseInView() throws {
    // MZ7: frames F1, F2 in system S; F3 a one-frame system (its own system); F4 in T.
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"revision": 1, "owners": ["a", "b", "c", "d"],
     "pairs": [[0, 1, 3, 0], [0, 2, 5, 1], [1, 2, 2, 0], [2, 3, 0, 7], [0, 3, 1, 0]],
     "totals": {"exact": 11, "likely": 8}, "unresolved": {}, "truncated": false}
    """#.utf8))
    let summary = try WholeMapEdgeSummary(json)
    let owners = ["a": "F1", "b": "F2", "c": "F3", "d": "F4"], systems = ["F1": "S", "F2": "S", "F3": "F3", "F4": "T"]
    let set = WholeMapBundleSet(summary, frameByOwner: owners, systemOf: systems)
    #expect(set.bundles.count == 5)
    // S–F3 holds F1–F3 and F2–F3 (5+1 + 2); F1–F2 is inside S; S–T is F1–F4.
    #expect(set.systems == [WholeMapBundle(a: "F3", b: "S", exact: 7, likely: 1), WholeMapBundle(a: "F3", b: "T", exact: 0, likely: 7),
                            WholeMapBundle(a: "S", b: "T", exact: 1, likely: 0)])
    // Only pairs with an end in view, the heaviest first; the rest past the limit are counted.
    let seen = WholeMapBundleSet(summary, frameByOwner: owners, limit: 1, systemOf: systems, inView: ["F4", "T"])
    #expect(seen.bundles == [WholeMapBundle(a: "F3", b: "F4", exact: 0, likely: 7)])
    #expect(seen.hidden == 1, "F1–F4 also has an end in view; F1–F3 and others don't count")
    #expect(seen.systems == [WholeMapBundle(a: "F3", b: "T", exact: 0, likely: 7)])
    // MZ7 review: a chosen frame line's systems' line is kept whatever the limit (it stands
    // for it while a system is one block): with one line between frames, F3–F4, its F3–T
    // line is kept over the heavier F3–S.
    let one = WholeMapBundleSet(summary, frameByOwner: owners, limit: 1, systemOf: systems)
    #expect(one.bundles == [WholeMapBundle(a: "F3", b: "F4", exact: 0, likely: 7)])
    #expect(one.systems == [WholeMapBundle(a: "F3", b: "T", exact: 0, likely: 7)], "the chosen line's systems first")
    // Without systems, none are folded (older callers).
    #expect(WholeMapBundleSet(summary, frameByOwner: owners).systems.isEmpty)
}

@Test func communitiesDecodeWithTheirHubsAndRanks() throws {
    // MS10.
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"revision": 4, "status": "complete", "communities": [
      {"rank": 0, "owners": ["a", "b"], "files": 12, "hubs": [["a/core.ts", 9]]},
      {"rank": 1, "owners": ["c", "d"], "files": 5, "hubs": []}]}
    """#.utf8))
    let communities = try WholeMapCommunities(json)
    #expect(communities.rankByOwner == ["a": 0, "b": 0, "c": 1, "d": 1])
    #expect(communities.communities[0].hubs.first?.path == "a/core.ts")
    #expect(throws: (any Error).self) {
        try WholeMapCommunities(try JSONDecoder().decode(JSONValue.self, from: Data(#"{"revision": 1, "status": "complete", "communities": [{"rank": 0}]}"#.utf8)))
    }
}

@Test func aSystemsConnectionsAndAFilesEdgesDecode() throws {
    // MS9.
    let summary = try WholeMapEdgeSummary(try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"revision": 3, "owners": ["a", "b", "c"], "pairs": [[0, 1, 100, 20], [0, 2, 5, 0], [2, 0, 30, 6]],
     "totals": {"exact": 135, "likely": 26}, "unresolved": {}, "truncated": false, "hubs": [["b/core.ts", 9]]}
    """#.utf8)))
    #expect(summary.hubs == [.init(path: "b/core.ts", importers: 9)])
    let a = summary.connections(of: ["a"])
    #expect(a.imports == 125 && a.importsSystems == 2 && a.importedBy == 36 && a.importedBySystems == 1 && a.likely == 26)
    #expect(summary.connections(of: ["b"]).importedBy == 120 && summary.connections(of: ["b"]).imports == 0)
    #expect(summary.connections(of: ["none"]).isEmpty)
    // MS9 review: a frame holding a and c: their pairs are inside it; b and c
    // in one system count once.
    let ac = summary.connections(of: ["a", "c"])
    #expect(ac.imports == 120 && ac.importsSystems == 1 && ac.importedBy == 0 && ac.likely == 20)
    let grouped = summary.connections(of: ["a"], systemOf: ["b": "g", "c": "g"])
    #expect(grouped.importsSystems == 1 && grouped.importedBySystems == 1)
    // N3: a, b and c in one group g: a's siblings count as themselves, never as g.
    let siblings = summary.connections(of: ["a"], systemOf: ["a": "g", "b": "g", "c": "g"])
    #expect(siblings.importsSystems == 2 && siblings.importedBySystems == 1 && siblings.imports == 125)
    // N3 review: b and c are two owners in one sibling frame f: that frame
    // counts once.
    let oneFrame = summary.connections(of: ["a"], systemOf: ["a": "g", "b": "g", "c": "g"],
                                       frameOf: ["a": "fa", "b": "f", "c": "f"])
    #expect(oneFrame.importsSystems == 1 && oneFrame.importedBySystems == 1 && oneFrame.imports == 125)
    // A group named like a sibling's frame stays apart from it.
    let named = summary.connections(of: ["a"], systemOf: ["a": "g", "b": "g", "c": "x"], frameOf: ["b": "x"])
    #expect(named.importsSystems == 2)
    // An older runtime's summary has no hubs.
    let old = try WholeMapEdgeSummary(try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"revision": 3, "owners": [], "pairs": [], "totals": {"exact": 0, "likely": 0}, "unresolved": {}, "truncated": false}
    """#.utf8)))
    #expect(old.hubs.isEmpty)
    let edges = try WholeMapFileEdges(try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"revision": 3, "path": "b/core.ts", "imports": [], "imported_by": [["a/x.ts", "a", "exact"], ["c/y.ts", null, "likely"]],
     "imports_count": 0, "imported_by_count": 2, "truncated": false}
    """#.utf8)))
    #expect(edges.importedBy == [.init(path: "a/x.ts", owner: "a", likely: false), .init(path: "c/y.ts", owner: nil, likely: true)])
    #expect(throws: (any Error).self) {
        try WholeMapFileEdges(try JSONDecoder().decode(JSONValue.self, from: Data(#"{"revision": 3, "path": "x", "imports": [["a", null, "maybe"]], "imported_by": [], "imports_count": 1, "imported_by_count": 0, "truncated": false}"#.utf8)))
    }
}

/// UI8: the hit test on a 500-node, 1,000-edge scene answers as measuring every
/// route would, and under 1 ms a move (it ran on every mouse move at 120 Hz).
@Test func hitTestingIndexesRoutesAndAnswersAsBefore() throws {
    let p = try fixture("fastapi-default.full")
    let scene = ArchitectureProjection(p).scene(.initialOverview(p))
    let base = try NativeSceneLayout.layout(scene.input)
    var seed: UInt64 = 42
    func next(_ range: Double) -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) * range }
    let nodes = (0..<500).map { i in SceneNodeFrame(id: "n\(i)", frame: SceneRect(x: next(6000), y: next(4000), width: 120, height: 60)) }
    var edges = (0..<1000).map { i in
        SceneEdgeRoute(id: "e\(i)", sections: [[GraphPoint(x: next(6000), y: next(4000)), GraphPoint(x: next(6000), y: next(4000)),
                                                 GraphPoint(x: next(6000), y: next(4000))]])
    }
    edges.append(SceneEdgeRoute(id: "long", sections: [[GraphPoint(x: -400_000, y: 2000), GraphPoint(x: 400_000, y: 2001)]]))
    let geometry = SceneGeometry(viewKey: base.viewKey, width: 6000, height: 4000, nodes: nodes, edges: edges)
    let laidOut = ArchitectureLaidOutScene(scene: scene, geometry: geometry)
    func everyRoute(_ point: GraphPoint, tolerance: Double = 6) -> ArchitectureSceneHit? {
        for node in geometry.nodes where node.frame.contains(point) { return .card(node.id) }
        var best: (distance: Double, id: String)?
        for edge in geometry.edges { for section in edge.sections { for (a, b) in zip(section, section.dropFirst()) {
            let d = ArchitectureSceneHitTesting.distance(point, a, b)
            if d <= tolerance, d < best?.distance ?? .infinity { best = (d, edge.id) }
        } } }
        return best.map { .edge($0.id) }
    }
    var points = (0..<2000).map { _ in GraphPoint(x: next(6000), y: next(4000)) }
    // Points on routes, so edges are hit too.
    for edge in edges.prefix(300) { let s = edge.sections[0]; points.append(GraphPoint(x: (s[0].x + s[1].x) / 2, y: (s[0].y + s[1].y) / 2)) }
    points.append(GraphPoint(x: 123_456, y: 2000.5))
    var edgeHits = 0
    for point in points {
        let hit = ArchitectureSceneHitTesting.hit(laidOut, at: point)
        #expect(hit == everyRoute(point), "at \(point)")
        if case .edge = hit { edgeHits += 1 }
    }
    #expect(edgeHits >= 300, "the long route and the midpoints are found")
    #expect(ArchitectureSceneHitTesting.hit(laidOut, at: GraphPoint(x: .nan, y: 0)) == nil)
    let start = Date()
    for point in points { _ = ArchitectureSceneHitTesting.hit(laidOut, at: point) }
    let perHit = Date().timeIntervalSince(start) / Double(points.count)
    #expect(perHit < 0.001, "\(perHit * 1000) ms a hit")
}
