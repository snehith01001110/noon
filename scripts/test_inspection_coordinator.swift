import AtlasCore
import Foundation

private struct FixtureFailure: Error { let message: String }
private func print(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private let reviewID = Data("a.js".utf8).base64EncodedString()
private func graph(_ id: String, revision: String = "r1", logical: Bool = false) -> JSONValue {
    let areas = logical ? ["old", "new"] : ["dir:\(id):Lg"]
    return .object(["schema_version": .number(1), "project_id": .string(id), "revision": .string(revision),
                    "observed_at": .number(42), "head_commit": .string("source-head"), "coverage": .string("inventory_only"),
                    "supported_scope": .string("fixture"), "diagnostics": .array([]), "file_count": .number(1),
                    "areas": .array(areas.map { .object(["id": .string($0), "name": .string($0), "kind": .string(logical ? "logical" : "directory"), "file_count": .number(1)]) }),
                    "edges": .array([])])
}
private func changes(_ id: String, files: [String] = [reviewID]) -> JSONValue {
    .object(["session_id": .string(id), "base_commit": .string("exact-creation"), "head_commit": .string("later"),
             "observed_at": .number(42), "files": .array(files.map {
        .object(["id": .string($0), "path": .string("a.js"), "status": .string("M"), "binary": .bool(false)])
    })])
}
private func preflight(_ id: String, result: String = "clean") -> JSONValue {
    .object(["session_id": .string(id), "source_ref": .string("refs/heads/atlas/\(id)"), "source_commit": .string("source"),
             "base_commit": .string("exact-creation"), "workspace_on_session_branch": .bool(true), "excluded_uncommitted": .number(0),
             "target_ref": .string("refs/heads/main"), "target_commit": .string("target"), "target_checkout": .string("project_root"),
             "merge_base": .string("exact-creation"), "result": .string(result), "reason": .null, "conflicts": .array([]),
             "conflicts_truncated": .bool(false), "observed_at": .number(44)])
}
private func page(_ key: GraphPageKey, files: [String] = [reviewID], total: Int? = nil, next: String? = nil) -> JSONValue {
    .object(["schema_version": .number(1), "project_id": .string(key.projectID), "revision": .string(key.revision),
             "area_id": .string(key.areaID), "total_count": .number(Double(total ?? files.count)),
             "next_cursor": next.map(JSONValue.string) ?? .null, "files": .array(files.map {
        .object(["id": .string(WorkspaceFileIdentity.graphFileID(projectID: key.projectID, reviewFileID: $0)!),
                 "path": .string("same display"), "kind": .string("regular")])
    })])
}
private func session(_ id: String, project: String, state: String = "running", attention: Bool = false, integration: String? = nil) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string(project), "title": .string("Same task"),
                          "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([]),
                          "workspace": .string("/fixture/\(id)"), "branch": .string("atlas/\(id)"),
                          "state": .string(state), "created_at": .number(1), "attention": .bool(attention), "integration": integration.map(JSONValue.string) ?? .null]).decode(SessionRecord.self)
}

private actor FixtureLoader: InspectionLoading {
    var values: [InspectionKey: JSONValue] = [:]
    var failures: Set<InspectionKey> = []
    var held: Set<InspectionKey> = []
    var waiting: [InspectionKey: [CheckedContinuation<Void, Never>]] = [:]
    var history: [InspectionKey] = []
    var active = 0
    var maximumActive = 0

    func set(_ key: InspectionKey, value: JSONValue) { values[key] = value }
    func fail(_ key: InspectionKey) { failures.insert(key) }
    func hold(_ key: InspectionKey) { held.insert(key) }
    func release(_ key: InspectionKey) {
        held.remove(key)
        for continuation in waiting.removeValue(forKey: key) ?? [] { continuation.resume() }
    }
    func stats() -> (history: [InspectionKey], maximumActive: Int) { (history, maximumActive) }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        history.append(key); active += 1; maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        let value = values[key] ?? defaultValue(key), fails = failures.contains(key)
        if held.contains(key) { await withCheckedContinuation { waiting[key, default: []].append($0) } }
        await Task.yield()
        if fails { throw RuntimeFailure("Fixture project unavailable") }
        return value
    }
    private func defaultValue(_ key: InspectionKey) -> JSONValue {
        switch key {
        case .graph(let id): graph(id)
        case .changes(let id): changes(id)
        case .diff(let id, let fileID):
            .object(["session_id": .string(id), "file_id": .string(fileID), "path": .string("a.js"),
                     "patch": .string("+\(id) only\n"), "binary": .bool(false), "truncated": .bool(false), "observed_at": .number(43)])
        case .files(let key): page(key)
        case .evidence: .null
        case .integration(let id): preflight(id)
        }
    }
}

private let activityStream = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private func activityPage(_ seq: Int, requested: String?, dropped: Int = 0, gap: Bool = false,
                          reset: Bool = false, stream: String = activityStream) throws -> ActivityPage {
    try JSONValue.object(["schema_version": .number(1), "stream_id": .string(stream),
        "requested_cursor": requested.map(JSONValue.string) ?? .null, "next_cursor": .string("\(stream):\(seq)"),
        "high_watermark": .number(Double(seq)), "dropped_through": .number(Double(dropped)),
        "gap": .bool(gap), "reset": .bool(reset), "has_more": .bool(false),
        "retention_count": .number(4096), "retention_bytes": .number(8 * 1024 * 1024),
        "events": .array([.object(["seq": .number(Double(seq)), "session_id": .string("s"), "project_id": .string("a"),
            "at": .number(1), "source": .string("claude_hooks"), "kind": .string("read"), "value": .string("Read"),
            "file_id": .string(reviewID)])])]).decode(ActivityPage.self)
}
private actor FixtureActivityLoader: ActivityLoading {
    var page: ActivityPage?
    var held = false
    var waiting: CheckedContinuation<Void, Never>?
    var count = 0
    func configure(_ page: ActivityPage, hold: Bool = false) { self.page = page; held = hold }
    func calls() -> Int { count }
    func release() { held = false; waiting?.resume(); waiting = nil }
    func activity(cursor: String?) async throws -> ActivityPage {
        count += 1
        let page = page
        if held { await withCheckedContinuation { waiting = $0 } }
        guard let page else { throw RuntimeFailure("Fixture activity unavailable") }
        return page
    }
}

@MainActor private func idle(_ queue: InspectionQueue, seconds: Double = 4) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while queue.inFlightCount > 0 || queue.pendingCount > 0 {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "queue did not drain") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
@MainActor private func started(_ loader: FixtureLoader, _ key: InspectionKey) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !(await loader.stats().history.contains(key)) {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "request not started") }
        await Task.yield()
    }
}
@MainActor private func settle(_ coordinator: InspectionCoordinator, rounds: Int = 3) async throws {
    for _ in 0..<rounds { coordinator.tick(); try await idle(coordinator.queue) }
}

@MainActor private func editorDismissalMembership() async throws {
    for scenario in ["visible", "hidden", "other project"] {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        workspace.update(projectIDs: ["p", "q"], sessions: [])
        coordinator.update(projectIDs: ["p", "q"], sessions: [])
        try await idle(coordinator.queue)
        let area = "dir:p:Lg", selectedProject = scenario == "other project" ? "q" : "p"
        workspace.select(.area(projectID: selectedProject, areaID: "dir:\(selectedProject):Lg"))
        if selectedProject == "q" {
            coordinator.setExpandedAreas(["dir:q:Lg"], projectID: "q")
            try await idle(coordinator.queue)
        }
        // Hold the first uncached page so early dismissal cannot be masked by completed inventory.
        let first = GraphPageKey(projectID: "p", revision: "r1", areaID: area, cursor: nil)
        let second = GraphPageKey(projectID: "p", revision: "r1", areaID: area, cursor: "next")
        await loader.set(.files(first), value: page(first, total: 2, next: "next"))
        await loader.set(.files(second), value: page(second, files: [Data("b.js".utf8).base64EncodedString()], total: 2))
        await loader.hold(.files(first))
        if scenario == "hidden" { workspace.hideDetails() }
        coordinator.setExpandedAreas([area], projectID: "p")
        try await started(loader, .files(first))
        let selection = workspace.state.selection
        coordinator.restoreAreaMembershipAfterEditing(projectID: "p")
        await loader.release(.files(first)); try await idle(coordinator.queue)
        try await settle(coordinator, rounds: 5)
        let history = await loader.stats().history
        if scenario == "visible" {
            try check(history.contains(.files(second)), "editor dismissal stopped visible inspector pagination")
            try check(coordinator.memberships["p"]?.filesByArea[area]?.count == 2 &&
                      coordinator.memberships["p"]?.completeAreas.contains(area) == true,
                      "visible inspector membership did not finish after editor dismissal")
        } else {
            try check(!history.contains(.files(second)), "dismissal requested files for a hidden or unrelated inspector")
            if scenario == "other project" {
                try check(coordinator.memberships["q"]?.completeAreas.contains("dir:q:Lg") == true,
                          "closing another project's editor lost visible inspector membership")
            }
        }
        try check(workspace.state.selection == selection && workspace.sessions.isEmpty,
                  "editor dismissal changed selection or session ownership")
        coordinator.shutdown()
        print("PASS editor dismissal membership: \(scenario)")
    }
}

@main struct InspectionCoordinatorFixture {
    @MainActor static func main() async throws {
        try await editorDismissalMembership()
        try await queueFixtures()
        try await cacheFixtures()
        try await activityFixtures()
        try await activityRecoveryAdmissionFixture()
        try await integrationFixtures()
        if let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] { try await realRuntimeFixture(binary) }
        else { print("SKIP real runtime responsiveness: set ATLAS_RUNTIME") }
    }

    @MainActor static func integrationFixtures() async throws {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, integrationAvailable: true)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        let sessions = [try session("s0", project: "a"), try session("s1", project: "a")]
        workspace.update(projectIDs: ["a"], sessions: sessions); coordinator.update(projectIDs: ["a"], sessions: sessions)
        workspace.select(.session("s0")); workspace.setDetailTab(.changes, sessionID: "s0")
        for _ in 0..<20 { try await settle(coordinator) }
        let isIntegration: (InspectionKey) -> Bool = { if case .integration = $0 { true } else { false } }
        let timerHistory = await loader.stats().history
        try check(!timerHistory.contains(where: isIntegration), "refresh timer scheduled an integration check")
        coordinator.checkIntegration(sessionID: "s0"); try await idle(coordinator.queue)
        try check(reviews.snapshot(sessionID: "s0").integration?.result == .clean && !reviews.snapshot(sessionID: "s0").integrationChecking &&
                  reviews.snapshot(sessionID: "s1").integration == nil, "explicit check did not publish to its own session")
        // A finished merge drops the check it started from but keeps the session's review.
        let changesBefore = reviews.snapshot(sessionID: "s0").changes?.observedAt
        reviews.clearIntegration(sessionID: "s0")
        try check(reviews.snapshot(sessionID: "s0").integration == nil && reviews.snapshot(sessionID: "s0").integrationError == nil
                  && reviews.snapshot(sessionID: "s0").changes?.observedAt == changesBefore, "clearing a merged check changed other review state")
        await loader.fail(.integration("s0"))
        coordinator.checkIntegration(sessionID: "s0"); try await idle(coordinator.queue)
        try check(reviews.snapshot(sessionID: "s0").integration == nil && reviews.snapshot(sessionID: "s0").integrationError != nil,
                  "failed check retained an answer for commits that may have moved")
        await loader.set(.integration("s1"), value: preflight("someone-else"))
        coordinator.checkIntegration(sessionID: "s1"); try await idle(coordinator.queue)
        try check(reviews.snapshot(sessionID: "s1").integration == nil && reviews.snapshot(sessionID: "s1").integrationError != nil,
                  "mismatched session identity was published")
        await loader.set(.integration("s1"), value: preflight("s1", result: "future_result"))
        coordinator.checkIntegration(sessionID: "s1"); try await idle(coordinator.queue)
        try check(reviews.snapshot(sessionID: "s1").integration == nil, "unknown result was accepted")
        let before = await loader.stats().history.count
        coordinator.checkIntegration(sessionID: "missing"); try await idle(coordinator.queue)
        let disabled = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader)
        disabled.update(projectIDs: ["a"], sessions: sessions)
        try await idle(disabled.queue)
        let disabledBefore = await loader.stats().history.count
        disabled.checkIntegration(sessionID: "s0"); try await idle(disabled.queue)
        let after = await loader.stats().history.count
        try check(after == disabledBefore && disabledBefore >= before && !disabled.isCheckingIntegration(sessionID: "s0"),
                  "check ran for an unknown session or without the runtime capability")
        await loader.hold(.integration("s0"))
        coordinator.checkIntegration(sessionID: "s0"); try await started(loader, .integration("s0"))
        try check(coordinator.isCheckingIntegration(sessionID: "s0") && reviews.snapshot(sessionID: "s0").integrationChecking,
                  "in-flight check not reported")
        coordinator.update(projectIDs: ["a"], sessions: [sessions[1]])
        await loader.release(.integration("s0")); try await idle(coordinator.queue)
        try check(reviews.snapshots["s0"] == nil, "removed session revived by a late integration result")
        print("PASS integration checks run only on request, bind session identity, clear on failure and reject late results")
    }

    @MainActor static func queueFixtures() async throws {
        let loader = FixtureLoader(), queue = InspectionQueue(loader: loader, maximumPending: 12)
        await loader.hold(.graph("block-a")); await loader.hold(.graph("block-b"))
        var published: [InspectionKey] = []
        queue.onResult = { key, _ in published.append(key) }
        queue.enqueue(.graph("block-a"), projectID: "a", priority: .background)
        queue.enqueue(.graph("block-b"), projectID: "b", priority: .background)
        try await started(loader, .graph("block-a")); try await started(loader, .graph("block-b"))
        for _ in 0..<1000 {
            queue.enqueue(.graph("block-a"), projectID: "a", priority: .selected)
            queue.enqueue(.graph("block-a"), projectID: "a", priority: .selected, force: true)
        }
        try check(queue.inFlightCount == 2 && queue.pendingCount == 1, "identical refreshes multiplied work")
        for id in ["p", "q", "r"] { queue.enqueue(.graph(id), projectID: id, priority: .background) }
        for index in 0..<40 { queue.enqueue(.diff(sessionID: "selected", fileID: "\(index)"), projectID: "hot", priority: .selected) }
        try check(queue.pendingCount == 12, "queue capacity was not enforced")
        await loader.release(.graph("block-a")); await loader.release(.graph("block-b"))
        try await idle(queue)
        let stats = await loader.stats()
        try check(stats.maximumActive == 2 && queue.maximumObservedInFlight == 2, "more than two actual requests")
        try check(stats.history.filter { $0 == .graph("block-a") }.count == 2 &&
                  published.filter { $0 == .graph("block-a") }.count == 1, "superseded generation was published")
        let afterBlocks = Array(stats.history.dropFirst(2))
        for (index, id) in ["p", "q", "r"].enumerated() {
            let position = afterBlocks.firstIndex(of: .graph(id))!
            try check(position <= (index + 1) * 4 - 1, "selected work starved background project")
        }
        var consecutive = 0
        for key in afterBlocks {
            if case .diff = key { consecutive += 1 }
            else { consecutive = 0 }
            if afterBlocks.suffix(from: afterBlocks.firstIndex(of: key)!).contains(.graph("r")) {
                try check(consecutive <= 3, "background fairness quota exceeded")
            }
        }
        print("PASS global two-request cap, bounded coalescing, one follow-up, selected priority and project fairness")

        let lateLoader = FixtureLoader(), lateQueue = InspectionQueue(loader: lateLoader)
        await lateLoader.hold(.graph("removed"))
        var lateResults: [InspectionKey] = []
        lateQueue.onResult = { key, _ in lateResults.append(key) }
        lateQueue.enqueue(.graph("removed"), projectID: "removed", priority: .background)
        try await started(lateLoader, .graph("removed"))
        lateQueue.invalidate { $0 == .graph("removed") }
        lateQueue.enqueue(.graph("kept"), projectID: "kept", priority: .selected)
        try check(lateQueue.inFlightCount == 2, "invalidation prematurely freed an executing RPC slot")
        await lateLoader.release(.graph("removed")); try await idle(lateQueue)
        try check(lateResults == [.graph("kept")], "removed identity was revived by late response")
        print("PASS invalidation retains the executing slot and rejects late publication")
    }

    @MainActor static func cacheFixtures() async throws {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        let sessions = try (0..<8).map { try session("s\($0)", project: ["a", "b", "c"][$0 % 3]) }
        workspace.update(projectIDs: ["a", "b", "c"], sessions: sessions)
        await loader.hold(.graph("a")); await loader.hold(.graph("b"))
        coordinator.update(projectIDs: ["a", "b", "c"], sessions: sessions)
        try await started(loader, .graph("a")); try await started(loader, .graph("b"))
        let beforeFlood = await loader.stats().history.count
        let pendingBeforeFlood = coordinator.queue.pendingCount
        for _ in 0..<500 { coordinator.tick() }
        let afterFlood = await loader.stats().history.count
        try check(coordinator.queue.inFlightCount == 2 && coordinator.queue.pendingCount == pendingBeforeFlood &&
                  afterFlood == beforeFlood, "three projects/eight sessions duplicated requests")
        await loader.release(.graph("a")); await loader.release(.graph("b"))
        try await settle(coordinator)
        let stats = await loader.stats()
        try check(stats.history.filter { if case .changes = $0 { true } else { false } }.count == 8,
                  "map/detail consumers fetched changes independently")
        try check(coordinator.graphs.count == 3 && reviews.snapshots.count == 8 &&
                  coordinator.attributions["a"]?.filesByArea["dir:a:Lg"]?.count == 3 &&
                  coordinator.attributions["b"]?.filesByArea["dir:b:Lg"]?.count == 3 &&
                  coordinator.attributions["c"]?.filesByArea["dir:c:Lg"]?.count == 2, "project overlays were incomplete")
        print("PASS three projects/eight sessions share changes and membership without redraw-triggered requests")

        workspace.select(.session("s0")); workspace.setDetailTab(.changes, sessionID: "s0")
        try await settle(coordinator)
        try check(reviews.snapshot(sessionID: "s0").diff?.sessionID == "s0", "selected diff was not loaded")
        await loader.fail(.graph("a"))
        coordinator.refreshGraph(projectID: "a"); try await idle(coordinator.queue)
        try check(coordinator.graphs["a"]?.snapshot?.revision == "r1" && coordinator.graphs["a"]?.error != nil &&
                  coordinator.graphs["b"]?.snapshot?.revision == "r1" && coordinator.graphs["b"]?.error == nil,
                  "failing project blanked good cached graphs")
        print("PASS selected review priority and stale graph isolation")

        let newID = Data("new.js".utf8).base64EncodedString()
        await loader.set(.changes("s1"), value: changes("s1", files: [reviewID, newID]))
        coordinator.refreshReview(sessionID: "s1"); try await idle(coordinator.queue)
        try check(coordinator.attributions["b"]?.unmatchedFilesBySession["s1"] == [newID],
                  "new file inherited source folder membership")
        try check(coordinator.attributions["b"]?.potentialOverlaps.count == 1, "shared edits were not counted as potential overlap")
        print("PASS workspace-only changes and exact-identity potential overlaps")

        let budgetLoader = FixtureLoader(), budgetWorkspace = WorkspaceModel(), budgetReviews = SessionReviewModel()
        let budget = InspectionCoordinator(workspace: budgetWorkspace, reviews: budgetReviews, loader: budgetLoader,
                                           graphByteLimit: 2000, reviewByteLimit: 1800, membershipByteLimit: 1000,
                                           projectMembershipByteLimit: 100)
        var history = sessions
        history += try (0..<30).map { try session("history-\($0)", project: "a", state: "stopped") }
        budgetWorkspace.update(projectIDs: ["a", "b", "c"], sessions: history)
        budgetWorkspace.select(.session("history-29"))
        budget.update(projectIDs: ["a", "b", "c"], sessions: history)
        try await settle(budget)
        let budgetStats = await budgetLoader.stats()
        try check(!budgetStats.history.contains(.changes("history-0")) &&
                  budgetStats.history.contains(.changes("history-29")), "all historical workspaces were rescanned")
        try check(budgetReviews.snapshots.values.reduce(0, { $0 + $1.changesCost + $1.diffCost }) <= 1800 &&
                  budgetReviews.snapshot(sessionID: "history-29").changes != nil, "budget evicted selected review or exceeded bytes")
        try check(budget.graphs.values.reduce(0, { $0 + $1.cost }) <= 2000 &&
                  budget.memberships.values.reduce(0, { $0 + $1.cost }) <= 1000, "graph/membership budget exceeded")
        try check(budget.memberships.values.contains { $0.limitError != nil }, "membership limit was hidden")
        print("PASS cache bytes, selected retention, visible membership limit and selective history refresh")

        try await revisionFixtures()
        let errorLoader = FixtureLoader(), errorWorkspace = WorkspaceModel(), errorReviews = SessionReviewModel()
        let errorCache = InspectionCoordinator(workspace: errorWorkspace, reviews: errorReviews, loader: errorLoader,
                                               projectMembershipByteLimit: 90)
        errorWorkspace.update(projectIDs: ["p"], sessions: [try session("s", project: "p")])
        await errorLoader.set(.graph("p"), value: graph("p", logical: true))
        for area in ["old", "new"] {
            await errorLoader.fail(.files(GraphPageKey(projectID: "p", revision: "r1", areaID: area, cursor: nil)))
        }
        errorCache.update(projectIDs: ["p"], sessions: [try session("s", project: "p")])
        try await settle(errorCache)
        try check(errorCache.memberships["p"]?.limitError != nil && errorCache.memberships["p"]?.errors.count == 1 &&
                  errorCache.memberships["p"]?.cost == 81, "failure messages escaped the membership cache budget")
        errorCache.shutdown()
        print("PASS failed membership messages consume budget and stop unbounded error accumulation")
        coordinator.shutdown(); budget.shutdown()
    }

    @MainActor static func revisionFixtures() async throws {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        let sessions = try [session("s", project: "p")]
        workspace.update(projectIDs: ["p"], sessions: sessions)
        await loader.set(.graph("p"), value: graph("p", logical: true))
        let old1 = GraphPageKey(projectID: "p", revision: "r1", areaID: "old", cursor: nil)
        let new1 = GraphPageKey(projectID: "p", revision: "r1", areaID: "new", cursor: nil)
        await loader.set(.files(old1), value: page(old1))
        await loader.set(.files(new1), value: page(new1, files: []))
        coordinator.update(projectIDs: ["p"], sessions: sessions); try await settle(coordinator)
        try check(coordinator.attributions["p"]?.filesByArea["old"]?["s"]?.count == 1, "initial logical membership missing")
        let old2 = GraphPageKey(projectID: "p", revision: "r2", areaID: "old", cursor: nil)
        let new2 = GraphPageKey(projectID: "p", revision: "r2", areaID: "new", cursor: nil)
        await loader.set(.graph("p"), value: graph("p", revision: "r2", logical: true))
        await loader.set(.files(old2), value: page(old2, files: []))
        await loader.set(.files(new2), value: page(new2))
        await loader.hold(.files(new2))
        coordinator.refreshGraph(projectID: "p"); try await idle(coordinator.queue)
        coordinator.tick(); try await started(loader, .files(new2))
        try await Task.sleep(for: .milliseconds(20))
        try check(coordinator.attributions["p"]?.filesByArea["old"]?["s"]?.count == 1 &&
                  coordinator.staleAttributionProjects.contains("p"), "partial revision moved the badge early")
        await loader.release(.files(new2)); try await idle(coordinator.queue)
        try check(coordinator.attributions["p"]?.filesByArea["old"] == nil &&
                  coordinator.attributions["p"]?.filesByArea["new"]?["s"]?.count == 1 &&
                  !coordinator.staleAttributionProjects.contains("p"), "logical move retained duplicate or stale badge")
        print("PASS revision staging moves logical attribution once after membership completes")

        let wrong = GraphPageKey(projectID: "p", revision: "r3", areaID: "old", cursor: nil)
        await loader.set(.graph("p"), value: graph("p", revision: "r3", logical: true))
        await loader.set(.files(wrong), value: page(wrong))
        await loader.hold(.files(wrong))
        coordinator.refreshGraph(projectID: "p"); try await idle(coordinator.queue)
        coordinator.tick(); try await started(loader, .files(wrong))
        await loader.set(.graph("p"), value: graph("p", revision: "r4", logical: true))
        coordinator.refreshGraph(projectID: "p")
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while coordinator.graphs["p"]?.snapshot?.revision != "r4" {
            if ContinuousClock.now > deadline { throw FixtureFailure(message: "new graph revision did not arrive") }
            await Task.yield()
        }
        await loader.release(.files(wrong)); try await idle(coordinator.queue)
        try check(coordinator.memberships["p"]?.revision == "r4" && coordinator.memberships["p"]?.filesByArea.isEmpty == true,
                  "late membership page revived an old graph revision")
        coordinator.shutdown()
        print("PASS stale membership pages cannot cross graph revisions")

        let pageLoader = FixtureLoader(), pageWorkspace = WorkspaceModel(), pageReviews = SessionReviewModel()
        let pages = InspectionCoordinator(workspace: pageWorkspace, reviews: pageReviews, loader: pageLoader)
        pageWorkspace.update(projectIDs: ["p"], sessions: sessions)
        let first = GraphPageKey(projectID: "p", revision: "r1", areaID: "dir:p:Lg", cursor: nil)
        let second = GraphPageKey(projectID: "p", revision: "r1", areaID: "dir:p:Lg", cursor: "next")
        await pageLoader.set(.files(first), value: page(first, total: 2, next: "next"))
        await pageLoader.set(.files(second), value: page(second, files: [Data("b.js".utf8).base64EncodedString()], total: 2, next: "next"))
        pages.update(projectIDs: ["p"], sessions: sessions); try await settle(pages)
        try check(pages.memberships["p"]?.errors["dir:p:Lg"] != nil &&
                  pages.memberships["p"]?.filesByArea["dir:p:Lg"]?.count == 1, "repeated cursor appended duplicate pages")
        let countBefore = await pageLoader.stats().history.count
        for _ in 0..<100 { pages.update(projectIDs: ["p"], sessions: sessions) }
        try await idle(pages.queue)
        let countAfter = await pageLoader.stats().history.count
        try check(countAfter == countBefore, "snapshot/redraw updates bypassed retry cooldown")
        pages.shutdown()
        print("PASS bounded pagination, repeated-cursor rejection and failure retry cooldown")
    }

    @MainActor static func activityFixtures() async throws {
        let loader = FixtureLoader(), feed = FixtureActivityLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, activityLoader: feed)
        let sessions = [try session("s", project: "a", integration: "claude_hooks")]
        workspace.update(projectIDs: ["a"], sessions: sessions)
        coordinator.update(projectIDs: ["a"], sessions: sessions)
        try await settle(coordinator)
        let positions = workspace.graphLayout
        await feed.configure(try activityPage(1, requested: nil), hold: true)
        let pending = Task { await coordinator.pollActivity() }
        while await feed.calls() < 1 { await Task.yield() }
        for _ in 0..<100 { await coordinator.pollActivity() }
        let feedCalls = await feed.calls()
        try check(feedCalls == 1, "activity polling exceeded one in-flight request")
        await feed.release(); await pending.value
        try check(coordinator.activityTargets[1]?.areaID == "dir:a:Lg" && coordinator.activityError == nil,
                  "complete exact membership did not attribute observed file")
        try check(workspace.graphLayout == positions && workspace.sessions.first?.state == .running,
                  "activity publication changed topology or lifecycle")
        print("PASS activity feed one in-flight request, exact file attribution and stable topology")

        let newKey = InspectionKey.files(GraphPageKey(projectID: "a", revision: "r2", areaID: "new", cursor: nil))
        let oldKey = GraphPageKey(projectID: "a", revision: "r2", areaID: "old", cursor: nil)
        await loader.set(.graph("a"), value: graph("a", revision: "r2", logical: true))
        await loader.set(.files(oldKey), value: page(oldKey, files: []))
        await loader.hold(newKey)
        coordinator.refreshGraph(projectID: "a"); try await idle(coordinator.queue)
        coordinator.tick(); try await started(loader, newKey)
        try check(coordinator.activityTargets[1]?.areaID == nil, "old membership survived graph revision change")
        await loader.release(newKey); try await settle(coordinator)
        try check(coordinator.activityTargets[1]?.areaID == "new" && coordinator.activityTargets[1]?.revision == "r2",
                  "regrouped activity did not use current membership")
        print("PASS activity membership is withheld during revision change and follows regrouping")

        let layout = workspace.graphLayout
        await feed.configure(try activityPage(6, requested: coordinator.activity.cursor, dropped: 5, gap: true))
        await coordinator.pollActivity()
        let firstToken = coordinator.activityRecoveryToken!
        coordinator.update(projectIDs: ["a"], sessions: sessions)
        try check(coordinator.activityRecoveryToken == firstToken, "a possibly older snapshot cleared recovery")
        await feed.configure(try activityPage(1, requested: coordinator.activity.cursor, reset: true,
                                              stream: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"))
        await coordinator.pollActivity()
        let newerToken = coordinator.activityRecoveryToken!
        let reviewCount = await loader.stats().history.filter { $0 == .changes("s") }.count
        coordinator.completeActivityRecovery(token: firstToken); try await idle(coordinator.queue)
        try check(coordinator.activityRecoveryToken == newerToken, "snapshot in flight swallowed a newer recovery")
        let newReviewCount = await loader.stats().history.filter { $0 == .changes("s") }.count
        try check(newReviewCount > reviewCount,
                  "gap recovery did not refresh authoritative workspace review")
        coordinator.completeActivityRecovery(token: newerToken)
        try check(coordinator.activityRecoveryToken == nil && workspace.graphLayout == layout,
                  "gap recovery moved graph or remained uncleared")
        let cursor = coordinator.activity.cursor
        await feed.configure(try activityPage(2, requested: cursor, stream: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"), hold: true)
        let before = await feed.calls()
        let late = Task { await coordinator.pollActivity() }
        while await feed.calls() == before { await Task.yield() }
        coordinator.shutdown(); await feed.release(); await late.value
        try check(coordinator.activity.cursor == cursor && coordinator.activityError == nil,
                  "late activity response published after shutdown")
        print("PASS gap snapshot tokens, workspace refresh and shutdown discard without topology changes")
    }

    @MainActor static func activityRecoveryAdmissionFixture() async throws {
        let loader = FixtureLoader(), feed = FixtureActivityLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, activityLoader: feed)
        let sessions = [try session("s", project: "a", integration: "claude_hooks")]
        workspace.update(projectIDs: ["a"], sessions: sessions)
        coordinator.update(projectIDs: ["a"], sessions: sessions)
        try await settle(coordinator)
        await feed.configure(try activityPage(1, requested: nil)); await coordinator.pollActivity()
        await feed.configure(try activityPage(6, requested: coordinator.activity.cursor, dropped: 5, gap: true))
        await coordinator.pollActivity()
        await loader.hold(.graph("block-one")); await loader.hold(.graph("block-two"))
        coordinator.queue.enqueue(.graph("block-one"), projectID: "a", priority: .background)
        coordinator.queue.enqueue(.graph("block-two"), projectID: "a", priority: .background)
        try await started(loader, .graph("block-one")); try await started(loader, .graph("block-two"))
        for index in 0..<64 { coordinator.queue.enqueue(.graph("filler-\(index)"), projectID: "a", priority: .background) }
        let countBefore = await loader.stats().history.filter { $0 == .changes("s") }.count
        coordinator.completeActivityRecovery(token: coordinator.activityRecoveryToken!)
        coordinator.queue.invalidate { if case .graph(let id) = $0 { return id != "a" }; return false }
        await loader.release(.graph("block-one")); await loader.release(.graph("block-two"))
        try await idle(coordinator.queue)
        coordinator.tick(); try await idle(coordinator.queue)
        let countAfter = await loader.stats().history.filter { $0 == .changes("s") }.count
        coordinator.shutdown()
        try check(countAfter > countBefore, "full queue silently dropped activity recovery refresh")
        print("PASS activity recovery retries admission after a full inspection queue")
    }

    @MainActor static func realRuntimeFixture(_ binary: String) async throws {
        let fixtureRoot = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("build/test-fixtures", isDirectory: true)
        print("Atlas application fixture directory: \(fixtureRoot.path)")
        let root = fixtureRoot.appendingPathComponent("atlas-g07-real-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ repo: URL, _ args: [String]) throws -> String {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo.path] + args; process.standardOutput = output; process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw RuntimeFailure(String(decoding: data, as: UTF8.self)) }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
        do {
            try await client.handshake()
            var repos: [String: URL] = [:], indexBefore: [String: Data] = [:]
            for number in 0..<3 {
                let repo = root.appendingPathComponent("repo-\(number)")
                try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
                _ = try git(repo, ["init", "-q", "-b", "main"])
                _ = try git(repo, ["config", "user.email", "atlas-tests@example.invalid"])
                _ = try git(repo, ["config", "user.name", "Atlas Tests"])
                try Data("initial\n".utf8).write(to: repo.appendingPathComponent("a.js"))
                _ = try git(repo, ["add", "."]); _ = try git(repo, ["commit", "-qm", "creation"])
                let id = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string!
                repos[id] = repo; indexBefore[id] = try Data(contentsOf: repo.appendingPathComponent(".git/index"))
            }
            let projects = repos.keys.sorted()
            var ids: [String] = []
            for number in 0..<8 {
                let id = UUID().uuidString.lowercased(); ids.append(id)
                _ = try await client.request("session.start", params: .object([
                    "id": .string(id), "project_id": .string(projects[number % 3]), "title": .string("G07 shell \(number)"),
                    "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([])
                ]))
                let deadline = ContinuousClock.now.advanced(by: .seconds(12))
                while try await client.snapshot().sessions.first(where: { $0.id == id })?.state != .running {
                    if ContinuousClock.now > deadline { throw FixtureFailure(message: "fixture shell failed to start") }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            func terminalText(_ id: String) async throws -> String {
                var after: Int64 = 0, text = ""
                for _ in 0..<64 {
                    let page = try await client.request("session.output", params: .object(["id": .string(id), "after": .number(Double(after))])).decode(OutputPage.self)
                    if page.chunks.isEmpty { return text }
                    for chunk in page.chunks {
                        guard let data = Data(base64Encoded: chunk.data), chunk.seq > after else {
                            throw FixtureFailure(message: "invalid fixture terminal page")
                        }
                        text += String(decoding: data, as: UTF8.self); after = chunk.seq
                    }
                }
                throw FixtureFailure(message: "fixture terminal output exceeded page budget")
            }
            let markerCommand = Data("atlas_g11_marker=retained; printf 'G11_PID:%s:%s\\n' \"$$\" \"$atlas_g11_marker\"\n".utf8).base64EncodedString()
            _ = try await client.request("session.input", params: .object(["id": .string(ids[0]), "data": .string(markerCommand)]))
            var initialTerminal = ""
            for _ in 0..<100 {
                initialTerminal = try await terminalText(ids[0])
                if initialTerminal.range(of: "G11_PID:[0-9]+:retained", options: .regularExpression) != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard let initialMatch = initialTerminal.range(of: "G11_PID:[0-9]+:retained", options: .regularExpression) else {
                throw FixtureFailure(message: "live shell did not establish PID/marker: \(initialTerminal.debugDescription)")
            }
            let initialPIDMarker = String(initialTerminal[initialMatch])
            let snapshot = try await client.snapshot()
            for value in snapshot.sessions { try Data("edited \(value.id)\n".utf8).write(to: URL(fileURLWithPath: value.workspace).appendingPathComponent("a.js")) }
            var originals: [URL: Data] = [:]
            for id in projects.prefix(2) {
                let config = repos[id]!.appendingPathComponent(".git/config"), fifo = root.appendingPathComponent("blocked-\(id)")
                guard mkfifo(fifo.path, 0o600) == 0 else { throw FixtureFailure(message: "FIFO creation failed") }
                let original = try Data(contentsOf: config); originals[config] = original
                var modified = original; modified.append(Data("\n[include]\n\tpath = \(fifo.path)\n".utf8))
                try modified.write(to: config)
            }
            let workspace = WorkspaceModel(), reviews = SessionReviewModel()
            let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: RuntimeInspectionLoader(client: client), activityLoader: RuntimeActivityLoader(client: client))
            workspace.update(projectIDs: Set(projects), sessions: snapshot.sessions)
            coordinator.update(projectIDs: Set(projects), sessions: snapshot.sessions)
            try await Task.sleep(for: .milliseconds(100))
            try check(coordinator.queue.inFlightCount == 2, "real inspection queue did not fill")
            let start = ContinuousClock.now
            let supportsActivity = await client.supportsActivity()
            try check(supportsActivity, "activity capability not negotiated")
            await coordinator.pollActivity()
            try check(Set(coordinator.activity.observations.map(\.sessionID)) == Set(ids) && coordinator.activityError == nil,
                      "bounded activity feed blocked behind repository scans or lost ownership")
            let command = Data("printf 'G07_CONTROL_INPUT\\n'\n".utf8).base64EncodedString()
            _ = try await client.request("session.input", params: .object(["id": .string(ids[0]), "data": .string(command)]))
            var output = ""
            while !output.contains("G07_CONTROL_INPUT\r\n") {
                output = try await terminalText(ids[0])
                if ContinuousClock.now - start > .seconds(2) { throw FixtureFailure(message: "terminal input blocked behind scans") }
                try await Task.sleep(for: .milliseconds(10))
            }
            _ = try await client.request("session.stop", params: .object(["id": .string(ids[7])]))
            while try await client.snapshot().sessions.first(where: { $0.id == ids[7] })?.state != .stopped {
                if ContinuousClock.now - start > .seconds(2) { throw FixtureFailure(message: "Stop/snapshot blocked behind scans") }
                try await Task.sleep(for: .milliseconds(10))
            }
            let repeatCommand = Data("printf 'G11_PID:%s:%s\\n' \"$$\" \"$atlas_g11_marker\"\n".utf8).base64EncodedString()
            _ = try await client.request("session.input", params: .object(["id": .string(ids[0]), "data": .string(repeatCommand)]))
            var repeated = false
            for _ in 0..<100 {
                let text = try await terminalText(ids[0])
                if text.components(separatedBy: initialPIDMarker).count >= 3 { repeated = true; break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try check(repeated, "activity and blocked inspection changed live shell PID/marker")
            print("PASS retained live shell \(initialPIDMarker) during activity and two blocked repository scans")
            let controlDuration = ContinuousClock.now - start
            try check(coordinator.queue.inFlightCount == 2, "blocked scans had already finished before controls")
            for (config, original) in originals { try original.write(to: config) }
            try await idle(coordinator.queue, seconds: 12)
            for id in projects { coordinator.refreshGraph(projectID: id) }
            try await settle(coordinator)
            let final = try await client.snapshot()
            try check(final.sessions.filter { $0.state == .running }.count == 7 &&
                      final.sessions.filter { $0.state == .stopped }.count == 1, "inspection work changed another session lifecycle")
            try check(coordinator.queue.maximumObservedInFlight == 2 && reviews.snapshots.count == 8 &&
                      coordinator.graphs.values.filter { $0.snapshot != nil }.count == 3, "real three-project/eight-session refresh incomplete")
            for (id, repo) in repos {
                try check(try Data(contentsOf: repo.appendingPathComponent(".git/index")) == indexBefore[id], "inspection changed source index")
                try check(try String(contentsOf: repo.appendingPathComponent("a.js"), encoding: .utf8) == "initial\n", "inspection changed source file")
                try check(try git(repo, ["status", "--porcelain"]).isEmpty, "source fixture is dirty")
            }
            coordinator.shutdown(); try await client.shutdown()
            print("PASS real three-project/eight-PTY queue; input, Stop and snapshots responsive during two blocked Git scans (\(controlDuration))")
            print("G07/G11-A: 16 application inspection fixtures passed including real runtime acceptance")
        } catch {
            try? await client.shutdown()
            throw error
        }
    }
}
