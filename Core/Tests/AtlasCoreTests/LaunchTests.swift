import Foundation
import Testing
@testable import AtlasCore

// SP6: the agent check made before the login shell was read, and the launch reads.

private func tools(_ pending: Bool?) throws -> ToolsStatus {
    let field = pending.map { #","login_environment_pending":\#($0)"# } ?? ""
    return try JSONDecoder().decode(ToolsStatus.self, from: Data(#"{"git":{"available":true},"providers":[]\#(field)}"#.utf8))
}

@Test func aPendingCheckIsAskedAgainOnceWhenTheLoginEnvironmentIsReady() throws {
    var recheck = ToolsRecheck()
    #expect(recheck.searching, "nothing has answered yet")
    let asked1 = recheck.shouldRecheck(loginEnvironmentReady: true)
    #expect(!asked1, "no reply to recheck")
    recheck.checked(try tools(true))
    #expect(recheck.searching)
    #expect(recheck.isDue(loginEnvironmentReady: true) && !recheck.isDue(loginEnvironmentReady: false))
    let asked2 = recheck.shouldRecheck(loginEnvironmentReady: nil)
    #expect(!asked2)
    let asked3 = recheck.shouldRecheck(loginEnvironmentReady: false)
    #expect(!asked3)
    let asked4 = recheck.shouldRecheck(loginEnvironmentReady: true)
    #expect(asked4)
    let asked5 = recheck.shouldRecheck(loginEnvironmentReady: true)
    #expect(!asked5, "once, while the recheck is out")
    recheck.checked(try tools(false))
    #expect(!recheck.searching)
    let asked6 = recheck.shouldRecheck(loginEnvironmentReady: true)
    #expect(!asked6, "a complete reply is final")
}

@Test func aFailedRecheckIsAskedAgainAtMostThreeTimes() throws {
    var recheck = ToolsRecheck()
    recheck.checked(try tools(true))
    for _ in 0..<2 {
        let asked7 = recheck.shouldRecheck(loginEnvironmentReady: true)
        #expect(asked7)
        recheck.failed()
        #expect(recheck.searching)
    }
    let asked8 = recheck.shouldRecheck(loginEnvironmentReady: true)
    #expect(asked8)
    recheck.failed()
    let asked9 = recheck.shouldRecheck(loginEnvironmentReady: true)
    #expect(!recheck.searching && !asked9, "Rescan asks after that")
}

@Test func runtimesBeforeTheFlagNeverRecheck() throws {
    var recheck = ToolsRecheck()
    recheck.checked(try tools(nil))
    let asked10 = recheck.shouldRecheck(loginEnvironmentReady: true)
    #expect(!recheck.searching && !asked10)
    var older = ToolsRecheck()
    older.checked(nil) // `providers` only
    #expect(!older.searching)
    var failed = ToolsRecheck()
    failed.failed() // the first check didn't answer: nothing is being looked for
    #expect(!failed.searching)
}

@Test func theSnapshotCarriesTheLoginEnvironmentFlag() throws {
    let decode = { (extra: String) in
        try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]\#(extra)}"#.utf8))
    }
    #expect(try decode(#","login_environment_ready":true"#).loginEnvironmentReady == true)
    #expect(try decode(#","login_environment_ready":false"#).loginEnvironmentReady == false)
    #expect(try decode("").loginEnvironmentReady == nil)
    #expect(try decode(#","login_environment_ready":"x""#).loginEnvironmentReady == nil, "never the snapshot's failure")
}

@Test func anAgentNotFoundWhileSearchingIsStillBeingLookedFor() {
    let searching = AgentLaunch.choices(providers: [], git: nil, searching: true)
    #expect(searching.allSatisfy { !$0.available && $0.problem!.contains("still looking") })
    let settled = AgentLaunch.choices(providers: [], git: nil)
    #expect(settled.allSatisfy { $0.problem!.contains("wasn’t found") })
}

@Test func launchReadsKeepEachFilesError() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent("launch-reads-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fresh = LaunchReads(dataDirectory: directory)
    #expect((try? fresh.layout.get()) == WorkspaceLayoutPreferences())
    #expect(!fresh.presentationExists)
    #expect((try? fresh.workbench.get()) == WorkbenchState())
    #expect((try? fresh.agents.get()) == AgentRoster())
    try Data("not json".utf8).write(to: WorkspaceLayoutStorage(dataDirectory: directory).fileURL)
    let broken = await LaunchReads.read(dataDirectory: directory)
    #expect((try? broken.layout.get()) == nil, "an unreadable layout is reported, not reset")
    #expect((try? broken.agents.get()) == AgentRoster(), "the other files still load")
}
