import Foundation
import Testing
@testable import AtlasCore

// XP9: a task and its copies of other projects, as the app sees them.

private func record(_ id: String, project: String, copyOf: String? = nil, state: String = "running") throws -> SessionRecord {
    var fields: [String: JSONValue] = [
        "id": .string(id), "project_id": .string(project), "title": .string("Do it"), "provider": .string("Claude Code"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/w/" + id), "branch": .string("atlas/" + id),
        "state": .string(state), "created_at": .number(1), "attention": .bool(false),
    ]
    if let copyOf { fields["copy_of"] = .string(copyOf) }
    return try JSONValue.object(fields).decode(SessionRecord.self)
}

@Test func copiesFoldIntoTheirTask() throws {
    let task = try record("t", project: "web"), b = try record("cb", project: "backend", copyOf: "t")
    let orphan = try record("co", project: "ui", copyOf: "gone"), other = try record("u", project: "web")
    let split = TaskCopies.split([task, b, orphan, other])
    #expect(split.tasks.map(\.id) == ["t", "co", "u"])
    #expect(split.copies["t"]?.map(\.id) == ["cb"])
    #expect(split.task(of: "cb") == "t" && split.task(of: "co") == "co" && split.task(of: "t") == "t")
    #expect(split.isCopy("cb") && !split.isCopy("co"))
    #expect(TaskCopies.name(task: "Agent 1", project: "backend") == "Agent 1 · backend")
    // A record without copy_of decodes as before.
    #expect(task.copyOf == nil && b.copyOf == "t")
}

@Test func theRememberedChoiceIsPrunedToTheComputersProjects() {
    #expect(AlsoWorksIn.remembered(["b", "gone", "a", "c"], starting: "a", available: ["c", "b", "d"]) == ["c", "b"])
    #expect(AlsoWorksIn.remembered(nil, starting: "a", available: ["b"]) == [])
    #expect(AlsoWorksIn.remembered((0..<12).map(String.init), starting: "x", available: (0..<12).map(String.init)).count == 8)
    #expect(AlsoWorksIn.label([]) == "None" && AlsoWorksIn.label(["backend", "ui"]) == "backend, ui")
    #expect(TaskCopiesText.alsoIn(["backend", "ui"]) == "also in backend, ui" && TaskCopiesText.chip(["backend"]) == "+ backend")
}

@Test func theExplorerAndGoToFileListARunningTasksCopies() throws {
    let task = try record("t", project: "web"), b = try record("cb", project: "backend", copyOf: "t")
    let roots = ExplorerSections.roots(scope: .allProjects, projectIDs: ["web", "backend"], sessions: [task], selectedSessionID: nil,
                                       revealed: nil, cleaned: [], copies: ["t": [b]]).map(\.root)
    #expect(roots == [.project("web"), .project("backend"), .session("t"), .session("cb")])
    let cleaned = ExplorerSections.roots(scope: .allProjects, projectIDs: ["web"], sessions: [task], selectedSessionID: nil,
                                         revealed: nil, cleaned: ["cb"], copies: ["t": [b]]).map(\.root)
    #expect(!cleaned.contains(.session("cb")))
    let found = GoToFileScopes.roots(scope: .allProjects, projectIDs: ["web"], sessions: [task], selectedSessionID: nil, cleaned: [],
                                     copies: ["t": [b]])
    #expect(found.roots == [.project("web"), .session("t"), .session("cb")])
}

@Test func aCopysTouchesAreTheTasksOwnWorkInItsProject() {
    let copyTouch = ArchitectureTouch(path: Array("api.ts".utf8), seq: 2, at: 20, kind: .edit,
                                      place: TouchPlace(projectID: "backend", checkout: .own))
    let own = ArchitectureTouch(path: Array("a.ts".utf8), seq: 1, at: 10, kind: .read)
    let found = TaskWhereaboutsResolver.resolve(ownProject: "web", touches: [own, copyTouch])
    #expect(found == TaskWhereabouts(projectID: "backend", checkout: .own, touch: copyTouch))
    #expect(TaskWhereText.line(found, ownProject: "web", name: { $0 })! == ("in backend", false))
}

@Test func aRunningTaskWithCopiesCountsOnce() throws {
    let decoder = JSONDecoder()
    func record(_ id: String, copyOf: String? = nil, state: String = "running") throws -> SessionRecord {
        var json: [String: Any] = ["id": id, "project_id": "p", "title": "t", "provider": "Shell", "program": "/bin/sh", "args": [],
                                   "workspace": "/w/\(id)", "branch": "atlas/\(id)", "state": state, "created_at": 1, "attention": false]
        if let copyOf { json["copy_of"] = copyOf }
        return try decoder.decode(SessionRecord.self, from: JSONSerialization.data(withJSONObject: json))
    }
    let sessions = [try record("t"), try record("c1", copyOf: "t"), try record("c2", copyOf: "t"), try record("orphan", copyOf: "gone")]
    #expect(sessions.activeTaskCount == 2)
}
