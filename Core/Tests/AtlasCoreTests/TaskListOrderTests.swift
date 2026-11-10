import Foundation
import Testing
@testable import AtlasCore

// SP4a: the Tasks list's order (computed once per change of the sessions) and the
// Changes interval of tasks whose row is off screen (decision 5).

private func task(_ id: String, project: String = "p", state: SessionState = .running, created: Int64,
                  archived: Bool = false) throws -> SessionRecord {
    try JSONValue.object([
        "id": .string(id), "project_id": .string(project), "title": .string("Task"), "provider": .string("Shell"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/" + id),
        "branch": .string("atlas/" + id), "state": .string(state.rawValue), "created_at": .number(Double(created)),
        "attention": .bool(false), "draft_id": .null, "agent_state": .null, "archived": .bool(archived),
    ]).decode(SessionRecord.self)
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
