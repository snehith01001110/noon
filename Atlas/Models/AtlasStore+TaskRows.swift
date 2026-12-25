import AppKit
import AtlasCore
import Combine
import Foundation

/// SP4a: the Agents list's rows. Each row draws a `TaskRowModel` the store refreshes from
/// what it holds (`taskRowContent`); the list orders task IDs once per change of the
/// sessions (`WorkspaceModel.taskOrder`).
@MainActor extension AtlasStore {
    /// Wires the registry and the rows' actions; called once from `init`.
    func attachTaskRows() {
        taskRows.content = { [weak self] id in self?.taskRowContent(id) }
        // The store's own publishes (agents, merges, busy) and the sub-models it reads,
        // each directly, so the rows don't rely on the store forwarding them.
        taskRows.observe([objectWillChange.map { _ in }.eraseToAnyPublisher(),
                          workspace.objectWillChange.map { _ in }.eraseToAnyPublisher()] +
                         connections.flatMap { [$0.inspections.objectWillChange.map { _ in }.eraseToAnyPublisher(),
                                                $0.reviews.objectWillChange.map { _ in }.eraseToAnyPublisher()] })
        let actions = taskRowActions
        actions.select = { [weak self] id in self?.listedSession(id).map { self?.selectLiveSession($0) } }
        actions.locate = { [weak self] id in self?.listedSession(id).map { self?.locateAgent($0) } }
        actions.remove = { [weak self] id in self?.listedSession(id).map { self?.removeSession($0) } }
        actions.showChanges = { [weak self] id in
            guard let self, let session = listedSession(id) else { return }
            selectLiveSession(session); workspace.setDetailTab(.changes, sessionID: id)
        }
        actions.revealWorkspace = { [weak self] in self?.revealRoot(.session($0)) }
        actions.openTerminal = { [weak self] in self?.openTerminal(root: .session($0)) }
        actions.renameTask = { [weak self] id in self?.taskRenameRequest = id }
        actions.merge = { [weak self] id in self?.mergeFlows.request = id }
        actions.push = { [weak self] id in self?.mergeFlows.pushRequest = id }
        actions.startWaitingNow = { [weak self] in self?.startWaitingNow($0) }
        actions.cancelWaiting = { [weak self] in self?.cancelWaiting($0) }
        // PL13: each computer's freeing status, and which workspaces hold unsaved files.
        autoFree.onFreed = { [weak self] freed in
            if let self, !freed.isSubset(of: self.cleanedWorkspaces) { self.cleanedWorkspaces.formUnion(freed) }
        }
        autoFree.start { [weak self] in self?.connections ?? [] }
        if autoFreeUnsaved == nil {
            autoFreeUnsaved = workspace.workbench.$dirtyDocuments.sink { [weak self] dirty in
                guard let self else { return }
                let sessions = Array(Set(dirty.compactMap { $0.root.sessionID }))
                autoFree.reportUnsaved(sessions, connections: connections) { [weak self] in self?.connection(forSession: $0) }
            }
        }
        // PL12: tasks pushed before are asked now and then whether their work landed
        // (one timer, however often the rows are attached).
        if pushedStatusTimer == nil {
            pushedStatusTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshPushedStatuses() }
            }
        }
        // A finished Commit and Merge refreshes the task's Changes and its check.
        mergeFlows.onFinish = { [weak self] id in
            self?.connection(forSession: id)?.reviews.clearIntegration(sessionID: id)
            self?.connection(forSession: id)?.inspections.refreshReview(sessionID: id)
        }
        actions.showProjectOnMap = { [weak self] id in self?.listedSession(id).map { self?.showProjectOnMap($0.projectID) } }
        actions.shown = { [weak self] id, shown in self?.connection(forSession: id)?.inspections.rowVisibility.setShown(id, shown) }
    }

    private func listedSession(_ id: String) -> SessionRecord? { liveSessions.first { $0.id == id } }

    /// What a listed task's row draws now; nil once it isn't listed.
    func taskRowContent(_ id: String) -> TaskRowContent? {
        guard let session = listedSession(id), !session.isArchived else { return nil }
        let note = coordinationNote(session)
        let mergeFirst = mergeFirstLine(session)
        let changes = reviews(forSession: id).snapshot(sessionID: id).changes
        // PL12: its work is already in its branch's target, seen by a fetch.
        let landedBase = mergeFlows.branchStatuses[id].flatMap { $0.contained == true ? $0.base : nil }
        let merged = TaskRowContent.hidesGit(active: session.state.isActive,
                                             merged: !(integratedTargets[id] ?? []).isEmpty || landedBase != nil)
        var content = TaskRowContent.make(
            session: session, agent: agent(id), project: projectName(for: session), selected: selectedLiveSessionID == id,
            busy: isBusy(session), activity: agentBoard.activity[id], changed: merged ? nil : changes?.listedCount,
            told: ActivityObservation.noonToldCount(inspections(forSession: id).activity.observations, of: session), outside: agentBoard.outside[id],
            coordination: TaskRowContent.withMergeFirst(mergeFirst, note.lines(names: agentNames), warns: note.warns),
            coordinationWarns: note.warns,
            integrated: integratedTargets[id],
            canRemove: !busy && connection(forSession: id)?.ready == true,
            canRename: !busy && connection(forSession: id)?.ready == true && connection(forSession: id)?.sessionRenameAvailable == true,
            hostAlias: connection(forSession: id)?.endpoint.hostID.map { hostAliases[$0] ?? $0 },
            whereabouts: session.state.isActive ? agentWhereLine(session) : nil,
            starting: session.state == .preparing ? TaskStartText.phrase(starting: agentBoard.starting[id], queued: agentBoard.queued.contains(id),
                                                                          provider: session.provider) : nil,
            git: TaskRowGit(merged ? nil : changes))
        content.say(AgentMessageLines(task: id, messages: agentBoard.messages) { listedSession($0)?.headline })
        // PL10: Commit and Merge… while the agent isn't working and there is work to merge.
        content.canMerge = canOfferMergeFlow(session)
        // PL12: not once the workspace was freed, its branch with it (the changes last read stay).
        content.canPush = !cleanedWorkspaces.contains(id) && connection(forSession: id)?.branchPushAvailable == true && !CommitPlan.blockedByAgent(session)
            && ((changes?.ahead ?? 0) > 0 || session.pushTarget != nil)
        if let landedBase { content.landed = "Its changes are in \(landedBase)" }
        // XP9: the other projects it also works in.
        let also = (taskCopies.copies[id] ?? []).map { projectName(projectID: $0.projectID) }
        if !also.isEmpty { content.metaParts.append(TaskCopiesText.alsoIn(also)) }
        return content
    }
    /// PA6: a finished task (its agent done, not merged) that running tasks
    /// change or use files of says to merge it first; nil otherwise.
    func mergeFirstLine(_ session: SessionRecord) -> String? {
        guard session.agentState == "review" || !session.state.isActive else { return nil }
        let running = Set(liveSessions.filter { $0.id != session.id && $0.state.isActive && $0.agentState != "review" }.map(\.id))
        return coordinationNote(session).mergeFirst(running: running)
    }

    /// XP5: where a task's agent is, from the runtime's last touch (both agents).
    func agentWhereLine(_ session: SessionRecord) -> (text: String, warns: Bool)? {
        let whereabouts = agentLastTouches.touches[session.id].map {
            TaskWhereaboutsResolver.resolve(ownProject: session.projectID, touches: [$0])
        } ?? nil
        return TaskWhereText.line(whereabouts, ownProject: session.projectID, name: { projectName(projectID: $0) })
    }

    /// PL10: Commit and Merge is offered while the agent isn't working (stopped, ended
    /// or waiting at rest) and the task has commits ahead or uncommitted files; for a
    /// task's copy (XP9), while its task's agent isn't working.
    func canOfferMergeFlow(_ session: SessionRecord) -> Bool {
        let agent = record(taskCopies.task(of: session.id)) ?? session
        guard let connection = connection(forSession: session.id), connection.ready, connection.mergeAvailable,
              connection.commits.available, session.state != .preparing, !CommitPlan.blockedByAgent(agent),
              !mergeFlows.isRunning(session.id) else { return false }
        let changes = reviews(forSession: session.id).snapshot(sessionID: session.id).changes
        return (changes?.ahead ?? 0) > 0 || changes?.sections.contains { [.staged, .unstaged, .untracked].contains($0.kind) && !$0.files.isEmpty } == true
    }

    /// The Tasks list's order for its project filter (nil: every project).
    func taskOrder(projectID: String?) -> TaskListOrder {
        workspace.taskOrder(projectID: projectID, slots: agents.identities.mapValues(\.slot),
                            merged: Set(integratedTargets.filter { !$0.value.isEmpty }.keys))
    }

    /// PL7: the user's own name for a task; empty goes back to the agent's title or
    /// the instructions' first line.
    func renameTask(sessionID: String, to name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        perform(.session(sessionID)) { client in
            _ = try await client.request("session.rename", params: .object(["id": .string(sessionID), "title": .string(title)]))
        }
    }

    func projectName(for session: SessionRecord) -> String { projectName(projectID: session.projectID) }
    func projectName(projectID: String) -> String {
        projects.first { $0.id == UUID(uuidString: projectID) }?.name ?? "Unavailable project"
    }
}
