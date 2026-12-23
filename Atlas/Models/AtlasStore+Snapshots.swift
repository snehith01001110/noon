import AtlasCore
import Foundation

@MainActor extension AtlasStore {
    func refresh() async throws {
        // An explicit refresh updates each current relay; a disconnected computer's
        // retained snapshot is never replaced by an empty one.
        for connection in connections where connection.ready { try await connection.refresh() }
    }
    var mergedArchitecture: [String: ArchitectureProjectState] {
        connections.reduce(into: [:]) { result, connection in result.merge(connection.inspections.architecture) { _, newer in newer } }
    }
    var mergedCodeGraph: [String: CodeGraphStatus] {
        // Each status is keyed by the project's globally unique identity.
        connections.reduce(into: [:]) { result, connection in result.merge(connection.codeGraph) { _, newer in newer } }
    }
    func applyConnections() throws {
        var records: [AtlasProject] = [], savedDrafts: [TaskDraft] = [], sessions: [SessionRecord] = []
        var confirming: Set<UUID> = [], touches: [String: ArchitectureTouch] = [:]
        var busyIDs: Set<String> = [], hasBusy = false, queued: Set<String> = [], outside: [String: SessionOutside] = [:]
        var starting: [String: String] = [:], setupFailures: [String: TaskSetupFailure] = [:]
        var stopCommands: [String: Int] = [:], leftAfterStop: [String: [String]] = [:]
        var integrations: [IntegrationAttempt] = [], integrated: [RuntimeSnapshot.IntegratedTarget] = []
        var waiting: [WaitingTask] = [], messages: [AgentMessages] = [], loads: [ComputerLoad] = []
        for connection in connections {
            guard let snapshot = connection.snapshot else { continue }
            for record in snapshot.projects {
                guard let id = UUID(uuidString: record.id) else { throw RuntimeFailure("Couldn’t read Noon’s saved projects.") }
                records.append(AtlasProject(id: id, name: record.name, path: record.path, isDemo: false,
                                            hostID: connection.endpoint.hostID, folderPresent: record.folderPresent))
                if record.requiresFolderConfirmation == true { confirming.insert(id) }
            }
            for record in snapshot.drafts {
                guard let id = UUID(uuidString: record.id), let projectID = UUID(uuidString: record.projectID) else { throw RuntimeFailure("Couldn’t read Noon’s saved drafts.") }
                savedDrafts.append(TaskDraft(id: id, projectID: projectID, title: record.title, provider: record.provider,
                    createdAt: Date(timeIntervalSince1970: Double(record.createdAt) / 1000), requestedScope: record.requestedScope,
                    requestedContext: record.requestedContext))
            }
            sessions += connection.sessions
            touches.merge(SessionLastTouch.touches(snapshot.lastTouches, of: Set(connection.sessions.map(\.id)))) { _, next in next }
            if let busy = snapshot.busy { busyIDs.formUnion(busy); hasBusy = true }
            queued.formUnion(snapshot.queued ?? [])
            starting.merge(snapshot.starting ?? [:]) { _, next in next }
            setupFailures.merge(snapshot.setup ?? [:]) { _, next in next }
            stopCommands.merge(snapshot.commands ?? [:]) { _, next in next }
            leftAfterStop.merge(snapshot.leftAfterStop ?? [:]) { _, next in next }
            outside.merge((snapshot.outside ?? [:]).filter { entry in connection.sessions.contains { $0.id == entry.key } }) { _, next in next }
            integrations += snapshot.integrations; integrated += snapshot.integrated ?? []
            waiting += snapshot.waiting ?? []
            messages += snapshot.messages ?? [] // both tasks run on one computer
            if connection.ready, let load = snapshot.machineLoad { // a lost host's says nothing
                loads.append(ComputerLoad(host: connection.endpoint.hostID.map { hostAliases[$0] ?? $0 }, load: load))
            }
        }
        let started = Set(sessions.map(\.id)); launchIDs = launchIDs.filter { !started.contains($0.value.1) }
        if projectsNeedingConfirmation != confirming { projectsNeedingConfirmation = confirming }
        // XP9: copies are their task's: never rows, notifications or agents of their own.
        let split = TaskCopies.split(sessions)
        if split != taskCopies { taskCopies = split }
        sessions = split.tasks
        if projects != [.demo] + records { projects = [.demo] + records }
        if !projectsLoaded { projectsLoaded = true }
        let projectIDs = Set(records.map { $0.id.uuidString.lowercased() })
        architectureMap.pruneStoredGeometry(keeping: projectIDs)
        if drafts != savedDrafts { drafts = savedDrafts }
        if waitingTasks != waiting { waitingTasks = waiting }
        workspace.update(projectIDs: projectIDs, sessions: sessions, projectOrder: records.map { $0.id.uuidString.lowercased() },
                         complete: connections.allSatisfy { $0.snapshot != nil }, copies: split.copies)
        let known: (FilesRoot) -> Bool = { root in
            switch root { case .project(let id): projectIDs.contains(id); case .session(let id): started.contains(id); case .computer: false }
        }
        fileLookup.retain(known)
        fileSearch.retain(known)
        reconcileAgents(sessions)
        followAgentChoices(sessions)
        autoFree.refreshIfDue(connections)
        // PL14: the guide's facts, from what the window already shows.
        let live = sessions.filter { !$0.isArchived && $0.copyOf == nil }
        guide.update(FirstSessionGuide.Facts(
            hasAgent: agentChoices.contains(where: \.available), projects: records.count,
            mapReady: mergedArchitecture.values.contains { $0.read != nil }, tasks: live.count,
            tokenOnMap: !touches.isEmpty, needsYou: live.contains { $0.attention },
            finished: live.contains { $0.endedAt != nil },
            merged: integratedTargets.contains { !$0.value.isEmpty }),
            // Decided once this Mac's task service has answered and the saved hosts are
            // read: any project, task (archived too) or saved host is an existing install.
            ready: hostsLoaded && local.snapshot != nil,
            existing: !records.isEmpty || !sessions.isEmpty || !hostRecords.isEmpty)
        notifications.observe(sessions,
                              projects: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, projectName(for: $0)) }))
        openPendingNotification()
        if touches != agentLastTouches.touches { agentLastTouches.touches = touches }
        followAgentsIntoProjects(sessions)
        let busy = hasBusy ? busyIDs : nil
        if busy != agentBoard.terminalBusy { agentBoard.terminalBusy = busy }
        if queued != agentBoard.queued { agentBoard.queued = queued }
        if starting != agentBoard.starting { agentBoard.starting = starting }
        if setupFailures != agentBoard.setupFailures { agentBoard.setupFailures = setupFailures }
        if stopCommands != agentBoard.stopCommands { agentBoard.stopCommands = stopCommands }
        if leftAfterStop != agentBoard.leftAfterStop { agentBoard.leftAfterStop = leftAfterStop }
        // PL1: a started task's row is listed.
        for session in sessions { PerformanceLog.shared.taskRowShown(session.id) }
        if outside != agentBoard.outside { agentBoard.outside = outside }
        if messages != agentBoard.messages { agentBoard.messages = messages }
        if loads != agentBoard.loads { agentBoard.loads = loads }
        absorb(integrations, integrated: integrated)
        seenOnMac.note(liveSessions, now: Date())
        syncConnections(); updateDockBadge(); acknowledgeViewed()
    }

    // Moved whole from AtlasStore.swift (its size limit).
    /// A name an agent was given before a task and its agent shared one name becomes
    /// its task's name, once. The name stays in the roster until a snapshot shows the
    /// task named (by this or by the user), so a task whose computer isn't connected
    /// yet, can't rename (an older helper) or refused the rename keeps it. Each task is
    /// sent at most one rename per launch, on its own computer's client: never through
    /// `perform`, which would hold the store busy from inside a snapshot.
    func carryOverAgentNames(_ sessions: [SessionRecord]) {
        let named = agents.identities.values.filter { $0.name != nil }
        guard !named.isEmpty else { return }
        var roster = agents
        for identity in named {
            guard let name = identity.name, let session = sessions.first(where: { $0.id == identity.sessionID }) else { continue }
            if session.userTitle != nil { roster.forgetName(sessionID: identity.sessionID); continue }
            guard !agentNameCarryOvers.contains(identity.sessionID), let connection = connection(forSession: identity.sessionID),
                  connection.ready, connection.sessionRenameAvailable, let client = connection.client else { continue }
            agentNameCarryOvers.insert(identity.sessionID)
            let id = identity.sessionID
            Task { _ = try? await client.request("session.rename", params: .object(["id": .string(id), "title": .string(name)])) }
        }
        guard roster != agents else { return }
        agents = roster
        saveAgents()
    }
}
