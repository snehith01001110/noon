import AtlasCore
import Foundation

/// PL10: Commit and Merge's runs, one per task: the sheet it is asked from, each run's
/// progress as its steps go, and a run Noon quit in the middle of, found on reopening
/// and said in Changes until dismissed. Its own model, so a step's progress redraws the
/// sheet and the Merge line only, never the window.
@MainActor final class MergeFlowModel: ObservableObject {
    struct Run: Equatable, Codable {
        var plan: MergeFlowPlan
        var progress: MergeFlowProgress
        var title: String
    }
    /// The task whose Commit and Merge sheet shows.
    @Published var request: String?
    @Published private(set) var runs: [String: Run] = [:]
    /// Runs found unfinished when Noon opened (it quit or stopped in the middle).
    @Published private(set) var interrupted: [String: Run] = [:]
    /// PL11: Update from the project's branch, by task: running, or how it ended.
    enum Update: Equatable { case running, updated(String), conflicts([String]), refused(String) }
    /// An outcome holds for the commits it was for; Changes shows it only while the
    /// task's branch and the project's are still there.
    struct UpdateRecord: Equatable { var state: Update; let head: String; let target: String }
    @Published var updates: [String: UpdateRecord] = [:]
    func update(_ sessionID: String, at head: String, target: String) -> Update? {
        guard let record = updates[sessionID] else { return nil }
        return record.state == .running || (record.head == head && record.target == target) ? record.state : nil
    }
    /// PL12: where each task's work stands on its remote (read when Changes shows it,
    /// after a push, and now and then for tasks pushed before), and its pushes.
    @Published var branchStatuses: [String: BranchStatus] = [:]
    enum Push: Equatable { case running, pushed(String), failed(String) }
    @Published var pushes: [String: Push] = [:]
    /// The task whose Push Branch sheet shows.
    @Published var pushRequest: String?
    /// PL11: the task whose Ask Agent to Resolve sheet shows, and its conflicting files.
    @Published var askRequest: AskRequest?
    struct AskRequest: Identifiable, Equatable { let id: String; let files: [String]; let target: String; var copy: CopyPlace? = nil }
    private let defaults: UserDefaults
    static let key = "noon.mergeFlows"
    /// Called when a run ends (refresh the task's Changes and merge check).
    var onFinish: ((String) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // A run saved without its end didn't end: Noon quit or stopped in the middle.
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([String: Run].self, from: data) {
            interrupted = saved.filter { !$0.value.progress.finished }
        }
        save()
    }

    func isRunning(_ sessionID: String) -> Bool { runs[sessionID].map { !$0.progress.finished } ?? false }

    func start(_ plan: MergeFlowPlan, sessionID: String, projectID: String, title: String, runner: any MergeFlowRunning) {
        guard !isRunning(sessionID) else { return }
        interrupted[sessionID] = nil
        runs[sessionID] = Run(plan: plan, progress: MergeFlowProgress(plan: plan), title: title)
        save()
        Task { [weak self] in
            _ = await MergeFlow.run(plan, sessionID: sessionID, projectID: projectID, runner: runner) { progress in
                await MainActor.run { self?.update(sessionID, progress) }
            }
            await MainActor.run { self?.onFinish?(sessionID) }
        }
    }
    private func update(_ sessionID: String, _ progress: MergeFlowProgress) {
        runs[sessionID]?.progress = progress
        save()
    }
    /// Forgets a finished run (the sheet closed) or an interrupted one (dismissed).
    func dismiss(_ sessionID: String) {
        if !isRunning(sessionID) { runs[sessionID] = nil }
        interrupted[sessionID] = nil
        save()
    }
    func reconcile(sessionIDs: Set<String>) {
        guard runs.keys.contains(where: { !sessionIDs.contains($0) }) || interrupted.keys.contains(where: { !sessionIDs.contains($0) }) else { return }
        runs = runs.filter { sessionIDs.contains($0.key) || !$0.value.progress.finished }
        interrupted = interrupted.filter { sessionIDs.contains($0.key) }
        save()
    }
    /// Only unfinished runs are kept on disk: what to say if Noon stops now.
    private func save() {
        let unfinished = runs.filter { !$0.value.progress.finished }.merging(interrupted) { current, _ in current }
        if unfinished.isEmpty { defaults.removeObject(forKey: Self.key); return }
        if let data = try? JSONEncoder().encode(unfinished) { defaults.set(data, forKey: Self.key) }
    }
}

/// PL11: a task's copy of another project, named in the message to its agent.
struct CopyPlace: Equatable { let project: String; let path: String }
