import Foundation
import Testing
@testable import AtlasCore

private let context = PerformanceReportContext(configuration: "Release", appVersion: "0.5.0", build: "6",
                                               projects: 1, tasks: 2, runningTasks: 1)

struct TaskStartTimingTests {
    @Test func aStartingTaskSaysWhatItWaitsFor() {
        #expect(TaskStartText.phrase(starting: "checkout", queued: true, provider: "Codex") == "Waiting for another task's workspace")
        #expect(TaskStartText.phrase(starting: "checkout", queued: false, provider: "Codex") == "Checking out")
        #expect(TaskStartText.phrase(starting: "room", queued: false, provider: "Codex") == "Freeing a merged workspace first")
        #expect(TaskStartText.phrase(starting: "copies", queued: false, provider: "Codex") == "Preparing its other projects")
        #expect(TaskStartText.phrase(starting: "agent", queued: false, provider: "Claude Code") == "Starting Claude Code")
        // An older runtime, or a phase this app doesn't know: the record's own words.
        #expect(TaskStartText.phrase(starting: nil, queued: false, provider: "Codex") == nil)
        #expect(TaskStartText.phrase(starting: "later", queued: false, provider: "Codex") == nil)
    }

    @Test func theSnapshotsStartingIsReadAndABadEntryCostsOnlyItself() throws {
        let json = #"{"projects":[],"drafts":[],"sessions":[],"starting":{"a":"checkout","b":7,"c":"agent"}}"#
        let snapshot = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.starting == ["a": "checkout", "c": "agent"])
        let older = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]}"#.utf8))
        #expect(older.starting == nil)
    }

    @Test func theReportJoinsTheAppsStampsWithTheRuntimesPhasesNewestFirst() throws {
        let log = PerformanceLog(processStart: Date())
        let returned = Date(timeIntervalSince1970: 1_800_000_000)
        log.taskStartBegan("t1", wall: returned)
        log.taskStartBegan("t2", wall: returned.addingTimeInterval(1))
        log.taskRowShown("t1"); log.taskRowShown("t1")
        log.terminalWillDraw(sessionID: "t1", hasContent: false)
        log.terminalWillDraw(sessionID: "t1", hasContent: true)
        log.taskRowShown("unknown")
        let timing = try JSONDecoder().decode(TaskStartTiming.self, from: Data(#"""
            {"session_id":"t1","provider":"Codex","at":1800000000040,"together":1,"total_s":1.5,
             "phases":[{"name":"checks","s":0.1},{"name":"checkout","s":1.2},{"name":"spawn","s":0.2}]}
            """#.utf8))
        let other = TaskStartTiming(sessionID: "t9", provider: "Shell", at: 0, together: 0, totalSeconds: 0.2, phases: [])
        let starts = PerformanceReport.starts(stamps: log.taskStarts, timings: [timing, other])
        #expect(starts.map(\.session_id) == ["t2", "t1", "t9"])
        let first = try #require(starts.first { $0.session_id == "t1" })
        #expect(first.request_ms == 40 && first.runtime_total_s == 1.5 && first.together == 1)
        #expect(first.phase_order == ["checks", "checkout", "spawn"] && first.phases_s?["checkout"] == 1.2)
        #expect(first.row_shown_ms != nil && first.terminal_first_frame_ms != nil)
        #expect(starts[0].runtime_total_s == nil && starts[0].row_shown_ms == nil)
        // The saved report carries them (the app's stamps) and its text names them.
        var report = log.report(context)
        #expect(report.starts?.count == 2)
        report.starts = starts
        let text = PerformanceLog.text(report)
        #expect(text.contains("Task starts (newest first):") && text.contains("Codex: 1.5 s (checks 0.1, checkout 1.2, spawn 0.2)"))
        // A report from before PL1 still decodes.
        var encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as! [String: Any]
        encoded["starts"] = nil
        let older = try JSONDecoder().decode(PerformanceReport.self, from: JSONSerialization.data(withJSONObject: encoded))
        #expect(older.starts == nil)
    }

    @Test func onlyTheLastTwentyStartsAreStamped() {
        let log = PerformanceLog(processStart: Date())
        for n in 0..<25 { log.taskStartBegan("t\(n)") }
        log.taskStartBegan("t24")
        #expect(log.taskStarts.count == TaskStartStamps.kept)
        #expect(log.taskStarts.first?.sessionID == "t5" && log.taskStarts.last?.sessionID == "t24")
    }
}
