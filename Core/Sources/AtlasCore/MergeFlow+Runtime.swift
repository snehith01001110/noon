import Foundation

/// PL10: Commit and Merge's steps against the runtime, each the request the app
/// already makes, with its guards: `session.git.stage` and `session.git.commit`
/// (refused while the agent works, on `index.lock`, by hooks), a fresh
/// `session.integration.preflight`, `session.integration.merge` of the exact commits
/// that check reported (re-checked by the runtime before it writes), `session.stop`,
/// Workspace Cleanup's preview and commit (its whole proof), and the Repository tab's
/// Push bound to the status it was confirmed from.
public struct RuntimeMergeFlowRunner: MergeFlowRunning {
    let client: RuntimeClient
    public init(client: RuntimeClient) { self.client = client }

    public func stage(sessionID: String, fileIDs: [String]) async throws -> GitWriteResult {
        try await client.stage(sessionID: sessionID, fileIDs: fileIDs, unstage: false)
    }
    public func commit(sessionID: String, message: String, skipHooks: Bool) async throws -> GitWriteResult {
        try await client.commit(sessionID: sessionID, message: message, skipHooks: skipHooks)
    }
    public func check(sessionID: String) async throws -> IntegrationPreflight {
        try await client.request("session.integration.preflight", params: .object(["id": .string(sessionID)]), timeout: 60)
            .decode(IntegrationPreflight.self)
    }
    public func merge(_ check: IntegrationPreflight, skipHooks: Bool) async throws -> IntegrationAttempt {
        guard let source = check.sourceCommit, let target = check.targetCommit, let targetRef = check.targetRef else {
            throw RuntimeFailure("The check named no commits to merge.")
        }
        let requestID = UUID().uuidString.lowercased()
        var attempt: IntegrationAttempt
        do {
            attempt = try await client.startMerge(sessionID: check.sessionID, targetRef: targetRef, expectedSource: source,
                                                  expectedTarget: target, requestID: requestID, skipHooks: skipHooks)
        } catch {
            // The attempt may have been journaled before the reply was lost.
            attempt = try await client.mergeStatus(requestID: requestID)
        }
        // A merge runs the repository's hooks, which may take minutes.
        let deadline = Date().addingTimeInterval(30 * 60)
        var failures = 0
        while attempt.state.isPending, Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
            do { attempt = try await client.mergeStatus(requestID: requestID); failures = 0 }
            catch where RuntimeClient.isAwaitingReply(error) {}
            catch { failures += 1; if failures >= 5 { throw error } }
        }
        return attempt
    }
    public func stopAndFree(sessionID: String, targetRef: String) async throws -> String {
        var stopped = false
        let sessions = try await client.snapshot().sessions
        guard let record = sessions.first(where: { $0.id == sessionID }) else { throw RuntimeFailure("The task is gone.") }
        // A copy has no agent of its own: its task's is the one that writes there.
        let agent = record.copyOf.flatMap { task in sessions.first { $0.id == task } } ?? record
        // The agent may have started a turn while the merge ran: it is never stopped mid-work.
        if CommitPlan.blockedByAgent(agent) {
            throw RuntimeFailure("The agent is working again, so it wasn't stopped and its workspace is kept.")
        }
        if record.copyOf != nil {
            if agent.state.isActive { throw RuntimeFailure("Its task's agent still runs; free this copy once the task stops.") }
        } else if record.state.isActive {
            _ = try await client.request("session.stop", params: .object(["id": .string(sessionID)]))
            stopped = true
            var active = true
            for _ in 0..<150 where active {
                try await Task.sleep(for: .milliseconds(100))
                active = try await client.snapshot().sessions.first(where: { $0.id == sessionID })?.state.isActive == true
            }
            if active { throw RuntimeFailure("The agent didn't stop within 15 seconds; its workspace is kept.") }
        }
        let full = await client.supportsFullWorkspaceCleanup()
        let preview = try await client.previewWorkspaceCleanup(sessionID: sessionID, targetRef: full ? nil : targetRef, timeout: 60)
        guard preview.eligible else {
            throw RuntimeFailure((stopped ? "The agent stopped, but its workspace is kept: " : "Its workspace is kept: ") + preview.message)
        }
        // Files Git ignores would go with it and nobody saw them listed: kept, and named.
        let ignored = preview.disposable.filter { !$0.isSettings }
        if !ignored.isEmpty || preview.disposableOmitted > 0 {
            let names = ignored.prefix(5).map(\.path).joined(separator: ", ") + (ignored.count > 5 || preview.disposableOmitted > 0 ? ", …" : "")
            throw RuntimeFailure((stopped ? "The agent stopped, but its workspace is kept" : "Its workspace is kept")
                + ": it holds files Git ignores (\(names)) that freeing would delete. Free it from File → Workspace Cleanup, which lists them.")
        }
        let result = try await client.commitWorkspaceCleanup(request: try workspaceCleanupRequest(preview), externalWritersClosed: true,
                                                             timeout: WorkspaceCleanupFormat.commitTimeout)
        guard result["kind"].string != "needs_attention" else {
            throw RuntimeFailure((result["message"].string ?? "The workspace wasn't fully removed.") + " File → Workspace Cleanup shows where it stands.")
        }
        let size = preview.workspaceBytes.map { " (\(WorkspaceCleanupFormat.size($0)))" } ?? ""
        return (stopped ? "Stopped the agent and freed its workspace" : "Freed its workspace") + size + "."
    }
    public func push(projectID: String, branch: String, expectedHead: String) async throws -> String {
        let status = try await client.repositoryStatus(projectID: projectID)
        guard status.branch == branch, !status.detached else {
            throw RuntimeFailure("The project's checkout isn't on \(branch), so Noon doesn't push it from here.")
        }
        // Only what the merge left: another commit since (the user's, another task's merge) waits.
        guard status.head == expectedHead else {
            throw RuntimeFailure("\(branch) moved after the merge, so nothing was pushed; push it from the Repository tab.")
        }
        // Never creates a branch on a remote: that's the Repository tab's, with its own confirmation.
        guard status.upstream?.remote != nil, !(status.upstream?.isLocal ?? true), RepositoryCommandPreview.push(status) != nil else {
            throw RuntimeFailure("\(branch) has no upstream to push to; push it from the Repository tab the first time.")
        }
        let reply = try await client.operate(projectID: projectID, operation: .push, branch: nil,
                                             expected: RepositoryExpectation(confirming: status))
        if case .refused(let reason, let detail, _, _) = reply {
            throw RuntimeFailure(RepositoryText.reasonText(reason: reason, detail: detail))
        }
        let deadline = Date().addingTimeInterval(10 * 60)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(500))
            guard let operation = try await client.operation(projectID: projectID) else { continue }
            guard !operation.state.isRunning else { continue }
            guard operation.state == .succeeded else {
                throw RuntimeFailure(RepositoryText.reasonText(reason: operation.reason, detail: operation.detail))
            }
            return "Pushed \(branch)" + (status.upstream?.ref.map { " to \($0)" } ?? "") + "."
        }
        throw RuntimeFailure("The push is still running; the Repository tab shows when it ends.")
    }
}
