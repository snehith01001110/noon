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
