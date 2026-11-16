import AtlasCore
import Foundation

/// PL11: Update from the project's branch (Noon's own clean merge, `session.git.update`)
/// and Ask Agent to Resolve (a prepared message pasted into the agent's input, never sent).
@MainActor extension AtlasStore {
    /// Merges the project's branch into the task's at the commits Changes shows.
    func updateFromTarget(_ sessionID: String) {
        let changes = reviews(forSession: sessionID).snapshot(sessionID: sessionID).changes
        guard let client = connection(forSession: sessionID)?.client, let changes, changes.sessionID == sessionID,
              let targetRef = changes.targetRef, let target = changes.targetCommit,
              mergeFlows.updates[sessionID] != .running else { return }
        let name = targetRef.hasPrefix("refs/heads/") ? String(targetRef.dropFirst(11)) : targetRef
        mergeFlows.updates[sessionID] = .running
        Task {
            do {
                let (result, conflicts) = try await client.updateWorkspace(sessionID: sessionID, targetRef: targetRef,
                                                                           expectedTarget: target, expectedHead: changes.headCommit)
                if result.succeeded {
                    mergeFlows.updates[sessionID] = .updated("\(AskAgentText.updated) '\(name)': \(String((result.commit ?? "").prefix(7)))")
                } else if result.reason == "conflicts" {
                    mergeFlows.updates[sessionID] = .conflicts(conflicts)
                } else {
                    mergeFlows.updates[sessionID] = .refused(GitWriteText.reasonText(reason: result.reason, detail: result.detail))
                }
            } catch {
                mergeFlows.updates[sessionID] = .refused(AtlasIssue(error.localizedDescription).message)
            }
            connection(forSession: sessionID)?.reviews.clearIntegration(sessionID: sessionID)
            connection(forSession: sessionID)?.inspections.refreshReview(sessionID: sessionID)
        }
    }

    /// Opens the task's terminal, resumes an ended agent, and pastes `message` into its
    /// input for the user to read and send. Nothing is sent for them.
    func askAgent(_ sessionID: String, message: String) {
        let taskID = taskCopies.task(of: sessionID)
        guard let record = record(taskID), let client = connection(forSession: taskID)?.client else { return }
        if let refusal = UpdateOffer.askRefusal(agent: record) { runtimeError = refusal; return }
        workspace.select(.session(taskID))
        workspace.setDetailTab(.terminal, sessionID: taskID)
        let resume = !record.state.isActive
        if resume { resumeSession(record) }
        Task {
            if resume {
                // The resumed agent draws its input box after it starts.
                let deadline = Date().addingTimeInterval(30)
                while Date() < deadline, self.record(taskID)?.state != .running { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(2))
            }
            // The terminal's emulator exists once its tab draws.
            var refusal: String? = "Open the task's terminal first."
            for _ in 0..<30 {
                refusal = terminalRegistry.paste(message, client: client, sessionID: taskID)
                guard refusal == "Open the task's terminal first." else { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if let refusal { runtimeError = refusal } else { focusTerminal(sessionID: taskID) }
        }
    }
}
