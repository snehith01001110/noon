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
    let result = Placement.place([.init(sessionID: "s1", slot: 1, host: "p|card")],
                                 hosts: ["p|card": .init(rect: card, kind: .system)])
    let token = result.tokens["s1"]
    #expect(token?.rect.minX == 110 && token?.rect.maxX == 370)
    #expect(token?.rect.minY == 200 - Placement.rise && token!.rect.maxY < 200 + 10, "straddles the top edge, above the title row")
    #expect(result.tokens.count == 1)
}

@Test func twoAgentsOnOneSystemBothKeepReadableTokens() throws {
    let hosts: [String: Placement.Host] = ["p|card": .init(rect: card, kind: .system)]
    let tokens: [Placement.Token] = [
        .init(sessionID: "s2", slot: 2, host: "p|card"),
        .init(sessionID: "s1", slot: 1, host: "p|card"),
    ]
    let result = Placement.place(tokens, hosts: hosts)
    #expect(result.tokens.count == 2, "neither agent becomes a number or an overflow count")
    let s1 = try #require(result.tokens["s1"]), s2 = try #require(result.tokens["s2"])
    #expect(s1.rect.size.width >= Placement.minimumWidth && s2.rect.size.width == s1.rect.size.width)
    #expect(s1.rect.minX == 110 && s2.rect.maxX == 370)
    #expect(s1.rect.minY == s2.rect.minY && s1.rect.maxX + Placement.gap == s2.rect.minX)
    #expect(s1.rect.maxY < card.minY + 10, "both stay above the title row")
    #expect(Placement.place(tokens.reversed(), hosts: hosts) == result, "input order never matters")
}

@Test func crowdedSystemsKeepOneRowOnTheirEdge() throws {
    // Narrow ports previously hid four of these agents behind +N; rows stacked above
    // them then covered the system above, edge labels or the project title.
    let port = GraphRect(origin: GraphPoint(x: 0, y: 0), size: GraphSize(width: 160, height: 40))
    let tokens = (1...6).map { Placement.Token(sessionID: "s\($0)", slot: $0, host: "p|port") }
    let result = Placement.place(tokens, hosts: ["p|port": .init(rect: port, kind: .system)])
    #expect(result.tokens.count == 6, "every task has a visible token and its own click target")
    for (index, token) in tokens.enumerated() {
        let placed = try #require(result.tokens[token.sessionID])
        #expect(placed.rect.minY == port.minY - Placement.rise, "one row, never higher")
        #expect(placed.rect.size.width >= Placement.minimumWidth)
        if index > 0 {
            let previous = try #require(result.tokens[tokens[index - 1].sessionID])
            #expect(previous.rect.maxX + Placement.gap == placed.rect.minX, "slot order, left to right")
        }
    }
    let first = try #require(result.tokens["s1"]), last = try #require(result.tokens["s6"])
    #expect(abs((first.rect.minX - port.minX) - (port.maxX - last.rect.maxX)) < 0.001, "an overfull row extends evenly")
    #expect(Placement.place(tokens.reversed(), hosts: ["p|port": .init(rect: port, kind: .system)]) == result)
}

@Test func tokensNeverRiseIntoTheGapAboveTheirSystem() {
    for width in [160.0, 220, 280] {
        let host = GraphRect(origin: GraphPoint(x: 0, y: 100), size: GraphSize(width: width, height: 60))
        for count in 1...8 {
            let tokens = (1...count).map { Placement.Token(sessionID: "s\($0)", slot: $0, host: "p|h") }
            let frames = Placement.place(tokens, hosts: ["p|h": .init(rect: host, kind: .system)]).tokens.values.map(\.rect)
            #expect(frames.count == count)
            for (index, rect) in frames.enumerated() {
                // Layers are 40 pt apart; the title row starts 10 pt inside the card.
                #expect(rect.minY >= host.minY - Placement.rise && rect.maxY < host.minY + 10)
                #expect(rect.size.width >= Placement.minimumWidth)
                for other in frames.dropFirst(index + 1) { #expect(!rect.intersects(other)) }
            }
            // Within the system's own width whenever the narrowest tokens fit.
            let fits = Double(count) * Placement.minimumWidth + Double(count - 1) * Placement.gap <= width - 2 * Placement.inset
            if fits { #expect(frames.allSatisfy { $0.minX >= host.minX && $0.maxX <= host.maxX }) }
        }
    }
    // Two agents on the smallest card still show their names.
    let small = GraphRect(origin: GraphPoint(x: 0, y: 0), size: GraphSize(width: 220, height: 60))
    let two = Placement.place([.init(sessionID: "a", slot: 1, host: "h"), .init(sessionID: "b", slot: 2, host: "h")],
                              hosts: ["h": .init(rect: small, kind: .system)])
    #expect(two.tokens.values.allSatisfy { $0.rect.size.width >= Placement.nameWidth })
}

@Test func equalSlotsHaveStableSeparateTargets() throws {
    let hosts: [String: Placement.Host] = ["p|card": .init(rect: card, kind: .system)]
    let tokens: [Placement.Token] = ["c", "b", "a"].map { .init(sessionID: $0, slot: 1, host: "p|card") }
    let result = Placement.place(tokens, hosts: hosts)
    let a = try #require(result.tokens["a"]), b = try #require(result.tokens["b"]), c = try #require(result.tokens["c"])
    #expect(a.rect.minX < b.rect.minX && b.rect.minX < c.rect.minX, "session ID breaks a slot tie")
    #expect(a.rect.minY == card.minY - Placement.rise && b.rect.minY == a.rect.minY && c.rect.minY == a.rect.minY)
    #expect(a.rect.minX == card.minX + Placement.inset && c.rect.maxX == card.maxX - Placement.inset)
    #expect(Placement.place(tokens.reversed(), hosts: hosts) == result)
    let frames = result.tokens.values.map(\.rect)
    for (index, rect) in frames.enumerated() {
        for other in frames.dropFirst(index + 1) { #expect(!rect.intersects(other)) }
    }
}

@Test func agentsOutsideTheViewStackBesideTheProject() {
    let parking = GraphRect(origin: GraphPoint(x: 900, y: 44), size: GraphSize(width: 0, height: 0))
    let result = Placement.place([
        .init(sessionID: "b", slot: 2, host: "p|parking"),
        .init(sessionID: "a", slot: 1, host: "p|parking"),
        .init(sessionID: "x", slot: 3, host: "p|unknown"),
    ], hosts: ["p|parking": .init(rect: parking, kind: .parking)])
    #expect(result.tokens["a"]?.rect.minY == 44 && result.tokens["b"]?.rect.minY == 44 + Placement.height + Placement.gap)
    #expect(result.tokens["a"]?.rect.size.width == Placement.parkingWidth)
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
    #expect(badge.overlapPaths == [shared], "the shared file is named")
    #expect(result.outside.overlappingFiles == 0 && result.outside.overlapPaths.isEmpty)
}

// AM5: a terminal task looks busy while its files change.

@Test func busyIsWorkingOrARunningUnobservedAgentWithALiveTouch() throws {
    func task(_ state: String, agentState: String?) throws -> SessionRecord {
        try JSONValue.object(["id": .string("s"), "project_id": .string("p"), "title": .string("Busy"), "provider": .string("Shell"),
            "integration": agentState == nil ? .null : .string("claude_hooks"), "program": .string("/bin/sh"), "args": .array([]),
            "workspace": .string("/fixture"), "branch": .string("atlas/s"), "state": .string(state), "created_at": .number(1),
            "attention": .bool(false), "agent_state": agentState.map(JSONValue.string) ?? .null]).decode(SessionRecord.self)
    }
    #expect(try task("running", agentState: nil).isBusy(liveTouch: true))
    #expect(try !task("running", agentState: nil).isBusy(liveTouch: false))
    #expect(try !task("running", agentState: "ready").isBusy(liveTouch: true), "a hooked task that finished never glows from a late write")
    #expect(try !task("running", agentState: "review").isBusy(liveTouch: true))
    #expect(try task("running", agentState: "working").isBusy(liveTouch: false), "hooks decide for observed agents")
    let background = try task("running", agentState: "background")
    #expect(background.isWorking && background.isBusy(liveTouch: false) && !background.awaitsUser,
            "a reply that left commands running (tests, a dev server) still looks busy")
    #expect(background.statusLabel == "Running in background")
    #expect(try task("running", agentState: "connecting").isBusy(liveTouch: true), "hooks that never reported (Codex not trusted): writes decide")
    #expect(try !task("running", agentState: "connecting").isBusy(liveTouch: false))
    #expect(try !task("stopped", agentState: nil).isBusy(liveTouch: true))
    #expect(try !task("exited", agentState: nil).isBusy(liveTouch: true))
}
