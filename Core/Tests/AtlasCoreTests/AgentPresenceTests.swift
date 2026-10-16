import Foundation
import Testing
@testable import AtlasCore

private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }

@Test func theFirstChangeSetIsTheStartingPoint() {
    var ledger = AgentChangeLedger()
    let seeded = ledger.observe(sessionID: "s1", fileIDs: [id("a.swift"), id("b.swift")], now: 10)
    #expect(!seeded, "reopening Atlas lights nothing")
    #expect(ledger.touch(sessionID: "s1") == nil)
    let reordered = ledger.observe(sessionID: "s1", fileIDs: [id("b.swift"), id("a.swift")], now: 20)
    #expect(!reordered, "the same set in another order")
    let added = ledger.observe(sessionID: "s1", fileIDs: [id("a.swift"), id("b.swift"), "untracked:" + id("New.swift")], now: 30)
    #expect(added)
    #expect(ledger.touch(sessionID: "s1") == ArchitectureTouch(path: Array("New.swift".utf8), seq: 0, at: 30, kind: .changed))
    // Several new files at once: one touch, the first by path bytes, whatever the order.
    var other = AgentChangeLedger()
    other.observe(sessionID: "s2", fileIDs: [], now: 0)
    other.observe(sessionID: "s2", fileIDs: [id("z.swift"), id("m.swift"), id("../escape")], now: 5)
    #expect(other.touch(sessionID: "s2")?.path == Array("m.swift".utf8), "an unsafe ID never becomes a path")
}

@Test func stagingANewFileIsNotANewChange() {
    var ledger = AgentChangeLedger()
    ledger.observe(sessionID: "s1", fileIDs: ["untracked:" + id("New.swift")], now: 0)
    let staged = ledger.observe(sessionID: "s1", fileIDs: [id("New.swift")], now: 10)
    #expect(!staged && ledger.touch(sessionID: "s1") == nil, "the same path under its tracked ID")
}

@Test func aRevertedFileCountsAgainWhenItReturns() {
    var ledger = AgentChangeLedger()
    ledger.observe(sessionID: "s1", fileIDs: [id("a.swift")], now: 0)
    ledger.observe(sessionID: "s1", fileIDs: [], now: 10)
    #expect(ledger.touch(sessionID: "s1") == nil, "a file leaving the set is no touch")
    let returned = ledger.observe(sessionID: "s1", fileIDs: [id("a.swift")], now: 20)
    #expect(returned)
    #expect(ledger.touch(sessionID: "s1")?.at == 20)
    ledger.retain(sessionIDs: [])
    #expect(ledger.touch(sessionID: "s1") == nil)
    let restarted = ledger.observe(sessionID: "s1", fileIDs: [id("b.swift")], now: 30)
    #expect(!restarted, "a forgotten session starts again")
}

private typealias Placement = ArchitectureTokenPlacement
private let card = GraphRect(origin: GraphPoint(x: 100, y: 200), size: GraphSize(width: 280, height: 140))

@Test func aLoneAgentGetsTheWholeStrip() {
    let result = Placement.place([.init(sessionID: "s1", slot: 1, host: "p|card", at: 5)],
                                 hosts: ["p|card": .init(rect: card, kind: .system)])
    let token = result.tokens["s1"]
    #expect(token?.form == .full && token?.rect.minX == 110 && token?.rect.maxX == 370)
    #expect(token?.rect.minY == 200 - Placement.rise && token!.rect.maxY < 200 + 10, "straddles the top edge, above the title row")
    #expect(result.overflow.isEmpty)
}

@Test func theNewestAgentLeadsAndOthersAreDiscs() throws {
    let hosts: [String: Placement.Host] = ["p|card": .init(rect: card, kind: .system)]
    let tokens: [Placement.Token] = [
        .init(sessionID: "s1", slot: 1, host: "p|card", at: 5),
        .init(sessionID: "s2", slot: 2, host: "p|card", at: 9),
        .init(sessionID: "s3", slot: 3, host: "p|card", at: nil),
    ]
    let result = Placement.place(tokens, hosts: hosts)
    #expect(result.tokens["s2"]?.form == .full, "the last to touch the system")
    let s1 = try #require(result.tokens["s1"]), s3 = try #require(result.tokens["s3"])
    #expect(s1.form == .disc && s3.form == .disc && s1.rect.minX < s3.rect.minX, "then by recency; a fallback comes last")
    #expect(s3.rect.maxX == 370, "discs end at the strip's right end")
    let all = result.tokens.values.map(\.rect)
    for (i, a) in all.enumerated() { for b in all.dropFirst(i + 1) { #expect(!a.intersects(b) || a.maxX == b.minX) } }
    #expect(Placement.place(tokens.reversed(), hosts: hosts) == result, "input order never matters")
}

@Test func aFullStripEndsInPlusN() throws {
    // A 160-wide port: 140 of strip, room for two discs beside an 84 lead.
    let port = GraphRect(origin: GraphPoint(x: 0, y: 0), size: GraphSize(width: 160, height: 40))
    let tokens = (1...6).map { Placement.Token(sessionID: "s\($0)", slot: $0, host: "p|port", at: Int64(100 - $0)) }
    let result = Placement.place(tokens, hosts: ["p|port": .init(rect: port, kind: .system)])
    #expect(result.tokens["s1"]?.form == .full && result.tokens["s2"]?.form == .disc)
    #expect(result.tokens.count == 2, "the lead and one disc")
    let overflow = try #require(result.overflow.first)
    #expect(overflow.hidden == ["s3", "s4", "s5", "s6"] && overflow.rect.maxX == 150)
    #expect(overflow.rect.minX > result.tokens["s2"]!.rect.maxX)
}

@Test func agentsOutsideTheViewStackBesideTheProject() {
    let parking = GraphRect(origin: GraphPoint(x: 900, y: 44), size: GraphSize(width: 0, height: 0))
    let result = Placement.place([
        .init(sessionID: "b", slot: 2, host: "p|parking", at: nil),
        .init(sessionID: "a", slot: 1, host: "p|parking", at: nil),
        .init(sessionID: "x", slot: 3, host: "p|unknown", at: 3),
    ], hosts: ["p|parking": .init(rect: parking, kind: .parking)])
    #expect(result.tokens["a"]?.rect.minY == 44 && result.tokens["b"]?.rect.minY == 44 + Placement.height + Placement.gap)
    #expect(result.tokens["a"]?.rect.size.width == Placement.parkingWidth && result.tokens["a"]?.form == .full)
    #expect(result.tokens["x"] == nil, "an unknown host places nothing")
}

private func atlasPublication() throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: "atlas.structure", withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

@Test func changesFromSeveralSessionsAreCountedAsOverlaps() throws {
    let p = try atlasPublication()
    let projection = ArchitectureProjection(p), ownership = ArchitectureOwnershipIndex(p)
    let scene = projection.scene(ArchitectureSceneRequest())
    let overview = ArchitectureLaidOutScene(scene: scene, geometry: try NativeSceneLayout.layout(scene.input))
    let core = try #require(p.entities.first { $0.adapter == "swiftpm" && $0.name == "AtlasCore" && $0.kind == .library })
    let coreNode = try #require(overview.scene.cards.first { $0.entityID == core.id }?.nodeID)
    let shared = Array("Core/Sources/AtlasCore/ArchitectureMap.swift".utf8)
    let result = ArchitectureOverlay.build(overview, projection: projection, ownership: ownership, sessions: [
        ArchitectureOverlaySession(sessionID: "s2", changedFiles: [shared, Array("Core/Package.swift".utf8)]),
        ArchitectureOverlaySession(sessionID: "s1", changedFiles: [shared], readFiles: [Array("Core/Package.swift".utf8)]),
        ArchitectureOverlaySession(sessionID: "s3", changedFiles: [Array("docs/WORKTABLE.md".utf8)]),
    ], now: 0)
    let badge = try #require(result.badges[coreNode])
    #expect(badge.changedFiles == 2 && badge.overlappingFiles == 1 && badge.overlapSessions == ["s1", "s2"],
            "a read of a file another session changed is no overlap")
    #expect(result.outside.overlappingFiles == 0)
}
