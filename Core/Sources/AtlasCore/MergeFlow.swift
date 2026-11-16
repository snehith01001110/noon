import Foundation

/// PL10: from "the agent finished" to "it's in my branch" in one sheet: commit the
/// task's uncommitted files, check the merge again on the new commit, merge, then
/// (if chosen) stop the agent and free the workspace, and push the branch. Each step is
/// a request the app already makes, with every guard it has (the agent working,
/// `index.lock`, hooks, the expected commits); a step that fails stops the rest, and
/// the summary says what was and wasn't done. `MergeFlowRunning` is the runtime
/// (the app's `RuntimeClient`, a stand-in in the tests).
public enum MergeFlowStep: String, CaseIterable, Codable, Sendable {
    case commit, check, merge, free, push
}

public enum MergeFlowState: Equatable, Codable, Sendable {
    case waiting, running, done(String), failed(String), notRun
    public var isDone: Bool { if case .done = self { true } else { false } }
}

/// What the sheet's ticks chose.
public struct MergeFlowPlan: Equatable, Codable, Sendable {
    /// The uncommitted files to stage and commit (none: nothing to commit).
    public var fileIDs: [String]
    public var message: String
    /// The commit's `--no-verify` (Changes' own choice, said in the sheet).
    public var skipHooks: Bool
    /// The merge's `--no-verify`: its own tick in the sheet, off unless chosen.
    public var skipMergeHooks = false
    /// Then stop the agent and free the workspace.
    public var free: Bool
    /// Then push the project's branch (its upstream).
    public var push: Bool
    public var targetName: String
    public init(fileIDs: [String], message: String, skipHooks: Bool = false, skipMergeHooks: Bool = false, free: Bool, push: Bool,
                targetName: String) {
        self.fileIDs = fileIDs; self.message = message; self.skipHooks = skipHooks; self.skipMergeHooks = skipMergeHooks
        self.free = free; self.push = push
        self.targetName = targetName
    }
    public var steps: [MergeFlowStep] {
        (fileIDs.isEmpty ? [] : [.commit]) + [.check, .merge] + (free ? [.free] : []) + (push ? [.push] : [])
    }
}

public struct MergeFlowProgress: Equatable, Codable, Sendable {
    public var steps: [MergeFlowStep]
    public var states: [MergeFlowStep: MergeFlowState]
    public var finished = false
    public init(plan: MergeFlowPlan) {
        steps = plan.steps
        states = Dictionary(uniqueKeysWithValues: steps.map { ($0, MergeFlowState.waiting) })
    }
    public func state(_ step: MergeFlowStep) -> MergeFlowState { states[step] ?? .notRun }
    public var failed: Bool { states.values.contains { if case .failed = $0 { true } else { false } } }
    public var running: MergeFlowStep? { steps.first { states[$0] == .running } }

    /// What was and wasn't done, for the sheet and for a run found unfinished later.
    public func summary(_ plan: MergeFlowPlan) -> [String] {
        var lines: [String] = []
        for step in steps {
            switch state(step) {
            case .done(let text): lines.append(text)
            case .failed(let text): lines.append(text)
            case .running: lines.append(MergeFlowText.unfinished(step, plan: plan))
            case .waiting, .notRun: lines.append(MergeFlowText.notDone(step, plan: plan))
            }
        }
        return lines
    }
}

public protocol MergeFlowRunning: Sendable {
    func stage(sessionID: String, fileIDs: [String]) async throws -> GitWriteResult
    func commit(sessionID: String, message: String, skipHooks: Bool) async throws -> GitWriteResult
    /// A fresh `session.integration.preflight`.
    func check(sessionID: String) async throws -> IntegrationPreflight
    /// `session.integration.merge` of the check's commits; returns once it has ended.
    func merge(_ check: IntegrationPreflight, skipHooks: Bool) async throws -> IntegrationAttempt
    /// Stops the agent if it runs, then frees the workspace; what was done, or throws why not.
    func stopAndFree(sessionID: String, targetRef: String) async throws -> String
    /// Pushes the project's branch to its upstream, only while it is at `expectedHead`
    /// (the merge's commit: nothing the user didn't see goes with it); what was done,
    /// or throws why not.
    func push(projectID: String, branch: String, expectedHead: String) async throws -> String
}

public enum MergeFlow {
    /// Runs the plan's steps in order; `report` hears every change of state.
    public static func run(_ plan: MergeFlowPlan, sessionID: String, projectID: String, runner: any MergeFlowRunning,
                           report: @escaping @Sendable (MergeFlowProgress) async -> Void) async -> MergeFlowProgress {
        var progress = MergeFlowProgress(plan: plan)
        var check: IntegrationPreflight?
        var nothingToMerge = false
        // The project's branch as the merge left it: what Push may push.
        var mergedHead: String?
        func set(_ step: MergeFlowStep, _ state: MergeFlowState) async {
            progress.states[step] = state
            await report(progress)
        }
        for step in progress.steps {
            await set(step, .running)
            let outcome: MergeFlowState
            do {
                switch step {
                case .commit:
                    outcome = try await commit(plan, sessionID: sessionID, runner: runner)
                case .check:
                    var found = try await runner.check(sessionID: sessionID)
                    // A branch moved while it was checked: once more.
                    if found.result == .stale { found = try await runner.check(sessionID: sessionID) }
                    check = found
                    nothingToMerge = found.result == .upToDate
                    if nothingToMerge { mergedHead = found.targetCommit }
                    outcome = found.canMerge || nothingToMerge ? .done(found.summary + ".") : .failed(MergeFlowText.notMergeable(found))
                case .merge:
                    if nothingToMerge {
                        outcome = .done("Nothing to merge: \(plan.targetName) already has these commits.")
                    } else if let check {
                        let attempt = try await runner.merge(check, skipHooks: plan.skipMergeHooks)
                        mergedHead = attempt.resultCommit
                        outcome = attempt.state == .completed ? .done(attempt.summary + ".")
                            : .failed([attempt.summary + ".", attempt.detail].compactMap { $0 }.joined(separator: " "))
                    } else {
                        outcome = .failed("Not merged: the merge wasn't checked.")
                    }
                case .free:
                    outcome = .done(try await runner.stopAndFree(sessionID: sessionID, targetRef: check?.targetRef ?? "refs/heads/" + plan.targetName))
                case .push:
                    guard let mergedHead else { throw RuntimeFailure("The merge's commit isn't known, so nothing is pushed.") }
                    outcome = .done(try await runner.push(projectID: projectID, branch: plan.targetName, expectedHead: mergedHead))
                }
            } catch {
                outcome = .failed(MergeFlowText.failed(step, plan: plan, error: AtlasIssue(error.localizedDescription).message))
            }
            await set(step, outcome)
            if case .failed = outcome {
                for rest in progress.steps where progress.states[rest] == .waiting { progress.states[rest] = .notRun }
                break
            }
        }
        progress.finished = true
        await report(progress)
        return progress
    }

    private static func commit(_ plan: MergeFlowPlan, sessionID: String, runner: any MergeFlowRunning) async throws -> MergeFlowState {
        for batch in GitWriteLimits.batches(plan.fileIDs) {
            let staged = try await runner.stage(sessionID: sessionID, fileIDs: batch)
            guard staged.succeeded else {
                return .failed("Not committed: " + GitWriteText.reasonText(reason: staged.reason, detail: staged.detail))
            }
        }
        guard GitWriteLimits.messageAccepted(plan.message) else { return .failed("Not committed: the message is empty or too long.") }
        let result = try await runner.commit(sessionID: sessionID, message: plan.message, skipHooks: plan.skipHooks)
        guard result.succeeded else {
            return .failed("Not committed: " + GitWriteText.reasonText(reason: result.reason, detail: result.detail))
        }
        return .done(GitWriteText.committed(result) + ".")
    }
}

public enum MergeFlowText {
    public static func label(_ step: MergeFlowStep, plan: MergeFlowPlan) -> String {
        switch step {
        case .commit: "Commit \(Plural.count(plan.fileIDs.count, "uncommitted file"))"
        case .check: "Check the merge again"
        case .merge: "Merge into \(plan.targetName)"
        case .free: "Stop the agent and free this workspace"
        case .push: "Push \(plan.targetName)"
        }
    }
    static func notDone(_ step: MergeFlowStep, plan: MergeFlowPlan) -> String {
        switch step {
        case .commit: "Nothing was committed."
        case .check, .merge: "Nothing was merged into \(plan.targetName)."
        case .free: "The agent and its workspace were left as they were."
        case .push: "\(plan.targetName) wasn't pushed."
        }
    }
    static func unfinished(_ step: MergeFlowStep, plan: MergeFlowPlan) -> String {
        switch step {
        case .commit: "A commit was being made when this stopped; Changes shows whether it was."
        case .check: "Nothing was merged into \(plan.targetName)."
        case .merge: "A merge into \(plan.targetName) was running when this stopped; Changes shows its outcome."
        case .free: "The workspace was being freed when this stopped; File → Workspace Cleanup shows where it stands."
        case .push: "\(plan.targetName) was being pushed when this stopped; the Repository tab shows whether it was."
        }
    }
    static func failed(_ step: MergeFlowStep, plan: MergeFlowPlan, error: String) -> String {
        switch step {
        case .commit: "Not committed: \(error)"
        case .check, .merge: "Not merged into \(plan.targetName): \(error)"
        case .free: "Merged, but the workspace wasn't freed: \(error)"
        case .push: "Merged, but \(plan.targetName) wasn't pushed: \(error)"
        }
    }
    static func notMergeable(_ check: IntegrationPreflight) -> String {
        let target = check.targetName ?? "the branch"
        switch check.result {
        case .conflicts:
            let files = check.conflicts.prefix(3).map(\.path).joined(separator: ", ")
            return "Not merged: \(check.summary) (\(files)\(check.conflicts.count > 3 || check.conflictsTruncated ? ", …" : ""))."
        case .clean where check.targetWorktreeDirty == true:
            return "Not merged: \(target)'s checkout has uncommitted changes. Commit or stash them there first."
        case .clean: return "Not merged: \(target) isn't checked out where Noon can merge into it."
        default: return "Not merged: \(check.summary)."
        }
    }
}
