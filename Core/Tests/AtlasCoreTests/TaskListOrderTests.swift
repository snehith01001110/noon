import Foundation
import Testing
@testable import AtlasCore

// SP4a: the Tasks list's order (computed once per change of the sessions) and the
// Changes interval of tasks whose row is off screen (decision 5).

private func task(_ id: String, project: String = "p", state: SessionState = .running, created: Int64,
                  archived: Bool = false, agentState: String? = nil, ended: Int64? = nil,
                  extra: [String: JSONValue] = [:]) throws -> SessionRecord {
    var fields: [String: JSONValue] = [
        "id": .string(id), "project_id": .string(project), "title": .string("Task"), "provider": .string("Shell"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/" + id),
        "branch": .string("atlas/" + id), "state": .string(state.rawValue), "created_at": .number(Double(created)),
        "attention": .bool(false), "draft_id": .null, "agent_state": agentState.map { .string($0) } ?? .null, "archived": .bool(archived),
    ]
    if let ended { fields["ended_at"] = .number(Double(ended)) }
    fields.merge(extra) { _, new in new }
    return try JSONValue.object(fields).decode(SessionRecord.self)
}

@Test func taskListOrderHasNeedsYouWorkingFinishedAndMergedSections() throws {
    let sessions = [
        try task("w1", created: 1), try task("ask", created: 2, agentState: "approval"),
        try task("w2", created: 3, agentState: "working"), try task("input", created: 4, agentState: "input"),
        try task("old", state: .exited, created: 5, ended: 100), try task("new", state: .stopped, created: 6, ended: 300),
        try task("m1", state: .exited, created: 7, ended: 200), try task("m2", state: .exited, created: 8, ended: 400),
        // Ended before PL7 recorded when: placed by when it began.
        try task("legacy", state: .exited, created: 150),
    ]
    let order = TaskListOrder.make(sessions, projectID: nil, slots: ["w1": 3, "ask": 4, "w2": 1, "input": 2], merged: ["m1", "m2", "w1"])
    #expect(order.needsYou == ["input", "ask"], "waiting agents, by number")
    #expect(order.working == ["w2", "w1"], "a running task is never folded as merged")
    #expect(order.finished == ["new", "legacy", "old"], "newest ended first")
    #expect(order.merged == ["m2", "m1"])
    #expect(order.running == ["input", "ask", "w2", "w1"] && order.recent == ["new", "legacy", "old", "m2", "m1"])
}

@Test func aTaskGoesByTheUsersNameThenItsAgentsTitleThenItsInstructions() throws {
    let instructions: [String: JSONValue] = ["title": .string("Fix the login bug\nand the tests")]
    let plain = try task("a", created: 1, extra: instructions)
    #expect(plain.headline == "Fix the login bug" && plain.instructionsHeadline == "Fix the login bug")
    let titled = try task("b", created: 1, extra: instructions.merging(["agent_title": .string("Login redirect fix")]) { $1 })
    #expect(titled.headline == "Login redirect fix" && titled.instructionsHeadline == "Fix the login bug")
    let named = try task("c", created: 1, extra: instructions.merging(["agent_title": .string("Login redirect fix"),
                                                                       "user_title": .string("Auth week")]) { $1 })
    #expect(named.headline == "Auth week")
    // A blank name or title doesn't count.
    let blank = try task("d", created: 1, extra: instructions.merging(["agent_title": .string("  "), "user_title": .string("")]) { $1 })
    #expect(blank.headline == "Fix the login bug")
    // The local acknowledgement keeps them.
    #expect(named.acknowledged().headline == "Auth week")
}

@Test func taskListOrderPutsRunningAgentsByNumberThenFinishedNewestFirst() throws {
    let sessions = [
        try task("a", state: .running, created: 10), try task("b", state: .exited, created: 20),
        try task("c", state: .preparing, created: 30), try task("d", state: .failed, created: 40),
        try task("e", state: .running, created: 5), try task("f", state: .exited, created: 50, archived: true),
        try task("g", project: "q", state: .running, created: 1),
    ]
    let order = TaskListOrder.make(sessions, projectID: nil, slots: ["a": 2, "c": 1, "g": 3])
    // Numbered agents first by number; one without a number after them, by creation.
    #expect(order.running == ["c", "a", "g", "e"])
    // Finished newest first; archived tasks are never listed.
    #expect(order.recent == ["d", "b"])
    #expect(order.all == ["c", "a", "g", "e", "d", "b"] && !order.isEmpty)
    // The project filter.
    let q = TaskListOrder.make(sessions, projectID: "q", slots: ["g": 3])
    #expect(q.running == ["g"] && q.recent.isEmpty)
    #expect(TaskListOrder.make(sessions, projectID: "none", slots: [:]).isEmpty)
    // A state change moves a task between the sections and nothing else.
    let stopped = sessions.map { $0.id == "a" ? (try? task("a", state: .exited, created: 10)) ?? $0 : $0 }
    let after = TaskListOrder.make(stopped, projectID: nil, slots: ["a": 2, "c": 1, "g": 3])
    #expect(after.running == ["c", "g", "e"] && after.recent == ["d", "b", "a"])
}

@Test func offscreenRowsHaveTheirChangesReadEveryFifteenSecondsTheSelectedOneAlwaysEveryThree() {
    var visibility = TaskRowVisibility()
    #expect(TaskRowVisibility.shownChangesInterval == 3 && TaskRowVisibility.offscreenChangesInterval == 15)
    #expect(visibility.changesInterval(sessionID: "a", selectedID: nil) == 15)
    #expect(visibility.changesInterval(sessionID: "a", selectedID: "a") == 3, "the selected task, on screen or not")
    visibility.setShown("a", true)
    #expect(visibility.isShown("a") && visibility.changesInterval(sessionID: "a", selectedID: "b") == 3)
    // A row moving from Running to Recent appears before its old row disappears.
    visibility.setShown("a", true)
    visibility.setShown("a", false)
    #expect(visibility.isShown("a"), "still shown in its new section")
    visibility.setShown("a", false)
    #expect(!visibility.isShown("a") && visibility.changesInterval(sessionID: "a", selectedID: "b") == 15)
    // A stray disappearance never goes below zero.
    visibility.setShown("a", false)
    visibility.setShown("a", true)
    #expect(visibility.isShown("a"))
}
