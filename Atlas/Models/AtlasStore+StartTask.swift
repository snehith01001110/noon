import AtlasCore
import Foundation

// Starting a task: `runTask` (moved whole out of AtlasStore.swift for XP9).
@MainActor extension AtlasStore {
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
    /// PL5: the options remembered for a project's agent.
    func agentOptions(projectID: String?, agent: String) -> AgentOptions {
        guard let projectID, let data = UserDefaults.standard.data(forKey: AgentOptions.key(project: projectID, agent: agent)),
              let options = try? JSONDecoder().decode(AgentOptions.self, from: data) else { return AgentOptions() }
        return options
    }
    func rememberAgentOptions(_ options: AgentOptions, projectID: String, agent: String) {
        let key = AgentOptions.key(project: projectID, agent: agent)
        if options.isDefault { UserDefaults.standard.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(options) { UserDefaults.standard.set(data, forKey: key) }
        // The composer's agent menu reads these on each draw; nothing else it observes
        // changes on a pick, so without this its labels and checkmarks stayed stale.
        objectWillChange.send()
    }
    /// The composer's menu: one choice changed on what is stored now, never on a copy
    /// read when the menu was drawn (that copy undid the previous pick).
    func updateAgentOptions(projectID: String, agent: String, _ change: (inout AgentOptions) -> Void) {
        var options = agentOptions(projectID: projectID, agent: agent)
        change(&options)
        rememberAgentOptions(options, projectID: projectID, agent: agent)
    }

    /// A model or effort switched to in a task's own terminal becomes its project's
    /// remembered choice for that agent (as the agents keep it for new sessions), so
    /// the task box shows it and the next task starts with it. Each change is taken
    /// once (`AgentTerminalChoice`), remembered across launches.
    func followAgentChoices(_ sessions: [SessionRecord]) {
        let key = "atlas.agentTerminalChoices"
        var seen = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: AgentTerminalChoice.Seen].self, from: $0) } ?? [:]
        let changed = AgentTerminalChoice.unseen(sessions, seen: seen)
        guard !changed.isEmpty else { return }
        for session in changed {
            let options = agentOptions(projectID: session.projectID, agent: session.provider)
            if let next = AgentTerminalChoice.adopted(options, from: session, last: seen[session.id]) {
                rememberAgentOptions(next, projectID: session.projectID, agent: session.provider)
            }
            seen[session.id] = AgentTerminalChoice.seen(session)
        }
        if let data = try? JSONEncoder().encode(AgentTerminalChoice.pruned(seen)) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// The computer a task for this project starts on: the project's own, else (no
    /// project chosen yet) the one the window shows.
    func taskConnection(projectID: String?) -> RuntimeConnection {
        projectID.flatMap { connection(forProject: $0) } ?? displayedConnection
    }
    func taskHostProblem(projectID: UUID?) -> String? {
        guard let projectID, let host = projects.first(where: { $0.id == projectID })?.hostID,
              hosts[host]?.ready != true else { return nil }
        let alias = hostAliases[host] ?? host
        if let state = hostStates[host] {
            switch state {
            case .connecting(.install): return "Installing Noon’s helper on \(alias)…"
            case .connecting, .reconnecting: return HostText.status(state, alias: alias)
            case .connectedElsewhere: return "\(alias) is connected elsewhere. Reconnect to start a task."
            default: break
            }
        }
        return "Connect to \(alias) to start a task."
    }
    /// The agent the task box starts, as found on the project's own computer. Another
    /// computer's agent carries a path that doesn't exist there.
    func taskAgent(projectID: String?) -> AgentChoice {
        let choices = taskConnection(projectID: projectID).agentChoices
        return choices.first { $0.name == preferredAgent } ?? choices[0]
    }

    func runTask(agent requested: AgentChoice, title: String, projectID requestedProjectID: UUID? = nil, requestedScope: TaskScope? = nil,
                 requestedContext: ArchitectureTaskContext? = nil, also: [String] = [], options: AgentOptions? = nil,
                 after: String? = nil, onStarted: (() -> Void)? = nil) {
        taskStart(agent: requested, title: title, projectID: requestedProjectID, requestedScope: requestedScope,
                  requestedContext: requestedContext, also: also, options: options, after: after, onStarted: onStarted)?.launch()
    }

    /// A checked start and the id its task will have, so that its files can go there
    /// before it starts (AT3: `attached`). Nil, with the reason said, when it can't start.
    func taskStart(agent requested: AgentChoice, title: String, projectID requestedProjectID: UUID?, requestedScope: TaskScope?,
                   requestedContext: ArchitectureTaskContext?, also: [String], options: AgentOptions?, after: String?,
                   attached: [TaskAttachment] = [], fromSheet: Bool? = nil, onStarted: (() -> Void)?) -> (sessionID: String, launch: @MainActor () -> Void)? {
        let destination = requestedProjectID ?? selectedProjectID
        let projectID = destination.uuidString.lowercased()
        guard let project = projects.first(where: { $0.id == destination }), !project.isDemo, requested.available else { return nil }
        // The agent's path and mode are taken from the project's own computer, whatever
        // computer the caller's choice was read from: a host refuses a path found on this Mac.
        let agent = connection(forProject: projectID)?.agentChoices.first { $0.name == requested.name }
        guard let agent, agent.available, let program = agent.program, let mode = agent.mode else {
            runtimeError = agent?.problem ?? "\(requested.name) wasn’t found on this project’s computer. Click Rescan."
            return nil
        }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            try requestedScope?.validate(projectID: projectID)
            try requestedContext?.validate(projectID: projectID)
        } catch { runtimeError = error.localizedDescription; return nil }
        // PL5: the agent's options (given, else the project's remembered ones).
        // An older host's helper refuses them: its tasks start with the agent's defaults.
        let chosen = connection(forProject: projectID)?.agentOptionsAvailable == true
            ? options ?? agentOptions(projectID: projectID, agent: agent.name) : AgentOptions()
        let agentArguments: [String]
        do { agentArguments = try chosen.arguments(agent: agent.name) } catch { runtimeError = error.localizedDescription; return nil }
        // The same submission keeps its IDs until it starts or definitively fails, so
        // repeating it while a slow launch is pending cannot start a second agent: the
        // client refuses it, and once the launch lands the runtime returns that session.
        let submission = [projectID, agent.name, title, Self.canonical(requestedScope), Self.canonical(requestedContext),
                          also.joined(separator: ","), agentArguments.joined(separator: "\u{1E}"),
                          attached.map { "\($0.file)/\($0.name)/\($0.sha256)" }.joined(separator: "\u{1E}")].joined(separator: "\u{1F}")
        let ids = launchIDs[submission] ?? (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        launchIDs[submission] = ids
        let (draftID, sessionID) = ids
        // A sheet opened while files were copied for a task of the box stays open.
        let sheetShown = fromSheet ?? showNewTask
        return (sessionID, { [self] in
        // PL1: Return, for the start's stamps (once per task).
        PerformanceLog.shared.taskStartBegan(sessionID)
        perform(.project(projectID)) { client in
          do {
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
            // PL5: sent only when chosen, so a default launch is what it was.
            if !agentArguments.isEmpty { start["agent_options"] = .array(agentArguments.map { .string($0) }) }
            // AC4: sent only when off, so a default launch is what it was.
            if !(self.launchModes[sessionID]?.agentTools ?? AtlasSettingsView.agentToolsOn) { start["agent_tools"] = .bool(false) }
            // XP9: sent only when it isn't empty (`task_copies_v1`); the copies' ids are
            // minted with the task's and kept with them while the launch is pending.
            if !also.isEmpty {
                let copies = self.launchCopies[sessionID] ?? also.map { _ in UUID().uuidString.lowercased() }
                self.launchCopies[sessionID] = copies
                start["also"] = .array(zip(copies, also).map { .object(["id": .string($0), "project_id": .string($1)]) })
            }
            // AT3: its files, already sent; only when there are any, so a default launch is what it was.
            if !attached.isEmpty { start["attachments"] = .array(attached.map { .object($0.fields) }) }
            // PA5: kept to start once `after` is merged, instead of now.
            if let after {
                _ = try await client.request("session.after.create", params: .object(["start": .object(start), "after": .string(after)]))
                self.launchIDs[submission] = nil
                self.launchModes[sessionID] = nil
                self.launchCopies[sessionID] = nil
                if sheetShown { self.showNewTask = false }
                self.workspace.showTasks()
                onStarted?()
                return
            }
            let result = try await client.request("session.start", params: .object(start))
            self.launchIDs[submission] = nil
            self.launchModes[sessionID] = nil
            self.launchCopies[sessionID] = nil
            self.startedTask = StartedTask(serial: self.startedTask.serial + 1, title: title)
            if sheetShown { self.showNewTask = false }
            self.workspace.showTasks()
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
        })
    }

    /// PA5: a waiting task started now, or cancelled.
    func startWaitingNow(_ task: WaitingTask) {
        perform(.project(task.projectID)) { client in
            _ = try await client.request("session.after.start", params: .object(["id": .string(task.id)]))
        }
    }
    func cancelWaiting(_ task: WaitingTask) {
        perform(.project(task.projectID)) { client in
            _ = try await client.request("session.after.cancel", params: .object(["id": .string(task.id)]))
        }
    }
}
