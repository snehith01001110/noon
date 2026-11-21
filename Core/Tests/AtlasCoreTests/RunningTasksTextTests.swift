import Testing
@testable import AtlasCore

/// PA4: New Task's lines about the project's running tasks.
@Suite struct RunningTasksTextTests {
    let tasks = (1...5).map {
        RunningTasksText.Task(id: "t\($0)", name: "“Task \($0)”", agent: $0 % 2 == 0 ? "Codex" : "Claude Code",
                              files: $0 == 2 ? 0 : $0, place: $0 == 1 ? "in Runtime/src" : nil)
    }

    @Test func eachRunningTaskInALineThreeShownTheRestCounted() {
        #expect(RunningTasksText.lines([]) == [])
        #expect(RunningTasksText.lines(tasks) == [
            "“Task 1” (Claude Code): 1 file · in Runtime/src",
            "“Task 2” (Codex): no changes yet",
            "“Task 3” (Claude Code): 3 files",
            "and 2 more running",
        ])
        let unknown = RunningTasksText.Task(id: "x", name: "“X”", agent: "Codex", files: nil, place: nil)
        #expect(RunningTasksText.lines([unknown]) == ["“X” (Codex)"])
    }

    @Test func selectedSystemsARunningTaskChangesAreMarked() {
        let marks = RunningTasksText.systemMarks(
            selected: [(id: "e1", name: "Runtime"), (id: "e2", name: "App"), (id: "e3", name: "Site")],
            changing: ["e1": ["“A”"], "e3": ["“A”", "“B”"]])
        #expect(marks == ["Runtime: “A” is changing it", "Site: “A” and “B” are changing it"])
    }

    @Test func busyHubFilesAreNamed() {
        let hubs = RunningTasksText.hubs(["src/a.ts", "src/b.ts", "src/c.ts"], changedBy: ["src/b.ts": ["“A”", "“B”", "“C”"]])
        #expect(hubs == ["src/b.ts, one of the most imported files, is being changed by “A”, “B” and “C”"])
        #expect(RunningTasksText.hubs(["src/a.ts"], changedBy: [:]).isEmpty)
    }

    @Test func aParentOfAChangedSystemIsCreditedOncePerTask() {
        let parents = ["leaf": ["mid", "top"], "other": ["top"]]
        let credited = RunningTasksText.credit(["leaf": ["“A”"], "other": ["“A”", "“B”"]], ancestors: { parents[$0] ?? [] })
        #expect(credited["leaf"] == ["“A”"])
        #expect(credited["mid"] == ["“A”"])
        #expect(Set(credited["top"] ?? []) == ["“A”", "“B”"])
        #expect(credited["top"]?.count == 2)
        let marks = RunningTasksText.systemMarks(selected: [(id: "mid", name: "Runtime")], changing: credited)
        #expect(marks == ["Runtime: “A” is changing it"])
    }
}
