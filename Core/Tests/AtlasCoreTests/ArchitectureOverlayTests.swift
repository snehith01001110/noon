import Foundation
import Testing
@testable import AtlasCore

private func atlasPublication() throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: "atlas.structure", withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

private func laidOut(_ projection: ArchitectureProjection, _ request: ArchitectureSceneRequest) throws -> ArchitectureLaidOutScene {
    let scene = projection.scene(request)
    return ArchitectureLaidOutScene(scene: scene, geometry: try NativeSceneLayout.layout(scene.input))
}

private func raw(_ path: String) -> [UInt8] { Array(path.utf8) }

@Test func changesAttributeToTheDrawnSystemAndToTheComponentInFocus() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let core = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library })
    let component = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .component })
    let sessions = [
        ArchitectureOverlaySession(sessionID: "s1", changedFiles: [raw("Core/Sources/AtlasCore/ArchitectureMap.swift"), raw("docs/WORKTABLE.md")],
                                   readFiles: [raw("Core/Package.swift")], attention: true),
        ArchitectureOverlaySession(sessionID: "s2", changedFiles: [raw("Core/Sources/AtlasCore/ArchitectureMap.swift")]),
    ]
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions, now: 0)
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    let badge = try #require(result.badges[coreNode])
    #expect(badge.changedFiles == 1 && badge.readFiles == 1 && badge.sessions == ["s1", "s2"] && badge.attention,
            "one distinct changed file from two sessions, on the package card")
    // AM2: a docs change counts on the repository's card.
    let repositoryNode = try #require(overview.scene.cards.first { $0.kind == .repository }?.nodeID)
    #expect(result.badges[repositoryNode]?.changedFiles == 1 && result.badges[repositoryNode]?.sessions == ["s1"])
    #expect(result.outside.changedFiles == 0)
    // The same change shows on the component inside the package's focus scene.
    let focus = try laidOut(projection, ArchitectureSceneRequest(focus: core.id))
    let inFocus = ArchitectureOverlay.build(focus, projection: projection, ownership: ownership, sessions: sessions, now: 0)
    let componentNode = try #require(focus.scene.cards.first { $0.entityID == component.id }?.nodeID)
    #expect(inFocus.badges[componentNode]?.changedFiles == 1)
    // Order of sessions never changes the result.
    #expect(ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions.reversed(), now: 0) == result)
}

private let now: Int64 = 1_800_000_000_000
private func touch(_ path: String, seq: Int64, ago: Int64, _ kind: ArchitectureTouchKind = .read) -> ArchitectureTouch {
    ArchitectureTouch(path: raw(path), seq: seq, at: now - ago, kind: kind)
}

@Test func theNewestLiveTouchIsKeptPerDrawnSystemWithItsSession() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let core = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library })
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    let sessions = [
        // A search only: no count, but still the newest activity on the card.
        ArchitectureOverlaySession(sessionID: "s1", touches: [touch("Core/Package.swift", seq: 7, ago: 100, .search),
                                                              touch("docs/WORKTABLE.md", seq: 9, ago: 50)]),
        ArchitectureOverlaySession(sessionID: "s2", readFiles: [raw("Core/Sources/AtlasCore/ArchitectureMap.swift")],
                                   touches: [touch("Core/Sources/AtlasCore/ArchitectureMap.swift", seq: 4, ago: 200)]),
    ]
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions, now: now)
    let badge = try #require(result.badges[coreNode])
    #expect(badge.lastTouch == now - 100 && badge.lastTouchBy == "s1" && badge.readFiles == 1,
            "the newest of both sessions' files under the package, and who touched it")
    #expect(result.outside.lastTouch == nil, "the project header never highlights")
    let searchOnly = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: [sessions[0]], now: now)
    #expect(searchOnly.badges[coreNode]?.lastTouch == now - 100 && searchOnly.badges[coreNode]?.isEmpty == true)
    // Touch order within and across sessions never changes the result.
    let shuffled = sessions.reversed().map {
        ArchitectureOverlaySession(sessionID: $0.sessionID, readFiles: $0.readFiles, touches: $0.touches.reversed())
    }
    #expect(ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: shuffled, now: now) == result)
}

@Test func presenceFollowsTheNewestTouchHistoryIncluded() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let core = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library })
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: [
        // An old read elsewhere, then a recent edit in AtlasCore.
        ArchitectureOverlaySession(sessionID: "s1", touches: [touch("docs/WORKTABLE.md", seq: 2, ago: 60_000),
                                                              touch("Core/Sources/AtlasCore/ArchitectureMap.swift", seq: 3, ago: 1_000, .edit)]),
        // Only history, on a repository file: positioned, never lit.
        ArchitectureOverlaySession(sessionID: "s2", touches: [touch("docs/WORKTABLE.md", seq: 1, ago: 60_000)]),
        ArchitectureOverlaySession(sessionID: "s3"),
    ], now: now)
    let s1 = try #require(result.presence["s1"])
    #expect(s1.node == coreNode && s1.live && s1.touch.kind == .edit && s1.touch.path == raw("Core/Sources/AtlasCore/ArchitectureMap.swift"))
    let s2 = try #require(result.presence["s2"])
    let repositoryNode = try #require(overview.scene.cards.first { $0.kind == .repository }?.nodeID)
    #expect(s2.node == repositoryNode && !s2.live, "a docs file stands on the repository's card (AM2)")
    #expect(result.presence["s3"] == nil, "no touch, no presence: the app falls back to the anchor")
    #expect(result.badges[coreNode]?.lastTouchBy == "s1" && result.outside.lastTouch == nil)
    // History alone lights nothing.
    let history = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: [
        ArchitectureOverlaySession(sessionID: "s1", touches: [touch("Core/Package.swift", seq: 2, ago: 60_000)]),
    ], now: now)
    #expect(history.presence["s1"]?.node == coreNode && history.presence["s1"]?.live == false && history.badges[coreNode] == nil)
}

@Test func touchesOrderByTimeThenObservationThenKind() {
    let synthetic = touch("b", seq: 0, ago: 10, .changed), observed = touch("a", seq: 5, ago: 10, .search)
    #expect(observed.isNewer(than: synthetic) && !synthetic.isNewer(than: observed), "an observation of the same moment wins")
    #expect(touch("a", seq: 0, ago: 10, .edit).isNewer(than: synthetic), "then the kind")
    #expect(touch("z", seq: 1, ago: 9).isNewer(than: touch("a", seq: 9, ago: 10, .edit)), "time first")
    let x = touch("a", seq: 0, ago: 10, .changed), y = touch("b", seq: 0, ago: 10, .changed)
    #expect(x.isNewer(than: y) != y.isNewer(than: x), "a total order: path bytes break the last tie")
}

@Test func onlyRecentObservationsAreLive() {
    let now: Int64 = 1_800_000_000_000
    #expect(ArchitectureTouch.isLive(at: now, now: now) && ArchitectureTouch.isLive(at: now - 4_999, now: now))
    #expect(!ArchitectureTouch.isLive(at: now - 5_000, now: now), "history replayed at launch or a finished session's reads")
    #expect(!ArchitectureTouch.isLive(at: now + 60_000, now: now) && !ArchitectureTouch.isLive(at: 0, now: now))
}

@Test func requestedContextAnchorsTheSessionToItsSystem() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let core = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library })
    // A source group inside the package, by its legacy area key.
    let group = try #require(p.entities.first { entity in
        entity.kind == .sourceGroup && entity.legacyAreaKey != nil
            && entity.ownedPaths.contains { (try? ArchitectureText.decodePath($0, allowRoot: true)).map { $0.starts(with: Array("Core/".utf8)) } ?? false }
    })
    let project = "00000000-0000-4000-8000-000000000001"
    let areaID = try #require(group.legacyAreaKey).replacingOccurrences(of: "dir:", with: "dir:\(project):")
    let key = try #require(ArchitectureOverlaySession.areaKey(areaID, projectID: project))
    #expect(key == group.legacyAreaKey)
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership,
                                           sessions: [ArchitectureOverlaySession(sessionID: "s1", requestedAreaKeys: ["dir:unknown", key])], now: 0)
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    #expect(result.anchors["s1"] == coreNode && result.badges[coreNode]?.requestedBy == ["s1"])
    #expect(ArchitectureOverlay.build(overview, projection: projection, ownership: ownership,
                                      sessions: [ArchitectureOverlaySession(sessionID: "s2")], now: 0).anchors.isEmpty, "no context: the project")
    #expect(ArchitectureOverlaySession.path(fileID: Data("a/b.swift".utf8).base64EncodedString()) == Array("a/b.swift".utf8))
    #expect(ArchitectureOverlaySession.path(fileID: Data("../x".utf8).base64EncodedString()) == nil)
}

private func publication(_ name: String) throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

@Test func nestedPackagesReceiveTheirOwnFiles() throws {
    // excalidraw: `packages/element` sits under the `packages` folder group.
    let excalidraw = try publication("excalidraw.structure")
    let projection = ArchitectureProjection(excalidraw), ownership = ArchitectureOwnershipIndex(excalidraw)
    let element = try #require(excalidraw.entities.first { $0.adapter == "npm" && $0.name == "@excalidraw/element" })
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    let elementNode = try #require(overview.scene.cards.first { $0.entityID == element.id }?.nodeID)
    let elementPath = ArchitectureBytes.base64URL(Array("packages/element".utf8))
    let groups = excalidraw.entities.filter { $0.kind == .sourceGroup && $0.legacyAreaKey != nil }
    let area = try #require(groups.first { $0.ownedPaths == [elementPath] }?.legacyAreaKey)
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: [
        ArchitectureOverlaySession(sessionID: "s1", changedFiles: [raw("packages/element/src/bounds.ts")], requestedAreaKeys: [area]),
    ], now: 0)
    #expect(result.badges[elementNode]?.changedFiles == 1 && result.outside.changedFiles == 0, "the package card, not the header")
    #expect(result.anchors["s1"] == elementNode, "the package's folder anchors to the package")
    // Inside the package's focus the file is inside the view too.
    let focus = try laidOut(projection, ArchitectureSceneRequest(focus: element.id))
    let inFocus = ArchitectureOverlay.build(focus, projection: projection, ownership: ownership,
                                            sessions: [ArchitectureOverlaySession(sessionID: "s1", changedFiles: [raw("packages/element/src/bounds.ts")])], now: 0)
    #expect(inFocus.outside.changedFiles == 0)
    // Atlas: vendored packages inside other packages get their own files.
    let atlas = try publication("atlas.structure")
    let atlasProjection = ArchitectureProjection(atlas), atlasOwnership = ArchitectureOwnershipIndex(atlas)
    let atlasOverview = try laidOut(atlasProjection, ArchitectureSceneRequest())
    // The card (not a same-named binary or target) of a system.
    func card(_ adapter: String, _ name: String) throws -> String {
        try #require(atlasOverview.scene.cards.first { card in
            atlasProjection.entities[card.entityID].map { $0.adapter == adapter && $0.name == name } ?? false
        }?.nodeID)
    }
    let vendored = ArchitectureOverlay.build(atlasOverview, projection: atlasProjection, ownership: atlasOwnership, sessions: [
        ArchitectureOverlaySession(sessionID: "s1", changedFiles: [raw("Runtime/vendor/iso-code/src/adapters/x.rs"),
                                                                   raw("Terminal/vendor/SwiftTerm/Sources/SwiftTerm/Apple/x.swift")]),
    ], now: 0)
    let iso = try card("cargo", "iso-code"), swiftTerm = try card("swiftpm", "SwiftTerm")
    let runtime = try card("cargo", "atlas-runtime"), terminal = try card("swiftpm", "AtlasTerminal")
    #expect(vendored.badges[iso]?.changedFiles == 1)
    #expect(vendored.badges[swiftTerm]?.changedFiles == 1)
    #expect(vendored.badges[runtime] == nil && vendored.badges[terminal] == nil)
}

@Test func untrackedReviewFileIDsAreFiles() {
    let id = "untracked:" + Data("Core/Sources/AtlasCore/New.swift".utf8).base64EncodedString()
    #expect(ArchitectureOverlaySession.path(fileID: id) == Array("Core/Sources/AtlasCore/New.swift".utf8))
    #expect(ArchitectureOverlaySession.path(fileID: "untracked:" + Data("../x".utf8).base64EncodedString()) == nil)
}

// MARK: - Drawn homes (AM1)

private func fixture(_ name: String) throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

@Test func aRepositoryFileStandsOnTheRepositoryCardOnTheOverviewAndParksInsideASystem() throws {
    let p = try fixture("atlas.full")
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let overview = projection.scene(.initialOverview(p))
    var homes = ArchitectureDrawnHomes(overview, projection: projection, ownership: ownership)
    let repository = try #require(overview.cards.last)
    let app = try #require(overview.cards.first { $0.kind == .application && $0.title == "atlas" })
    let scripts = try #require(overview.cards.first { $0.kind == .sourceGroup && $0.title == "scripts" })
    #expect(repository.kind == .repository)
    // AM3: the app target owns the folder it compiles from. AM2: a loose folder
    // stands on its own card; docs and the root's files on the repository's card.
    // Before, all of them parked beside the project (AM1).
    #expect(homes.node(of: raw("Atlas/Views/WorkspaceCanvasView.swift")) == app.nodeID)
    #expect(homes.node(of: raw("scripts/verify.sh")) == scripts.nodeID)
    for path in ["docs/WORKTABLE.md", "AGENTS.md", "atlas.xcodeproj/project.pbxproj", ".github/workflows/ci.yml"] {
        #expect(homes.node(of: raw(path)) == repository.nodeID, "\(path) stands on the repository's card")
    }
    #expect(homes.node(of: raw("Core/Sources/AtlasCore/ArchitectureMap.swift")) != repository.nodeID)
    // The overlay places agents by the same rule.
    let sessions = [ArchitectureOverlaySession(sessionID: "s1", touches: [touch("docs/WORKTABLE.md", seq: 1, ago: 10, .edit)]),
                    ArchitectureOverlaySession(sessionID: "s2", touches: [touch("Runtime/src/main.rs", seq: 2, ago: 10, .edit)])]
    let laid = ArchitectureLaidOutScene(scene: overview, geometry: try NativeSceneLayout.layout(overview.input))
    let overlay = ArchitectureOverlay.build(laid, projection: projection, ownership: ownership, sessions: sessions, now: now)
    #expect(overlay.presence["s1"]?.node == repository.nodeID)
    #expect(overlay.presence["s2"]?.node == homes.node(of: raw("Runtime/src/main.rs")))
    // Inside a system the repository isn't drawn: the docs file is truly outside the view.
    let core = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library })
    var inside = ArchitectureDrawnHomes(projection.scene(ArchitectureSceneRequest(focus: core.id)), projection: projection, ownership: ownership)
    #expect(inside.node(of: raw("docs/WORKTABLE.md")) == nil)
    // Inside the repository, it stands on its folder's card.
    let repositoryScene = projection.scene(ArchitectureSceneRequest(focus: repository.entityID))
    var inRepository = ArchitectureDrawnHomes(repositoryScene, projection: projection, ownership: ownership)
    let docs = try #require(repositoryScene.cards.first { $0.title == "docs" })
    #expect(inRepository.node(of: raw("docs/WORKTABLE.md")) == docs.nodeID)
    // MR1: the packages aren't drawn inside the repository (they are the cards beside
    // it), so a Core file parks beside the project there, as inside any other system.
    #expect(!repositoryScene.cards.contains { $0.entityID == core.id })
    #expect(inRepository.node(of: raw("Core/Sources/AtlasCore/ArchitectureMap.swift")) == nil)
}

@Test func everyOwnerHasADrawnHomeWhereSystemsCoverTheRepository() throws {
    for name in ["ripgrep.structure", "solo-python.full", "taxonomy.structure"] {
        let p = try fixture(name)
        let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
        var homes = ArchitectureDrawnHomes(projection.scene(.initialOverview(p)), projection: projection, ownership: ownership)
        // Each owned path resolves to the entity that owns files through it, so this
        // covers every owner a file can have.
        for entity in p.entities {
            for path in entity.ownedPaths {
                let decoded = try ArchitectureText.decodePath(path, allowRoot: true)
                #expect(homes.node(of: decoded) != nil, "\(name): \(String(decoding: decoded, as: UTF8.self)) has a drawn home")
            }
        }
    }
}

@Test func aFolderWhosePackageIsOutsideTheContextStandsOnTheRepositoryCard() throws {
    // FastAPI's Compose context: the frontend's npm package is in another context, so
    // its folder sits on the repository's card, and so do its files.
    let p = try fixture("fastapi-compose.full")
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let context = try #require(p.contexts.first { $0.isDefault }).id
    let scene = projection.scene(ArchitectureSceneRequest(contextID: context))
    let repository = try #require(scene.cards.last)
    #expect(repository.kind == .repository && (repository.previews.map(\.name) + repository.hidden.compactMap { projection.entities[$0]?.name }).contains("frontend"))
    var homes = ArchitectureDrawnHomes(scene, projection: projection, ownership: ownership)
    #expect(homes.node(of: raw("frontend/src/main.tsx")) == repository.nodeID)
    #expect(homes.node(of: raw("scripts/test.sh")) == scene.cards.first { $0.title == "scripts" }?.nodeID)
}

@Test func aWorkspaceWriteMovesAndLightsTheAgentLikeAHookEdit() throws {
    // AM5: a terminal task (no integration) whose shell wrote a file.
    let p = try fixture("atlas.full")
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let task = try JSONValue.object(["id": .string("s1"), "project_id": .string("p"), "title": .string("Gemini"), "provider": .string("Gemini CLI"),
        "integration": .null, "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture"),
        "branch": .string("atlas/s1"), "state": .string("running"), "created_at": .number(1), "attention": .bool(false)]).decode(SessionRecord.self)
    let file = Data("Runtime/src/main.rs".utf8).base64EncodedString()
    let write = try JSONValue.object(["seq": .number(7), "session_id": .string("s1"), "project_id": .string("p"), "at": .number(Double(now - 100)),
        "source": .string("workspace_watch"), "kind": .string("edit"), "value": .string("write"), "file_id": .string(file)]).decode(ActivityObservation.self)
    let gitState = try JSONValue.object(["seq": .number(6), "session_id": .string("s1"), "project_id": .string("p"), "at": .number(Double(now - 200)),
        "source": .string("git_status"), "kind": .string("file_state"), "value": .string("??"), "file_id": .string(file)]).decode(ActivityObservation.self)
    let observed = ArchitectureOverlaySession.observedFiles([gitState, write], of: task)
    #expect(observed.edited == [raw("Runtime/src/main.rs")] && observed.touches.count == 1, "a Git file state is no touch")
    let overview = projection.scene(.initialOverview(p))
    let laid = ArchitectureLaidOutScene(scene: overview, geometry: try NativeSceneLayout.layout(overview.input))
    let session = ArchitectureOverlaySession(sessionID: "s1", editedFiles: observed.edited, touches: observed.touches)
    let overlay = ArchitectureOverlay.build(laid, projection: projection, ownership: ownership, sessions: [session], now: now)
    var homes = ArchitectureDrawnHomes(overview, projection: projection, ownership: ownership)
    let home = homes.node(of: raw("Runtime/src/main.rs"))
    let node = try #require(home)
    #expect(overlay.presence["s1"]?.node == node && overlay.presence["s1"]?.live == true && overlay.presence["s1"]?.touch.kind == .edit)
    #expect(overlay.badges[node]?.editedFiles == 1 && overlay.badges[node]?.lastTouchBy == "s1")
    // Another session's record never moves this agent.
    let foreign = try JSONValue.object(["seq": .number(8), "session_id": .string("s2"), "project_id": .string("p"), "at": .number(Double(now)),
        "source": .string("workspace_watch"), "kind": .string("edit"), "value": .string("write"), "file_id": .string(file)]).decode(ActivityObservation.self)
    #expect(ArchitectureOverlaySession.observedFiles([foreign], of: task).touches.isEmpty)
}

@Test func aWatcherEchoOfAHookEditNeverPullsTheAgentBack() throws {
    let task = try JSONValue.object(["id": .string("s1"), "project_id": .string("p"), "title": .string("Claude"), "provider": .string("Claude Code"),
        "integration": .string("claude_hooks"), "program": .string("/bin/claude"), "args": .array([]), "workspace": .string("/fixture"),
        "branch": .string("atlas/s1"), "state": .string("running"), "created_at": .number(1), "attention": .bool(false)]).decode(SessionRecord.self)
    func event(_ seq: Int, _ at: Int64, _ source: String, _ kind: String, _ file: String) throws -> ActivityObservation {
        try JSONValue.object(["seq": .number(Double(seq)), "session_id": .string("s1"), "project_id": .string("p"), "at": .number(Double(at)),
            "source": .string(source), "kind": .string(kind), "value": .string(source == "workspace_watch" ? "write" : "Write"),
            "file_id": .string(Data(file.utf8).base64EncodedString())]).decode(ActivityObservation.self)
    }
    // Edit a.swift, read b.swift; the watcher reports a.swift 300 ms after the edit.
    let echoed = ArchitectureOverlaySession.observedFiles([
        try event(1, 1_000, "claude_hooks", "edit", "a.swift"), try event(2, 1_100, "claude_hooks", "read", "b.swift"),
        try event(3, 1_300, "workspace_watch", "edit", "a.swift"), try event(4, 1_300, "workspace_watch", "edit", "c.swift")], of: task)
    #expect(echoed.edited == [raw("a.swift"), raw("c.swift")], "the echo isn't a second edit; another file's write counts")
    #expect(echoed.touches.map(\.path) == [raw("a.swift"), raw("b.swift"), raw("c.swift")])
    // Later than the window, a write of the same file is a new edit (a formatter, a script).
    let later = ArchitectureOverlaySession.observedFiles([
        try event(1, 1_000, "claude_hooks", "edit", "a.swift"),
        try event(2, 1_000 + ArchitectureOverlaySession.hookEchoWindow + 1, "workspace_watch", "edit", "a.swift")], of: task)
    #expect(later.touches.count == 2 && later.edited.count == 2)
}

@Test func anAgentStandsOnTheRuntimesLastTouchOnceItsRecordsAreGone() throws {
    // AG-R2: another task's flood pushed this one's records out of the app's 512.
    let p = try fixture("atlas.full")
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let task = try JSONValue.object(["id": .string("s1"), "project_id": .string("p"), "title": .string("Claude"), "provider": .string("Claude Code"),
        "integration": .string("claude_hooks"), "program": .string("/bin/claude"), "args": .array([]), "workspace": .string("/fixture"),
        "branch": .string("atlas/s1"), "state": .string("running"), "created_at": .number(1), "attention": .bool(false)]).decode(SessionRecord.self)
    let kept = ArchitectureTouch(path: raw("Runtime/src/main.rs"), seq: 9, at: now - 60_000, kind: .read)
    let observed = ArchitectureOverlaySession.observedFiles([], of: task, lastTouch: kept)
    #expect(observed.touches == [kept] && observed.read == [kept.path] && observed.edited.isEmpty)
    let overview = projection.scene(.initialOverview(p))
    let laid = ArchitectureLaidOutScene(scene: overview, geometry: try NativeSceneLayout.layout(overview.input))
    let session = ArchitectureOverlaySession(sessionID: "s1", readFiles: observed.read, touches: observed.touches)
    let overlay = ArchitectureOverlay.build(laid, projection: projection, ownership: ownership, sessions: [session], now: now)
    var homes = ArchitectureDrawnHomes(overview, projection: projection, ownership: ownership)
    let home = homes.node(of: kept.path)
    let node = try #require(home)
    #expect(overlay.presence["s1"]?.node == node && overlay.presence["s1"]?.live == false, "placed, not glowing")
    // While the record is still retained, the runtime's touch is the same one, not a second.
    let record = try JSONValue.object(["seq": .number(9), "session_id": .string("s1"), "project_id": .string("p"), "at": .number(Double(kept.at)),
        "source": .string("claude_hooks"), "kind": .string("read"), "value": .string("Read"),
        "file_id": .string(Data("Runtime/src/main.rs".utf8).base64EncodedString())]).decode(ActivityObservation.self)
    let both = ArchitectureOverlaySession.observedFiles([record], of: task, lastTouch: kept)
    #expect(both.touches == [kept] && both.read == [kept.path])
    // A newer retained record (the snapshot lagging the feed) still places the agent.
    let newerRecord = try JSONValue.object(["seq": .number(12), "session_id": .string("s1"), "project_id": .string("p"),
        "at": .number(Double(now)), "source": .string("claude_hooks"), "kind": .string("edit"), "value": .string("Edit"),
        "file_id": .string(Data("Runtime/src/server.rs".utf8).base64EncodedString())]).decode(ActivityObservation.self)
    let ahead = ArchitectureOverlaySession.observedFiles([newerRecord], of: task, lastTouch: kept)
    #expect(ahead.touches.count == 2 && ahead.edited == [raw("Runtime/src/server.rs")] && ahead.read == [kept.path])
    let moved = ArchitectureOverlay.build(laid, projection: projection, ownership: ownership,
        sessions: [ArchitectureOverlaySession(sessionID: "s1", readFiles: ahead.read, editedFiles: ahead.edited, touches: ahead.touches)],
        now: now)
    #expect(moved.presence["s1"]?.touch.path == raw("Runtime/src/server.rs") && moved.presence["s1"]?.live == true)
}

@Test func anOverlayStaysTheSameForItsWholeValiditySpan() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    let file = raw("Core/Sources/AtlasCore/ArchitectureMap.swift")
    let sessions = [
        ArchitectureOverlaySession(sessionID: "s1", touches: [ArchitectureTouch(path: file, seq: 1, at: 10_000, kind: .edit)]),
        ArchitectureOverlaySession(sessionID: "s2", touches: [ArchitectureTouch(path: raw("Runtime/src/server.rs"), seq: 2, at: 12_000, kind: .read)]),
    ]
    let now: Int64 = 14_000
    let span = ArchitectureOverlay.validity(sessions: sessions, now: now)
    // s1's touch stops being live at 15,000, s2's at 17,000; s2 became live at 7,000.
    #expect(span == 7_000..<15_000)
    let built = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions, now: now)
    for t in [span.lowerBound, 9_999, 14_999] {
        #expect(ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions, now: t) == built, "\(t)")
    }
    #expect(ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions, now: span.upperBound) != built,
            "s1's touch expires at the span's end")
    #expect(ArchitectureOverlay.validity(sessions: [ArchitectureOverlaySession(sessionID: "idle")], now: now) == Int64.min..<Int64.max)
    // A corrupt time at Int64's ends saturates instead of trapping.
    let corrupt = [ArchitectureOverlaySession(sessionID: "s3", touches: [ArchitectureTouch(path: file, seq: 3, at: .max, kind: .read),
                                                                          ArchitectureTouch(path: file, seq: 4, at: .min, kind: .read)])]
    #expect(ArchitectureOverlay.validity(sessions: corrupt, now: now).contains(now))
}

/// UI9: drawn homes kept across rebuilds of one scene give the overlay a fresh build
/// gives, as the sessions' files and touches change.
@Test func keptHomesBuildTheSameOverlayAsFreshOnes() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    var homes = ArchitectureDrawnHomes(overview.scene, projection: projection, ownership: ownership)
    let files = p.entities.flatMap(\.ownedPaths).prefix(200).flatMap { [raw($0), raw($0 + "/File.swift")] }
        + [raw("Core/Sources/AtlasCore/ArchitectureMap.swift"), raw("docs/WORKTABLE.md"), raw("not/in/the/repository.swift"), raw("")]
    #expect(files.count > 50)
    for round in 0..<6 {
        let sessions = (0..<4).map { s in
            ArchitectureOverlaySession(sessionID: "s\(s)",
                                       changedFiles: Array(files.dropFirst((round * 37 + s * 11) % files.count).prefix(60)),
                                       readFiles: Array(files.dropFirst((round * 13 + s * 5) % files.count).prefix(20)),
                                       touches: [ArchitectureTouch(path: files[(round * 7 + s) % files.count], seq: Int64(s), at: Int64(round * 1000 + s), kind: .edit)])
        }
        let kept = ArchitectureOverlay.build(overview, projection: projection, homes: &homes, sessions: sessions, now: Int64(round * 1000 + 2))
        let fresh = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions, now: Int64(round * 1000 + 2))
        #expect(kept == fresh && !kept.badges.isEmpty, "round \(round)")
    }
}
