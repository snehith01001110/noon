import Foundation
import Testing
@testable import AtlasCore

// XP5: where a task is, across projects.

private func touch(_ path: String, at: Int64, seq: Int64 = 1, kind: ArchitectureTouchKind = .read,
                   place: TouchPlace? = nil) -> ArchitectureTouch {
    ArchitectureTouch(path: Array(path.utf8), seq: seq, at: at, kind: kind, place: place)
}
private let backend = TouchPlace(projectID: "backend", checkout: .folder)

@Test func theNewestTouchWinsAcrossProjects() {
    let own = touch("src/a.ts", at: 10)
    let there = touch("api.ts", at: 20, place: backend)
    let found = TaskWhereaboutsResolver.resolve(ownProject: "web", touches: [own, there])
    #expect(found == TaskWhereabouts(projectID: "backend", checkout: .folder, touch: there))
    let back = touch("src/b.ts", at: 30)
    #expect(TaskWhereaboutsResolver.resolve(ownProject: "web", touches: [own, there, back])?.projectID == "web")
    #expect(TaskWhereaboutsResolver.resolve(ownProject: "web", touches: [own, there, back])?.checkout == .own)
    // Another checkout of a project, and of the task's own.
    let copy = touch("api.ts", at: 40, place: TouchPlace(projectID: "backend", checkout: .other))
    #expect(TaskWhereaboutsResolver.resolve(ownProject: "web", touches: [copy])?.checkout == .other)
    let ownFolder = touch("src/a.ts", at: 50, place: TouchPlace(projectID: "web", checkout: .folder))
    #expect(TaskWhereaboutsResolver.resolve(ownProject: "web", touches: [copy, ownFolder])
        == TaskWhereabouts(projectID: "web", checkout: .folder, touch: ownFolder))
}

@Test func aChangeSetTouchOfTheSameMomentAndNoTouches() {
    // An observation after a change-set touch of the same moment is newer (by sequence).
    let changed = ArchitectureTouch(path: Array("src/a.ts".utf8), seq: 0, at: 10, kind: .changed)
    let read = touch("api.ts", at: 10, seq: 5, place: backend)
    #expect(TaskWhereaboutsResolver.resolve(ownProject: "web", touches: [changed, read])?.projectID == "backend")
    #expect(TaskWhereaboutsResolver.resolve(ownProject: "web", touches: []) == nil)
}

@Test func touchesGoToTheirProjects() {
    let own = touch("a", at: 1), there = touch("b", at: 2, place: backend)
    let ownFolder = touch("c", at: 3, place: TouchPlace(projectID: "web", checkout: .folder))
    let grouped = TaskWhereaboutsResolver.byProject(ownProject: "web", touches: [own, there, ownFolder])
    #expect(grouped["web"] == [own, ownFolder] && grouped["backend"] == [there] && grouped.count == 2)
}

@Test func theMapAddsAProjectAnAgentMovesInto() {
    let shows: (String) -> Bool = { $0 == "web" }
    // A live move from a shown project to a hidden one adds it.
    #expect(MapScopeFollow.additions(previous: ["t": "web"], current: ["t": "backend"], live: ["t"], shows: shows) == ["backend"])
    // History (not live) adds nothing.
    #expect(MapScopeFollow.additions(previous: ["t": "web"], current: ["t": "backend"], live: [], shows: shows).isEmpty)
    // Hidden again: no change of project, nothing added.
    #expect(MapScopeFollow.additions(previous: ["t": "backend"], current: ["t": "backend"], live: ["t"], shows: shows).isEmpty)
    // A task never on the map (moving between hidden projects) adds nothing.
    #expect(MapScopeFollow.additions(previous: ["t": "docs"], current: ["t": "backend"], live: ["t"], shows: shows).isEmpty)
    // First seen: no previous, nothing.
    #expect(MapScopeFollow.additions(previous: [:], current: ["t": "backend"], live: ["t"], shows: shows).isEmpty)
    // Two agents into two projects.
    #expect(MapScopeFollow.additions(previous: ["t": "web", "u": "web"], current: ["t": "backend", "u": "docs"],
                                     live: ["t", "u"], shows: shows) == ["backend", "docs"])
}

@Test func whatTheRowAndCardSay() {
    let names = ["backend": "backend", "web": "web"]
    func line(_ project: String, _ checkout: TaskCheckout) -> (String, Bool)? {
        TaskWhereText.line(TaskWhereabouts(projectID: project, checkout: checkout, touch: touch("a", at: 1)),
                           ownProject: "web", name: { names[$0] ?? $0 }).map { ($0.text, $0.warns) }
    }
    #expect(line("web", .own) == nil)
    #expect(line("backend", .own)! == ("in backend", false))
    #expect(line("backend", .folder)! == ("in backend’s own folder, not a copy", true))
    #expect(line("backend", .other)! == ("in another task’s copy of backend", false))
    #expect(line("web", .folder)! == ("in this project’s own folder, not its copy", true))
    #expect(line("web", .other)! == ("in another task’s copy", false))
    #expect(TaskWhereText.line(nil, ownProject: "web", name: { $0 }) == nil)
    #expect(TaskWhereText.timeline(agent: "Agent 1", value: "edit", file: "api.ts", project: "backend") == "Agent 1 edited api.ts in backend")
}

@Test func anOutsideRecordWithAFileIsATouchInItsPlace() throws {
    let session = try JSONValue.object([
        "id": .string("s"), "project_id": .string("p"), "title": .string("T"), "provider": .string("Claude Code"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/w/s"), "branch": .string("atlas/s"),
        "state": .string("running"), "created_at": .number(1), "attention": .bool(false), "integration": .string("claude_hooks"),
    ]).decode(SessionRecord.self)
    let record = try JSONDecoder().decode(ActivityObservation.self, from: Data("""
        {"seq":3,"session_id":"s","project_id":"p","at":7,"source":"claude_hooks","kind":"outside","value":"edit",
         "file_id":"\(Data("src/api.ts".utf8).base64EncodedString())","place":{"project":"backend","checkout":"folder"}}
        """.utf8))
    let found = ArchitectureOverlaySession.observedFiles([record], of: session)
    #expect(found.read.isEmpty && found.edited.isEmpty)
    #expect(found.touches == [ArchitectureTouch(path: Array("src/api.ts".utf8), seq: 3, at: 7, kind: .edit, place: backend)])
    // The runtime's last touch in another project keeps its place and lights nothing of the task's own.
    let last = SessionLastTouch(fileID: Data("x.ts".utf8).base64EncodedString(), kind: "edit", at: 9, seq: 4,
                                place: ActivityPlace(project: "backend", checkout: "sandbox"))
    let withLast = ArchitectureOverlaySession.observedFiles([], of: session, lastTouch: last.touch)
    #expect(withLast.edited.isEmpty && withLast.touches.first?.place == TouchPlace(projectID: "backend", checkout: .other))
}
