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
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions)
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    let badge = try #require(result.badges[coreNode])
    #expect(badge.changedFiles == 1 && badge.readFiles == 1 && badge.sessions == ["s1", "s2"] && badge.attention,
            "one distinct changed file from two sessions, on the package card")
    #expect(result.outside.changedFiles == 1 && result.outside.sessions == ["s1"], "a docs change counts on the project")
    // The same change shows on the component inside the package's focus scene.
    let focus = try laidOut(projection, ArchitectureSceneRequest(focus: core.id))
    let inFocus = ArchitectureOverlay.build(focus, projection: projection, ownership: ownership, sessions: sessions)
    let componentNode = try #require(focus.scene.cards.first { $0.entityID == component.id }?.nodeID)
    #expect(inFocus.badges[componentNode]?.changedFiles == 1)
    // Order of sessions never changes the result.
    #expect(ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions.reversed()) == result)
}

@Test func theNewestObservedFileActivityIsKeptPerDrawnSystem() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let core = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library })
    let overview = try laidOut(projection, ArchitectureSceneRequest())
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    let sessions = [
        // A search only: no count, but still the newest activity on the card.
        ArchitectureOverlaySession(sessionID: "s1", touches: [ArchitectureTouch(path: raw("Core/Package.swift"), seq: 7),
                                                              ArchitectureTouch(path: raw("docs/WORKTABLE.md"), seq: 9)]),
        ArchitectureOverlaySession(sessionID: "s2", readFiles: [raw("Core/Sources/AtlasCore/ArchitectureMap.swift")],
                                   touches: [ArchitectureTouch(path: raw("Core/Sources/AtlasCore/ArchitectureMap.swift"), seq: 4)]),
    ]
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: sessions)
    let badge = try #require(result.badges[coreNode])
    #expect(badge.lastTouch == 7 && badge.readFiles == 1, "the newest of both sessions' files under the package")
    #expect(result.outside.lastTouch == nil, "the project header never highlights")
    let searchOnly = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: [sessions[0]])
    #expect(searchOnly.badges[coreNode]?.lastTouch == 7 && searchOnly.badges[coreNode]?.isEmpty == true)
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
                                           sessions: [ArchitectureOverlaySession(sessionID: "s1", requestedAreaKeys: ["dir:unknown", key])])
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    #expect(result.anchors["s1"] == coreNode && result.badges[coreNode]?.requestedBy == ["s1"])
    #expect(ArchitectureOverlay.build(overview, projection: projection, ownership: ownership,
                                      sessions: [ArchitectureOverlaySession(sessionID: "s2")]).anchors.isEmpty, "no context: the project")
    #expect(ArchitectureOverlaySession.path(fileID: Data("a/b.swift".utf8).base64EncodedString()) == Array("a/b.swift".utf8))
    #expect(ArchitectureOverlaySession.path(fileID: Data("../x".utf8).base64EncodedString()) == nil)
}

@Test func laneCardsFollowTheirAnchorsWithoutOverlapping() {
    let placed = ArchitectureAgentLane.place([("b", 10), ("a", 10), ("c", 1000), ("d", 50)], laneX: 900)
    let frames = ["a", "b", "d", "c"].compactMap { placed[$0] }
    #expect(frames.count == 4 && frames.allSatisfy { $0.minX == 900 })
    #expect(placed["a"]!.minY == 10, "the earliest anchor keeps its height")
    for (x, y) in zip(frames, frames.dropFirst()) { #expect(!x.intersects(y) && x.maxY <= y.minY) }
    #expect(placed["c"]!.minY == 1000, "a far anchor is not pushed")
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
    ])
    #expect(result.badges[elementNode]?.changedFiles == 1 && result.outside.changedFiles == 0, "the package card, not the header")
    #expect(result.anchors["s1"] == elementNode, "the package's folder anchors to the package")
    // Inside the package's focus the file is inside the view too.
    let focus = try laidOut(projection, ArchitectureSceneRequest(focus: element.id))
    let inFocus = ArchitectureOverlay.build(focus, projection: projection, ownership: ownership,
                                            sessions: [ArchitectureOverlaySession(sessionID: "s1", changedFiles: [raw("packages/element/src/bounds.ts")])])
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
    ])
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
