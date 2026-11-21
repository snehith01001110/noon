import AppKit
import AtlasCore
import SwiftUI

// GP4: the project's Repository tab and its model, off screen (no window is shown). A
// fake runner stands in for the runtime's operations and a fake loader for its status
// reads: which states show what, which buttons are enabled, the confirmation's
// command, layout at 340, 500 and 900 pt and in a short pane with a long failure and
// 200 files, the status polls (only while the tab shows; 30 s for the navigator), the
// operation polls (every 500 ms while it runs, then stop), and late replies dropped.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw FixtureFailure(message: message) }
        return self
    }
}

// MARK: Data

private let longBranch = "feature/" + String(repeating: "a-very-long-branch-name-", count: 6) + "end"
private func commits(_ count: Int) -> [RepositoryStatus.Commit] {
    (0..<count).map { index in
        let sha = String(format: "%040x", count - index)
        let parent = String(format: "%040x", count - index - 1)
        return RepositoryStatus.Commit(sha: sha, short: String(sha.suffix(7)),
                                       subject: index == 0 ? String(repeating: "A long subject that keeps going ", count: 8) : "Commit \(index)",
                                       author: index % 3 == 0 ? "Ada Lovelace-Byron of a Very Long Name" : "Ada",
                                       time: 1_761_700_000 - Int64(index * 3600), parents: [parent],
                                       refs: index == 0 ? ["HEAD -> main", "origin/main", "tag: v1.0.0-really-long-tag-name", "fork/main"] : [])
    }
}
private func branches(_ count: Int) -> [RepositoryStatus.Branch] {
    [RepositoryStatus.Branch(name: "main", sha: "1", upstream: "origin/main", ahead: 2, behind: 1, current: true, checkedOutAt: "/repo"),
     RepositoryStatus.Branch(name: "atlas/11111111-2222-3333-4444-555555555555", sha: "2", checkedOutAt: "/data/workspaces/1111", taskID: "t1"),
     RepositoryStatus.Branch(name: longBranch, sha: "3", upstream: "origin/" + longBranch, upstreamGone: true)]
        + (0..<max(0, count - 3)).map { RepositoryStatus.Branch(name: "topic-\($0)", sha: "\($0)", upstream: "origin/topic-\($0)", ahead: $0, behind: 0) }
}
private func status(branch: String? = "main", detached: Bool = false, upstream: RepositoryStatus.Upstream? = .init(remote: "origin", branch: "main", ref: "origin/main", ahead: 2, behind: 1),
                    dirty: RepositoryStatus.Dirty = .init(untracked: 4), commitCount: Int = 60, branchCount: Int = 40,
                    observedAt: Int64 = 10, operation: RepositoryOperation? = nil, origin: Bool = true) -> RepositoryStatus {
    RepositoryStatus(head: String(format: "%040x", commitCount), branch: branch, detached: detached, upstream: upstream,
                     remotes: origin ? [.init(name: "origin", url: "https://example.com/" + String(repeating: "deep/", count: 30) + "repo.git"),
                                        .init(name: "fork", url: "git@github.com:someone/repo.git")] : [],
                     dirty: dirty, commits: commits(commitCount), branches: branches(branchCount), remoteBranches: 12,
                     lastFetch: 1_761_700_000_000, operation: operation, observedAt: observedAt)
}
private func record(_ kind: RepositoryOperationKind = .pull, _ state: RepositoryOperation.State, id: String = "op", cancellable: Bool = false,
                    reason: String? = nil, detail: String? = nil, paths: [String] = [], output: String? = nil, startedAt: Int64 = 100,
                    changed: RepositoryOperation.Changed? = nil, branch: String? = nil) -> RepositoryOperation {
    RepositoryOperation(operationID: id, operation: kind, branch: branch, state: state, startedAt: startedAt,
                        command: kind == .pull ? "git fetch --prune origin && git merge --ff-only origin/main" : "git \(kind.rawValue)",
                        output: output, reason: reason, detail: detail, changed: changed, cancellable: cancellable, paths: paths)
}

// MARK: Fakes

/// Records every call; answers `operate` from a script, and `operation` from a list
/// of records (the last repeats). Holds `operate` while `hold` is set.
private actor FakeRunner: RepositoryOperating {
    enum Call: Equatable { case operate(RepositoryOperationKind, String?), operation, cancel }
    private(set) var expectations: [RepositoryExpectation?] = []
    private(set) var calls: [(call: Call, at: ContinuousClock.Instant)] = []
    var reply: RepositoryOperateReply = .started(operationID: "op", command: "git fetch --prune origin")
    var records: [RepositoryOperation?] = []
    var hold = false
    var error: RuntimeFailure?
    private var held: [CheckedContinuation<Void, Never>] = []
    func script(reply: RepositoryOperateReply? = nil, records: [RepositoryOperation?]? = nil, hold: Bool? = nil,
                error: RuntimeFailure?? = nil) {
        if let error { self.error = error }
        if let reply { self.reply = reply }
        if let records { self.records = records }
        if let hold { self.hold = hold }
    }
    func release() { hold = false; held.forEach { $0.resume() }; held.removeAll() }
    func reset() { calls.removeAll(); expectations.removeAll() }
    func callList() -> [Call] { calls.map(\.call) }
    func sentExpectations() -> [RepositoryExpectation?] { expectations }
    func pollTimes() -> [ContinuousClock.Instant] { calls.filter { $0.call == .operation }.map(\.at) }
    func operate(projectID: String, operation: RepositoryOperationKind, branch: String?,
                 expected: RepositoryExpectation?) async throws -> RepositoryOperateReply {
        calls.append((.operate(operation, branch), .now))
        expectations.append(expected)
        if hold { await withCheckedContinuation { held.append($0) } }
        if let error { throw error }
        return reply
    }
    func operation(projectID: String) async throws -> RepositoryOperation? {
        calls.append((.operation, .now))
        guard !records.isEmpty else { return nil }
        return records.count == 1 ? records[0] : records.removeFirst()
    }
    func cancel(projectID: String) async throws -> Bool {
        calls.append((.cancel, .now)); return true
    }
}

/// Answers `.repository` with a status; can hold replies to deliver them late.
private actor StatusLoader: InspectionLoading {
    private(set) var history: [InspectionKey] = []
    var observedAt: Int64 = 10
    var hold = false
    private var held: [CheckedContinuation<Void, Never>] = []
    func set(observedAt: Int64? = nil, hold: Bool? = nil) {
        if let observedAt { self.observedAt = observedAt }
        if let hold { self.hold = hold }
    }
    func release() { hold = false; held.forEach { $0.resume() }; held.removeAll() }
    func clear() { history.removeAll() }
    func keys() -> [InspectionKey] { history }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        history.append(key)
        let observed = observedAt
        if hold { await withCheckedContinuation { held.append($0) } }
        guard case .repository = key else { throw RuntimeFailure("not a repository read") }
        let value = status(observedAt: observed)
        return try JSONValue.encode(EncodableStatus(value))
    }
}

/// The runtime's JSON for a status (the Core types decode only).
private struct EncodableStatus: Encodable {
    let status: RepositoryStatus
    init(_ status: RepositoryStatus) { self.status = status }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(status.head, forKey: Key("head")); try c.encode(status.branch, forKey: Key("branch"))
        try c.encode(status.detached, forKey: Key("detached"))
        if let upstream = status.upstream {
            var u = c.nestedContainer(keyedBy: Key.self, forKey: Key("upstream"))
            try u.encode(upstream.remote, forKey: Key("remote")); try u.encode(upstream.branch, forKey: Key("branch"))
            try u.encode(upstream.ref, forKey: Key("ref")); try u.encode(upstream.ahead, forKey: Key("ahead"))
            try u.encode(upstream.behind, forKey: Key("behind")); try u.encode(upstream.gone, forKey: Key("gone"))
        }
        var d = c.nestedContainer(keyedBy: Key.self, forKey: Key("dirty"))
        try d.encode(status.dirty.staged, forKey: Key("staged")); try d.encode(status.dirty.unstaged, forKey: Key("unstaged"))
        try d.encode(status.dirty.unmerged, forKey: Key("unmerged")); try d.encode(status.dirty.untracked, forKey: Key("untracked"))
        var list = c.nestedUnkeyedContainer(forKey: Key("commits"))
        for commit in status.commits {
            var e = list.nestedContainer(keyedBy: Key.self)
            try e.encode(commit.sha, forKey: Key("sha")); try e.encode(commit.short, forKey: Key("short"))
            try e.encode(commit.subject, forKey: Key("subject")); try e.encode(commit.author, forKey: Key("author"))
            try e.encode(commit.time, forKey: Key("time")); try e.encode(commit.parents, forKey: Key("parents"))
            try e.encode(commit.refs, forKey: Key("refs"))
        }
        try c.encode(status.observedAt, forKey: Key("observed_at"))
    }
    struct Key: CodingKey {
        var stringValue: String; var intValue: Int? { nil }
        init(_ value: String) { stringValue = value }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

@MainActor private func idle(_ queue: InspectionQueue) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while queue.inFlightCount > 0 || queue.pendingCount > 0 {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "queue did not drain") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
@MainActor private func waitUntil(_ message: String, seconds: Double = 5, _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while await !condition() {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: message) }
        try await Task.sleep(for: .milliseconds(5))
    }
}
private func session(_ id: String, project: String, archived: Bool = false) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string(project), "title": .string("Task"), "provider": .string("Shell"),
                          "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/\(id)"),
                          "branch": .string("atlas/\(id)"), "state": .string("running"), "created_at": .number(1),
                          "attention": .bool(false), "archived": .bool(archived)]).decode(SessionRecord.self)
}
private func repositoryKeys(_ keys: [InspectionKey], _ project: String = "p") -> Int {
    keys.filter { $0 == .repository(project) }.count
}

// MARK: Status polls

/// The Repository tab's status: every 5 s while it shows, 30 s for the selected or
/// focused project otherwise (the navigator's ⇡⇣), never for other projects; late
/// (older) replies are dropped; nothing without the capability.
@MainActor private func statusPolls() async throws {
    let loader = StatusLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
    let repository = RepositoryModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, repository: repository)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    let sessions = [try session("s0", project: "q")]
    workspace.update(projectIDs: ["p", "q", "r"], sessions: sessions); coordinator.update(projectIDs: ["p", "q", "r"], sessions: sessions)
    // Without repository_panel_v1: no tab, no reads.
    workspace.select(.project("p"))
    let start = Date()
    coordinator.tick(now: start); try await idle(coordinator.queue)
    let reads1 = repositoryKeys(await loader.keys())
    try check(reads1 == 0 && !workspace.repositoryAvailable, "a status was read without the capability")
    coordinator.setRepositoryAvailable(true)
    try check(workspace.repositoryAvailable && workspace.detailContent == .selection(.project("p")) && coordinator.shownRepositoryProjectID == "p",
              "the selected project's Repository isn't shown")
    coordinator.tick(now: start); try await idle(coordinator.queue)
    let reads2 = repositoryKeys(await loader.keys())
    try check(reads2 == 1 && repository.status("p") != nil, "the shown tab wasn't read")
    // Each tick is timed from the last read's end (which the coordinator stamps with
    // the real clock): 5 s while shown.
    func ticked(after seconds: Double, _ project: String = "p") async throws -> Int {
        coordinator.tick(now: Date().addingTimeInterval(seconds)); try await idle(coordinator.queue)
        return repositoryKeys(await loader.keys(), project)
    }
    for (offset, expected) in [(2.0, 1), (4.5, 1), (5.2, 2), (4.5, 2), (5.2, 3)] {
        let count = try await ticked(after: offset)
        try check(count == expected, "\(offset) s after the last read: \(count) reads, expected \(expected)")
    }
    // Browse Files (WB2: the Explorer) keeps the project selected and its Repository shown.
    workspace.showProject("p", tab: .files)
    try check(workspace.explorerVisible && workspace.state.selection == .project("p") && coordinator.shownRepositoryProjectID == "p",
              "Browse Files changed the Repository's poll: \(String(describing: coordinator.shownRepositoryProjectID))")
    // Hidden details: 30 s.
    workspace.hideDetails()
    for (offset, expected) in [(6.0, 3), (25.0, 3), (31.0, 4)] {
        let count = try await ticked(after: offset)
        try check(count == expected, "hidden details, \(offset) s after the last read: \(count) reads, expected \(expected)")
    }
    // A task of project q selected, nothing focused: q every 30 s, p and r never.
    await loader.clear()
    workspace.select(.session("s0"))
    try check(coordinator.shownRepositoryProjectID == nil && coordinator.backgroundRepositoryProjectIDs == ["q"],
              "a task's selection polls \(coordinator.backgroundRepositoryProjectIDs)")
    for offset in [0.0, 6.0, 12.0] { _ = try await ticked(after: offset, "q") }
    let keys = await loader.keys()
    try check(repositoryKeys(keys, "q") == 1 && repositoryKeys(keys, "p") == 0 && repositoryKeys(keys, "r") == 0,
              "after selecting a task: \(keys)")
    // Nothing selected or focused: no reads at all.
    await loader.clear()
    workspace.select(.none)
    for offset in [0.0, 40.0] { _ = try await ticked(after: offset) }
    let none = await loader.keys().filter { if case .repository = $0 { return true }; return false }
    try check(none.isEmpty, "repository reads with nothing selected: \(none)")
    // Nothing selected with a project scope (WB2): the details pane shows that project's
    // Repository, read at once and every 5 s; All projects again: none.
    workspace.focus(.project("r")); if !workspace.detailsVisible { workspace.toggleDetails() }
    try check(workspace.detailContent == .repository(projectID: "r") && workspace.detailsVisible && coordinator.shownRepositoryProjectID == "r",
              "the scoped project's Repository isn't shown with nothing selected: \(String(describing: workspace.detailContent))")
    await loader.clear()
    for (offset, expected) in [(0.0, 1), (5.2, 2)] {
        let count = try await ticked(after: offset, "r")
        try check(count == expected, "the scoped project, \(offset) s: \(count) reads, expected \(expected)")
    }
    workspace.focus(.allProjects)
    try check(workspace.detailContent == nil && !workspace.detailsVisible && coordinator.shownRepositoryProjectID == nil,
              "All projects with nothing selected still shows a Repository")
    // Late replies: an older observation never replaces a newer one.
    repository.publishStatus(status(observedAt: 500, operation: nil), projectID: "p", cost: 10)
    repository.publishStatus(status(branch: "stale", observedAt: 400), projectID: "p", cost: 10)
    try check(repository.status("p")?.branch == "main" && repository.status("p")?.observedAt == 500, "an older status replaced a newer one")
    // A queued read for a project removed meanwhile is dropped, and its data with it.
    workspace.select(.project("p"))
    await loader.set(observedAt: 900, hold: true)
    coordinator.refreshRepository(projectID: "p")
    try await waitUntil("the read didn't start") { coordinator.queue.inFlightCount == 1 }
    workspace.update(projectIDs: ["q"], sessions: sessions); coordinator.update(projectIDs: ["q"], sessions: sessions)
    await loader.release(); try await idle(coordinator.queue)
    try check(repository.status("p") == nil, "a removed project's late status was kept")
    print("PASS status polls: 5 s while the tab shows, 30 s for the selected or focused project, never otherwise; late and removed replies dropped")
}

// MARK: Operations

/// Operate, the 500 ms polls while it runs (and none after), its end refreshing the
/// status, Cancel only while cancellable, refusals, local timeouts, late replies after
/// a reconnect, and the quit check.
@MainActor private func operations() async throws {
    let runner = FakeRunner()
    let repository = RepositoryModel()
    var ended: [String] = []
    repository.onOperationEnded = { ended.append($0) }
    repository.publishStatus(status(), projectID: "p", cost: 1)
    // Without the capability nothing runs.
    repository.operate(projectID: "p", operation: .fetch)
    let early = await runner.callList()
    try check(repository.starting.isEmpty && early.isEmpty, "an operation ran without repository_operations_v1")
    repository.connect(runner: runner, available: true)

    // A fetch that runs about 1.3 s: polled every 500 ms, then not again.
    let running = record(.fetch, .running, cancellable: true, output: "$ git fetch --prune origin\n")
    await runner.script(reply: .started(operationID: "op", command: "git fetch --prune origin"),
                        records: [running, running, running, record(.fetch, .succeeded, changed: .init(upstreamBefore: "a", upstreamAfter: "b"))])
    repository.operate(projectID: "p", operation: .fetch)
    try check(repository.starting["p"] == .fetch && repository.isBusy("p"), "no starting state")
    repository.operate(projectID: "p", operation: .push)
    try await waitUntil("the operation never ended") { !repository.isTracking("p") && repository.operation("p")?.state == .succeeded }
    let calls = await runner.callList()
    try check(calls.filter { if case .operate = $0 { return true }; return false }.count == 1, "a second operate ran while busy: \(calls)")
    let polls = await runner.pollTimes()
    try check(polls.count == 4, "polled \(polls.count) times for a 4-record run")
    for (a, b) in zip(polls, polls.dropFirst()) {
        let gap = b - a
        try check(gap >= .milliseconds(450) && gap < .milliseconds(900), "polls \(gap) apart")
    }
    try check(ended == ["p"], "its end didn't refresh the status: \(ended)")
    try await Task.sleep(for: .milliseconds(1200))
    let later = await runner.pollTimes()
    try check(later.count == 4, "polling continued after the operation ended")
    let banner = try repository.banner("p").unwrap("no banner after a fetch")
    try check(banner.tone == .success && banner.headline == "Fetched. origin/main has new commits.", "banner \(banner)")
    repository.dismissBanner("p")
    try check(repository.banner("p") == nil, "dismissed banner stayed")

    // Cancel only while cancellable.
    await runner.reset()
    let updating = record(.pull, .running, id: "op2", cancellable: false)
    await runner.script(reply: .started(operationID: "op2", command: "git merge"), records: [updating, updating, record(.pull, .cancelled, id: "op2", reason: "cancelled")])
    repository.operate(projectID: "p", operation: .pull)
    try await waitUntil("no running record") { repository.operation("p")?.operationID == "op2" && repository.operation("p")?.state == .running && !(repository.operation("p")?.cancellable ?? true) }
    repository.cancel(projectID: "p")
    try await waitUntil("the pull never ended") { !repository.isTracking("p") }
    let sent = await runner.callList()
    try check(!sent.contains(.cancel), "Cancel was sent while updating files")
    await runner.reset()
    await runner.script(reply: .started(operationID: "op3", command: "git push"), records: [record(.push, .running, id: "op3", cancellable: true)])
    repository.operate(projectID: "p", operation: .push)
    try await waitUntil("no cancellable record") { repository.operation("p")?.operationID == "op3" && repository.operation("p")?.cancellable == true }
    repository.cancel(projectID: "p")
    try check(repository.operation("p")?.cancellable == false, "Cancel stayed offered after a click")
    try await waitUntil("cancel wasn't sent") { await runner.callList().contains(.cancel) }
    await runner.script(records: [record(.push, .cancelled, id: "op3", reason: "cancelled", detail: "Stopped on request")])
    try await waitUntil("the push never ended") { !repository.isTracking("p") }

    // A refusal: a banner, nothing tracked.
    await runner.reset()
    await runner.script(reply: .refused(reason: "dirty", detail: "x", paths: [], path: nil))
    repository.operate(projectID: "p", operation: .pull)
    try await waitUntil("no refusal") { repository.banner("p")?.headline == RepositoryText.reasonText(reason: "dirty", detail: nil) }
    try check(!repository.isTracking("p") && !repository.isBusy("p"), "a refusal is tracked or busy")

    // A local timeout: the polls find how it went.
    await runner.reset()
    await runner.script(records: [record(.fetch, .running, id: "op4", startedAt: 300), record(.fetch, .succeeded, id: "op4", startedAt: 300)],
                        error: .some(RuntimeFailure("Starting the operation is taking longer than expected; Noon shows it once Git starts.", code: "local_timeout")))
    repository.operate(projectID: "p", operation: .fetch)
    try await waitUntil("a timed-out start wasn't followed") { repository.operation("p")?.operationID == "op4" && repository.operation("p")?.state == .succeeded }
    try check(repository.notices["p"] == nil && repository.banner("p")?.headline == "Fetched.", "the timeout's notice stayed: \(String(describing: repository.banner("p")))")
    await runner.script(error: .some(nil))

    // Late replies after a reconnect are dropped.
    await runner.reset()
    await runner.script(reply: .started(operationID: "late", command: "git fetch"), records: [record(.fetch, .running, id: "late", cancellable: true)], hold: true)
    repository.operate(projectID: "p", operation: .fetch)
    try await waitUntil("operate wasn't sent") { await runner.callList().count == 1 }
    repository.connect(runner: runner, available: true)
    await runner.release()
    try await Task.sleep(for: .milliseconds(200))
    try check(repository.operation("p")?.operationID != "late" && !repository.isTracking("p") && repository.starting.isEmpty,
              "a reply from before the reconnect was used")

    // Status replies: a running operation is tracked; an older one never replaces a newer one.
    await runner.reset()
    let detached = record(.switch, .runningDetached, id: "op5", startedAt: 500, branch: "topic")
    await runner.script(records: [detached, record(.switch, .succeeded, id: "op5", startedAt: 500, branch: "topic")])
    repository.publishStatus(status(observedAt: 2000, operation: detached), projectID: "p", cost: 1)
    try check(repository.operation("p")?.state == .runningDetached && repository.isBusy("p"), "a running_detached status wasn't adopted")
    try check(RepositoryText.quitAlert(writes: [], operations: repository.running.map {
        RepositoryOperationInProgress(project: "atlas", operation: $0.operation, updatingFiles: $0.updatingFiles) })?.title
        == "A branch switch is updating files in “atlas”", "the quit check didn't see Git finishing")
    try await waitUntil("the restart's operation wasn't followed") { repository.operation("p")?.state == .succeeded }
    repository.publishStatus(status(observedAt: 3000, operation: record(.fetch, .succeeded, id: "older", startedAt: 100)), projectID: "p", cost: 1)
    try check(repository.operation("p")?.operationID == "op5", "an older operation replaced the newer one")
    repository.publishStatus(status(observedAt: 3100, operation: detached), projectID: "p", cost: 1)
    try check(repository.operation("p")?.state == .succeeded, "an ended operation went back to running")
    try check(repository.running.isEmpty, "the quit check sees an ended operation")
    // The review's probe: a push running when the task service restarts. The new
    // runtime knows nothing of it (fetches and pushes leave no marker): its poll
    // answers nothing, and the push ends with an unknown outcome instead of keeping
    // the project busy (buttons disabled, Cancel, the quit check) until Noon relaunches.
    let lost = RepositoryModel()
    var lostEnded: [String] = []
    lost.onOperationEnded = { lostEnded.append($0) }
    let before = FakeRunner()
    lost.connect(runner: before, available: true, exact: true)
    await before.script(records: [record(.push, .running, id: "push-1", cancellable: true, startedAt: 700)])
    lost.publishStatus(status(observedAt: 700, operation: record(.push, .running, id: "push-1", cancellable: true, startedAt: 700)), projectID: "p", cost: 1)
    try check(lost.isBusy("p") && lost.running.count == 1, "the running push wasn't held")
    lost.disconnect()
    let restarted = FakeRunner()
    await restarted.script(records: [nil])
    lost.connect(runner: restarted, available: true, exact: true)
    try await waitUntil("a push the new runtime doesn't know stayed running") { !(lost.operation("p")?.state.isRunning ?? true) }
    try check(lost.operation("p")?.state == .unknown && !lost.isBusy("p") && lost.running.isEmpty
              && !RepositoryHeader.showsCancel(lost.operation("p")), "the lost push: \(String(describing: lost.operation("p")))")
    try check(RepositoryHeader.actions(lost.status("p")!, busy: lost.isBusy("p")).fetch.enabled, "Fetch stayed disabled")
    try check(lost.banner("p")?.headline.contains("restarted while this push ran") == true
              && lost.banner("p")?.headline.contains("git log @{u}") == true, "banner \(String(describing: lost.banner("p")))")
    try check(RepositoryText.quitAlert(writes: [], operations: lost.running.map {
        RepositoryOperationInProgress(project: "atlas", operation: $0.operation, updatingFiles: $0.updatingFiles) }) == nil,
              "quitting still asks about the lost push")
    try check(lostEnded == ["p"], "its end didn't refresh the status")
    // Also when only a status (with no operation) arrives after the restart.
    let second = RepositoryModel()
    let secondRunner = FakeRunner()
    await secondRunner.script(records: [record(.fetch, .running, id: "f-1", cancellable: true, startedAt: 800)])
    second.connect(runner: secondRunner, available: true)
    second.publishStatus(status(observedAt: 800, operation: record(.fetch, .running, id: "f-1", cancellable: true, startedAt: 800)), projectID: "p", cost: 1)
    second.disconnect()
    second.connect(runner: secondRunner, available: true)
    await secondRunner.script(records: [nil])
    second.publishStatus(status(observedAt: 900, operation: nil), projectID: "p", cost: 1)
    try await waitUntil("a status without the fetch didn't end it") { second.operation("p")?.state == .unknown && !second.isBusy("p") }
    second.disconnect(); lost.disconnect()

    // What a confirmation sends reaches the runner.
    await runner.reset()
    let shown = RepositoryExpectation(branch: "main", head: String(repeating: "a", count: 40), upstream: "origin/main")
    await runner.script(reply: .refused(reason: "head_moved", detail: "main is now at bbbbbbb, not aaaaaaa as confirmed", paths: [], path: nil))
    repository.connect(runner: runner, available: true, exact: true)
    repository.operate(projectID: "p", operation: .push, expected: shown)
    try await waitUntil("the push wasn't sent") { await runner.sentExpectations().count == 1 }
    let sentExpected = await runner.sentExpectations()
    try check(sentExpected == [shown], "the push sent \(sentExpected)")
    try await waitUntil("no refusal") { repository.banner("p")?.headline == RepositoryText.reasonText(reason: "head_moved", detail: nil) }
    try check(repository.banner("p")?.details.first?.contains("bbbbbbb") == true, "the refusal's detail was dropped")

    repository.disconnect()
    try check(!repository.operationsAvailable, "disconnect left operations available")
    print("PASS operations: one at a time, polled every 500 ms while running and not after, Cancel only while cancellable, refusals, late replies dropped, the quit check, a push lost in a restart ends, confirmations reach the runner")
}

// MARK: Layout

@MainActor private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
@MainActor private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { descendants(view).compactMap { $0 as? T } }

@MainActor private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

private struct Hosted {
    let host: NSView
    let window: NSWindow
    let needed: CGSize
}
@MainActor private func hosted<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> Hosted {
    let root = view.frame(width: width, height: height)
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    for _ in 0..<5 { host.layoutSubtreeIfNeeded(); spin(0.03) }
    let needed = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: height))
    return Hosted(host: host, window: window, needed: needed)
}
/// Nothing outside a scroll view's clip passes the pane.
@MainActor private func withinBounds(_ shown: Hosted, width: CGFloat, height: CGFloat, _ name: String) throws {
    func scrolled(_ view: NSView) -> Bool {
        var parent = view.superview
        while let next = parent { if next is NSClipView { return true }; parent = next.superview }
        return false
    }
    try check(shown.needed.width <= width + 0.5, "\(name): needs \(shown.needed.width) pt of \(width)")
    for view in descendants(shown.host) where !view.isHidden && !scrolled(view) {
        let box = view.convert(view.bounds, to: shown.host)
        try check(box.minY >= -0.5 && box.maxY <= height + 0.5 && box.minX >= -0.5 && box.maxX <= width + 0.5,
                  "\(name): \(type(of: view)) at \(box) passes the \(width)×\(height) pane")
    }
}

@MainActor private func pane(_ repository: RepositoryModel, mergeOrder: [String]? = nil) -> some View {
    RepositoryPane(projectID: "p", model: repository, projectName: "atlas",
                   agent: { $0 == "t1" ? RepositoryAgentLabel(slot: 2, title: "Fix the parser") : nil },
                   taskIsLive: { $0 == "t1" }, showTask: { _ in }, mergeOrder: mergeOrder)
}

/// Each state at 340, 500 and 900 pt: what shows, which buttons are enabled, no overflow.
@MainActor private func states() async throws {
    let runner = FakeRunner()
    func model(_ value: RepositoryStatus, _ operation: RepositoryOperation? = nil, operations: Bool = true) async -> RepositoryModel {
        let repository = RepositoryModel()
        repository.setPanelAvailable(true)
        if operations { repository.connect(runner: runner, available: true) }
        var shown = value
        if let operation { shown = RepositoryStatus(head: value.head, branch: value.branch, detached: value.detached, upstream: value.upstream,
                                                     remotes: value.remotes, dirty: value.dirty, commits: value.commits, branches: value.branches,
                                                     remoteBranches: value.remoteBranches, lastFetch: value.lastFetch, operation: operation,
                                                     observedAt: value.observedAt) }
        // Running records keep polling the fake; answer with the same record.
        await runner.script(records: [operation])
        repository.publishStatus(shown, projectID: "p", cost: 1)
        return repository
    }
    let paths = (0..<200).map { "Sources/" + String(repeating: "nested-folder/", count: 6) + "file-\($0).swift" }
    let longDetail = String(repeating: "Untracked or ignored files would be overwritten or removed. ", count: 12)
    let cases: [(String, RepositoryStatus, RepositoryOperation?, [String: Bool], [String])] = [
        ("idle", status(), nil, ["Fetch": true, "Pull…": true, "Push…": true], ["origin/main"]),
        ("dirty", status(dirty: .init(staged: 1, unstaged: 2, untracked: 3)), nil, ["Fetch": true, "Pull…": false, "Push…": true], ["1 staged · 2 changed · 3 untracked"]),
        ("unpublished", status(upstream: nil), nil, ["Fetch": true, "Pull…": false, "Publish…": true], ["No upstream"]),
        ("detached", status(branch: nil, detached: true, upstream: nil), nil, ["Pull…": false, "Push…": false], ["Detached at"]),
        ("running", status(), record(.fetch, .running, cancellable: true, output: "$ git fetch\n"), ["Fetch": false, "Pull…": false, "Push…": false, "Cancel": true],
         ["Fetching…", "$ git fetch"]),
        ("updating", status(), record(.pull, .running, cancellable: false), ["Fetch": false, "Pull…": false], ["Pulling…", "can’t be cancelled"]),
        ("running_detached", status(), record(.switch, .runningDetached, branch: "topic"), ["Fetch": false], ["Switching to topic…", "Finishing after Noon restarted"]),
        ("failed with paths", status(), record(.switch, .refused, reason: "would_overwrite", detail: longDetail, paths: paths, output: String(repeating: "x\n", count: 5000), branch: "topic"),
         ["Fetch": true, "Show All 200 Files…": true, "Output…": true], ["would be overwritten"]),
        ("succeeded", status(), record(.push, .succeeded), ["Fetch": true], ["Pushed main to origin/main."]),
    ]
    for (name, value, operation, expectedButtons, expectedTexts) in cases {
        let repository = await model(value, operation)
        for width in [CGFloat(340), 500, 900] {
            let shown = hosted(pane(repository), width: width, height: 700)
            defer { shown.window.close() }
            try withinBounds(shown, width: width, height: 700, "\(name) at \(Int(width))")
            // The buttons the header draws for this state, and Cancel only while cancellable.
            let actions = RepositoryHeader.actions(repository.status("p")!, busy: repository.isBusy("p"))
            var found: [String: Bool] = [:]
            for action in [actions.fetch, actions.pull, actions.push] { found[action.title] = action.enabled }
            if RepositoryHeader.showsCancel(repository.operation("p")) { found["Cancel"] = true }
            if let banner = repository.banner("p") {
                if banner.paths.count > RepositoryBannerView.shownPaths { found["Show All \(banner.paths.count) Files…"] = true }
                if banner.output != nil { found["Output…"] = true }
            }
            for (label, enabled) in expectedButtons {
                let state = try found[label].unwrap("\(name): no \(label) button in \(found.keys.sorted())")
                try check(state == enabled, "\(name): \(label) is \(state ? "enabled" : "disabled")")
            }
            if operation?.cancellable != true || operation?.state != .running { try check(found["Cancel"] == nil, "\(name): Cancel offered while not cancellable") }
            // What the strip and header say.
            var words = [RepositoryText.dirtySummary(value.dirty), value.upstream?.ref ?? "No upstream", value.detached ? "Detached at" : value.branch ?? ""]
            if let operation = repository.operation("p"), operation.state.isRunning {
                words += [RepositoryText.running(operation.operation, branch: operation.branch), "$ " + (operation.command ?? "")]
                if operation.state == .runningDetached { words.append(RepositoryText.finishingAfterRestart) }
                else if operation.updatingFiles { words.append(RepositoryText.updatingFiles) }
            } else if let banner = repository.banner("p") { words.append(banner.headline) }
            for text in expectedTexts {
                try check(words.contains { $0.contains(text) }, "\(name): no “\(text)” in \(words)")
            }
            // A running operation shows its progress; an idle pane none.
            let spinners = all(NSProgressIndicator.self, in: shown.host).count
            try check((operation?.state.isRunning == true) == (spinners > 0), "\(name) at \(Int(width)): \(spinners) progress indicators")
            // The output is behind a button, never laid out in the pane.
            try check(all(NSTextView.self, in: shown.host).allSatisfy { $0.string.count < 1000 }, "\(name): output laid out inline")
        }
        repository.disconnect()
    }
    // Without repository_operations_v1: no buttons, a sentence instead.
    let readOnly = await model(status(), operations: false)
    let shown = hosted(pane(readOnly), width: 500, height: 600)
    try check(!readOnly.operationsAvailable && shown.needed.width <= 500.5, "read-only pane offered operations")
    shown.window.close()
    print("PASS states: idle, dirty, unpublished, detached, running (Cancel), updating (no Cancel), running_detached, failed with 200 files, succeeded at 340/500/900 pt")
}

/// A removed task's branch stays in the repository, but its details can't stay open: the
/// next snapshot clears the selection (the panel opened and closed at once), so its
/// row offers no Show Task. A task still in Noon keeps it, and its selection holds.
@MainActor private func taskRows() async throws {
    let workspace = WorkspaceModel()
    let sessions = [try session("t1", project: "p"), try session("t2", project: "p", archived: true)]
    workspace.update(projectIDs: ["p"], sessions: sessions)
    workspace.select(.session("t2"))
    workspace.update(projectIDs: ["p"], sessions: sessions)
    try check(workspace.state.selection == .none, "a removed task's selection stayed: this test no longer shows the cause")
    workspace.select(.session("t1"))
    workspace.update(projectIDs: ["p"], sessions: sessions)
    try check(workspace.state.selection == .session("t1"), "a live task's selection was cleared")

    let id = "11111111-2222-3333-4444-555555555555"
    let list = [RepositoryStatus.Branch(name: "main", sha: "1", current: true),
                RepositoryStatus.Branch(name: "topic", sha: "2"),
                RepositoryStatus.Branch(name: "atlas/\(id)", sha: "3", taskID: "t1"),
                RepositoryStatus.Branch(name: "atlas/aaaaaaaa-2222-3333-4444-555555555555", sha: "4", taskID: "t2")]
    let repository = RepositoryModel()
    repository.setPanelAvailable(true)
    repository.connect(runner: FakeRunner(), available: true)
    let base = status()
    repository.publishStatus(RepositoryStatus(head: base.head, branch: base.branch, detached: base.detached, upstream: base.upstream,
                                              remotes: base.remotes, dirty: base.dirty, commits: base.commits, branches: list,
                                              remoteBranches: base.remoteBranches, lastFetch: base.lastFetch, observedAt: base.observedAt),
                             projectID: "p", cost: 1)
    try check(RepositorySections.taskToShow(list[2], liveTasks: ["t1"]) == "t1", "a live task's row has no Show Task")
    try check(RepositorySections.taskToShow(list[3], liveTasks: ["t1"]) == nil, "a removed task's row offers Show Task")
    try check(RepositorySections.taskToShow(list[1], liveTasks: ["t1"]) == nil, "a plain branch offers Show Task")
    // VoiceOver hears all a row shows; its label replaces the row's own text.
    let ahead = RepositoryStatus.Branch(name: "topic", ahead: 2, behind: 1)
    try check(RepositoryBranchRow.spokenName(ahead, agent: nil) == "topic, 2 commits to push, 1 to pull", "row name: sync state")
    let gone = RepositoryStatus.Branch(name: "old", upstream: "origin/old", upstreamGone: true)
    try check(RepositoryBranchRow.spokenName(gone, agent: nil) == "old, upstream gone", "row name: upstream gone")
    try check(RepositoryBranchRow.spokenName(list[2], agent: RepositoryAgentLabel(slot: 1, title: "Fix the parser")) == "Fix the parser",
              "row name: an agent's task")
    // GH1 review: only polls refused for want of a slot are asked again unseen.
    let slot = RuntimeFailure("Two repository reads are still pending.", code: "not_sent")
    try check(InspectionCoordinator.retriesNextTick(.repository("p"), slot)
              && InspectionCoordinator.retriesNextTick(.changes("s"), RuntimeFailure("busy", code: "busy")), "a refused poll is shown")
    try check(!InspectionCoordinator.retriesNextTick(.fileList(root: .project("p"), dirID: "", includeIgnored: false), slot),
              "a read asked for once is asked again at once (it would spin)")
    try check(!InspectionCoordinator.retriesNextTick(.repository("p"), RuntimeFailure("Not a commit ID")), "a real failure is hidden")
    // GH1: a removed task's branch isn't listed at all (it stays in the repository).
    let groups = RepositoryBranchGroups(list, liveTasks: ["t1"])
    try check((groups.own + groups.tasks).map(\.name) == ["main", "topic", "atlas/\(id)"], "a removed task's branch is listed")
    for width in [CGFloat(340), 500] {
        let shown = hosted(pane(repository), width: width, height: 700)
        defer { shown.window.close() }
        try withinBounds(shown, width: width, height: 700, "task rows at \(Int(width))")
    }
    repository.disconnect()
    print("PASS a removed task's branch isn't listed (its selection can't hold); a live task's offers Show Task, and holds")
}

/// The narrow pane in a short window (≈520 pt): a long failure with 200 files stays
/// within its bound, and the history keeps a scrolling area below it.
@MainActor private func shortPane() async throws {
    let runner = FakeRunner()
    let repository = RepositoryModel()
    repository.setPanelAvailable(true)
    repository.connect(runner: runner, available: true)
    let paths = (0..<200).map { "dir/" + String(repeating: "long-name-", count: 8) + "\($0).txt" }
    let failure = record(.pull, .failed, reason: "interrupted_update",
                         detail: String(repeating: "The update stopped partway; check whether these changes came from the update before restoring anything. ", count: 10),
                         paths: paths, output: String(repeating: "$ git merge\nerror\n", count: 3000))
    await runner.script(records: [failure])
    repository.publishStatus(status(dirty: .init(staged: 3, unstaged: 40, untracked: 9), operation: failure), projectID: "p", cost: 1)
    // ND1 review: a long merge order too, bounded as the banner is.
    let order = ["Agent 1 and Agent 2 first: they merge together with no text conflicts"]
        + (3...8).map { "Then Agent \($0): conflicts with 'main' in 2 files, Agent \($0 - 1) in 3 files; may conflict with Agent 1 (not forecast)" }
    for (width, height, merge) in [(CGFloat(340), CGFloat(520), false), (500, 520, false), (900, 480, false), (340, 420, false),
                                   (340, 520, true), (500, 520, true), (900, 480, true), (340, 420, true)] {
        let shown = hosted(pane(repository, mergeOrder: merge ? order : nil), width: width, height: height)
        defer { shown.window.close() }
        try withinBounds(shown, width: width, height: height, "short pane \(Int(width))×\(Int(height))")
        try check(shown.needed.height <= height + 0.5, "the pane needs \(shown.needed.height) pt of \(height)")
        let scrolls = all(NSScrollView.self, in: shown.host)
        try check(scrolls.count >= 2, "\(scrolls.count) scroll views (banner and sections expected)")

        let clips = scrolls.map { ($0.convert($0.bounds, to: shown.host), $0.documentView?.frame.height ?? 0) }
        let banner = try clips.min { $0.0.minY < $1.0.minY }.unwrap("no scroll views")
        let sections = try clips.max { $0.0.height < $1.0.height }.unwrap("no sections")
        try check(clips.allSatisfy { $0.0.height <= height }, "a scroll view is taller than the pane")
        try check(clips.contains { $0.0.height <= RepositoryOperationArea.maximumHeight + 0.5 && $0.0.height >= RepositoryOperationArea.minimumHeight - 0.5 },
                  "the banner isn't bounded: \(clips.map(\.0))")
        try check(sections.0.height >= RepositorySections.minimumHeight - 0.5, "the history has \(sections.0.height) pt in a \(height) pt pane")
        try check(sections.1 > sections.0.height, "the history doesn't scroll (\(sections.1) in \(sections.0.height))")
        print("  \(Int(width))×\(Int(height)): banner \(Int(banner.0.height)) pt, sections \(Int(sections.0.height)) pt of \(Int(sections.1))")
    }
    // ND1 review: in a roomy idle pane the order shows in full, its lines on
    // screen above the branches, in the list that scrolls.
    let idle = RepositoryModel()
    idle.setPanelAvailable(true)
    idle.publishStatus(status(), projectID: "p", cost: 1)
    func listHeight(_ mergeOrder: [String]?) throws -> CGFloat {
        let shown = hosted(pane(idle, mergeOrder: mergeOrder), width: 340, height: 900)
        defer { shown.window.close() }
        try withinBounds(shown, width: 340, height: 900, "roomy pane")
        let scrolls = all(NSScrollView.self, in: shown.host)
        return try scrolls.map { $0.documentView?.frame.height ?? 0 }.max().unwrap("no list")
    }
    let without = try listHeight(nil), with = try listHeight(Array(order.prefix(2)))
    try check(with - without >= 50, "the order isn't shown in full in the list (\(without) pt without, \(with) pt with)")
    print("  roomy 340×900: the list is \(Int(with - without)) pt taller with a 2-line order")
    repository.disconnect()
    print("PASS a short pane holds the header, a long failure with 200 files (bounded), and a scrolling history; a merge order scrolls with the branches")
}

/// The confirmation shows the command the runtime will run and what Push never does.
@MainActor private func confirmations() throws {
    let cases: [(RepositoryConfirmation, RepositoryStatus, [String], String)] = [
        (.push, status(), ["git push origin refs/heads/main:refs/heads/main", "Pushes only main.", RepositoryText.pushNote,
                          "origin/main has 1 commit main doesn’t"], "Push"),
        (.push, status(upstream: nil), ["git push --set-upstream origin main", "origin/main (new; becomes its upstream)"], "Publish"),
        (.pull, status(), ["git fetch --prune origin && git merge --ff-only origin/main", RepositoryText.pullNote], "Pull"),
    ]
    for (kind, value, expected, _) in cases {
        for width in [CGFloat(500)] {
            let shown = hosted(RepositoryConfirmationSheet(kind: kind, status: value, projectName: "atlas", exact: true, confirm: { _ in }), width: width, height: 520)
            defer { shown.window.close() }
            let sheet = RepositoryConfirmationSheet(kind: kind, status: value, projectName: "atlas", confirm: { _ in })
            try check(sheet.command == expected[0], "\(kind) confirmation shows \(sheet.command), expected \(expected[0])")
            // Confirming sends what the sheet shows.
            try check(sheet.expectation == RepositoryExpectation(branch: value.branch, head: value.head, upstream: value.upstream?.ref ?? ""),
                      "\(kind) confirmation sends \(sheet.expectation)")
            var confirmed: RepositoryExpectation?
            RepositoryConfirmationSheet(kind: kind, status: value, projectName: "atlas", confirm: { confirmed = $0 }).confirm(sheet.expectation)
            try check(confirmed == sheet.expectation, "the confirm closure got \(String(describing: confirmed))")
            // A v2 runtime pushes the shown commit by its id.
            let exact = RepositoryConfirmationSheet(kind: kind, status: value, projectName: "atlas", exact: true, confirm: { _ in }).command
            if kind == .push { try check(exact.contains(value.head!) && !exact.contains("refs/heads/main:"), "exact push shows \(exact)") }
            try withinBounds(shown, width: width, height: 520, "\(kind) confirmation")
            try check(shown.needed.height <= 520, "\(kind) confirmation needs \(shown.needed.height) pt")
        }
    }
    print("PASS confirmations show the exact command (push, publish, pull) and that Push is never forced")
}

/// The navigator's ⇡⇣: shown once read and out of sync; nothing otherwise.
@MainActor private func navigatorBadge() throws {
    let repository = RepositoryModel()
    func width() -> CGFloat {
        let shown = hosted(RepositoryAheadBehindBadge(projectID: "p", model: repository), width: 120, height: 20)
        defer { shown.window.close() }
        return NSHostingController(rootView: RepositoryAheadBehindBadge(projectID: "p", model: repository)).sizeThatFits(in: CGSize(width: 120, height: 20)).width
    }
    try check(width() < 1, "a badge before the status was read: \(width())")
    repository.publishStatus(status(), projectID: "p", cost: 1)
    try check(width() > 10, "no badge for a branch 2 ahead, 1 behind")
    repository.publishStatus(status(upstream: .init(remote: "origin", branch: "main", ref: "origin/main", ahead: 0, behind: 0), observedAt: 20), projectID: "p", cost: 1)
    try check(width() < 1, "a badge for a branch in sync")
    print("PASS the navigator's ⇡⇣ shows when the branch is ahead or behind")
}

@main struct RepositoryPaneFixture {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try await statusPolls()
            try await operations()
            try await states()
            try await taskRows()
            try await shortPane()
            try confirmations()
            try navigatorBadge()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
