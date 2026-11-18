import Foundation
import Testing
@testable import AtlasCore

private func notificationSession(_ state: String = "running", agent: String? = nil,
                                 id: String = "a", exit: Int? = nil, archived: Bool = false,
                                 resumes: Int = 0, attention: Bool = true, error: String? = nil) throws -> SessionRecord {
    var json: [String: Any] = ["id": id, "project_id": "p", "title": "private instructions",
        "provider": "Codex", "program": "codex", "args": [], "workspace": "/fixture",
        "branch": "atlas/a", "state": state, "created_at": 0, "attention": attention,
        "archived": archived, "resumes": resumes]
    json["agent_state"] = agent
    json["exit_code"] = exit
    json["error"] = error
    return try JSONDecoder().decode(SessionRecord.self, from: JSONSerialization.data(withJSONObject: json))
}

@Test func notificationBaselineIsSilentIncludingOldFailuresAndAttention() throws {
    var ledger = AgentNotificationLedger()
    let sessions = try [notificationSession(agent: "input"), notificationSession("failed", id: "b"),
                        notificationSession("exited", id: "c", exit: 0)]
    #expect(ledger.observe(sessions).isEmpty)
    #expect(ledger.observe(sessions).isEmpty)
    // A new failure that happens entirely between polls must still notify.
    #expect(try ledger.observe(sessions + [notificationSession("failed", id: "d")]).map(\.kind) == [.error])
}

@Test func notificationsRearmAndDoNotDependOnAttentionAcknowledgement() throws {
    var ledger = AgentNotificationLedger()
    _ = try ledger.observe([notificationSession(agent: "working")])
    for kind in ["approval", "input", "error", "review"] {
        let session = try notificationSession(agent: kind, attention: false)
        #expect(ledger.observe([session]).count == 1)
        #expect(ledger.observe([session]).isEmpty)
    }
    _ = try ledger.observe([notificationSession(agent: "background")])
    #expect(try ledger.observe([notificationSession(agent: "review")]).map(\.kind) == [.completed])
    #expect(try ledger.observe([notificationSession("exited", exit: 0)]).isEmpty)
}

@Test func notificationStopAndBackgroundAreSilentAndNonzeroExitIsError() throws {
    var ledger = AgentNotificationLedger()
    _ = ledger.observe([])
    for state in ["preparing", "running", "stopping", "stopped"] {
        #expect(try ledger.observe([notificationSession(state, agent: "background")]).isEmpty)
    }
    #expect(try ledger.observe([notificationSession("exited", exit: 1)]).map(\.kind) == [.error])
    _ = try ledger.observe([notificationSession("running")])
    #expect(try ledger.observe([notificationSession("interrupted")]).map(\.kind) == [.error])
}

@Test func notificationsIgnoreArchivesAndTrackAgentsIndependently() throws {
    var ledger = AgentNotificationLedger()
    _ = ledger.observe([])
    #expect(try ledger.observe([notificationSession(agent: "review", archived: true)]).isEmpty)
    #expect(try ledger.observe([notificationSession(agent: "review")]).isEmpty)
    let both = try [notificationSession(agent: "input"), notificationSession(agent: "review", id: "b")]
    #expect(ledger.observe(both).map(\.kind) == [.input, .completed])
    #expect(ledger.observe(both.reversed()).isEmpty)
    #expect(ledger.observe([]).isEmpty)
}

@Test func notificationsDistinguishResumedAgentThatFinishesBetweenPolls() throws {
    var ledger = AgentNotificationLedger()
    _ = try ledger.observe([notificationSession("exited", exit: 0)])
    #expect(try ledger.observe([notificationSession("exited", exit: 0, resumes: 1)]).map(\.kind) == [.completed])
    #expect(try ledger.observe([notificationSession("exited", exit: 0, resumes: 1)]).isEmpty)
}

@Test func notificationPreparationStopUsesTheRuntimeCancellationRecord() throws {
    var ledger = AgentNotificationLedger()
    _ = try ledger.observe([notificationSession("preparing")])
    let cancelled = try notificationSession("interrupted", error:
        "Workspace preparation cancelled; any checkout it made is kept.")
    #expect(ledger.observe([cancelled]).isEmpty)
    #expect(ledger.current.isEmpty)
    #expect(ledger.observe([cancelled]).isEmpty)
    _ = try ledger.observe([notificationSession("preparing", resumes: 1)])
    #expect(try ledger.observe([notificationSession("interrupted", resumes: 1, error: "Supervisor lost")]).map(\.kind) == [.error])
}

@Test func notificationRuntimeErrorsOverrideUnchangedProviderStateWithoutMaskingLaterTurns() throws {
    var ledger = AgentNotificationLedger()
    _ = try ledger.observe([notificationSession(agent: "review")])
    let error = "Terminal input queue is full; input was not delivered"
    let failed = try notificationSession(agent: "review", error: error)
    #expect(ledger.observe([failed]).map(\.kind) == [.error])
    #expect(ledger.current["a"] == .error)
    #expect(ledger.observe([failed]).isEmpty)
    #expect(ledger.current["a"] == .error)
    // The runtime keeps the old error across provider-state changes.
    #expect(try ledger.observe([notificationSession(agent: "working", error: error)]).isEmpty)
    #expect(ledger.current.isEmpty)
    #expect(try ledger.observe([failed]).map(\.kind) == [.completed])
    #expect(try ledger.observe([notificationSession(agent: "review", error: "PTY resize failed")]).map(\.kind) == [.error])
}

/// PL16: a runtime from before the wording change (an older SSH helper) still sends the
/// old cancellation text; a stop during preparation stays silent either way.
@Test func notificationPreparationStopIsSilentWithTheOlderRuntimesText() throws {
    var ledger = AgentNotificationLedger()
    _ = try ledger.observe([notificationSession("preparing")])
    let cancelled = try notificationSession("interrupted", error:
        "Workspace preparation cancelled; any created checkout is retained.")  // user-text: internal
    #expect(try ledger.observe([cancelled]).isEmpty)
}

// NT2: a banner is who and what, then the task's name and project on one short line.
@Test func notificationTextIsWhoAndWhatThenTheTaskAndProject() {
    let long = "Refactor the onboarding flow so that new users who sign up via Google are routed through the workspace picker"
    let approval = AgentNotificationText.make(kind: .approval, agent: "Agent 2", project: "noon-website", taskName: long)
    #expect(approval.title == "Agent 2 needs approval")
    #expect(approval.body == "Refactor the onboarding flow so that new users who sign up… — noon-website")
    #expect(approval.body.count <= AgentNotificationText.taskNameCharacters + " — noon-website".count)
    #expect(AgentNotificationText.make(kind: .completed, agent: "Backend fixer", project: "atlas", taskName: "Fix login redirect")
            == ("Backend fixer finished", "Fix login redirect — atlas"))
    #expect(AgentNotificationText.make(kind: .input, agent: "Agent 1", project: "atlas", taskName: nil).body == "atlas")
    // Titles off and no project: the title says it all.
    #expect(AgentNotificationText.make(kind: .error, agent: nil, project: nil, taskName: nil) == ("Agent hit an error", ""))
    #expect(AgentNotificationText.make(kind: .error, agent: " ", project: "", taskName: "  ") == ("Agent hit an error", ""))
    #expect(AgentNotificationText.make(kind: .input, agent: "Agent 3", project: nil, taskName: "Ship it").body == "Ship it")
}
