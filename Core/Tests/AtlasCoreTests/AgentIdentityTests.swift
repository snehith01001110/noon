import Foundation
import Testing
@testable import AtlasCore

@Test func newAgentsTakeTheLowestFreeSlotInCreationOrder() {
    var roster = AgentRoster()
    let first = roster.reconcile(held: [("b", 20), ("a", 10), ("c", 20)])
    #expect(first && roster["a"]?.slot == 1 && roster["b"]?.slot == 2 && roster["c"]?.slot == 3, "creation order, then ID")
    #expect(roster["b"]?.displayName == "Agent 2")
    let unchanged = roster.reconcile(held: [("c", 20), ("a", 10), ("b", 20)])
    #expect(!unchanged, "the same tasks in another order change nothing")
    // Removing Agent 1 frees its slot for the next task; the others keep theirs.
    roster.reconcile(held: [("b", 20), ("c", 20), ("d", 30), ("e", 40)])
    #expect(roster["a"] == nil && roster["b"]?.slot == 2 && roster["c"]?.slot == 3)
    #expect(roster["d"]?.slot == 1 && roster["e"]?.slot == 4)
}

@Test func renamingKeepsTheSlotAndCleansTheName() {
    var roster = AgentRoster()
    roster.reconcile(held: [("a", 1)])
    let renamed = roster.rename(sessionID: "a", to: "  Frontend\n refactor\t")
    #expect(renamed && roster["a"]?.displayName == "Frontend refactor" && roster["a"]?.slot == 1)
    let same = roster.rename(sessionID: "a", to: "Frontend refactor")
    #expect(!same)
    roster.rename(sessionID: "a", to: String(repeating: "x", count: 60))
    #expect(roster["a"]?.name?.count == AgentRoster.maximumNameLength)
    roster.rename(sessionID: "a", to: "   ")
    #expect(roster["a"]?.name == nil && roster["a"]?.displayName == "Agent 1", "empty restores the default")
    roster.rename(sessionID: "a", to: "Agent 1")
    #expect(roster["a"]?.name == nil, "typing the default is the default")
    let unknown = roster.rename(sessionID: "missing", to: "x")
    #expect(!unknown)
    #expect(AgentRoster.cleanedName("a\u{0}b\u{7}c") == "a b c")
    for raw in ["a\u{2028}\u{301}", "x\u{2029}\u{FE0F}y", "e" + String(repeating: "\u{301}", count: 400)] {
        let once = AgentRoster.cleanedName(raw)
        #expect(once.map { AgentRoster.cleanedName($0) == $0 } ?? true, "cleaning is idempotent")
        #expect((once?.utf8.count ?? 0) <= AgentRoster.maximumNameBytes)
    }
}

@Test func aSavedNameIsCleanedOnLoad() throws {
    let directory = try identityDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = AgentIdentityStorage(dataDirectory: directory)
    try Data(#"{"schemaVersion":1,"agents":[{"sessionID":"a","slot":3,"name":" padded "}]}"#.utf8).write(to: storage.fileURL)
    let roster = try storage.load()
    #expect(roster["a"]?.slot == 3 && roster["a"]?.name == "padded", "the agents keep their numbers")
}

private func identityDirectory() throws -> URL {
    let directory = atlasFixtureDirectory.appendingPathComponent("atlas-agents-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func identitiesRoundTripPrivately() throws {
    let directory = try identityDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = AgentIdentityStorage(dataDirectory: directory)
    #expect(try storage.load() == AgentRoster(), "no file yet")
    var roster = AgentRoster()
    roster.reconcile(held: [("a", 1), ("b", 2)])
    roster.rename(sessionID: "b", to: "Codex docs")
    try storage.save(roster)
    #expect(try storage.load() == roster)
    let attributes = try FileManager.default.attributesOfItem(atPath: storage.fileURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func anUnreadableFileIsSetAside() throws {
    let directory = try identityDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = AgentIdentityStorage(dataDirectory: directory)
    let bad: [String] = [
        "{malformed",
        #"{"schemaVersion":2,"agents":[]}"#,
        #"{"schemaVersion":1,"agents":[{"sessionID":"a","slot":1},{"sessionID":"b","slot":1}]}"#,
        #"{"schemaVersion":1,"agents":[{"sessionID":"a","slot":1},{"sessionID":"a","slot":2}]}"#,
        #"{"schemaVersion":1,"agents":[{"sessionID":"a","slot":0}]}"#,
        #"{"schemaVersion":1,"agents":[{"sessionID":"","slot":1}]}"#,
    ]
    for text in bad {
        try Data(text.utf8).write(to: storage.fileURL)
        #expect(throws: AgentIdentityStorageError.self) { try storage.load() }
    }
    try Data(repeating: 32, count: AgentIdentityStorage.byteLimit + 1).write(to: storage.fileURL)
    #expect(throws: AgentIdentityStorageError.self) { try storage.load() }
    try storage.setAside()
    #expect(!FileManager.default.fileExists(atPath: storage.fileURL.path))
    #expect(try Data(contentsOf: storage.setAsideURL).count == AgentIdentityStorage.byteLimit + 1, "the old bytes are kept")
    #expect(try storage.load() == AgentRoster())
    // A second bad file replaces the first one set aside.
    try Data("{".utf8).write(to: storage.fileURL)
    try storage.setAside()
    #expect(try Data(contentsOf: storage.setAsideURL) == Data("{".utf8))
}

/// UI3: no agent's colour reads as selected or waiting (amber), amber under the
/// pointer (ember) or failed (red), and the six stay apart from each other.
@Test func agentColoursKeepAwayFromTheThemesMeanings() {
    func distance(_ a: Double, _ b: Double) -> Double { min(abs(a - b), 1 - abs(a - b)) }
    let meanings: [(String, UInt32)] = [("amber", 0xd8a657), ("ember", 0xe78a4e), ("red", 0xea6962)]
    let hues = AgentPalette.colors.map(AgentPalette.hue)
    for (slot, hue) in hues.enumerated() {
        for (name, colour) in meanings {
            #expect(distance(hue, AgentPalette.hue(colour)) >= 0.04, "Agent \(slot + 1) is too near \(name)")
        }
    }
    #expect(Set(AgentPalette.colors).count == 6)
    #expect(abs(AgentPalette.hue(0xff0000)) < 0.001 && abs(AgentPalette.hue(0x00ff00) - 1.0 / 3) < 0.001)
}
