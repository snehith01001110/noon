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
              mergeFlows.updates[sessionID]?.state != .running else { return }
        let name = targetRef.hasPrefix("refs/heads/") ? String(targetRef.dropFirst(11)) : targetRef
        let head = changes.headCommit
        func set(_ state: MergeFlowModel.Update) { mergeFlows.updates[sessionID] = .init(state: state, head: head, target: target) }
        set(.running)
        Task {
            do {
                let (result, conflicts) = try await client.updateWorkspace(sessionID: sessionID, targetRef: targetRef,
                                                                           expectedTarget: target, expectedHead: changes.headCommit)
                if result.succeeded {
                    // Said against the commits it made, so it shows once Changes catches up.
                    mergeFlows.updates[sessionID] = .init(state: .updated("\(AskAgentText.updated) '\(name)': \(String((result.commit ?? "").prefix(7)))"),
                                                          head: result.commit ?? head, target: target)
                } else if result.reason == "conflicts" {
                    set(.conflicts(conflicts))
                } else {
                    set(.refused(GitWriteText.reasonText(reason: result.reason, detail: result.detail)))
                }
            } catch {
                set(.refused(AtlasIssue(error.localizedDescription).message))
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
            // The agent at rest by its hooks (a resumed one too, once it started), and its
            // current run's terminal taking pastes (the marks on): never keystrokes into a
            // startup prompt or menu. Waits up to 45 s, then says why not.
            let deadline = Date().addingTimeInterval(resume ? 45 : 5)
            var refusal: String? = "The agent isn’t ready for a message yet."
            while Date() < deadline {
                if let current = self.record(taskID), current.state == .running, current.agentState != nil,
                   UpdateOffer.askRefusal(agent: current) == nil {
                    refusal = terminalRegistry.paste(message, client: client, sessionID: taskID, generation: current.resumes ?? 0)
                    if refusal == nil { break }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if let refusal { runtimeError = refusal } else { focusTerminal(sessionID: taskID) }
        }
    }
}
