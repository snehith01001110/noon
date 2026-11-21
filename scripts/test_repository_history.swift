import AppKit
import AtlasCore
import SwiftUI

// GH1/GH2 off screen (no window is shown): the Repository panel's history read a page
// at a time (`RepositoryHistoryModel` with a fake loader: pages from a fixed start,
// a new HEAD starts over, late replies dropped), a commit tab's model (a fake reader:
// one patch read at a time, only for files on screen and open), the commit page laid
// out at 600 and 1,200 pt, the pure helpers (days, boxes, initials, merging), and the
// document area's new tabs (diffs and commits: open, close, the limit, reconcile, never
// saved).

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
@MainActor private func spin(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}
/// Waits by suspending, so the main actor's other jobs (the models' tasks) run meanwhile;
/// spinning the run loop inside a main-actor job wouldn't run them.
@MainActor private func eventually(_ seconds: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if condition() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return condition()
}
@MainActor private func pause(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }

private func sha(_ n: Int) -> String { String(format: "%040x", n) }
private func commit(_ n: Int, time: Int64 = 1_763_600_000) -> RepositoryStatus.Commit {
    RepositoryStatus.Commit(sha: sha(n), short: String(sha(n).suffix(7)), subject: "Commit \(n)", author: "Ada Lovelace", time: time,
                            parents: [sha(n - 1)])
}

// MARK: Pure helpers

private func helpers() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_763_640_000) // Thursday, November 20, 2025 12:00 UTC
    let day: Int64 = 86_400
    let list = [commit(9, time: 1_763_640_000 - 60), commit(8, time: 1_763_640_000 - 120), commit(7, time: 1_763_640_000 - day),
                commit(6, time: 1_763_640_000 - 3 * day), commit(5, time: 1_763_640_000 - 400 * day)]
    let days = RepositoryHistory.days(list, now: now, calendar: calendar)
    try check(days.map(\.title) == ["Today", "Yesterday", "Monday, November 17", "October 16, 2024"], "day titles: \(days.map(\.title))")
    try check(days.map(\.commits.count) == [2, 1, 1, 1], "commits per day")
    try check(RepositoryHistory.merged(status: [commit(3), commit(2)], pages: [commit(2), commit(1)]).map(\.sha) == [sha(3), sha(2), sha(1)],
              "a commit shows once")
    try check(RepositoryHistory.boxes(additions: 0, deletions: 0) == (0, 0, 5), "no lines: grey boxes")
    try check(RepositoryHistory.boxes(additions: 100, deletions: 1) == (4, 1, 0), "a deletion keeps a red box")
    try check(RepositoryHistory.boxes(additions: 1, deletions: 100) == (1, 4, 0), "an addition keeps a green box")
    try check(RepositoryHistory.boxes(additions: 2, deletions: 0) == (2, 0, 3), "few lines: few boxes")
    try check(RepositoryHistory.initials("Ada Lovelace") == "AL" && RepositoryHistory.initials("bot") == "B" && RepositoryHistory.initials("") == "?",
              "initials")
    try check(RepositoryHistory.isObjectID(sha(1)) && !RepositoryHistory.isObjectID("HEAD") && !RepositoryHistory.isObjectID(String(repeating: "A", count: 40)),
              "object IDs")
    print("PASS days, merged pages, five boxes, initials, object IDs")
}

// MARK: The document area's new tabs

@MainActor private func tabs() throws {
    let file = WorkbenchDocument.file(.session("s"), fileID: FilesNavigation.fileID(changesID: "YS50eHQ="))
    let diff = WorkbenchDocument.changes(sessionID: "s", fileID: "YS50eHQ=")
    let commitTab = WorkbenchDocument.commit(projectID: "p", sha: sha(1))
    try check(diff.isTab && !diff.isFile && commitTab.isTab && !WorkbenchDocument.map.isTab, "diff and commit tabs are tabs, not files")
    try check(diff.displayPath == "a.txt" && diff.owner == .session("s") && commitTab.owner == .project("p"), "a diff names its file; owners")
    var state = WorkbenchState()
    state.open(file); state.open(diff); state.open(commitTab)
    try check(state.active == commitTab && state.files == [file, diff, commitTab], "tabs open in order, the last active")
    state.move(commitTab, to: 1)
    try check(state.files.first == commitTab, "a commit tab moves")
    try check(state.recentFiles == [file], "only files are recent files")
    state.close(commitTab)
    try check(state.active == diff, "closing the active tab activates the last one")
    // The limit counts every tab, and the least recent clean one goes.
    for n in 0..<(WorkbenchState.maximumFiles - 1) { state.open(.commit(projectID: "p", sha: sha(100 + n))) }
    try check(state.files.count == WorkbenchState.maximumFiles && !state.contains(file), "the 21st tab closes the least recent")
    state.reconcile(projectIDs: [], sessionIDs: ["s"])
    try check(state.files == [diff], "a removed project's commits close; a live task's diff stays: \(state.files)")
    state.open(commitTab)
    state.reconcile(projectIDs: ["p"], sessionIDs: [])
    try check(state.files == [commitTab], "a removed task's diff closes")
    // Never saved: an older Noon couldn't read them. The map and files are.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gh1-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var saved = WorkbenchState()
    saved.open(file); saved.open(diff); saved.open(commitTab)
    let storage = WorkbenchStorage(dataDirectory: folder)
    try storage.save(saved)
    let loaded = try storage.load()
    try check(loaded.files == [file] && loaded.active == .map, "diff and commit tabs aren't saved: \(loaded.files)")
    for document in [diff, commitTab] {
        let back = try JSONDecoder().decode(WorkbenchDocument.self, from: JSONEncoder().encode(document))
        try check(back == document, "\(document) round-trips")
    }
    let bad = #"{"kind":"commit","project":"p","sha":"HEAD"}"#
    try check((try? JSONDecoder().decode(WorkbenchDocument.self, from: Data(bad.utf8))) == nil, "a commit tab needs a full ID")
    print("PASS diff and commit tabs: open, move, close, the 20-tab limit, closed with their task or project, never saved")
}

// MARK: History pages

private actor Calls {
    var list: [(from: String, skip: Int, limit: Int, count: Bool)] = []
    var gate: CheckedContinuation<Void, Never>?
    var held = false
    func record(_ call: (String, Int, Int, Bool)) { list.append(call) }
    func hold() { held = true }
    func wait() async { if held { await withCheckedContinuation { gate = $0 } } }
    func release() { held = false; gate?.resume(); gate = nil }
    func all() -> [(from: String, skip: Int, limit: Int, count: Bool)] { list }
}

@MainActor private func history() async throws {
    let calls = Calls()
    let load: RepositoryHistoryModel.Load = { from, skip, limit, count in
        await calls.record((from, skip, limit, count))
        await calls.wait()
        if count { return RepositoryHistoryPage(from: from, commits: [], more: true, total: 250) }
        let start = 250 - skip
        let commits = (0..<min(limit, max(0, start))).map { commit(start - $0) }
        return RepositoryHistoryPage(from: from, commits: commits, more: skip + commits.count < 250)
    }
    let model = RepositoryHistoryModel()
    model.sync(head: sha(250), complete: true, load: load)
    try check(!model.more, "a whole history in the status reads no pages")
    let model2 = RepositoryHistoryModel()
    model2.sync(head: sha(250), complete: false, load: load)
    try check(model2.more, "a longer history has more")
    let ready1 = await eventually { model2.total == 250 }
    try check(ready1, "the history is counted")
    model2.loadMore(shown: 60)
    let ready2 = await eventually { !model2.loading && model2.pages.count == 100 }
    try check(ready2, "a page of 100 after the status's 60")
    model2.loadMore(shown: 160)
    let ready3 = await eventually { !model2.loading && model2.pages.count == 190 && !model2.more }
    try check(ready3, "the last page ends the history")
    let pages = await calls.all().filter { !$0.count }
    try check(pages.map(\.skip) == [60, 160] && pages.allSatisfy { $0.from == sha(250) && $0.limit == RepositoryHistory.pageSize },
              "pages start from the status's HEAD: \(pages.map(\.skip))")
    model2.loadMore(shown: 250)
    await pause(0.1)
    let after = await calls.all().filter { !$0.count }.count
    try check(after == 2, "nothing more is read at the end")
    // A late page for the old HEAD is dropped once HEAD moves.
    let model3 = RepositoryHistoryModel()
    model3.sync(head: sha(250), complete: false, load: load)
    await calls.hold()
    model3.loadMore(shown: 60)
    let ready4 = await eventually { model3.loading }
    try check(ready4, "loading")
    model3.sync(head: sha(251), complete: false, load: load)
    await calls.release()
    await pause(0.2)
    try check(model3.pages.isEmpty && model3.anchor == sha(251) && model3.more, "a page read for an older HEAD was kept")
    // Without the runtime's history, only the status's commits.
    let model4 = RepositoryHistoryModel()
    model4.sync(head: sha(250), complete: false, load: nil)
    try check(!model4.more && model4.total == nil, "an older runtime offers no pages")
    print("PASS history pages: from the status's HEAD after its 60, counted, ended, a new HEAD starts over, late pages dropped")
}

// MARK: A commit tab

private final class FakeReader: RepositoryCommitReading, @unchecked Sendable {
    let lock = NSLock()
    var diffs: [String] = []
    var inFlight = 0, most = 0
    let detail: RepositoryCommitDetail
    /// Past 0, each patch is 1,000 added lines this long (the memory budget's check).
    let lineBytes: Int
    init(detail: RepositoryCommitDetail, lineBytes: Int = 0) { self.detail = detail; self.lineBytes = lineBytes }
    func repositoryCommit(projectID: String, sha: String, timeout: TimeInterval) async throws -> RepositoryCommitDetail { detail }
    func repositoryCommitDiff(projectID: String, sha: String, fileID: String, highlight: Bool, timeout: TimeInterval) async throws -> FileDiff {
        lock.withLock { diffs.append(fileID); inFlight += 1; most = max(most, inFlight) }
        try await Task.sleep(for: .milliseconds(20))
        lock.withLock { inFlight -= 1 }
        if fileID == "bad" { throw RuntimeFailure("That file isn't changed in this commit") }
        let patch = lineBytes > 0
            ? "diff --git a/\(fileID) b/\(fileID)\n--- a/\(fileID)\n+++ b/\(fileID)\n@@ -0,0 +1,1000 @@\n"
                + String(repeating: "+" + String(repeating: "x", count: lineBytes) + "\n", count: 1000)
            : "diff --git a/\(fileID) b/\(fileID)\n--- a/\(fileID)\n+++ b/\(fileID)\n@@ -1,3 +1,3 @@ func main\n a\n-b\n+B\n c\n"
        let value = JSONValue.object(["session_id": .string(""), "file_id": .string(fileID), "path": .string(fileID), "patch": .string(patch),
                                      "binary": .bool(false), "truncated": .bool(false), "observed_at": .number(1)])
        return try value.decode(FileDiff.self)
    }
}

private func detail(files: Int) -> RepositoryCommitDetail {
    RepositoryCommitDetail(sha: sha(7), short: "0000007", parents: [sha(6), sha(5)], comparedTo: sha(6), author: "Ada Lovelace",
                           time: 1_763_600_000, refs: ["HEAD -> main", "tag: v1.2"],
                           subject: "Fix the parser when a line is very long " + String(repeating: "and keeps going ", count: 6),
                           body: "A body.\n\nWith two paragraphs and a long line " + String(repeating: "of text ", count: 30),
                           files: (0..<files).map { n in
                               .init(id: n == 1 ? "bad" : "f\(n)", path: "Sources/Module\(n)/" + String(repeating: "deep/", count: n % 4) + "File\(n).swift",
                                     oldPath: n == 2 ? "Sources/Old.swift" : nil, status: n == 2 ? "R" : n == 3 ? "A" : "M",
                                     additions: n == 4 ? nil : n * 3, deletions: n == 4 ? nil : n, binary: n == 4)
                           })
}

@MainActor private func commitTab() async throws {
    let reader = FakeReader(detail: detail(files: 6))
    let model = CommitDetailModel(projectID: "p", sha: sha(7), client: { reader })
    await model.load()
    try check(model.detail?.files.count == 6 && model.error == nil, "the commit loads")
    // Only files on screen and open are read, one at a time, top first.
    model.section("f3").closed = true
    for id in ["f0", "f5", "bad", "f3"] { model.setShown(id, true) }
    let ready5 = await eventually { model.section("f5").loaded }
    try check(ready5, "shown files are read: \(reader.lock.withLock { reader.diffs }), "
              + ["f0", "bad", "f5"].map { "\($0) loaded \(model.section($0).loaded) error \(model.section($0).error ?? "-")" }.joined(separator: "; "))
    try check(reader.lock.withLock { reader.diffs } == ["f0", "bad", "f5"], "read top first, closed ones skipped: \(reader.diffs)")
    try check(reader.lock.withLock { reader.most } == 1, "one read at a time")
    try check(model.section("f0").rows.count == 5 && model.section("f0").pairedRows.count == 4, "rows unified and paired")
    try check(model.section("bad").error != nil && model.section("bad").loaded, "a failed read says so")
    model.setShown("f2", false)
    await pause(0.1)
    try check(!reader.lock.withLock { reader.diffs }.contains("f2"), "a file never shown isn't read")
    // Review: a failed file reads again on Try Again.
    let before = reader.lock.withLock { reader.diffs.count }
    model.retry("bad")
    let retried = await eventually { model.section("bad").loaded && reader.lock.withLock { reader.diffs.count } == before + 1 }
    try check(retried && model.section("bad").error != nil, "Try Again reads the file again")
    // Review: past 48 MiB, patches off screen are dropped and read again when shown.
    let big = FakeReader(detail: detail(files: 4), lineBytes: 10_000)
    let heavy = CommitDetailModel(projectID: "p", sha: sha(7), client: { big })
    await heavy.load()
    heavy.setShown("f0", true)
    let first = await eventually(10) { heavy.section("f0").loaded }
    heavy.setShown("f0", false); heavy.setShown("f2", true)
    let second = await eventually(10) { heavy.section("f2").loaded }
    try check(first && second && !heavy.section("f0").loaded && heavy.section("f2").file != nil,
              "an off-screen patch past the budget is dropped, the shown one kept")
    heavy.setShown("f0", true)
    let again = await eventually(10) { heavy.section("f0").loaded }
    try check(again && big.lock.withLock { big.diffs } == ["f0", "f2", "f0"], "a dropped patch is read again when shown")
    let unavailable = CommitDetailModel(projectID: "p", sha: sha(7), client: { nil })
    await unavailable.load()
    try check(unavailable.error != nil && unavailable.detail == nil, "no runtime: an error, not a spinner")
    print("PASS a commit tab: its files read as they show, top first, one at a time, closed ones not; a failure says so and reads again on Try Again; past 48 MiB off-screen patches are dropped")

    // The page at 600 pt (unified) and 1,200 pt (split offered), every file open.
    for (width, split) in [(CGFloat(600), false), (1200, true)] {
        UserDefaults.standard.set(split, forKey: "noon.changes.sideBySide")
        let page = CommitPage(model: model, fontSize: 12, openCommit: { _ in })
        let host = NSHostingView(rootView: page.frame(width: width, height: 800))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); spin(0.03) }
        let needed = NSHostingController(rootView: page).sizeThatFits(in: CGSize(width: width, height: 800))
        try check(needed.width <= width + 0.5, "the commit page needs \(needed.width) pt of \(width)")
        window.close()
    }
    UserDefaults.standard.removeObject(forKey: "noon.changes.sideBySide")
    try check(RepositoryHistoryText.showing(detail(files: 6)) == "Showing 6 changed files with 33 additions and 11 deletions",
              RepositoryHistoryText.showing(detail(files: 6)))
    print("PASS the commit page lays out at 600 and 1,200 pt; its summary line")
}

@main struct RepositoryHistoryFixture {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try helpers()
            try tabs()
            try await history()
            try await commitTab()
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
