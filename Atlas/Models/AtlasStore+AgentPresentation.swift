import AtlasCore
import Foundation

@MainActor extension AtlasStore {
    func openNotifiedTask(_ id: String) {
        pendingNotificationSessionID = id
        openPendingNotification()
    }
    func openPendingNotification() {
        guard let id = pendingNotificationSessionID,
              liveSessions.contains(where: { $0.id == id && !$0.isArchived }) else { return }
        pendingNotificationSessionID = nil
        showAttention = false
        focusTerminal(sessionID: id)
        notifications.clear(sessionID: id)
    }

    /// XP9: a task's copy goes by its task's agent.
    func agent(_ sessionID: String) -> AgentIdentity? { agents[sessionID] ?? agents[taskCopies.task(of: sessionID)] }
    /// The one name a task and its agent go by (`SessionRecord.headline`: the user's
    /// name for it, else the title its agent gave the conversation, else its
    /// instructions' first line). A task's copy goes by its task's. Nil once removed.
    func agentName(_ sessionID: String) -> String? {
        (record(taskCopies.task(of: sessionID)) ?? record(sessionID))?.headline
    }
    /// XP9: the projects whose copy a running task no longer has (cleaned up, left
    /// out of a resume).
    func removedCopies(of session: SessionRecord) -> [String] {
        guard session.state.isActive else { return [] }
        return (taskCopies.copies[session.id] ?? []).filter { !$0.state.isActive }.map { projectName(projectID: $0.projectID) }
    }
    /// Whether a task's agent looks busy: working on a turn, or, for a terminal task,
    /// writing files right now (the map's live touches, AM5).
    func isBusy(_ session: SessionRecord) -> Bool {
        session.isBusy(liveTouch: connection(forSession: session.id)?.snapshot?.busy.map { $0.contains(session.id) } ?? agentBoard.live.contains(session.id))
    }
    func isBusy(sessionID: String) -> Bool { liveSessions.first { $0.id == sessionID }.map(isBusy) ?? false }

    /// CO4: where this task's changes meet other tasks': the files both changed (the
    /// app's own overlaps), and the runtime's delete/modify warnings and imports.
    func coordinationNote(_ session: SessionRecord) -> CoordinationNote {
        inspections(forSession: session.id).coordinationNotes[session.id] ?? CoordinationNote()
    }

    /// ND1: a project's suggested merge order (CO7), in lines; nil without one.
    func mergeOrderLines(projectID: String) -> [String]? {
        let coordination = inspections(forProject: projectID).coordination[projectID]
        return CoordinationText.mergeOrder(coordination?.mergeOrder, branch: coordination?.targetBranch, names: agentNames)
    }

    /// Agents by name in slot order, quoted and cut short for a sentence
    /// (“Fix the parser” and “Add a cache”); a removed task is "another task".
    func agentNames(_ sessionIDs: [String]) -> String {
        let ordered = Set(sessionIDs).sorted { (agent($0)?.slot ?? .max, $0) < (agent($1)?.slot ?? .max, $1) }
        // Agents are listed even when two share a name; tasks without one are said once.
        let named = ordered.compactMap { agentName($0) }.map { "“\(TaskInstructions.shortened($0, to: 40))”" }
        let names = named + (named.count < ordered.count ? ["another task"] : [])
        return ListFormatter.localizedString(byJoining: names)
    }
    /// The other tasks whose changes share files with this one's.
    func overlapPartners(of sessionID: String) -> [String] {
        Array(Set((inspections(forSession: sessionID).overlapPartners[sessionID] ?? [:]).values.joined()))
    }


    /// XP5: a project a running agent just moved into is added to what the map shows
    /// (`MapScopeFollow`): only for a live touch, so history replayed at launch adds
    /// nothing, and a project hidden again stays hidden until an agent next moves there.
    func followAgentsIntoProjects(_ sessions: [SessionRecord]) {
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        var current: [String: String] = [:], live: Set<String> = []
        for session in sessions where session.state.isActive && !session.isArchived {
            let touch = agentLastTouches.touches[session.id]
            current[session.id] = touch?.place?.projectID ?? session.projectID
            if let touch, ArchitectureTouch.isLive(at: touch.at, now: now) { live.insert(session.id) }
        }
        let scope = workspace.state.canvasScope, all = mapScopeProjects.map(\.id)
        // A task first seen (a new task, a host's tasks after launch) moved nowhere.
        let previous = agentProjects
        let added = MapScopeFollow.additions(previous: previous, current: current, live: live, shows: scope.shows)
            .filter(all.contains)
        agentProjects = current
        guard !added.isEmpty else { return }
        // A set keeps the projects of a computer that hasn't reported yet (XP1).
        let shown: Set<String> = if case .projects(let ids) = scope { ids } else { Set(scope.shown(in: all)) }
        let unreported = shown.subtracting(all)
        workspace.widen(to: unreported.isEmpty ? CanvasScope.showing(shown.union(added), of: all) : .projects(shown.union(added)))
    }
}
