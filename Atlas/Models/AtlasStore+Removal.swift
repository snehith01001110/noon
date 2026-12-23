import AppKit
import AtlasCore

/// WL4: removing a task deletes its workspace, branch and history. What would be lost
/// is counted by the runtime and named first; a task that holds nothing asks once.
extension AtlasStore {
    /// False when the user kept the task.
    func removeForGood(_ session: SessionRecord, client: RuntimeClient) async throws -> Bool {
        // Text typed into one of its files and not saved is work the runtime can't see (ED1).
        if let unsaved = workspace.workbench.cleanupRefusal(sessionID: session.id) { throw RuntimeFailure(unsaved) }
        try await stopped(session, client: client)
        let loss = try await client.previewTaskRemoval(sessionID: session.id)
        // Stopping it was already confirmed, and nothing is lost: one question is enough.
        if !loss.nothing || !session.state.isActive {
            let alert = NSAlert()
            alert.messageText = TaskRemovalText.title(loss)
            alert.informativeText = TaskRemovalText.message(loss, name: session.headline)
            let confirm = alert.addButton(withTitle: TaskRemovalText.button(loss))
            let cancel = alert.addButton(withTitle: "Cancel")
            if !loss.nothing {
                // Return keeps the work; deleting it takes a click.
                alert.alertStyle = .critical
                confirm.hasDestructiveAction = true
                confirm.keyEquivalent = ""
                cancel.keyEquivalent = "\r"
            }
            guard await AlertSheet.ask(alert) == .alertFirstButtonReturn else { return false }
        }
        // Also its copies in other projects, and what was typed while the question was open.
        for held in loss.workspaces {
            if let unsaved = workspace.workbench.cleanupRefusal(sessionID: held.sessionID) { throw RuntimeFailure(unsaved) }
        }
        let notes = try await client.removeTask(sessionID: session.id, confirmed: loss)
        if selectedLiveSessionID == session.id { workspace.select(.none) }
        if !notes.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = TaskRemovalText.removed(session.headline)
            alert.informativeText = notes.joined(separator: " ")
            _ = await AlertSheet.ask(alert)
        }
        return true
    }

    /// The one question before finished tasks are deleted (Workspace Cleanup).
    func confirmDeleting(_ found: [(WorkspaceCleanupModel.Chosen, TaskLoss)]) async -> Bool {
        let question = FinishedTasksText.question(found.map { ($0.0.title, $0.1) }, bytes: found.reduce(0) { $0 + $1.0.bytes })
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        let confirm = alert.addButton(withTitle: question.button), cancel = alert.addButton(withTitle: "Cancel")
        if !found.allSatisfy(\.1.nothing) {
            alert.alertStyle = .critical
            confirm.hasDestructiveAction = true
            confirm.keyEquivalent = ""
            cancel.keyEquivalent = "\r"
        }
        return await AlertSheet.ask(alert) == .alertFirstButtonReturn
    }
    /// A task's copies in other projects.
    func copies(ofTask id: String) -> [String] {
        connection(forSession: id)?.sessions.filter { $0.copyOf == id }.map(\.id) ?? []
    }

    func finishedTasks(ofProject id: UUID) -> Int {
        liveSessions.filter { $0.projectID == id.uuidString.lowercased() && $0.copyOf == nil && !$0.state.isActive }.count
    }

    /// The runtime deletes the finished tasks' workspaces that hold no work by itself,
    /// once the project is removed. NL5: those that hold some are named first, and go
    /// with it if the user says so.
    func removeProject(_ projectID: String, name: String, client: RuntimeClient) async throws {
        let tasks = liveSessions.filter { $0.projectID == projectID && $0.copyOf == nil }
        guard !tasks.contains(where: \.state.isActive) else { throw RuntimeFailure("This project has running tasks. Stop or remove them before removing the project.") }
        var holding: [(WorkspaceCleanupModel.Chosen, TaskLoss)] = [], unchecked = 0
        if !tasks.isEmpty {
            let checking = WorkspaceCheckSheet(count: tasks.count)
            checking.present()
            for task in tasks {
                let loss = checking.skipped ? nil : await checking.run { try? await client.previewTaskRemoval(sessionID: task.id) }
                guard let loss else { unchecked += 1; continue }
                if loss.nothing { continue }
                let bytes = autoFree.tasks.first { $0.id == task.id }?.bytes ?? 0
                holding.append((.init(id: task.id, title: task.headline, bytes: bytes, copies: copies(ofTask: task.id)), loss))
            }
            checking.dismiss()
        }
        var kept: String?
        if !holding.isEmpty || unchecked > 0 {
            let alert = NSAlert()
            alert.messageText = holding.isEmpty ? "Remove \(name) without checking its tasks?" : "Also delete the work in its finished tasks?"
            alert.informativeText = FinishedTasksText.project(name, losses: holding.map(\.1), unchecked: unchecked, bytes: holding.reduce(0) { $0 + $1.0.bytes })
            alert.addButton(withTitle: "Remove and Keep Work")
            if !holding.isEmpty { alert.addButton(withTitle: "Remove and Delete Work").hasDestructiveAction = true }
            alert.addButton(withTitle: "Cancel")
            switch await AlertSheet.ask(alert) {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn where !holding.isEmpty:
                let model = WorkspaceCleanupModel()
                model.refusal = { [weak self] in self?.workspace.workbench.cleanupRefusal(sessionID: $0) }
                let outcome = await model.delete(holding) { _ in client }
                if !outcome.failed.isEmpty { kept = FinishedTasksText.outcome(deleted: 0, bytes: 0, failed: outcome.failed) }
            default: return
            }
        }
        _ = try await client.request("project.remove", params: .object(["id": .string(projectID)]))
        if selectedProjectID.uuidString.lowercased() == projectID { selectedProjectID = AtlasProject.demo.id }
        autoFree.refresh(connections)
        if let kept { runtimeError = kept + " See File → Workspace Cleanup." }
    }

    /// A host whose runtime can't delete a task whole yet: the task leaves the list, and
    /// its workspace goes only if its work is merged.
    func removeKeepingWorkspace(_ session: SessionRecord, client: RuntimeClient) async throws {
        if session.state.isActive { try await archive(session, client: client); return }
        // CL3: a finished task whose work is merged can take its workspace with it.
        var preview: WorkspaceCleanupPreview?
        if await client.supportsFullWorkspaceCleanup(),
           let status = try? await client.request("session.workspace.cleanup.status", params: .object(["id": .string(session.id)])),
           status["kind"].string == "not_requested" {
            let checking = WorkspaceCheckSheet(count: 1)
            checking.present()
            preview = await checking.run { try? await client.previewWorkspaceCleanup(sessionID: session.id, targetRef: nil, timeout: 30) }
            checking.dismiss()
        }
        // A workspace holding unsaved text in Noon is kept (ED1).
        let eligible = preview?.eligible == true && self.workspace.workbench.cleanupRefusal(sessionID: session.id) == nil
        var deleteWorkspace = false
        if eligible, let preview {
            let alert = NSAlert()
            alert.messageText = "Remove this task?"
            alert.informativeText = "Its work is merged, so you can also delete its workspace and branch."
                + (WorkspaceCleanupFormat.ignoredList([preview]).map { " Ignored files would be deleted too: \($0)." } ?? "")
                + " Deleting the workspace can’t be undone."
            // The safe choice is the default; deleting needs the acknowledgement.
            alert.addButton(withTitle: "Remove Only")
            let delete = alert.addButton(withTitle: "Remove and Delete Workspace"
                + (preview.workspaceBytes.map { " (\(WorkspaceCleanupFormat.size($0)))" } ?? ""))
            delete.hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            let acknowledgement = AlertAcknowledgement(alert: alert, enabling: delete,
                title: "Editors and terminals using its workspace are closed")
            switch await AlertSheet.ask(alert) {
            case .alertFirstButtonReturn: deleteWorkspace = false
            case .alertSecondButtonReturn: deleteWorkspace = acknowledgement.checked
            default: return
            }
        } else if (self.integratedTargets[session.id] ?? []).isEmpty {
            // A removed task can't be reopened in Atlas; a merged one has nothing left to lose.
            let alert = NSAlert()
            alert.messageText = "Remove this task?"
            alert.informativeText = "You can’t reopen “\(session.headline)” afterward. Its unmerged changes stay on disk, but you can’t merge them from Noon."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            guard await AlertSheet.ask(alert) == .alertFirstButtonReturn else { return }
        }
        try await self.archive(session, client: client)
        if deleteWorkspace, let preview {
            let result = try await client.commitWorkspaceCleanup(request: try workspaceCleanupRequest(preview), externalWritersClosed: true,
                                                                 timeout: WorkspaceCleanupFormat.commitTimeout)
            if result["kind"].string == "needs_attention" {
                self.runtimeError = (result["message"].string ?? "Couldn’t fully delete the workspace.") + " See File → Workspace Cleanup."
            }
        }
    }

    /// Stops a task that is still live and waits until it has ended (an agent can take
    /// a while to save its work), at most a minute.
    private func stopped(_ session: SessionRecord, client: RuntimeClient) async throws {
        // Recheck the authoritative identity; navigation never invokes this path.
        // `snapshot()` decodes off the main actor (a large history is several ms).
        var snapshot = try await client.snapshot()
        if let current = snapshot.sessions.first(where: { $0.id == session.id }), current.state.isActive {
            if current.state != .stopping {
                _ = try await client.request("session.stop", params: .object(["id": .string(session.id)]))
            }
            for _ in 0..<240 {
                try await Task.sleep(for: .milliseconds(250))
                snapshot = try await client.snapshot()
                if snapshot.sessions.first(where: { $0.id == session.id })?.state.isActive != true { return }
            }
            throw RuntimeFailure(TaskRemovalText.stillStopping(session.headline))
        }
    }
    /// Removes a task from the task list, stopping it first if it is still live.
    private func archive(_ session: SessionRecord, client: RuntimeClient) async throws {
        try await stopped(session, client: client)
        _ = try await client.request("session.archive", params: .object(["id": .string(session.id), "archived": .bool(true)]))
        if self.selectedLiveSessionID == session.id { self.workspace.select(.none) }
    }
}
