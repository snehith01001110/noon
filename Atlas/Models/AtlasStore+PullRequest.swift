import AppKit
import AtlasCore
import Foundation

/// PL12: a task's branch pushed under a readable name, its pull request opened in the
/// browser, and where its work stands on the remote.
@MainActor extension AtlasStore {
    /// Reads where the task's work stands (`session.branch.status`).
    func refreshBranchStatus(_ sessionID: String) {
        guard let connection = connection(forSession: sessionID), connection.branchPushAvailable,
              let client = connection.client else { return }
        Task {
            if let status = try? await client.branchStatus(sessionID: sessionID), status.sessionID == sessionID {
                if mergeFlows.branchStatuses[sessionID] != status { mergeFlows.branchStatuses[sessionID] = status }
            }
        }
    }
    /// Now and then, for tasks pushed before, so a row can say their work landed.
    func refreshPushedStatuses() {
        let pushed = liveSessions.filter { $0.pushTarget != nil && !$0.isArchived }.prefix(8)
        for session in pushed { refreshBranchStatus(session.id) }
    }

    /// Pushes the task's branch at `head` to `branch` on `remote`, then follows the
    /// operation to its end (as the Repository tab does).
    func pushBranch(_ sessionID: String, remote: String, branch: String, head: String) {
        guard let session = record(sessionID), let client = connection(forSession: sessionID)?.client,
              mergeFlows.pushes[sessionID] != .running else { return }
        mergeFlows.pushes[sessionID] = .running
        Task {
            do {
                switch try await client.pushBranch(sessionID: sessionID, remote: remote, branch: branch, expectedHead: head) {
                case .refused(let reason, let detail, _, _):
                    mergeFlows.pushes[sessionID] = .failed(TaskPushText.failed(reason: reason, detail: detail))
                case .started(let operationID, _):
                    let deadline = Date().addingTimeInterval(10 * 60)
                    while Date() < deadline {
                        try await Task.sleep(for: .milliseconds(400))
                        guard let operation = try await client.operation(projectID: session.projectID),
                              operation.operationID == operationID, !operation.state.isRunning else { continue }
                        mergeFlows.pushes[sessionID] = operation.state == .succeeded
                            ? .pushed("Pushed to \(remote)/\(branch).")
                            : .failed(TaskPushText.failed(reason: operation.reason, detail: operation.detail))
                        break
                    }
                    if mergeFlows.pushes[sessionID] == .running {
                        mergeFlows.pushes[sessionID] = .failed("The push is still running; the Repository tab shows when it ends.")
                    }
                }
            } catch {
                mergeFlows.pushes[sessionID] = .failed(AtlasIssue(error.localizedDescription).message)
            }
            refreshBranchStatus(sessionID)
            connection(forSession: sessionID)?.inspections.refreshReview(sessionID: sessionID)
        }
    }

    /// Opens the host's page for a pull request from the pushed branch, or copies the
    /// branch's name for a host Noon doesn't know.
    func openPullRequest(_ sessionID: String) {
        guard let status = mergeFlows.branchStatuses[sessionID], let branch = status.branch else { return }
        if let web = status.web, let url = web.compare(base: status.baseBranch ?? "main", branch: branch) {
            NSWorkspace.shared.open(url)
        } else {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(branch, forType: .string)
        }
    }
}
