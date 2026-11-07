import AtlasCore
import Combine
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
private func changes(_ id: String, files: [String] = [reviewID], head: String = "later", target: String? = nil, ahead: Int? = nil) -> JSONValue {
    .object(["session_id": .string(id), "base_commit": .string("exact-creation"), "head_commit": .string(head),
             "observed_at": .number(42), "files": .array(files.map {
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
        case .architecture: .null
        case .evidence: .null
        case .integration(let id): preflight(id)
        case .fileList, .file, .repository, .entityFiles, .fileFind, .highlightedFile, .highlight, .wholeMapFiles, .wholeMapEdges, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint: .null
        }
    }
}

private let activityStream = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private func activityPage(_ seq: Int, requested: String?, dropped: Int = 0, gap: Bool = false,
                          reset: Bool = false, stream: String = activityStream, codegraph: JSONValue = .null,
                          coordination: JSONValue = .null) throws -> ActivityPage {
    try JSONValue.object(["schema_version": .number(1), "stream_id": .string(stream), "codegraph": codegraph,
        "coordination": coordination,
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
        do { try await evidenceRecoveryFixtures() }
        catch {
            if ProcessInfo.processInfo.environment["ATLAS_A22_EXPECT_FAILURE"] == "1" {
                FileHandle.standardError.write(Data("EXPECTED_A22_CONTROL: \(error)\n".utf8)); exit(73)
            }
            throw error
        }
        try await editorDismissalMembership()
        try await queueFixtures()
        try await cacheFixtures()
        try await onDemandGraphFixtures()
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
            try await realEvidenceRecoveryFixture(binary)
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
                  == "Couldn’t build the map. Noon can’t read the map its task service made. If this keeps happening, update Noon, or send its log (Help → Reveal Logs).",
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

        // UI10: with both shared slots held and the queue full of Changes polls, a
        // whole-map read is still admitted and runs in the map's own slot.
        let busyLoader = FixtureLoader(), busyQueue = InspectionQueue(loader: busyLoader, maximumPending: 8)
        await busyLoader.hold(.changes("slow-1")); await busyLoader.hold(.changes("slow-2"))
        var answered: [InspectionKey] = []
        busyQueue.onResult = { key, _ in answered.append(key) }
        busyQueue.enqueue(.changes("slow-1"), projectID: "p", priority: .background)
        busyQueue.enqueue(.changes("slow-2"), projectID: "p", priority: .background)
        try await started(busyLoader, .changes("slow-1")); try await started(busyLoader, .changes("slow-2"))
        for index in 0..<20 { busyQueue.enqueue(.changes("poll-\(index)"), projectID: "p", priority: .background) }
        try check(busyQueue.pendingCount == 8 && !busyQueue.enqueue(.changes("refused"), projectID: "p", priority: .background),
                  "the shared lane wasn't full")
        let edges = InspectionKey.wholeMapEdges(WholeMapEdgesRequest(projectID: "p", revision: 1, owners: ["a"], attempt: 1))
        try check(busyQueue.admitsMapRead && busyQueue.enqueue(edges, projectID: "p", priority: .selected), "a map read was refused")
        try await started(busyLoader, edges)
        try check(busyQueue.inFlightCount == 3, "the map read didn't take its own slot")
        for _ in 0..<200 where !answered.contains(edges) { await Task.yield() }
        try check(answered.contains(edges), "the map read waited for the polls")
        let second = InspectionKey.wholeMapLive(WholeMapLiveRequest(projectID: "p", attempt: 1))
        await busyLoader.hold(second)
        busyQueue.enqueue(second, projectID: "p", priority: .selected)
        try await started(busyLoader, second)
        let third = InspectionKey.communities(WholeMapCommunitiesRequest(projectID: "p", revision: 1, attempt: 1))
        busyQueue.enqueue(third, projectID: "p", priority: .selected)
        for _ in 0..<50 { await Task.yield() }
        try check(busyQueue.inFlightCount == 3 && busyQueue.isPending(third), "more than one read in the map's slot")
        await busyLoader.release(second); await busyLoader.release(.changes("slow-1")); await busyLoader.release(.changes("slow-2"))
        try await idle(busyQueue)
        try check(answered.contains(third) && busyQueue.maximumObservedInFlight == 3, "the queue didn't drain")
        print("PASS UI10: whole-map reads have a lane and a slot of their own beside full Changes polls")
    }

    /// The app's mode: legacy area graphs are read only while a view asks for them,
    /// and potential overlaps come from change lists alone.
    @MainActor static func onDemandGraphFixtures() async throws {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, legacyGraphsOnDemand: true)
        let sessions = try ["s0", "s1"].map { try session($0, project: "a") }
        workspace.update(projectIDs: ["a", "b"], sessions: sessions)
        coordinator.update(projectIDs: ["a", "b"], sessions: sessions)
        for _ in 0..<5 { coordinator.tick() }
        try await settle(coordinator)
        var history = await loader.stats().history
        try check(!history.contains(where: { if case .graph = $0 { true } else if case .files = $0 { true } else { false } }),
                  "on-demand mode read a graph or its pages without a request")
        try check(coordinator.overlappingFileCounts == ["s0": 1, "s1": 1], "overlaps without a graph were not counted")
        try check(coordinator.overlapPartners["s0"]?.values.flatMap { $0 } == ["s1"]
                  && coordinator.overlapPartners["s1"]?.values.flatMap { $0 } == ["s0"], "each task names the other on the shared file")
        coordinator.refreshGraph(projectID: "a"); try await idle(coordinator.queue)
        history = await loader.stats().history
        try check(!history.contains(.graph("a")), "Refresh Map read an unrequested graph")
        coordinator.demandGraph(projectID: "a")
        try await idle(coordinator.queue)
        history = await loader.stats().history
        try check(history.contains(.graph("a")) && !history.contains(.graph("b")) && coordinator.graphs["a"] != nil,
                  "a requested graph was not read, or another project's was")
        coordinator.releaseGraph(projectID: "a")
        let before = await loader.stats().history.filter { $0 == .graph("a") }.count
        for _ in 0..<5 { coordinator.tick(now: Date().addingTimeInterval(600)) }
        try await settle(coordinator)
        let after = await loader.stats().history.filter { $0 == .graph("a") }.count
        try check(after == before, "a released graph kept being read")
        let pages = await loader.stats().history
        try check(!pages.contains(where: { if case .files = $0 { true } else { false } }), "on demand, a graph's file pages were read")
        // With no window on screen, background reads pause and resume when one shows.
        let sessions2 = try ["h0"].map { try session($0, project: "b") }
        coordinator.isPresented = { false }
        coordinator.update(projectIDs: ["a", "b"], sessions: sessions + sessions2)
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
        print("PASS on-demand legacy graphs: none read until asked, overlaps from change lists, released demand stops reads; reads pause with no window")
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
        // The membership limit shows once a cached review and a cached graph of one
        // project meet. Under these tiny budgets two concurrent Changes replies
        // race, and when project a's lands last no membership is wanted until the
        // next reads (3 s for Changes, 5 s for graphs): the flake since P0.4. Each
        // round moves the clock on so they're read again; bounded.
        var rounds = 0
        while !budget.memberships.values.contains(where: { $0.limitError != nil }) && rounds < 50 {
            rounds += 1
            budget.tick(now: Date().addingTimeInterval(Double(rounds) * 6))
            try await idle(budget.queue)
        }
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
        try check(coordinator.activityTargets[1]?.areaID == "dir:a:Lg" && coordinator.activityError == nil,
                  "complete exact membership did not attribute observed file")
        try check(workspace.state.selection == selection && workspace.sessions.first?.state == .running,
                  "activity publication changed topology or lifecycle")
        try check(codeGraphs == [["a": CodeGraphStatus(state: "complete", generation: 4, filesDone: 9, filesTotal: 9)]],
                  "the page's code graph statuses reached the map (LM8a): \(codeGraphs)")
        coordinator.onCodeGraph = nil
        print("PASS activity feed one in-flight request, exact file attribution and stable topology; code graph statuses passed on")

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


private let expiryMessage = "Graph generation expired or unavailable; refresh the overview before paging"
private func recoveryGraph(_ id: String, revision: String, edges: [String]) -> JSONValue {
    guard case .object(var fields) = graph(id, revision: revision, logical: true) else { fatalError() }
    fields["edges"] = .array(edges.map { .object(["id": .string($0), "source_area_id": .string("old"),
        "target_area_id": .string("new"), "kind": .string("dependency"), "evidence_count": .number(2), "evidence_sample": .array([])]) })
    return .object(fields)
}
private func recoveryPage(_ key: GraphEvidenceKey, partial: Bool) -> JSONValue {
    let ids = partial ? (key.cursor == nil ? ["one"] : ["two"]) : ["one", "two"]
    return .object(["schema_version": .number(1), "project_id": .string(key.projectID), "revision": .string(key.revision),
        "edge_id": .string(key.edgeID), "total_count": .number(2), "next_cursor": partial && key.cursor == nil ? .string("more") : .null,
        "evidence": .array(ids.map { .object(["id": .string($0), "source_file_id": .string("file:\(key.projectID):YQ"),
            "target_file_id": .string("file:\(key.projectID):Yg"), "import_specifier": .string("./b"), "resolver_kind": .string("fixture")]) })])
}
private actor RecoveryLoader: InspectionLoading {
    var revision = "r1", edges = ["link", "other"]
    var resident = true, partial = false
    var graphError: String?, pageError: String?, staleError: String?
    var holdNext: Set<InspectionKey> = []
    var waiting: [InspectionKey: [CheckedContinuation<Void, Never>]] = [:]
    var history: [(InspectionKey, Bool)] = []
    func expire() { resident = false }
    func configure(revision: String? = nil, partial: Bool? = nil, graphError: String? = nil, pageError: String? = nil) {
        if let revision { self.revision = revision }; if let partial { self.partial = partial }
        self.graphError = graphError; self.pageError = pageError
    }
    func stale(_ message: String?) { staleError = message }
    func removeEdge() { edges = [];revision = "r2" }
    func hold(_ key: InspectionKey) { holdNext.insert(key) }
    func release(_ key: InspectionKey) {
        if var values = waiting[key], !values.isEmpty {
            let first = values.removeFirst();waiting[key] = values;first.resume()
        }
    }
    func calls() -> [(InspectionKey, Bool)] { history }
    func inspect(_ key: InspectionKey) async throws -> JSONValue { try await inspect(key, refresh: false) }
    func inspect(_ key: InspectionKey, refresh: Bool) async throws -> JSONValue {
        history.append((key, refresh))
        let value: JSONValue, error: String?
        switch key {
        case .graph(let id):
            var result = recoveryGraph(id, revision: revision, edges: edges)
            if let staleError, case .object(var fields) = result {
                fields["index_state"] = .object(["state": .string("stale"), "error": .string(staleError),
                    "watching": .bool(false), "recovered_from_disk": .bool(false)])
                result = .object(fields)
            }
            value = result; error = graphError
        case .evidence(let page): value = recoveryPage(page, partial: partial); error = pageError ?? (resident ? nil : expiryMessage)
        case .changes(let id): value = changes(id); error = nil
        default: value = .null; error = "Unexpected recovery fixture request"
        }
        if holdNext.remove(key) != nil { await withCheckedContinuation { waiting[key, default: []].append($0) } }
        if let error { throw RuntimeFailure(error) }
        if case .graph = key { resident = true }
        return value
    }
}
@MainActor private func recoveryStarted(_ loader: RecoveryLoader, _ key: InspectionKey, count: Int = 1) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while await loader.calls().filter({ $0.0 == key }).count < count {
        try check(ContinuousClock.now < deadline, "recovery request did not start")
        try await Task.sleep(for: .milliseconds(2))
    }
}
@MainActor private func recoverySetup(_ loader: RecoveryLoader, projects: Set<String> = ["p"]) async throws -> (WorkspaceModel, InspectionCoordinator) {
    let workspace = WorkspaceModel(), coordinator = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    workspace.update(projectIDs: projects, sessions: []); coordinator.update(projectIDs: projects, sessions: [])
    try await idle(coordinator.queue)
    return (workspace, coordinator)
}
@MainActor private func expiredSelection(_ loader: RecoveryLoader, _ workspace: WorkspaceModel, _ coordinator: InspectionCoordinator) async throws {
    await loader.expire(); workspace.select(.dependency(projectID: "p", edgeID: "link"))
    try await idle(coordinator.queue); try check(coordinator.evidence?.error == expiryMessage, "expiry control did not fail")
}
@MainActor private func recovered(_ coordinator: InspectionCoordinator, revision: String = "r1") throws {
    try check(coordinator.evidence?.error == nil && coordinator.evidence?.loaded == true &&
              coordinator.evidence?.revision == revision && coordinator.evidence?.records.map(\.id) == ["one", "two"],
              "explicit expiry recovery did not restart exact evidence")
}
@MainActor private func evidenceRecoveryFixtures() async throws {
    for revision in ["r1", "r2"] {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader)
        defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        await loader.configure(revision: revision)
        let before = await loader.calls().count
        coordinator.retryEvidence(); try await idle(coordinator.queue)
        try recovered(coordinator, revision: revision)
        let added = Array(await loader.calls().dropFirst(before))
        try check(added.count == 2 && added[0].0 == .graph("p") && added[0].1 &&
                  added[1].0 == .evidence(GraphEvidenceKey(projectID: "p", revision: revision, edgeID: "link", cursor: nil)),
                  "Retry did not restore overview before accepted-revision first page")
        try check(workspace.state.selection == .dependency(projectID: "p", edgeID: "link") && workspace.sessions.isEmpty,
                  "recovery changed selection or sessions")
        print("PASS expired evidence recovery: \(revision)")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader)
        defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        coordinator.refreshGraph(projectID: "p"); try await idle(coordinator.queue); try recovered(coordinator)
        print("PASS expired evidence recovery: explicit map refresh")
    }
    do {
        let loader = RecoveryLoader(); await loader.configure(partial: true)
        let (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        workspace.select(.dependency(projectID: "p", edgeID: "link")); try await idle(coordinator.queue)
        try check(coordinator.evidence?.records.map(\.id) == ["one"] && coordinator.evidence?.nextCursor == "more", "partial control absent")
        await loader.expire(); coordinator.loadMoreEvidence(); try await idle(coordinator.queue)
        try check(coordinator.evidence?.error == expiryMessage, "partial expiry absent")
        await loader.configure(partial: false)
        coordinator.retryEvidence(); try await idle(coordinator.queue); try recovered(coordinator)
        print("PASS expired evidence recovery: partial records and cursor reset")
    }
    do {
        let loader = RecoveryLoader(); await loader.configure(pageError: "Ordinary page unavailable")
        let (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        workspace.select(.dependency(projectID: "p", edgeID: "link")); try await idle(coordinator.queue)
        await loader.configure();let before = await loader.calls().count
        coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator)
        let added = Array(await loader.calls().dropFirst(before))
        try check(added.count == 1 && !added[0].1, "ordinary page error caused overview scan")
        print("PASS evidence recovery: ordinary error stays page-only")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        await loader.configure(graphError: "Overview unavailable")
        coordinator.retryEvidence();try await idle(coordinator.queue)
        try check(coordinator.evidence?.error == "Overview unavailable", "overview failure not visible")
        let before = await loader.calls().count
        coordinator.tick();try await idle(coordinator.queue)
        let afterTick = await loader.calls().count
        try check(afterTick == before, "overview failure caused endless retry")
        await loader.configure();coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator)
        print("PASS expired evidence recovery: visible overview failure and explicit retry")
    }
    for revision in ["r1", "r2"] {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader);defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        await loader.configure(revision: revision);await loader.stale("Index refresh failed")
        let before = await loader.calls().count
        coordinator.retryEvidence();try await idle(coordinator.queue)
        let after = await loader.calls().count
        try check(coordinator.evidence?.error == "Index refresh failed" && after == before + 1 &&
                  coordinator.evidence?.revision == revision, "stale overview incorrectly restarted evidence")
        await loader.stale(nil);coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator, revision: revision)
        print("PASS expired evidence recovery: stale overview \(revision) remains visible until explicit retry")
    }
    for failure in ["failed", "stale"] {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader);defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        if failure == "failed" { await loader.configure(graphError: "Overview retry failed") }
        else { await loader.stale("Overview retry stale") }
        coordinator.retryEvidence();try await idle(coordinator.queue)
        let expectedError = coordinator.evidence?.error
        try check(expectedError != nil, "background recovery failure control absent")
        await loader.configure(revision: "r2");await loader.stale(nil)
        let before = await loader.calls().count
        coordinator.tick(now: Date().addingTimeInterval(6));try await idle(coordinator.queue)
        let added = Array(await loader.calls().dropFirst(before))
        try check(coordinator.graphs["p"]?.snapshot?.revision == "r2" && coordinator.evidence?.error == expectedError &&
                  !added.contains(where: { if case .evidence = $0.0 { true } else { false } }),
                  "background revision silently cleared explicit recovery failure")
        coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator, revision: "r2")
        print("PASS expired evidence recovery: background revision retains \(failure) error until Retry")
    }
    for failure in ["failed", "stale"] {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader);defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        if failure == "failed" { await loader.configure(graphError: "Overview retry failed") }
        else { await loader.stale("Overview retry stale") }
        coordinator.retryEvidence();try await idle(coordinator.queue)
        let expectedError = coordinator.evidence?.error
        try check(expectedError != nil && coordinator.evidence?.requiresOverviewRefresh == true,
                  "cache recovery failure control absent")
        await loader.configure();await loader.stale(nil)
        let projects = Set(["p"] + (0..<32).map { String(format: "z%02d", $0) })
        workspace.update(projectIDs: projects, sessions: []);coordinator.update(projectIDs: projects, sessions: [])
        try await idle(coordinator.queue)
        try check(coordinator.graphs.count == 32 && coordinator.graphs["p"] == nil &&
                  workspace.state.selection == .dependency(projectID: "p", edgeID: "link"),
                  "selected overview cache eviction control absent")
        let before = await loader.calls().count
        coordinator.tick();try await idle(coordinator.queue)
        try check(coordinator.evidence?.error == expectedError && coordinator.evidence?.requiresOverviewRefresh == true,
                  "cache eviction silently cleared explicit recovery failure")
        coordinator.tick(now: Date().addingTimeInterval(6));try await idle(coordinator.queue)
        let added = Array(await loader.calls().dropFirst(before))
        try check(coordinator.evidence?.error == expectedError &&
                  !added.contains(where: { if case .evidence = $0.0 { true } else { false } }),
                  "cache reload silently resumed paging without explicit Retry")
        coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator)
        try check(coordinator.graphs.count <= 32 && coordinator.queue.maximumObservedInFlight <= 2 && workspace.sessions.isEmpty,
                  "cache recovery exceeded existing bounds or created sessions")
        print("PASS expired evidence recovery: cache eviction retains \(failure) error until Retry")
    }
    for outcome in ["success", "failed", "stale", "edge removed"] {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader);defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        if outcome == "failed" { await loader.configure(graphError: "Held overview failed") }
        else if outcome == "stale" { await loader.stale("Held overview stale") }
        else if outcome == "edge removed" { await loader.removeEdge() }
        await loader.hold(.graph("p"));coordinator.retryEvidence();try await recoveryStarted(loader, .graph("p"), count: 2)
        let before = await loader.calls().count
        let projects = Set(["p"] + (0..<32).map { String(format: "z%02d", $0) })
        workspace.update(projectIDs: projects, sessions: []);coordinator.update(projectIDs: projects, sessions: [])
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while coordinator.queue.pendingCount > 0 || coordinator.queue.inFlightCount > 1 {
            try check(ContinuousClock.now < deadline, "held recovery cache eviction did not drain unrelated work")
            try await Task.sleep(for: .milliseconds(2))
        }
        try check(coordinator.graphs.count == 32 && coordinator.graphs["p"] == nil,
                  "in-flight recovery cache eviction control absent")
        coordinator.tick()
        try await Task.sleep(for: .milliseconds(10))
        let added = Array(await loader.calls().dropFirst(before))
        try check(coordinator.evidence?.error == expiryMessage && coordinator.evidence?.requiresOverviewRefresh == true &&
                  !added.contains(where: { if case .evidence = $0.0 { true } else { false } }),
                  "cache eviction revoked in-flight recovery or raced its page")
        await loader.release(.graph("p"));try await idle(coordinator.queue)
        if outcome == "success" { try recovered(coordinator) }
        else {
            let completed = Array(await loader.calls().dropFirst(before))
            try check(!completed.contains(where: { if case .evidence = $0.0 { true } else { false } }),
                      "held unsuccessful overview resumed paging")
            if outcome == "edge removed" { try check(coordinator.evidence == nil, "known edge removal retained recovery") }
            else {
                let expectedError = outcome == "failed" ? "Held overview failed" : "Held overview stale"
                try check(coordinator.evidence?.error == expectedError && coordinator.evidence?.requiresOverviewRefresh == true,
                          "held unsuccessful overview lost its completed error")
                await loader.configure();await loader.stale(nil)
                coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator)
            }
        }
        try check(coordinator.queue.maximumObservedInFlight <= 2 && coordinator.graphs.count <= 32,
                  "held recovery exceeded existing bounds")
        print("PASS expired evidence recovery: in-flight overview cache eviction \(outcome)")
    }
    for message in ["Unrelated diagnostic quoting: " + expiryMessage, expiryMessage + "; another problem", "Generation expired", "Ordinary unavailable page"] {
        let loader = RecoveryLoader();await loader.configure(pageError: message)
        let (workspace, coordinator) = try await recoverySetup(loader);defer { coordinator.shutdown() }
        workspace.select(.dependency(projectID: "p", edgeID: "link"));try await idle(coordinator.queue)
        try check(coordinator.evidence?.error == message, "quoted error control absent")
        await loader.configure();let before = await loader.calls().count
        coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator)
        let added = Array(await loader.calls().dropFirst(before))
        try check(added.count == 1 && !added.contains(where: { if case .graph = $0.0 { true } else { false } }),
                  "unrelated diagnostic triggered overview recovery")
        print("PASS evidence recovery: nonexact diagnostic stays page-only")
    }
    for change in ["other", "none", "remove", "edge removed"] {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        if change == "edge removed" { await loader.removeEdge() }
        await loader.hold(.graph("p"));let before = await loader.calls().count
        coordinator.retryEvidence();try await recoveryStarted(loader, .graph("p"), count: 2)
        for _ in 0..<12 { coordinator.retryEvidence() }
        let afterRepeated = await loader.calls().count
        try check(afterRepeated == before + 1, "repeated Retry did not coalesce")
        if change == "other" { workspace.select(.dependency(projectID: "p", edgeID: "other"));try await Task.sleep(for: .milliseconds(10)) }
        if change == "none" { workspace.select(.none) }
        if change == "remove" { workspace.update(projectIDs: [], sessions: []);coordinator.update(projectIDs: [], sessions: []) }
        await loader.release(.graph("p"));try await idle(coordinator.queue)
        try check(coordinator.evidence?.edgeID != "link", "revoked relationship recovered obsolete evidence")
        if change == "other" { try check(coordinator.evidence?.edgeID == "other", "recovery lost new relationship") }
        print("PASS expired evidence recovery: revoke on \(change)")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        await loader.hold(.graph("p"));coordinator.queue.enqueue(.graph("p"), projectID: "p", priority: .background)
        try await recoveryStarted(loader, .graph("p"), count: 2)
        coordinator.retryEvidence(); await loader.configure(revision: "r2")
        await loader.release(.graph("p"));try await idle(coordinator.queue);try recovered(coordinator, revision: "r2")
        print("PASS expired evidence recovery: coalesced in-flight overview")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        for id in ["block-a", "block-b"] {
            await loader.hold(.changes(id));coordinator.queue.enqueue(.changes(id), projectID: "p", priority: .selected)
            try await recoveryStarted(loader, .changes(id))
        }
        for index in 0..<coordinator.queue.maximumPending {
            try check(coordinator.queue.enqueue(.changes("fill-\(index)"), projectID: "p", priority: .background), "queue saturation control failed")
        }
        coordinator.retryEvidence();for _ in 0..<12 { coordinator.retryEvidence() }
        try check(coordinator.queue.pendingCount == 64 && coordinator.queue.inFlightCount == 2, "recovery exceeded queue bounds")
        await loader.release(.changes("block-a"));await loader.release(.changes("block-b"))
        try await idle(coordinator.queue);coordinator.tick();try await idle(coordinator.queue);try recovered(coordinator)
        try check(coordinator.queue.maximumObservedInFlight == 2, "recovery exceeded inspection concurrency")
        let forced = await loader.calls().filter { $0.0 == .graph("p") && $0.1 }
        try check(forced.count == 1, "rejected recovery was lost or duplicated")
        print("PASS expired evidence recovery: saturated queue retains admission")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        for id in ["block-a", "block-b"] {
            await loader.hold(.changes(id));coordinator.queue.enqueue(.changes(id), projectID: "p", priority: .selected)
            try await recoveryStarted(loader, .changes(id))
        }
        coordinator.queue.enqueue(.graph("p"), projectID: "p", priority: .background)
        coordinator.retryEvidence()
        await loader.release(.changes("block-a"));await loader.release(.changes("block-b"))
        try await idle(coordinator.queue);try recovered(coordinator)
        let graphs = await loader.calls().filter { $0.0 == .graph("p") }
        try check(graphs.count == 2 && graphs.last?.1 == true, "coalesced pending overview was not forced")
        print("PASS expired evidence recovery: pending overview upgraded to refresh")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader); defer { coordinator.shutdown() }
        try await expiredSelection(loader, workspace, coordinator)
        await loader.configure(pageError: expiryMessage)
        coordinator.retryEvidence();try await idle(coordinator.queue)
        try check(coordinator.evidence?.error == expiryMessage, "second expiry control absent")
        let before = await loader.calls().count
        coordinator.tick();try await idle(coordinator.queue);let after = await loader.calls().count
        try check(after == before, "second expiry caused automatic overview loop")
        await loader.configure();coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator)
        print("PASS expired evidence recovery: another expiry requires explicit retry")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader)
        try await expiredSelection(loader, workspace, coordinator)
        await loader.hold(.graph("p"));coordinator.retryEvidence();try await recoveryStarted(loader, .graph("p"), count: 2)
        let oldError = coordinator.evidence?.error, oldRevision = coordinator.graphs["p"]?.snapshot?.revision
        coordinator.shutdown();await loader.release(.graph("p"));try await idle(coordinator.queue)
        try check(coordinator.evidence?.error == oldError && coordinator.graphs["p"]?.snapshot?.revision == oldRevision,
                  "shutdown accepted late recovery")
        print("PASS expired evidence recovery: shutdown discards late overview")
    }
    do {
        let loader = RecoveryLoader(), (workspace, coordinator) = try await recoverySetup(loader);defer { coordinator.shutdown() }
        workspace.select(.dependency(projectID: "p", edgeID: "link"));try await idle(coordinator.queue)
        let key = InspectionKey.evidence(GraphEvidenceKey(projectID: "p", revision: "r1", edgeID: "link", cursor: nil))
        await loader.hold(key);coordinator.queue.enqueue(key, projectID: "p", priority: .selected, force: true)
        try await recoveryStarted(loader, key, count: 2)
        workspace.select(.none);await loader.expire();workspace.select(.dependency(projectID: "p", edgeID: "link"))
        await loader.release(key);try await idle(coordinator.queue);coordinator.tick();try await idle(coordinator.queue)
        try check(coordinator.evidence?.error == expiryMessage && coordinator.evidence?.records.isEmpty == true,
                  "delayed same-key reply contaminated replacement selection")
        coordinator.retryEvidence();try await idle(coordinator.queue);try recovered(coordinator)
        print("PASS expired evidence recovery: delayed same-key evidence discarded")
    }
}


@MainActor private func realEvidenceRecoveryFixture(_ binary: String) async throws {
    let fixtureRoot = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/test-fixtures")
    let root = fixtureRoot.appendingPathComponent("atlas-a22-nine-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ repo: URL, _ args: [String]) throws -> String {
        let process = Process(), pipe = Pipe();process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repo.path] + args;process.standardOutput = pipe;process.standardError = pipe
        try process.run();let data = pipe.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RuntimeFailure(String(decoding: data, as: UTF8.self)) }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
    do {
        try await client.handshake()
        var repos: [(id: String, repo: URL, head: String)] = []
        for index in 0..<9 {
            let repo = root.appendingPathComponent("repo-\(index)")
            for folder in ["src/source", "src/target"] {
                try FileManager.default.createDirectory(at: repo.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            try Data("import '../target/index.js';\n".utf8).write(to: repo.appendingPathComponent("src/source/index.js"))
            try Data("export const value=1;\n".utf8).write(to: repo.appendingPathComponent("src/target/index.js"))
            _ = try git(repo, ["init", "-q", "-b", "main"])
            _ = try git(repo, ["config", "user.email", "atlas-tests@example.invalid"])
            _ = try git(repo, ["config", "user.name", "Atlas Tests"])
            _ = try git(repo, ["add", "."]);_ = try git(repo, ["commit", "-qm", "A22 recovery fixture"])
            let id = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string!
            repos.append((id, repo, try git(repo, ["rev-parse", "HEAD"])))
        }
        let selected = repos[0].id
        let workspace = WorkspaceModel(), coordinator = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: RuntimeInspectionLoader(client: client))
        defer { coordinator.shutdown() }
        workspace.onPresentationChange = { coordinator.syncSelection() }
        workspace.update(projectIDs: [selected], sessions: []);coordinator.update(projectIDs: [selected], sessions: [])
        try await idle(coordinator.queue, seconds: 12)
        guard let graph = coordinator.graphs[selected]?.snapshot, let edge = graph.edges.first else { throw FixtureFailure(message: "real recovery graph absent") }
        let expected = try await client.request("project.graph.evidence", params: .object(["id": .string(selected), "schema_version": .number(2),
            "revision": .string(graph.revision), "edge_id": .string(edge.id), "limit": .number(200)])).decode(GraphEvidencePage.self)
        try check(!expected.evidence.isEmpty, "real evidence control empty")
        let scope = workspace.state.canvasScope
        for action in ["Retry", "map refresh"] {
            workspace.select(.none)
            // Actual retained-cache eviction: the other eight registered projects
            // displace selected's memory and persisted immutable generation.
            for repo in repos.dropFirst() {
                _ = try await client.request("project.graph", params: .object(["id": .string(repo.id), "schema_version": .number(2), "refresh": .bool(true)]))
            }
            workspace.select(.dependency(projectID: selected, edgeID: edge.id));try await idle(coordinator.queue, seconds: 12)
            try check(coordinator.evidence?.error?.contains(expiryMessage) == true, "real nine-project expiry absent")
            if action == "Retry" { coordinator.retryEvidence() } else { coordinator.refreshGraph(projectID: selected) }
            try await idle(coordinator.queue, seconds: 12)
            try check(coordinator.evidence?.error == nil && coordinator.evidence?.loaded == true &&
                      coordinator.evidence?.records == expected.evidence && coordinator.evidence?.revision == graph.revision,
                      "real same-revision recovery did not restore exact evidence")
            try check(workspace.state.canvasScope == scope && workspace.state.selection == .dependency(projectID: selected, edgeID: edge.id),
                      "real recovery changed layout or selected relationship")
            print("PASS real nine-project eviction: \(action) restores same-revision exact evidence")
        }
        for repo in repos {
            try check(try git(repo.repo, ["rev-parse", "HEAD"]) == repo.head && git(repo.repo, ["status", "--porcelain"]).isEmpty,
                      "evidence recovery changed owned source repository")
        }
        let final = try await client.snapshot()
        try check(final.sessions.isEmpty, "graph recovery created sessions")
        try check(coordinator.queue.maximumObservedInFlight <= 2, "real recovery exceeded inspection bound")
        coordinator.shutdown();try await client.shutdown()
    } catch { try? await client.shutdown();throw error }
}
