import Foundation
import Testing
@testable import AtlasCore

private func loss(_ commits: Int?, _ files: Int?) -> TaskLoss {
    TaskLoss(workspaces: [.init(sessionID: "s", projectID: "p", commits: commits, changedFiles: files, untrackedFiles: files.map { _ in 0 }, state: "x")])
}

@Test func finishedTasksAreReadAndAnOlderRuntimeHasNone() throws {
    let row = #"{"session_id":"a","title":"Fix login","project_id":"p","project":"shop","removed":true,"deleting":false,"bytes":2000000,"commits":1,"files":2,"code":"workspace_dirty","reason":"it has 2 uncommitted files","kept":false,"asks":true,"ended_at":5}"#
    func status(_ tasks: String) throws -> AutoFreeStatus {
        try JSONDecoder().decode(AutoFreeStatus.self, from: Data(#"{"at_once":true,"days":null,"finished_bytes":0,"finished":0,"can_free":0,"kept":[],"freed":[]\#(tasks)}"#.utf8))
    }
    #expect(try status("").tasks == nil)
    let task = try #require(try status(",\"tasks\":[\(row)]").tasks?.first)
    #expect(task.asks && task.removed && task.bytes == 2_000_000)
    #expect(FinishedTasksText.holds(task) == "1 commit and 2 uncommitted files aren’t anywhere else")
    #expect(FinishedTasksText.foot([task]) == "1 finished task needs your decision · 2 MB")
    // What couldn't be read is null, and never hides the other tasks or reads as nothing.
    let unread = row.replacingOccurrences(of: "\"commits\":1,\"files\":2,\"code\":\"workspace_dirty\",\"reason\":\"it has 2 uncommitted files\"",
                                          with: "\"commits\":null,\"files\":null,\"code\":\"unreadable\",\"reason\":\"Git was told to ignore changes in it\"")
    let both = try #require(try status(",\"tasks\":[\(unread),\(row)]").tasks)
    #expect(both.count == 2 && both[0].commits == nil && FinishedTasksText.holds(both[0]) == "Git was told to ignore changes in it")
}

@Test func theFootIsThereOnlyForADecision() {
    let waiting = FinishedTask(sessionID: "a", title: "A", commits: 1, code: "unmerged_commits")
    #expect(FinishedTasksText.foot([]) == nil && FinishedTasksText.foot([waiting]) == nil)
    let asks = FinishedTask(sessionID: "b", title: "B", code: "no_commits", asks: true)
    #expect(FinishedTasksText.foot([waiting, asks, asks]) == "2 finished tasks need your decision")
}

@Test func everyRowSaysWhatItHoldsAndNeverACommand() {
    func said(_ code: String?, _ reason: String? = nil, commits: Int = 0, deleting: Bool = false) -> String {
        FinishedTasksText.holds(FinishedTask(sessionID: "a", title: "A", deleting: deleting, commits: commits, code: code, reason: reason))
    }
    #expect(said("unmerged_commits", "x", commits: 1) == "1 commit isn’t anywhere else")
    // Pushed, so elsewhere too, and still not merged.
    #expect(said("unmerged_commits", "it has commits not merged into main") == "It has commits not merged into main")
    #expect(said("in_use", "it is in use by node (12)") == "It is in use by node (12)")
    #expect(said("no_commits") == "It made no commits" && said(nil).hasPrefix("Merged."))
    // Its copy in another project has some.
    #expect(said("no_commits", commits: 1) == "1 commit isn’t anywhere else")
    #expect(FinishedTasksText.holds(FinishedTask(sessionID: "a", title: "A", commits: nil, files: nil, code: "no_commits", reason: "its task made no commits")) == "Noon couldn’t check all of it")
    #expect(said("stuck", "couldn't be deleted: Operation not permitted") == "Couldn’t be deleted: Operation not permitted")
    #expect(FinishedTasksText.holds(FinishedTask(sessionID: "a", title: "A", commits: nil, files: 1, code: "workspace_dirty")) == "1 uncommitted file isn’t anywhere else; part of it couldn’t be read")
    #expect(said("unreadable") == "Noon couldn’t check it" && said("x", deleting: true).hasPrefix("Removing…"))
}

@Test func oneQuestionNamesWhatEachTaskWouldLose() {
    let one = FinishedTasksText.question([("Fix login", loss(1, 0))], bytes: 5)
    #expect(one.title == "Delete this task and its work?" && one.message.contains("“Fix login” has 1 commit") && one.button == "Delete")
    let many = FinishedTasksText.question([("Empty", loss(0, 0)), ("Fix login", loss(2, 1)), ("Odd", loss(nil, 0))], bytes: 38_000_000_000)
    #expect(many.title == "Delete 3 tasks and their work?" && many.button == "Delete")
    #expect(many.message.hasPrefix("• Odd (couldn’t be fully checked)\n• Fix login: 2 commits and 1 uncommitted file\n"))
    #expect(many.message.contains("couldn’t check all of them") && many.message.contains("38 GB") && many.message.contains("can’t undo"))
    let none = FinishedTasksText.question([("A", loss(0, 0)), ("B", loss(0, 0))], bytes: 0)
    #expect(none.title == "Remove 2 tasks?" && none.button == "Remove" && none.message.contains("None has work"))
    #expect(FinishedTasksText.question((1...8).map { ("T\($0)", loss(1, 0)) }, bytes: 0).message.contains("and 2 more, with 2 commits\n"))
    // The one that couldn't be read is named however many there are.
    let hidden = FinishedTasksText.question((1...7).map { ("T\($0)", loss(1, 0)) } + [("Odd", loss(nil, nil))], bytes: 0)
    #expect(hidden.message.hasPrefix("• Odd (couldn’t be fully checked)\n") && hidden.message.contains("and 2 more, with 2 commits"))
}

@Test func removingAProjectSaysWhatGoesWithIt() {
    #expect(FinishedTasksText.removal("shop", finished: 0) == "Remove shop from Noon? The project’s files stay on disk.")
    let one = FinishedTasksText.removal("shop", finished: 1)
    #expect(one.contains("1 finished task goes with it") && one.contains("ignored files included") && one.contains("can’t undo"))
    #expect(FinishedTasksText.project("shop", losses: [], unchecked: 2, bytes: 0).hasPrefix("Noon didn’t check 2 finished tasks of shop. Work in them is kept"))
}

@Test func removingAProjectSaysWhichWorkItsTasksHold() {
    let text = FinishedTasksText.project("shop", losses: [loss(2, 0), loss(0, 1)], unchecked: 1, bytes: 1_000_000)
    #expect(text.hasPrefix("2 finished tasks of shop have 2 commits and 1 uncommitted file that aren’t anywhere else (1 MB). Delete that work, or keep it"))
    #expect(text.contains("1 other task wasn’t checked and is kept too") && text.hasSuffix("Your project folder stays as it is."))
    #expect(FinishedTasksText.project("shop", losses: [loss(nil, nil)], unchecked: 0, bytes: 0).hasPrefix("1 finished task of shop couldn’t be fully read, so it may hold work."))
}

@Test func theOutcomeSaysWhatWasntDeleted() {
    #expect(FinishedTasksText.outcome(deleted: 0, bytes: 0, failed: []) == nil)
    #expect(FinishedTasksText.outcome(deleted: 3, bytes: 38_000_000_000, failed: []) == "Deleted 3 tasks (38 GB).")
    #expect(FinishedTasksText.outcome(deleted: 1, bytes: 0, failed: [("Fix login", "It is busy.")]) == "Deleted 1 task. 1 couldn’t be deleted: “Fix login”: It is busy.")
}
