import AppKit
import AtlasCore
import Combine
import Foundation

@MainActor extension AtlasStore {
    var connections: [RuntimeConnection] { [local] + hosts.keys.sorted().compactMap { hosts[$0] } }
    func connection(forProject id: String) -> RuntimeConnection? {
        connections.first { $0.snapshot?.projects.contains { $0.id == id } == true }
    }
    func connection(forSession id: String) -> RuntimeConnection? {
        // A removed project's retained task still belongs to its original computer.
        connections.first { $0.snapshot?.sessions.contains { $0.id == id } == true }
    }
    func connection(for client: RuntimeClient) -> RuntimeConnection? { connections.first { $0.client === client } }
    /// The projects as the map's scope controls see them, in sidebar order (XP2).
    var mapScopeProjects: [MapScopeProject] {
        projects.filter { !$0.isDemo }.map { MapScopeProject(id: $0.id.uuidString.lowercased(), name: $0.name, computer: $0.hostID) }
    }
    /// One computer's projects (nil: this Mac), in sidebar order.
    func projectIDs(onComputer host: HostID?) -> [String] {
        MapScopePresentation.projectIDs(onComputer: host, in: mapScopeProjects)
    }
    /// Shows or hides one project on the map (its row's eye, the toolbar's ticks); the
    /// last shown project stays.
    func setShownOnMap(_ id: String, _ shown: Bool) {
        let scope = workspace.state.canvasScope, all = mapScopeProjects.map(\.id)
        let next = shown ? scope.adding(id, of: all) : scope.removing(id, of: all)
        if next != scope { workspace.focus(next) }
    }
    /// Shows one computer's projects only (nil: this Mac); nothing when it has none.
    func showOnlyComputer(_ host: HostID?) {
        if let scope = MapScopePresentation.scope(showingComputer: host, in: mapScopeProjects) { workspace.focus(scope) }
    }
    /// Adds one computer's projects to what the map shows.
    func addComputerToMap(_ host: HostID?) {
        let scope = workspace.state.canvasScope, all = mapScopeProjects.map(\.id), ids = projectIDs(onComputer: host)
        guard !ids.isEmpty else { return }
        let next = CanvasScope.showing(Set(scope.shown(in: all)).union(ids), of: all)
        if next != scope { workspace.focus(next) }
    }
    /// "Show on Map" (a project's menu, the Tasks list's "Show Project on Map"): the Map
    /// tab, with the project added to what the map shows (XP2); "Show Only This
    /// Project" is `workspace.showProjectOnMap`.
    func showProjectOnMap(_ id: String, focusMap: Bool = false) {
        workspace.workbench.activate(.map)
        workspace.focus(workspace.state.canvasScope.adding(id, of: mapScopeProjects.map(\.id)))
        if focusMap { workspace.focusMap() }
    }
    /// The toolbar's words for what the map shows.
    var mapScopeTitle: String {
        MapScopePresentation.title(scope: workspace.state.canvasScope, projects: mapScopeProjects, computers: hostAliases)
    }
    var displayedConnection: RuntimeConnection {
        if let id = workspace.state.selection.sessionID, let found = connection(forSession: id) { return found }
        if case .project(let id) = workspace.state.selection, let found = connection(forProject: id) { return found }
        if let id = workspace.state.selection.mapProjectID, let found = connection(forProject: id) { return found }
        if let id = workspace.workbench.activeFile {
            switch id.root {
            case .session(let id): if let found = connection(forSession: id) { return found }
            case .project(let id): if let found = connection(forProject: id) { return found }
            case .computer: if let found = connection(for: id.root) { return found }
            }
        }
        return connection(forProject: selectedProjectID.uuidString.lowercased()) ?? local
    }
    func connection(for root: FilesRoot) -> RuntimeConnection? {
        switch root {
        case .project(let id): connection(forProject: id)
        case .session(let id): connection(forSession: id)
        case .computer(let id): connections.first { ($0.endpoint.hostID ?? "") == id }
        }
    }
    func reviews(forSession id: String) -> SessionReviewModel { (connection(forSession: id) ?? unavailable).reviews }
    func files(for root: FilesRoot) -> FilesModel { (connection(for: root) ?? unavailable).files }
    func inspections(forProject id: String) -> InspectionCoordinator { (connection(forProject: id) ?? unavailable).inspections }
    func inspections(forSession id: String) -> InspectionCoordinator { (connection(forSession: id) ?? unavailable).inspections }
    func folderMissing(_ status: ArchitectureMapStatus, projectID: String) -> Bool {
        guard let project = projects.first(where: { $0.id.uuidString.lowercased() == projectID }) else { return false }
        // Never stat a remote path on the Mac, including older helpers without this field.
        return ArchitectureMapStatus.folderMissing(status, path: project.hostID == nil ? project.path : nil, folderPresent: project.folderPresent)
    }
    func client(forProject id: String) -> RuntimeClient? {
        guard let owner = connection(forProject: id), owner.ready else { return nil }; return owner.client
    }
    func client(forSession id: String) -> RuntimeClient? {
        guard let owner = connection(forSession: id), owner.ready else { return nil }; return owner.client
    }
    enum Destination { case local, project(String), session(String), draft(String) }
    func perform(_ destination: Destination, _ operation: @escaping @MainActor (RuntimeClient) async throws -> Void) {
        guard !busy, !shuttingDown else { return }
        busy = true; runtimeError = nil
        Task {
            defer { busy = false }
            do {
                let client: RuntimeClient
                switch destination {
                case .local:
                    guard local.ready, let connected = local.client else { throw RuntimeFailure("Noon isn’t connected. Click Reconnect.") }
                    client = connected
                case .project(let id): client = try await runtimeDirectory.client(forProject: id)
                case .session(let id): client = try await runtimeDirectory.client(forSession: id)
                case .draft(let id): client = try await runtimeDirectory.client(forDraft: id)
                }
                // Resolve once: changing focus during an operation never retargets it.
                try await operation(client)
                try await connection(for: client)?.refresh()
            } catch where RuntimeClient.isAwaitingReply(error) { }
            catch { runtimeError = error.localizedDescription }
        }
    }
    func makeConnection(_ endpoint: RuntimeEndpoint) -> RuntimeConnection {
        let connection = RuntimeConnection(endpoint: endpoint, directory: runtimeDirectory, workspace: workspace)
        connection.files.showsIgnored = UserDefaults.standard.bool(forKey: "atlas.filesShowIgnored")
        connection.reviews.previewMode = .diff  // GH2: no File preview in Changes.
        connection.inspections.isPresented = { NSApp?.windows.contains { $0.isVisible && $0.canBecomeMain && $0.occlusionState.contains(.visible) } ?? false }
        connection.inspections.externalFileFind = { [weak self] in self?.fileLookup.isOpen == true ? self?.fileLookup.wanted : nil }
        connection.inspections.onExternalFileFind = { [weak self] result, request in
            switch result {
            case .success(let found): self?.fileLookup.publish(found, for: request)
            case .failure(let error): self?.fileLookup.fail(error, for: request)
            }
        }
        connection.inspections.onCodeGraph = { [weak connection] in connection?.codeGraph = $0 ?? [:] }
        connection.onSnapshot = { [weak self, weak connection] _, client in
            guard let self, let connection else { return }
            try MainThreadActivity.run("refresh") { try batchTick { try applyConnections() } }
            terminalRegistry.update(client: client, sessions: connection.sessions, selected: terminalShown)
            if endpoint == .local { noteRefreshed(client) }
        }
        connection.onConnected = { [weak self, weak connection] client in
            if let connection { self?.autoMapped.subtract(connection.snapshot?.projects.map(\.id) ?? []) }
            client.onLateLaunchFailure { [weak self] message in
                Task { @MainActor in self?.runtimeError = "The task couldn’t start: \(message)" }
            }
            await self?.publishAgentNames(to: client)
        }
        connection.onDisconnected = { [weak self] message in
            if endpoint == .local { self?.runtimeError = message }
        }
        let selected = { [weak self, weak connection] in self?.displayedConnection === connection }
        var bindings = bindInspections(connection.inspections, isCurrent: { false },
            onArchitecture: { [weak self, weak connection] states in
                guard let self else { return }
                var merged: [String: ArchitectureProjectState] = [:]
                for other in connections where other !== connection { merged.merge(other.inspections.architecture) { _, next in next } }
                merged.merge(states) { _, next in next }
                architectureChanged(merged)
            },
            onCodeGraph: { [weak self] _ in self?.architectureMap.adoptCodeGraph(self?.mergedCodeGraph) })
        // Metadata affects menus and connection banners. Inspection/model publishes
        // remain observed by their views, without forwarding every poll to the window.
        bindings.append(connection.$ready.removeDuplicates().dropFirst().sink { [weak self] ready in
            guard let self else { return }
            if endpoint == .local { connecting = false; reconnecting = false }
            if selected() { objectWillChange.send() }
            DispatchQueue.main.async { [weak self, weak connection] in
                self?.syncConnections()
                if ready, let connection, let client = connection.client { Task { await self?.publishAgentNames(to: client) } }
            }
        })
        bindings.append(connection.$providers.removeDuplicates().dropFirst().sink { [weak self] _ in if selected() { DispatchQueue.main.async { [weak self, weak connection] in
                if let connection, self?.displayedConnection === connection { self?.updateConnectionTools(connection) }
            } } })
        bindings.append(connection.$git.removeDuplicates().dropFirst().sink { [weak self] _ in if selected() { DispatchQueue.main.async { [weak self, weak connection] in
                if let connection, self?.displayedConnection === connection { self?.updateConnectionTools(connection) }
            } } })
        bindings.append(connection.$toolsRecheck.removeDuplicates().dropFirst().sink { [weak self] _ in if selected() { DispatchQueue.main.async { [weak self, weak connection] in
                if let connection, self?.displayedConnection === connection { self?.updateConnectionTools(connection) }
            } } })
        bindings.append(connection.$rescanning.removeDuplicates().dropFirst().sink { [weak self] value in if selected() { self?.rescanning = value } })
        connection.inspections.onCodeGraph = { [weak self, weak connection] in
            connection?.codeGraph = $0 ?? [:]
            self?.architectureMap.adoptCodeGraph(self?.mergedCodeGraph)
        }
        workspace.workbench.onHighlightWanted = { [weak self] in
            for item in self?.connections ?? [] { item.inspections.scheduleBufferHighlight() }
        }
        bindings.append(connection.inspections.$wholeMapAvailable.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncConnections() }
        })
        bindings.append(connection.inspections.$wholeMapLiveAvailable.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncConnections() }
        })
        bindings.append(connection.inspections.$entityFilesAvailable.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncConnections() }
        })
        connectionBindings[endpoint] = bindings
        return connection
    }
    func syncConnections() {
        for connection in connections { connection.syncSelection() }
        workspace.workbench.refreshWriteAvailability()
        let current = displayedConnection
        updateConnectionTools(current)
        architectureMap.setWholeLiveAvailable(connections.contains { $0.inspections.wholeMapLiveAvailable })
        architectureMap.setWholeMapAvailable(connections.contains { $0.inspections.wholeMapAvailable })
        architectureMap.setFolderFilesAvailable(connections.contains { $0.inspections.entityFilesAvailable })
        workspace.setRepositoryAvailable(current.inspections.repositoryAvailable)
    }
    func updateConnectionTools(_ connection: RuntimeConnection) {
        if providers != connection.providers { providers = connection.providers }
        if git != connection.git { git = connection.git }
        if toolsRecheck != connection.toolsRecheck { toolsRecheck = connection.toolsRecheck }
        if rescanning != connection.rescanning { rescanning = connection.rescanning }
    }
    /// Called by the SSH owner when a fresh relay has finished connecting. Reusing
    /// the connection keeps its models and last observations through an outage.
    func setHostClient(_ client: RuntimeClient, host: SSHHost) {
        hostRecords[host.id] = host; hostAliases[host.id] = host.alias
        let connection: RuntimeConnection
        if let current = hosts[host.id] { connection = current }
        else { connection = makeConnection(.host(host.id)); hosts[host.id] = connection; attachTaskRows() }
        guard connection.client !== client else { return }
        if let previous = connection.client { terminalRegistry.dispose(client: previous); terminalPanel.registry.dispose(client: previous) }
        connection.start(client: client)
        objectWillChange.send()
    }
    func connectionMessage(forSession id: String) -> String {
        if let host = connection(forSession: id)?.endpoint.hostID { return "Reconnecting to \(hostAliases[host] ?? host)…" }
        return "Connecting…"
    }
    func scheduleFileLookup() {
        guard let request = fileLookup.wanted else {
            for connection in connections { connection.inspections.scheduleLookups() }
            return
        }
        guard let connection = connection(for: request.root) else {
            fileLookup.fail(RuntimeFailure("Noon is still connecting. Try again in a moment."), for: request); return
        }
        guard connection.ready else {
            let alias = connection.endpoint.hostID.map { hostAliases[$0] ?? $0 }
            fileLookup.fail(RuntimeFailure(alias.map { "Reconnecting to \($0)…" } ?? "Noon isn’t connected."), for: request); return
        }
        guard connection.inspections.goToFileAvailable else {
            fileLookup.fail(RuntimeFailure("Go to File isn’t available on this computer yet."), for: request); return
        }
        for connection in connections { connection.inspections.scheduleLookups() }
    }
    func refreshProjectMap(_ id: String) {
        guard let connection = connection(forProject: id), connection.ready else { return }
        connection.inspections.refreshArchitecture(projectID: id)
        connection.inspections.refreshGraph(projectID: id)
    }
    var fileLookupAvailable: Bool { connections.contains { $0.ready && $0.inspections.goToFileAvailable } }
    var localActiveSessionCount: Int { local.sessions.activeTaskCount }
    var remoteTasksQuitMessage: String {
        let names = hosts.keys.sorted().filter { hosts[$0]?.sessions.contains { $0.state.isActive } == true }.map { hostAliases[$0] ?? $0 }
        return names.isEmpty ? "" : " Tasks on \(ListFormatter.localizedString(byJoining: names)) keep running."
    }
}
