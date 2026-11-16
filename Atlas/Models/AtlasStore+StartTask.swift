import AppKit
import AtlasCore
import Foundation

// Starting a task: `runTask` (moved whole out of AtlasStore.swift for XP9).
@MainActor extension AtlasStore {
    /// PL4: the question at a project's first task: true to trust, false to keep asking.
    static func askAgentTrust(project: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = AgentTrustText.question(project: project)
        alert.informativeText = AgentTrustText.explanation
        alert.addButton(withTitle: AgentTrustText.trust)
        alert.addButton(withTitle: AgentTrustText.keepAsking)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// PL3: after a task's setup failed: run its command again, or start the agent anyway.
    func answerTaskSetup(sessionID: String, runAgain: Bool) {
        guard let client = client(forSession: sessionID) else { return }
        Task {
            do { try await client.answerTaskSetup(sessionID: sessionID, runAgain: runAgain) }
            catch { runtimeError = error.localizedDescription }
        }
    }

    /// Starts a task with a supported agent (Claude Code or Codex): saves its draft,
    /// then launches it in an isolated workspace with the agent's launch mode.
    func runTask(agent: AgentChoice, title: String, projectID requestedProjectID: UUID? = nil, requestedScope: TaskScope? = nil,
                 requestedContext: ArchitectureTaskContext? = nil, also: [String] = [], onStarted: (() -> Void)? = nil) {
        let destination = requestedProjectID ?? selectedProjectID
        guard let project = projects.first(where: { $0.id == destination }), !project.isDemo,
              agent.available, let program = agent.program, let mode = agent.mode else { return }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try requestedScope?.validate(projectID: destination.uuidString.lowercased())
            try requestedContext?.validate(projectID: destination.uuidString.lowercased())
        } catch { runtimeError = error.localizedDescription; return }
        let projectID = destination.uuidString.lowercased()
        // The same submission keeps its IDs until it starts or definitively fails, so
        // repeating it while a slow launch is pending cannot start a second agent: the
        // client refuses it, and once the launch lands the runtime returns that session.
        let submission = [projectID, agent.name, title, Self.canonical(requestedScope), Self.canonical(requestedContext),
                          also.joined(separator: ",")].joined(separator: "\u{1F}")
        let ids = launchIDs[submission] ?? (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        launchIDs[submission] = ids
        let (draftID, sessionID) = ids
        // PL1: Return, for the start's stamps (once per task).
        PerformanceLog.shared.taskStartBegan(sessionID)
        // PL4: a project's first task asks once whether its agents trust Noon's
        // workspaces of it (Claude Code and Codex ask about every new folder).
        let askTrust = project.agentTrust == "unset"
        let trusted = askTrust ? Self.askAgentTrust(project: project.name) : nil
        perform(.project(projectID)) { client in
          do {
            if let trusted { try await client.setAgentTrust(projectID: projectID, trusted: trusted) }
            guard try await self.confirmProjectIfNeeded(destination, client: client) else { return }
            let launchMode = try await self.refreshedLaunchMode(mode, program: program, launchID: sessionID, client: client) ?? mode
            let draft = try await self.draftParams(id: draftID, projectID: projectID, title: title, provider: agent.name,
                                                   scope: requestedScope, context: requestedContext, client: client)
            _ = try await client.request("draft.save", params: .object(draft))
            var start: [String: JSONValue] = [
                "id": .string(sessionID), "project_id": .string(projectID), "draft_id": .string(draftID),
                "title": .string(title), "provider": .string(agent.name), "program": .string(program),
                "args": .array([]), "integration": .string(launchMode.rawValue), "requested_scope": try requestedScope.map(JSONValue.encode) ?? .null
            ]
            // The launch carries exactly what the draft saved.
            if let context = draft["requested_context"] { start["requested_context"] = context }
            // AC4: sent only when off, so a default launch is what it was.
            if !AtlasSettingsView.agentToolsOn { start["agent_tools"] = .bool(false) }
            // XP9: sent only when it isn't empty (`task_copies_v1`); the copies' ids are
            // minted with the task's and kept with them while the launch is pending.
            if !also.isEmpty {
                let copies = self.launchCopies[sessionID] ?? also.map { _ in UUID().uuidString.lowercased() }
                self.launchCopies[sessionID] = copies
                start["also"] = .array(zip(copies, also).map { .object(["id": .string($0), "project_id": .string($1)]) })
            }
            let result = try await client.request("session.start", params: .object(start))
            self.launchIDs[submission] = nil
            self.launchModes[sessionID] = nil
            self.launchCopies[sessionID] = nil
            self.startedTask = StartedTask(serial: self.startedTask.serial + 1, title: title)
            self.showNewTask = false; self.workspace.showTasks()
            self.selectedLiveSessionID = result["id"].string
            onStarted?()
          } catch {
            if !RuntimeClient.isAwaitingReply(error) {
                self.launchIDs[submission] = nil
                self.launchModes[sessionID] = nil
                self.launchCopies[sessionID] = nil
            }
            throw Self.explainingSize(error)
          }
        }
    }
}
