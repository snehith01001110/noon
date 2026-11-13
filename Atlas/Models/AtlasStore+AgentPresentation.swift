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

    func agent(_ sessionID: String) -> AgentIdentity? { agents[sessionID] }
    /// Whether a task's agent looks busy: working on a turn, or, for a terminal task,
    /// writing files right now (the map's live touches, AM5).
    func isBusy(_ session: SessionRecord) -> Bool {
        session.isBusy(liveTouch: connection(forSession: session.id)?.snapshot?.busy.map { $0.contains(session.id) } ?? agentBoard.live.contains(session.id))
    }
    func isBusy(sessionID: String) -> Bool { liveSessions.first { $0.id == sessionID }.map(isBusy) ?? false }

    /// Agents by name in slot order, joined for a sentence ("Agent 2 and Agent 4"); a
    /// task without an agent (removed) is "another task".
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

    func agentNames(_ sessionIDs: [String]) -> String {
        let ordered = Set(sessionIDs).sorted { (agent($0)?.slot ?? .max, $0) < (agent($1)?.slot ?? .max, $1) }
        // Agents are listed even when two share a name; tasks without one are said once.
        let named = ordered.compactMap { agent($0)?.displayName }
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
        // A task first seen moves from its own project.
        var previous = agentProjects
        for session in sessions where previous[session.id] == nil { previous[session.id] = session.projectID }
        let added = MapScopeFollow.additions(previous: previous, current: current, live: live, shows: scope.shows)
            .filter(all.contains)
        agentProjects = current
        guard !added.isEmpty else { return }
        workspace.widen(to: CanvasScope.showing(Set(scope.shown(in: all)).union(added), of: all))
    }
}
