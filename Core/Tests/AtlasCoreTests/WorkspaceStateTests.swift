import Foundation
import Testing
@testable import AtlasCore

private func session(_ id: String, project: String, state: SessionState = .running, attention: Bool = false,
                     created: Int64 = 1, draft: String? = nil, agentState: String? = nil, archived: Bool = false) throws -> SessionRecord {
    let json: JSONValue = .object([
        "id": .string(id), "project_id": .string(project), "title": .string("Same task"), "provider": .string("Shell"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/" + id),
        "branch": .string("atlas/" + id), "state": .string(state.rawValue), "created_at": .number(Double(created)),
        "attention": .bool(attention), "draft_id": draft.map(JSONValue.string) ?? .null,
        "agent_state": agentState.map(JSONValue.string) ?? .null, "archived": .bool(archived)
    ])
    return try json.decode(SessionRecord.self)
}

@Test func projectTaskFilterUsesIdentityAndRetainsRemovedHistory() throws {
    let records = try [session("other-live", project: "b"), session("owned-live", project: "a"),
                       session("owned-removed", project: "a", state: .stopped, archived: true)]
    #expect(WorkspaceQueries.projectSessions("A", in: records).map(\.id) == ["owned-live", "owned-removed"])
    #expect(WorkspaceQueries.projectSessions(nil, in: records).map(\.id) == records.map(\.id))
    #expect(WorkspaceQueries.projectSessions("missing", in: records).isEmpty)
    #expect(records.first?.state == .running)
    #expect(records.last?.isArchived == true)
}

@Test func onlyRunningTasksBlockProjectRemoval() throws {
    let other = try session("other", project: "b")
    #expect(WorkspaceQueries.projectRemovalBlockReason("a", draftProjectIDs: ["A"], sessions: [other]) == nil)
    for state in [SessionState.preparing, .running, .stopping, .exited, .stopped, .failed, .interrupted] {
        for archived in [false, true] {
            let owned = try session("owned", project: "A", state: state, archived: archived)
            let reason = WorkspaceQueries.projectRemovalBlockReason("a", draftProjectIDs: ["a"], sessions: [owned, other])
            #expect((reason != nil) == state.isActive)
        }
    }
}

@Test func projectFocusDoesNotChangeGlobalSessionSelectionOrDock() throws {
    let sessions = try [session("a", project: "project-a"), session("b", project: "project-b")]
    var state = WorkspaceState()
    state.selection = .session("b")
    state.canvasScope = .project("project-a")
    state.reconcile(projectIDs: ["project-a", "project-b"], sessionIDs: ["a", "b"])
    #expect(state.selection == .session("b"))
    #expect(WorkspaceQueries.selectedSession(state.selection, in: sessions)?.projectID == "project-b")
    #expect(WorkspaceQueries.dockSessions(in: sessions).map(\.id) == ["a", "b"])
}

@Test func sameNamedAreasAndTasksHaveDistinctProjectIdentities() throws {
    let a = WorkspaceSelection.area(projectID: "a", areaID: "src")
    let b = WorkspaceSelection.area(projectID: "b", areaID: "src")
    #expect(Set([a, b]).count == 2)
    #expect(Set([WorkspaceSelection.dependency(projectID: "a", edgeID: "edge"),
                 .dependency(projectID: "b", edgeID: "edge")]).count == 2)
    let sessions = try [session("s-a", project: "a"), session("s-b", project: "b")]
    #expect(WorkspaceQueries.selectedSession(.session("s-b"), in: sessions)?.id == "s-b")
    #expect(WorkspaceQueries.selectedSession(.session("missing"), in: sessions) == nil)
}

@Test func missingSessionClearsSelectionWithoutPickingAReplacement() {
    var state = WorkspaceState()
    state.selection = .session("removed")
    state.detailTabBySessionID = ["removed": .changes, "retained": .terminal]
    state.selectedFileBySessionID = ["removed": "file", "retained": "other-file"]
    state.reconcile(projectIDs: ["project"], sessionIDs: ["retained"])
    #expect(state.selection == .none)
    #expect(state.detailTabBySessionID == ["retained": .terminal])
    #expect(state.selectedFileBySessionID == ["retained": "other-file"])
}

@Test func deletedProjectClearsItsCanvasAndGraphSelection() {
    for selection in [WorkspaceSelection.area(projectID: "removed", areaID: "src"),
                      .dependency(projectID: "removed", edgeID: "edge")] {
        var state = WorkspaceState()
        state.selection = selection
        state.canvasScope = .project("removed")
        state.viewportByScope = [.project("removed"): WorkspaceViewport(x: 20), .allProjects: WorkspaceViewport(x: 10)]
        state.reconcile(projectIDs: ["other"], sessionIDs: [])
        #expect(state.selection == .none)
        #expect(state.canvasScope == .allProjects)
        #expect(state.viewportByScope == [.allProjects: WorkspaceViewport(x: 10)])
    }
}

@Test func perSessionDetailAndPerScopeViewportRemainIndependent() {
    var state = WorkspaceState()
    state.detailTabBySessionID = ["a": .terminal, "b": .changes]
    state.selectedFileBySessionID = ["a": "file-a", "b": "file-b"]
    state.viewportByScope = [.allProjects: WorkspaceViewport(x: 100), .project("a"): WorkspaceViewport(scale: 2)]
    state.selection = .session("b")
    state.canvasScope = .project("a")
    state.reconcile(projectIDs: ["a", "b"], sessionIDs: ["a", "b"])
    #expect(state.detailTabBySessionID["a"] == .terminal)
    #expect(state.selectedFileBySessionID["b"] == "file-b")
    #expect(state.viewportByScope[.allProjects]?.x == 100)
    #expect(state.viewportByScope[.project("a")]?.scale == 2)
}

@Test func dockPartitionsHistoryAndOrdersByAttentionThenCreationAndID() throws {
    let records = try [
        session("z", project: "b", created: 3),
        session("ended-attention", project: "b", state: .failed, attention: true, created: 9),
        session("history", project: "a", state: .stopped),
        session("b", project: "a", created: 2), session("a", project: "b", created: 2),
        session("preparing", project: "a", state: .preparing, created: 4),
        session("stopping", project: "b", state: .stopping, created: 5)
    ]
    let expected = ["ended-attention", "a", "b", "z", "preparing", "stopping"]
    #expect(WorkspaceQueries.dockSessions(in: records).map(\.id) == expected)
    #expect(WorkspaceQueries.dockSessions(in: records.reversed()).map(\.id) == expected)
    #expect(WorkspaceQueries.historySessions(in: records).map(\.id) == ["history"])
}

@Test func acknowledgedInputRemainsObservedInputAndEndedAttentionMovesToHistory() throws {
    let input = try session("input", project: "a", attention: false, agentState: "input")
    let ended = try session("ended", project: "b", state: .exited, attention: false)
    #expect(input.statusLabel == "Needs input")
    #expect(WorkspaceQueries.dockSessions(in: [input, ended]).map(\.id) == ["input"])
    #expect(WorkspaceQueries.historySessions(in: [input, ended]).map(\.id) == ["ended"])
}

@Test func draftsUseExplicitLaunchLinksAndRemainAvailableAcrossProjects() throws {
    let drafts = ["unlinked", "launched", "failed", "interrupted"].map {
        DraftRecord(id: $0, projectID: $0 == "unlinked" ? "b" : "a", title: "Same task", provider: "Shell", createdAt: 1)
    }
    let sessions = try [session("old", project: "b"), session("running", project: "a", draft: "launched"),
                        session("failure", project: "a", state: .failed, draft: "failed"),
                        session("interrupted", project: "a", state: .interrupted, draft: "interrupted")]
    #expect(WorkspaceQueries.availableDrafts(in: drafts, sessions: sessions).map(\.id) == ["failed", "interrupted", "unlinked"])
}

@Test func removedSessionsStayAddressableButLeaveNormalListsAndKeepDraftLinks() throws {
    let original = try session("retained", project: "p", state: .exited, attention: true, draft: "draft")
    #expect(!original.isArchived) // Legacy snapshots omit the additive field.
    var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as! [String: Any]
    object["archived"] = true
    let removed = try JSONDecoder().decode(SessionRecord.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(WorkspaceQueries.dockSessions(in: [removed]).isEmpty)
    #expect(WorkspaceQueries.historySessions(in: [removed]).isEmpty)
    #expect(WorkspaceQueries.selectedSession(.session("retained"), in: [removed])?.id == "retained")
    #expect(!WorkspaceQueries.isDraftAvailable("draft", sessions: [removed]))
}

@Test func acknowledgedRecordClearsOnlyAttention() throws {
    let record = try session("a", project: "p", attention: true, created: 7, draft: "d", agentState: "approval")
    let cleared = record.acknowledged()
    #expect(!cleared.attention)
    #expect(cleared.id == record.id && cleared.state == record.state && cleared.agentState == "approval")
    #expect(cleared.createdAt == 7 && cleared.draftID == "d" && cleared.branch == record.branch)
    // Still waiting for an answer after the attention is seen.
    #expect(cleared.awaitsUser && record.awaitsUser)
    #expect(try !session("b", project: "p", agentState: "review").awaitsUser)
    #expect(try !session("c", project: "p", state: .stopped, agentState: "approval").awaitsUser)
    #expect(try session("d", project: "p", agentState: "working").isWorking)
}

@Test func acknowledgementsHideAttentionUntilAnAuthoritativeSnapshot() throws {
    var acks = AttentionAcknowledgements()
    let attended = try session("a", project: "p", attention: true)
    let other = try session("b", project: "p", attention: true)
    // A refresh started before the acknowledgement was confirmed still shows it cleared.
    let early = acks.beginRefresh()
    acks.sent("a")
    #expect(acks.isPending("a"))
    #expect(acks.apply([attended, other], serial: early).map(\.attention) == [false, true])
    let inFlight = acks.beginRefresh()
    acks.confirmed("a")
    #expect(!acks.isPending("a"))
    #expect(acks.apply([attended], serial: inFlight).map(\.attention) == [false])
    // A refresh started after the confirmation is authoritative: new attention shows.
    let later = acks.beginRefresh()
    #expect(acks.apply([attended], serial: later).map(\.attention) == [true])
    #expect(acks.apply([attended], serial: acks.beginRefresh()).map(\.attention) == [true])
    // A refused acknowledgement shows the attention again at once.
    acks.sent("b")
    acks.failed("b")
    #expect(acks.apply([other], serial: acks.beginRefresh()).map(\.attention) == [true])
    // A removed task is forgotten.
    acks.sent("gone")
    _ = acks.apply([other], serial: acks.beginRefresh())
    #expect(!acks.isPending("gone"))
}
