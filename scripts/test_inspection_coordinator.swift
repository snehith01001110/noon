import AtlasCore
import Combine
import Foundation

struct FixtureFailure: Error { let message: String }
func print(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
let reviewID = Data("a.js".utf8).base64EncodedString()
private func changes(_ id: String, files: [String] = [reviewID], head: String = "later", target: String? = nil, ahead: Int? = nil,
                     observed: Double = 42) -> JSONValue {
    .object(["session_id": .string(id), "base_commit": .string("exact-creation"), "head_commit": .string(head),
             "observed_at": .number(observed), "files": .array(files.map {
        .object(["id": .string($0), "path": .string("a.js"), "status": .string("M"), "binary": .bool(false)])
    }), "target_ref": target == nil ? .null : .string("refs/heads/main"), "target_commit": target.map(JSONValue.string) ?? .null,
             "ahead": ahead.map { .number(Double($0)) } ?? .null, "behind": ahead == nil ? .null : .number(0)])
}
private func preflight(_ id: String, result: String = "clean") -> JSONValue {
    .object(["session_id": .string(id), "source_ref": .string("refs/heads/atlas/\(id)"), "source_commit": .string("source"),
             "base_commit": .string("exact-creation"), "workspace_on_session_branch": .bool(true), "excluded_uncommitted": .number(0),
             "target_ref": .string("refs/heads/main"), "target_commit": .string("target"), "target_checkout": .string("project_root"),
             "merge_base": .string("exact-creation"), "result": .string(result), "reason": .null, "conflicts": .array([]),
             "conflicts_truncated": .bool(false), "observed_at": .number(44)])
}
private func session(_ id: String, project: String, state: String = "running", attention: Bool = false, integration: String? = nil) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string(project), "title": .string("Same task"),
                          "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([]),
                          "workspace": .string("/fixture/\(id)"), "branch": .string("atlas/\(id)"),
                          "state": .string(state), "created_at": .number(1), "attention": .bool(attention), "integration": integration.map(JSONValue.string) ?? .null]).decode(SessionRecord.self)
}

actor FixtureLoader: InspectionLoading {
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
        case .changes(let id): changes(id)
        case .diff(let id, let fileID):
            .object(["session_id": .string(id), "file_id": .string(fileID), "path": .string("a.js"),
                     "patch": .string("+\(id) only\n"), "binary": .bool(false), "truncated": .bool(false), "observed_at": .number(43)])
        case .architecture: .null
        case .integration(let id): preflight(id)
        case .fileList, .file, .repository, .entityFiles, .fileFind, .highlightedFile, .highlight, .wholeMapFiles, .wholeMapFileLines, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint, .patch: .null
        }
    }
}

@MainActor func idle(_ queue: InspectionQueue, seconds: Double = 4) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while queue.inFlightCount > 0 || queue.contains(where: { _ in true }) { // both lanes (UI10)
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "queue did not drain") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
@MainActor func started(_ loader: FixtureLoader, _ key: InspectionKey) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !(await loader.stats().history.contains(key)) {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "request not started") }
        await Task.yield()
    }
}
@MainActor private func waitUntil(_ what: String, _ done: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !(await done()) {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: what) }
        await Task.yield()
    }
}
@MainActor private func settle(_ coordinator: InspectionCoordinator, rounds: Int = 3) async throws {
    for _ in 0..<rounds { coordinator.tick(); try await idle(coordinator.queue) }
}

@main struct InspectionCoordinatorFixture {
    @MainActor static func main() async throws {
        try await queueFixtures(); try await queueLaneFixtures()
        try await cacheFixtures()
        try await overlapAndPresenceFixtures()
        try await activityFixtures()
        try await coordinationFixtures()
        try await footprintFixtures()
        try await activityRecoveryAdmissionFixture()
        try await integrationFixtures()
        try await automaticMergeCheckFixtures()
        try await architectureFixtures()
        try await architectureStatusFixtures()
        try await unreadableArchitectureFixtures()
        if let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] {
            try await realRuntimeFixture(binary)
        }
        else { print("SKIP real runtime responsiveness: set ATLAS_RUNTIME") }
    }

    /// SM05/SM08: architecture reads are scheduled (the focused project first), a validated
    /// snapshot whose ID matches the header is adopted, and a failed read keeps it.
    @MainActor static func architectureFixtures() async throws {
        let vector = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Runtime/fixtures/architecture/vectors/valid-base.json")
        let publication = try ArchitecturePublication.decode(Data(contentsOf: vector))
        let read: JSONValue = .object(["job": .object(["generation": .number(7), "state": .string("idle")]),
                                       "full": .object(["publication_id": .string(publication.publicationID),
                                                        "semantic_revision": .string(publication.semanticRevision),
                                                        "tier": .string("full"), "generation": .number(7)])])
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, architectureAvailable: true)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        await loader.set(.architecture("a"), value: read)
        coordinator.architectureSnapshots.store(publication, projectID: "a")
        workspace.update(projectIDs: ["a", "b"], sessions: []); coordinator.update(projectIDs: ["a", "b"], sessions: [])
        workspace.focus(.project("a"))
        for _ in 0..<10 { try await settle(coordinator) }
        try await idle(coordinator.queue)
        let history = await loader.stats().history
        // SM08: every project's map is shown on the all-projects canvas, so each
        // project is read; the focused project first, at selected priority.
        try check(history.contains(.architecture("a")) && history.contains(.architecture("b")), "every project's architecture is read")
        try check(history.firstIndex(of: .architecture("a"))! < history.firstIndex(of: .architecture("b"))!, "the focused project's architecture is read first")
        try check(coordinator.architecture["a"]?.read?.job.state == "idle", "architecture job state published")
        try check(coordinator.architecture["a"]?.publication?.publicationID == publication.publicationID, "validated snapshot adopted")
        await loader.fail(.architecture("a"))
        coordinator.queue.enqueue(.architecture("a"), projectID: "a", priority: .selected, force: true)
        try await idle(coordinator.queue)
        try check(coordinator.architecture["a"]?.error != nil && coordinator.architecture["a"]?.publication?.publicationID == publication.publicationID,
                  "a failed read keeps the last publication")
        coordinator.update(projectIDs: ["b"], sessions: [])
        try check(coordinator.architecture["a"] == nil, "a removed project's architecture is dropped")
        print("PASS architecture reads cover every project (focused first), adopt validated snapshots and survive failed reads")
    }

    /// SM13.1: with statuses on activity pages, a read map is read again only when
    /// its job status changes; without them, interval polling continues.
    @MainActor static func architectureStatusFixtures() async throws {
        let read: JSONValue = .object(["job": .object(["generation": .number(1), "state": .string("idle")])])
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, architectureAvailable: true)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        await loader.set(.architecture("a"), value: read)
        workspace.update(projectIDs: ["a"], sessions: []); coordinator.update(projectIDs: ["a"], sessions: [])
        workspace.focus(.project("a"))
        let idle1 = ArchitectureJobStatus(generation: 1, state: "idle")
        coordinator.adoptArchitectureStatuses(["a": idle1])
        for _ in 0..<5 { try await settle(coordinator) }
        try await idle(coordinator.queue)
        func reads() async -> Int { await loader.stats().history.filter { $0 == .architecture("a") }.count }
        let first = await reads()
        try check(first >= 1 && coordinator.architecture["a"]?.read != nil, "the first status reads the map")
        // Unchanged statuses and ticks do not read again.
        for _ in 0..<5 { coordinator.adoptArchitectureStatuses(["a": idle1]); coordinator.tick() }
        try await idle(coordinator.queue)
        let unchanged = await reads()
        try check(unchanged == first, "an unchanged status read the map again")
        // A run starting and finishing each read once.
        coordinator.adoptArchitectureStatuses(["a": ArchitectureJobStatus(generation: 2, state: "running")])
        try await idle(coordinator.queue)
        coordinator.adoptArchitectureStatuses(["a": ArchitectureJobStatus(generation: 2, state: "idle")])
        try await idle(coordinator.queue)
        let changed = await reads()
        try check(changed == first + 2, "status changes did not each read the map")
        // P0.8: a run's progress moves without reading the map again; the progress
        // model (the status line's) follows it, and an idle job clears it.
        coordinator.adoptArchitectureStatuses(["a": ArchitectureJobStatus(generation: 3, state: "running", tierRunning: "structure", elapsedMs: 100,
                                                                           progress: ArchitectureProgressReport(phase: "listing"))])
        try await idle(coordinator.queue)
        let started = await reads()
        for done in [10, 20, 30] {
            coordinator.adoptArchitectureStatuses(["a": ArchitectureJobStatus(generation: 3, state: "running", tierRunning: "structure", elapsedMs: UInt64(done * 100),
                                                                               progress: ArchitectureProgressReport(phase: "reading", done: done, total: 40))])
            try await idle(coordinator.queue)
        }
        let progressed = await reads()
        try check(progressed == started && started == changed + 1, "progress read the map again")
        try check(coordinator.architectureProgress.runs["a"]?.report == ArchitectureProgressReport(phase: "reading", done: 30, total: 40),
                  "the progress model follows the statuses")
        coordinator.adoptArchitectureStatuses(["a": ArchitectureJobStatus(generation: 3, state: "idle")])
        try await idle(coordinator.queue)
        try check(coordinator.architectureProgress.runs["a"] == nil, "an idle job keeps its progress")
        // A page without statuses (older runtime) falls back to polling.
        coordinator.adoptArchitectureStatuses(nil)
        try check(coordinator.architectureStatuses == nil, "statuses not cleared without a status page")
        print("PASS architecture maps are read on status changes only, with polling as the fallback")
    }

    /// P0.6: a publication that can't be read is fetched once (the loader asks the
    /// snapshots) and reported from the snapshots' failure; the job's state stays
    /// current, and an unchanged failure publishes nothing (each write redraws).
    @MainActor static func unreadableArchitectureFixtures() async throws {
        let header: JSONValue = .object(["publication_id": .string("sha256:unreadable"), "semantic_revision": .string("sha256:r"),
                                         "tier": .string("full"), "generation": .number(3)])
        func read(_ state: String) -> JSONValue {
            .object(["job": .object(["generation": .number(3), "state": .string(state)]), "full": header])
        }
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, architectureAvailable: true)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        // What the runtime loader does with a publication that fails to decode.
        var logged = 0
        try await coordinator.architectureSnapshots.load(projectID: "a", header: try ArchitectureHeader(header),
                                                         fetch: { try ArchitecturePublication.decode(Data("{}".utf8)) },
                                                         failed: { _ in logged += 1 })
        try check(logged == 1, "the failure was logged once")
        await loader.set(.architecture("a"), value: read("idle"))
        workspace.update(projectIDs: ["a"], sessions: []); coordinator.update(projectIDs: ["a"], sessions: [])
        workspace.focus(.project("a"))
        for _ in 0..<5 { try await settle(coordinator) }
        try await idle(coordinator.queue)
        let state = coordinator.architecture["a"]
        let error = state?.error ?? ""
        try check(error.hasPrefix("Noon can’t read this project’s map ("), "the failure reported: \(error)")
        try check(ArchitectureMapStatus.from(read: state?.read, publication: state?.publication, error: state?.error).message
                  == "Couldn’t build the map. Noon can’t read this project’s map. If this keeps happening, update Noon.",
                  "plain words")
        var published = 0
        let watch = coordinator.$architecture.dropFirst().sink { _ in published += 1 }
        defer { watch.cancel() }
        for _ in 0..<3 {
            coordinator.queue.enqueue(.architecture("a"), projectID: "a", priority: .selected, force: true)
            try await idle(coordinator.queue)
        }
        try check(published == 0, "an unchanged unreadable map published \(published) times")
        await loader.set(.architecture("a"), value: read("running"))
        coordinator.queue.enqueue(.architecture("a"), projectID: "a", priority: .selected, force: true)
        try await idle(coordinator.queue)
        try check(coordinator.architecture["a"]?.read?.job.state == "running" && coordinator.architecture["a"]?.error == error,
                  "the job's state stays current beside the failure")
        print("PASS an unreadable map is reported in plain words from one fetch, with the job's state current")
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

    /// The Changes tab runs the merge check by itself, once per pair of commits.
    @MainActor static func automaticMergeCheckFixtures() async throws {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, integrationAvailable: true)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        let sessions = [try session("s0", project: "a")]
        workspace.update(projectIDs: ["a"], sessions: sessions); coordinator.update(projectIDs: ["a"], sessions: sessions)
        let isIntegration: (InspectionKey) -> Bool = { if case .integration = $0 { true } else { false } }
        let checks = { await loader.stats().history.filter(isIntegration).count }
        let observe: (JSONValue) async throws -> Void = { value in
            await loader.set(.changes("s0"), value: value)
            coordinator.refreshReview(sessionID: "s0")
            for _ in 0..<3 { try await settle(coordinator) }
        }
        // Ahead of main, but on the Terminal tab: nothing runs.
        workspace.select(.session("s0"))
        try await observe(changes("s0", head: "c1", target: "t1", ahead: 1))
        var count = await checks(); try check(count == 0, "merge check ran outside the Changes tab")
        workspace.setDetailTab(.changes, sessionID: "s0")
        for _ in 0..<3 { try await settle(coordinator) }
        count = await checks(); try check(count == 1 && reviews.snapshot(sessionID: "s0").integration?.result == .clean, "Changes tab did not check the merge once")
        // The same commits again: never twice. A moved target branch: once more.
        try await observe(changes("s0", head: "c1", target: "t1", ahead: 1))
        count = await checks(); try check(count == 1, "unchanged commits were checked again")
        try await observe(changes("s0", head: "c1", target: "t2", ahead: 1))
        count = await checks(); try check(count == 2, "moved target branch was not checked again")
        // Merged, or nothing to compare with: no check.
        try await observe(changes("s0", head: "c1", target: "t3", ahead: 0))
        try await observe(changes("s0", head: "c2"))
        count = await checks(); try check(count == 2, "a branch with nothing to merge was checked")
        // A merge attempt that didn't complete clears the answer: checked again at once.
        try await observe(changes("s0", head: "c3", target: "t4", ahead: 1))
        count = await checks(); try check(count == 3, "new commits were not checked")
        reviews.clearIntegration(sessionID: "s0")
        for _ in 0..<2 { try await settle(coordinator) }
        count = await checks(); try check(count == 4 && reviews.snapshot(sessionID: "s0").integration != nil, "a cleared check was not run again")
        // A failed check: retried after the delay, not on every tick.
        await loader.fail(.integration("s0"))
        reviews.clearIntegration(sessionID: "s0")
        for _ in 0..<2 { try await settle(coordinator) }
        count = await checks(); try check(count == 5 && reviews.snapshot(sessionID: "s0").integrationError != nil, "cleared check did not run")
        for _ in 0..<3 { try await settle(coordinator) }
        count = await checks(); try check(count == 5, "a failed check was retried on every tick")
        coordinator.tick(now: Date().addingTimeInterval(InspectionCoordinator.mergeCheckRetry + 1)); try await idle(coordinator.queue)
        count = await checks(); try check(count == 6, "a failed check was never retried")
        print("PASS the Changes tab checks the merge by itself, once per pair of commits, again when cleared, and retries failures")
    }

    @MainActor static func queueFixtures() async throws {
        let loader = FixtureLoader(), queue = InspectionQueue(loader: loader, maximumPending: 12)
        await loader.hold(.repository("block-a")); await loader.hold(.repository("block-b"))
        var published: [InspectionKey] = []
        queue.onResult = { key, _ in published.append(key) }
        queue.enqueue(.repository("block-a"), projectID: "a", priority: .background)
        queue.enqueue(.repository("block-b"), projectID: "b", priority: .background)
        try await started(loader, .repository("block-a")); try await started(loader, .repository("block-b"))
        for _ in 0..<1000 {
            queue.enqueue(.repository("block-a"), projectID: "a", priority: .selected)
            queue.enqueue(.repository("block-a"), projectID: "a", priority: .selected, force: true)
        }
        try check(queue.inFlightCount == 2 && queue.pendingCount == 1, "identical refreshes multiplied work")
        for id in ["p", "q", "r"] { queue.enqueue(.repository(id), projectID: id, priority: .background) }
        for index in 0..<40 { queue.enqueue(.diff(sessionID: "selected", fileID: "\(index)"), projectID: "hot", priority: .selected) }
        try check(queue.pendingCount == 12, "queue capacity was not enforced")
        await loader.release(.repository("block-a")); await loader.release(.repository("block-b"))
        try await idle(queue)
        let stats = await loader.stats()
        try check(stats.maximumActive == 2 && queue.maximumObservedInFlight == 2, "more than two actual requests")
        try check(stats.history.filter { $0 == .repository("block-a") }.count == 2 &&
                  published.filter { $0 == .repository("block-a") }.count == 1, "superseded generation was published")
        let afterBlocks = Array(stats.history.dropFirst(2))
        for (index, id) in ["p", "q", "r"].enumerated() {
            let position = afterBlocks.firstIndex(of: .repository(id))!
            try check(position <= (index + 1) * 4 - 1, "selected work starved background project")
        }
        var consecutive = 0
        for key in afterBlocks {
            if case .diff = key { consecutive += 1 }
            else { consecutive = 0 }
            if afterBlocks.suffix(from: afterBlocks.firstIndex(of: key)!).contains(.repository("r")) {
                try check(consecutive <= 3, "background fairness quota exceeded")
            }
        }
        print("PASS global two-request cap, bounded coalescing, one follow-up, selected priority and project fairness")

        let lateLoader = FixtureLoader(), lateQueue = InspectionQueue(loader: lateLoader)
        await lateLoader.hold(.repository("removed"))
        var lateResults: [InspectionKey] = []
        lateQueue.onResult = { key, _ in lateResults.append(key) }
        lateQueue.enqueue(.repository("removed"), projectID: "removed", priority: .background)
        try await started(lateLoader, .repository("removed"))
        lateQueue.invalidate { $0 == .repository("removed") }
        lateQueue.enqueue(.repository("kept"), projectID: "kept", priority: .selected)
        try check(lateQueue.inFlightCount == 2, "invalidation prematurely freed an executing RPC slot")
        await lateLoader.release(.repository("removed")); try await idle(lateQueue)
        try check(lateResults == [.repository("kept")], "removed identity was revived by late response")
        print("PASS invalidation retains the executing slot and rejects late publication")
    }

    /// Potential overlaps come from the tasks' change lists alone; with no window on
    /// screen the background reads pause.
    @MainActor static func overlapAndPresenceFixtures() async throws {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader)
        let sessions = try ["s0", "s1"].map { try session($0, project: "a") }
        workspace.update(projectIDs: ["a", "b"], sessions: sessions)
        coordinator.update(projectIDs: ["a", "b"], sessions: sessions)
        for _ in 0..<5 { coordinator.tick() }
        try await settle(coordinator)
        try check(coordinator.overlappingFileCounts == ["s0": 1, "s1": 1], "overlaps were not counted")
        try check(coordinator.overlapPartners["s0"]?.values.flatMap { $0 } == ["s1"]
                  && coordinator.overlapPartners["s1"]?.values.flatMap { $0 } == ["s0"], "each task names the other on the shared file")
        // With no window on screen, background reads pause and resume when one shows.
        let hidden = [try session("h0", project: "b")]
        coordinator.isPresented = { false }
        coordinator.update(projectIDs: ["a", "b"], sessions: sessions + hidden)
        try await settle(coordinator)
        let hiddenBefore = await loader.stats().history.filter { $0 == .changes("h0") }.count
        for _ in 0..<5 { coordinator.tick(now: Date().addingTimeInterval(1200)) }
        try await settle(coordinator)
        let hiddenAfter = await loader.stats().history.filter { $0 == .changes("h0") }.count
        try check(hiddenAfter == hiddenBefore, "background changes were read with no window on screen")
        coordinator.isPresented = { true }
        coordinator.tick(now: Date().addingTimeInterval(1200)); try await settle(coordinator)
        let resumed = await loader.stats().history
        try check(resumed.contains(.changes("h0")), "background reads did not resume when a window showed")
        // The overlaps go with the project.
        coordinator.update(projectIDs: ["b"], sessions: hidden)
        try check(coordinator.overlappingFileCounts.isEmpty && coordinator.overlapPartners.isEmpty, "a removed project kept its overlaps")
        coordinator.shutdown()
        print("PASS overlaps from change lists; reads pause with no window")
    }

    @MainActor static func cacheFixtures() async throws {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        let sessions = try (0..<8).map { try session("s\($0)", project: ["a", "b", "c"][$0 % 3]) }
        workspace.update(projectIDs: ["a", "b", "c"], sessions: sessions)
        for session in sessions { await loader.hold(.changes(session.id)) }
        coordinator.update(projectIDs: ["a", "b", "c"], sessions: sessions)
        try await waitUntil("two requests started") { await loader.stats().history.count == 2 }
        let beforeFlood = await loader.stats().history.count
        let pendingBeforeFlood = coordinator.queue.pendingCount
        for _ in 0..<500 { coordinator.tick() }
        let afterFlood = await loader.stats().history.count
        try check(coordinator.queue.inFlightCount == 2 && coordinator.queue.pendingCount == pendingBeforeFlood &&
                  afterFlood == beforeFlood, "three projects/eight sessions duplicated requests")
        for session in sessions { await loader.release(.changes(session.id)) }
        try await settle(coordinator)
        let stats = await loader.stats()
        try check(stats.history.filter { if case .changes = $0 { true } else { false } }.count == 8,
                  "map/detail consumers fetched changes independently")
        try check(reviews.snapshots.count == 8 && coordinator.overlappingFileCounts.count == 8 &&
                  coordinator.overlapPartners["s0"]?[reviewID] == ["s3", "s6"] && coordinator.overlapPartners["s1"]?[reviewID] == ["s4", "s7"] &&
                  coordinator.overlapPartners["s2"]?[reviewID] == ["s5"], "a project's overlaps were incomplete or crossed projects")
        print("PASS three projects/eight sessions share changes without redraw-triggered requests")

        reviews.previewMode = .file; workspace.select(.session("s0")); workspace.setDetailTab(.changes, sessionID: "s0")  // PL8: File mode reads the one diff
        try await settle(coordinator)
        try check(reviews.snapshot(sessionID: "s0").diff?.sessionID == "s0", "selected diff was not loaded")
        await loader.fail(.changes("s3"))
        coordinator.refreshReview(sessionID: "s3"); try await idle(coordinator.queue)
        try check(reviews.snapshot(sessionID: "s3").changes != nil && reviews.snapshot(sessionID: "s3").changesError != nil &&
                  reviews.snapshot(sessionID: "s0").changesError == nil && coordinator.overlapPartners["s0"]?[reviewID] == ["s3", "s6"],
                  "a failed read blanked good cached changes")
        let countBefore = await loader.stats().history.filter { $0 == .changes("s3") }.count
        for _ in 0..<100 { coordinator.update(projectIDs: ["a", "b", "c"], sessions: sessions) }
        try await idle(coordinator.queue)
        let countAfter = await loader.stats().history.filter { $0 == .changes("s3") }.count
        try check(countAfter == countBefore, "snapshot/redraw updates bypassed the retry cooldown")
        print("PASS selected review priority, stale changes kept and failure retry cooldown")

        let newID = Data("new.js".utf8).base64EncodedString()
        await loader.set(.changes("s1"), value: changes("s1", files: [reviewID, newID], observed: 43))
        coordinator.refreshReview(sessionID: "s1"); try await idle(coordinator.queue)
        try check(coordinator.overlappingFileCounts["s1"] == 1 && coordinator.overlapPartners["s1"]?[newID] == nil,
                  "a file only one task changed was counted as an overlap")
        await loader.set(.changes("s4"), value: changes("s4", files: [newID], observed: 44))
        coordinator.refreshReview(sessionID: "s4"); try await idle(coordinator.queue)
        try check(coordinator.overlapPartners["s1"] == [reviewID: ["s7"], newID: ["s4"]], "overlaps didn't follow a task's new changes")
        print("PASS exact-identity potential overlaps follow new changes")

        let budgetLoader = FixtureLoader(), budgetWorkspace = WorkspaceModel(), budgetReviews = SessionReviewModel()
        let budget = InspectionCoordinator(workspace: budgetWorkspace, reviews: budgetReviews, loader: budgetLoader, reviewByteLimit: 1800)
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
        print("PASS cache bytes, selected retention and selective history refresh")
        coordinator.shutdown(); budget.shutdown()
    }

    /// CO4: a project's coordination is read when its page revision or its base moves
    /// while it has two tasks, at most every `coordinationInterval` and one read a
    /// project at a time; a failure is asked again after the interval, doubled for
    /// each failure in a row, and keeps what is shown.
    @MainActor static func coordinationFixtures() async throws {
        let loader = FixtureLoader(), feed = FixtureActivityLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, activityLoader: feed)
        let one = [try session("s", project: "a")], two = one + [try session("t", project: "a")]
        workspace.update(projectIDs: ["a"], sessions: one)
        coordinator.update(projectIDs: ["a"], sessions: one)
        try await settle(coordinator)
        func key(_ revision: Int) -> InspectionKey { .coordination(CoordinationRequest(projectID: "a", revision: revision)) }
        func reply(_ shared: Int) -> JSONValue {
            .object(["status": .string("complete"), "tasks": .array([]), "truncated": .bool(false),
                     "pairs": .array([.object(["a": .string("s"), "b": .string("t"), "live": .bool(true),
                                               "paths": .object(["count": .number(Double(shared)), "top": .array([]),
                                                                 "delete_modify": .number(0)])])])])
        }
        var seq = 0
        func counts(_ revision: Int, base: Int? = nil, forecasts: Int? = nil) async throws {
            seq += 1
            let codegraph: JSONValue = base.map { .object(["a": .object(["state": .string("complete"),
                                                                       "generation": .number(Double($0))])]) } ?? .null
            var entry: [String: JSONValue] = ["revision": .number(Double(revision)), "pairs": .number(1), "warnings": .number(0)]
            if let forecasts { entry["forecasts"] = .number(Double(forecasts)) }
            await feed.configure(try activityPage(seq, requested: coordinator.activity.cursor, codegraph: codegraph,
                coordination: .object(["a": .object(entry)])))
            await coordinator.pollActivity()
        }
        func reads() async -> [InspectionKey] {
            await loader.stats().history.filter { if case .coordination = $0 { return true }; return false }
        }
        func shown() -> Int? { coordinator.coordination["a"]?.pairs.first?.sharedCount }
        let start = Date()
        var read: [InspectionKey] = []
        for revision in 1...6 { await loader.set(key(revision), value: reply(revision)) }
        try await counts(1)
        coordinator.tick(now: start); try await settle(coordinator)
        read = await reads()
        try check(read.isEmpty && coordinator.coordination.isEmpty, "a project with one task was read")
        workspace.update(projectIDs: ["a"], sessions: two)
        coordinator.update(projectIDs: ["a"], sessions: two)
        coordinator.tick(now: start); try await settle(coordinator)
        read = await reads()
        try check(read == [key(1)] && shown() == 1, "two tasks' coordination wasn't read: \(read)")
        try await counts(2)
        coordinator.tick(now: start.addingTimeInterval(1)); try await settle(coordinator)
        read = await reads()
        try check(read == [key(1)], "a moved revision was read before the interval")
        coordinator.tick(now: start.addingTimeInterval(4)); try await settle(coordinator)
        read = await reads()
        try check(read == [key(1), key(2)] && shown() == 2, "a moved revision wasn't read after the interval")
        // A failure keeps what is shown; it is asked again after 6 s, then 12 s.
        await loader.fail(key(3))
        try await counts(3)
        coordinator.tick(now: start.addingTimeInterval(8)); try await settle(coordinator)
        coordinator.tick(now: start.addingTimeInterval(12)); try await settle(coordinator)
        read = await reads()
        try check(read.count == 3 && shown() == 2, "a failed read replaced the shown coordination or was retried within 6 s")
        coordinator.tick(now: start.addingTimeInterval(14.5)); try await settle(coordinator)
        coordinator.tick(now: start.addingTimeInterval(24)); try await settle(coordinator)
        read = await reads()
        try check(read.count == 4, "a failed read wasn't retried after 6 s, or was within 12 s: \(read.count)")
        // One read a project at a time: a newer revision waits for the one running.
        await loader.hold(key(4))
        try await counts(4)
        coordinator.tick(now: start.addingTimeInterval(27)); try await started(loader, key(4))
        try await counts(5)
        coordinator.tick(now: start.addingTimeInterval(31)); try await Task.sleep(for: .milliseconds(50))
        read = await reads()
        try check(read.count == 5, "a second read started while one ran: \(read)")
        await loader.release(key(4)); try await settle(coordinator)
        try check(shown() == 4, "the running read's reply wasn't shown")
        coordinator.tick(now: start.addingTimeInterval(35)); try await settle(coordinator)
        read = await reads()
        try check(read.last == key(5) && shown() == 5, "the newer revision wasn't read after the running one")
        // A new base (CO2's dependencies follow it) is read again, revision unchanged.
        try await counts(5, base: 2)
        coordinator.tick(now: start.addingTimeInterval(39)); try await settle(coordinator)
        read = await reads()
        try check(read.count == 7 && read.last == key(5), "a new base wasn't read again: \(read.count)")
        // CO5 review: a finished forecast is read again, the revision unchanged.
        try await counts(5, base: 2, forecasts: 1)
        coordinator.tick(now: start.addingTimeInterval(47)); try await settle(coordinator)
        read = await reads()
        try check(read.count == 8 && read.last == key(5), "a finished forecast wasn't read: \(read.count)")
        // A page without counts keeps what is shown; back to one task, nothing is.
        await feed.configure(try activityPage(seq + 1, requested: coordinator.activity.cursor, coordination: .object([:])))
        await coordinator.pollActivity(); seq += 1
        coordinator.tick(now: start.addingTimeInterval(51)); try await settle(coordinator)
        try check(shown() == 5, "a page without counts cleared what was shown")
        workspace.update(projectIDs: ["a"], sessions: one)
        coordinator.update(projectIDs: ["a"], sessions: one)
        coordinator.tick(now: start.addingTimeInterval(55)); try await settle(coordinator)
        try check(coordinator.coordination.isEmpty, "a project down to one task kept its coordination")
        // One task is read once forecasts exist: its forecast into the branch.
        try await counts(6, base: 2, forecasts: 2)
        coordinator.tick(now: start.addingTimeInterval(59)); try await settle(coordinator)
        try check(shown() == 6, "a single task's forecast wasn't read")
        print("PASS coordination read on a moved revision or base with two tasks, rate-limited, one at a time, retried with backoff")
    }

    /// ND4: a wanted footprint is read once a key, again for a new key (the task's
    /// changes moved), one a task at a time, and goes with its task. A failure is
    /// asked again only after a backoff (ND4 review: it looped), and no longer
    /// once unwanted.
    @MainActor static func footprintFixtures() async throws {
        let loader = FixtureLoader(), feed = FixtureActivityLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, activityLoader: feed)
        let tasks = [try session("s", project: "a")]
        workspace.update(projectIDs: ["a"], sessions: tasks)
        coordinator.update(projectIDs: ["a"], sessions: tasks)
        try await settle(coordinator)
        // No coordination counts: the key's revision part is -1.
        func key(_ k: String) -> InspectionKey { .footprint(FootprintRequest(sessionID: "s", key: "\(k):-1")) }
        func reply(_ changed: Int) -> JSONValue {
            .object(["status": .string("complete"), "session": .string("s"), "revision": .number(1), "truncated": .bool(false),
                     "systems": .array([.object(["owner": .string("core"), "added": .number(Double(changed)), "modified": .number(0),
                                                 "deleted": .number(0), "files_total": .number(Double(changed)), "files": .array([])])])])
        }
        func reads() async -> [InspectionKey] {
            await loader.stats().history.filter { if case .footprint = $0 { return true }; return false }
        }
        let start = Date()
        await loader.set(key("1"), value: reply(1))
        await loader.set(key("2"), value: reply(2))
        coordinator.wantFootprint(sessionID: "s", key: "1"); try await settle(coordinator)
        var read = await reads()
        try check(read == [key("1")] && coordinator.footprints["s"]?.systems.first?.changed == 1, "a wanted footprint wasn't read: \(read)")
        coordinator.wantFootprint(sessionID: "s", key: "1"); coordinator.tick(now: start); try await settle(coordinator)
        read = await reads()
        try check(read.count == 1, "the same key was read again")
        coordinator.wantFootprint(sessionID: "s", key: "2"); try await settle(coordinator)
        read = await reads()
        try check(read == [key("1"), key("2")] && coordinator.footprints["s"]?.systems.first?.changed == 2, "a new key wasn't read")
        // A failure: not again at once, nor before 2 s; then once more.
        await loader.fail(key("3"))
        coordinator.wantFootprint(sessionID: "s", key: "3"); try await settle(coordinator)
        for _ in 0..<20 { coordinator.tick(now: Date()); try await settle(coordinator, rounds: 1) }
        read = await reads()
        try check(read.count == 3, "a failed read looped: \(read.count) reads")
        coordinator.tick(now: Date().addingTimeInterval(2.5)); try await settle(coordinator)
        read = await reads()
        try check(read.count == 4 && coordinator.footprints["s"]?.systems.first?.changed == 2,
                  "a failed read wasn't asked again after the backoff, or replaced what was shown: \(read.count)")
        // Unwanted: never asked again, however long.
        coordinator.unwantFootprint(sessionID: "s")
        coordinator.tick(now: Date().addingTimeInterval(120)); try await settle(coordinator)
        read = await reads()
        try check(read.count == 4, "an unwanted footprint was read")
        workspace.update(projectIDs: ["a"], sessions: [])
        coordinator.update(projectIDs: ["a"], sessions: [])
        coordinator.tick(); try await settle(coordinator)
        try check(coordinator.footprints.isEmpty, "a removed task kept its footprint")
        print("PASS footprint read once a key, again when the task's changes move, a failure only after a backoff, gone with the task")
    }

    @MainActor static func activityFixtures() async throws {
        let loader = FixtureLoader(), feed = FixtureActivityLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, activityLoader: feed)
        let sessions = [try session("s", project: "a", integration: "claude_hooks")]
        workspace.update(projectIDs: ["a"], sessions: sessions)
        coordinator.update(projectIDs: ["a"], sessions: sessions)
        try await settle(coordinator)
        let selection = workspace.state.selection
        var codeGraphs: [[String: CodeGraphStatus]?] = []
        coordinator.onCodeGraph = { codeGraphs.append($0) }
        await feed.configure(try activityPage(1, requested: nil, codegraph: .object(["a": .object([
            "state": .string("complete"), "generation": .number(4), "files_done": .number(9), "files_total": .number(9)])])), hold: true)
        let pending = Task { await coordinator.pollActivity() }
        while await feed.calls() < 1 { await Task.yield() }
        for _ in 0..<100 { await coordinator.pollActivity() }
        let feedCalls = await feed.calls()
        try check(feedCalls == 1, "activity polling exceeded one in-flight request")
        await feed.release(); await pending.value
        try check(coordinator.activity.observations.map(\.seq) == [1] && coordinator.activityError == nil,
                  "the page was not published")
        try check(workspace.state.selection == selection && workspace.sessions.first?.state == .running,
                  "activity publication changed topology or lifecycle")
        try check(codeGraphs == [["a": CodeGraphStatus(state: "complete", generation: 4, filesDone: 9, filesTotal: 9)]],
                  "the page's code graph statuses reached the map (LM8a): \(codeGraphs)")
        // A removed task's records leave a hole: the page counts, and its statuses still reach the map.
        await feed.configure(try activityPage(4, requested: coordinator.activity.cursor, codegraph: .object(["a": .object([
            "state": .string("complete"), "generation": .number(4), "overlays": .number(1)])])))
        await coordinator.pollActivity()
        try check(coordinator.activityError == nil && coordinator.activity.observations.map(\.seq) == [1, 4]
                  && codeGraphs.count == 2 && codeGraphs.last??["a"]?.overlays == 1,
                  "a hole in the sequence stopped the feed: \(coordinator.activityError ?? "")")
        coordinator.onCodeGraph = nil
        print("PASS activity feed one in-flight request, stable topology; code graph statuses passed on")

        let scope = workspace.state.canvasScope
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
        try check(coordinator.activityRecoveryToken == nil && workspace.state.canvasScope == scope,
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
        await loader.hold(.repository("block-one")); await loader.hold(.repository("block-two"))
        coordinator.queue.enqueue(.repository("block-one"), projectID: "a", priority: .background)
        coordinator.queue.enqueue(.repository("block-two"), projectID: "a", priority: .background)
        try await started(loader, .repository("block-one")); try await started(loader, .repository("block-two"))
        for index in 0..<64 { coordinator.queue.enqueue(.repository("filler-\(index)"), projectID: "a", priority: .background) }
        let countBefore = await loader.stats().history.filter { $0 == .changes("s") }.count
        coordinator.completeActivityRecovery(token: coordinator.activityRecoveryToken!)
        coordinator.queue.invalidate { if case .repository(let id) = $0 { return id != "a" }; return false }
        await loader.release(.repository("block-one")); await loader.release(.repository("block-two"))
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
        let blocked = BlockedConfigs()
        defer { blocked.end(removing: root) }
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
            for id in projects.prefix(2) {
                let config = repos[id]!.appendingPathComponent(".git/config"), fifo = root.appendingPathComponent("blocked-\(id)")
                guard mkfifo(fifo.path, 0o600) == 0 else { throw FixtureFailure(message: "FIFO creation failed") }
                let original = try Data(contentsOf: config); blocked.originals[config] = original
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
            for (config, original) in blocked.originals { try original.write(to: config) }
            try await idle(coordinator.queue, seconds: 12)
            for id in ids { coordinator.refreshReview(sessionID: id) }
            try await settle(coordinator)
            let final = try await client.snapshot()
            try check(final.sessions.filter { $0.state == .running }.count == 7 &&
                      final.sessions.filter { $0.state == .stopped }.count == 1, "inspection work changed another session lifecycle")
            try check(coordinator.queue.maximumObservedInFlight == 2 && reviews.snapshots.count == 8 &&
                      reviews.snapshots.values.allSatisfy { $0.changes != nil }, "real three-project/eight-session refresh incomplete")
            for (id, repo) in repos {
                try check(try Data(contentsOf: repo.appendingPathComponent(".git/index")) == indexBefore[id], "inspection changed source index")
                try check(try String(contentsOf: repo.appendingPathComponent("a.js"), encoding: .utf8) == "initial\n", "inspection changed source file")
                try check(try git(repo, ["status", "--porcelain"]).isEmpty, "source fixture is dirty")
            }
            coordinator.shutdown(); try await client.shutdown()
            print("PASS real three-project/eight-PTY queue; input, Stop and snapshots responsive during two blocked Git scans (\(controlDuration))")
            print("G07/G11-A: the application inspection fixtures passed including real runtime acceptance")
        } catch {
            try? await client.shutdown()
            throw error
        }
    }
}
