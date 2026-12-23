import Foundation
import Testing
@testable import AtlasCore

private func loss(_ rows: [(Int?, Int?, Int?)]) -> TaskLoss {
    TaskLoss(workspaces: rows.enumerated().map { i, r in
        .init(sessionID: "s\(i)", projectID: "p", commits: r.0, changedFiles: r.1, untrackedFiles: r.2, state: "state\(i)")
    })
}

@Test func aFinishedRemovalWithANoteIsNoFailure() {
    #expect(TaskRemovalText.removed("Fix login") == "“Fix login” was removed")
    #expect(TaskRemovalText.stillStopping("Fix login").contains("nothing was deleted"))
}

@Test func removalSaysWhatWouldBeLost() throws {
    let raw = #"{"id":"s","workspaces":[{"session_id":"s","project_id":"p","folder":true,"commits":3,"changed_files":1,"untracked_files":1,"state":"x"}]}"#
    let read = try JSONDecoder().decode(TaskLoss.self, from: Data(raw.utf8))
    #expect(TaskRemovalText.title(read) == "Delete this task and its work?" && TaskRemovalText.button(read) == "Delete")
    #expect(TaskRemovalText.message(read, name: "Fix login").hasPrefix("“Fix login” has 3 commits and 2 uncommitted files that aren’t anywhere else. To keep work, cancel"))
    #expect(TaskRemovalText.message(loss([(1, 0, 0)]), name: "T").contains("1 commit that isn’t anywhere else"))
    // A task's copies count with it.
    #expect(TaskRemovalText.message(loss([(1, 0, 0), (2, 0, 1)]), name: "T").contains("3 commits and 1 uncommitted file that aren’t"))
    let none = loss([(0, 0, 0)])
    #expect(none.nothing && TaskRemovalText.button(none) == "Remove")
    #expect(TaskRemovalText.message(none, name: "T").contains("no work that isn’t already in your project"))
}

@Test func whatCouldNotBeReadIsNeverCalledNothing() throws {
    // An older or broken answer without counts reads as unknown, not zero.
    let raw = #"{"workspaces":[{"session_id":"s","project_id":"p","commits":null,"changed_files":null,"untracked_files":null,"state":"x"}]}"#
    let unread = try JSONDecoder().decode(TaskLoss.self, from: Data(raw.utf8))
    #expect(unread.unknown && !unread.nothing && TaskRemovalText.button(unread) == "Delete")
    #expect(TaskRemovalText.message(unread, name: "T").contains("couldn’t check"))
    #expect(TaskRemovalText.message(loss([(2, 0, 0), (nil, 0, 0)]), name: "T").contains("there may be more"))
}

@Test func mergedWorkspacesGoAtOnceUnlessTheUserChoseNever() {
    #expect(AutoFreeChoice(stored: nil, earlier: nil) == .atOnce)
    #expect(AutoFreeChoice(stored: nil, earlier: 3) == .atOnce)
    #expect(AutoFreeChoice(stored: nil, earlier: 0) == .never)
    for choice in AutoFreeChoice.all { #expect(AutoFreeChoice(stored: choice.stored, earlier: 0) == choice) }
    func status(_ days: Int?, _ atOnce: Bool?) -> AutoFreeStatus {
        AutoFreeStatus(days: days, atOnce: atOnce, finishedBytes: 0, finished: 0, canFree: 0, kept: [], freed: [])
    }
    #expect(AutoFreeChoice.atOnce.matches(status(nil, true)) && !AutoFreeChoice.atOnce.matches(status(3, false)))
    #expect(AutoFreeChoice.never.matches(status(0, false)) && !AutoFreeChoice.never.matches(status(nil, true)))
    // An older host can't: a day, its shortest, and it isn't asked again each minute.
    #expect(!AutoFreeChoice.atOnce.matches(status(nil, nil)) && AutoFreeChoice.atOnce.matches(status(1, nil)))
    #expect(AutoFreeChoice.atOnce.parameters(atOnceAvailable: false) == .object(["days": .number(1)]))
}
