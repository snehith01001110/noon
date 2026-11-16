import AtlasCore
import Foundation

// PL10: a Commit and Merge run saved while unfinished is found on reopening and said
// until dismissed; a finished run leaves nothing saved; the real MergeFlowModel, its
// own preferences suite (removed at the end).

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: Bool, _ message: String) throws { if !value { throw Failure(description: message) } }

private struct Quick: MergeFlowRunning {
    func stage(sessionID: String, fileIDs: [String]) async throws -> GitWriteResult { throw RuntimeFailure("unused") }
    func commit(sessionID: String, message: String, skipHooks: Bool) async throws -> GitWriteResult { throw RuntimeFailure("unused") }
    func check(sessionID: String) async throws -> IntegrationPreflight {
        try JSONDecoder().decode(IntegrationPreflight.self, from: Data(#"{"session_id":"s","source_ref":"refs/heads/atlas/s","source_commit":"a","base_commit":"b","workspace_on_session_branch":true,"excluded_uncommitted":0,"target_ref":"refs/heads/main","target_commit":"c","target_checkout":"project_root","merge_base":"b","result":"up_to_date","reason":null,"conflicts":[],"conflicts_truncated":false,"observed_at":1}"#.utf8))
    }
    func merge(_ check: IntegrationPreflight, skipHooks: Bool) async throws -> IntegrationAttempt { throw RuntimeFailure("unused") }
    func stopAndFree(sessionID: String, targetRef: String) async throws -> String { "Freed its workspace." }
    func push(projectID: String, branch: String, expectedHead: String) async throws -> String { "Pushed." }
}

@main struct MergeFlowModelFixture {
    @MainActor static func main() async throws {
        let suite = "noon-merge-flow-fixture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // 1. Noon quit during the merge: the saved run is found unfinished.
        let plan = MergeFlowPlan(fileIDs: ["a"], message: "x", free: true, push: false, targetName: "main")
        var progress = MergeFlowProgress(plan: plan)
        progress.states[.commit] = .done("Committed 9c2e1f4 · x (1 file).")
        progress.states[.check] = .done("Merges cleanly into main.")
        progress.states[.merge] = .running
        let saved = ["s": MergeFlowModel.Run(plan: plan, progress: progress, title: "x")]
        defaults.set(try JSONEncoder().encode(saved), forKey: MergeFlowModel.key)
        let reopened = MergeFlowModel(defaults: defaults)
        try check(reopened.interrupted["s"]?.progress == progress, "an unfinished run isn't reported on reopening")
        try check(reopened.interrupted["s"]!.progress.summary(plan).contains { $0.contains("Changes shows its outcome") }, "the report doesn't say what to check")
        // Still said after another reopening, until dismissed.
        try check(MergeFlowModel(defaults: defaults).interrupted["s"] != nil, "the report was lost on the next reopening")
        reopened.dismiss("s")
        try check(MergeFlowModel(defaults: defaults).interrupted.isEmpty, "a dismissed report came back")
        print("PASS an unfinished run is reported on reopening until dismissed")
        // 2. A run that finishes leaves nothing to report.
        let model = MergeFlowModel(defaults: defaults)
        var finished = false
        model.onFinish = { _ in finished = true }
        model.start(MergeFlowPlan(fileIDs: [], message: "", free: true, push: false, targetName: "main"), sessionID: "t", projectID: "p",
                    title: "t", runner: Quick())
        try check(defaults.data(forKey: MergeFlowModel.key) != nil, "a running run isn't saved")
        let deadline = Date().addingTimeInterval(5)
        while !finished, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try check(finished && model.runs["t"]?.progress.finished == true && !(model.runs["t"]?.progress.failed ?? true), "the run didn't finish")
        try check(defaults.data(forKey: MergeFlowModel.key) == nil, "a finished run stays saved")
        try check(MergeFlowModel(defaults: defaults).interrupted.isEmpty, "a finished run is reported as interrupted")
        print("PASS a finished run leaves nothing saved")
    }
}
