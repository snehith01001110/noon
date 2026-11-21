import AppKit
import AtlasCore
import AtlasTerminal
import Combine
import Foundation

@MainActor extension AtlasStore {
    /// The data folder and runtime executable, resolved on the first launch.
    /// A connection attempt is running (the first launch or a reconnect).

    /// Starts the task service after it stopped (UI7). The runtime restores its own
    /// projects, sessions and their history; nothing is stopped or created here,
    /// and the window's layout and map stay as they are.
    func reconnect() {
        // Never while a connection is starting: that attempt may still succeed.
        guard !local.ready, !shuttingDown, !reconnecting, !connecting else { return }
        reconnecting = true; connecting = true; runtimeError = nil
        polling?.cancel()
        let previous = local.client
        Task {
            // A connection that is still open keeps its runtime and running agents:
            // never stop them to reconnect. A closed one's process is already gone.
            let open = await previous?.isConnected() == true
            guard !shuttingDown else { reconnecting = false; connecting = false; return }
            if let previous, open {
                connect(firstLaunch: false, reusing: previous)
            } else {
                if let previous { terminalRegistry.dispose(client: previous) }
                if let previous { terminalPanel.registry.dispose(client: previous) }
                connect(firstLaunch: false)
            }
        }
    }

    /// Each connection attempt's number: an attempt that is no longer the latest
    /// (cancelled by a newer one) writes no shared state.
    /// PF2's stall watch (`startStallWatch`, AtlasStore+Performance.swift).

    func connect(firstLaunch: Bool, reusing existing: RuntimeClient? = nil) {
        connecting = true
        connectionGeneration += 1
        let generation = connectionGeneration
        polling = Task { [weak self] in
            guard let self else { return }
            let current = { generation == self.connectionGeneration && !Task.isCancelled }
            do {
                let executable: URL, directory: URL, importPreferences: Bool
                // SP6: the task service starts off the main thread while the layout files are read.
                var starting: Task<RuntimeClient, any Error>?
                if let location = runtimeLocation, !firstLaunch {
                    (executable, directory, importPreferences) = (location.executable, location.directory, false)
                } else {
                    guard let bundled = Bundle.main.url(forAuxiliaryExecutable: "atlas-runtime") else {
                        throw RuntimeFailure("Noon is missing a part it needs. Reinstall Noon.")
                    }
                    let configuration = try AtlasLaunchConfiguration.resolve(
                        bundleIdentifier: Bundle.main.bundleIdentifier,
                        environment: ProcessInfo.processInfo.environment,
                        applicationSupportDirectory: {
                            try FileManager.default.url(for: .applicationSupportDirectory,
                                in: .userDomainMask, appropriateFor: nil, create: true)
                        })
                    (executable, directory, importPreferences) = (bundled, configuration.dataDirectory, configuration.importsLegacyPreferences)
                    runtimeLocation = (bundled, directory)
                    if existing == nil { starting = Self.startRuntime(executable: bundled, dataDirectory: directory) }
                    let legacyPanes: WorkspacePresentationPreferences? = importPreferences ? .migrating(
                        navigatorVisible: UserDefaults.standard.object(forKey: "atlas.navigator.visible") as? Bool,
                        navigatorTab: UserDefaults.standard.string(forKey: "atlas.navigator.tab"),
                        detailWidth: UserDefaults.standard.object(forKey: "atlas.inspector.width") as? Double) : nil
                    let reads = await LaunchReads.read(dataDirectory: directory)
                    workspace.configureLayoutStorage(dataDirectory: directory, legacyPanePreferences: legacyPanes, reads: reads)
                    architectureMap.configure(dataDirectory: directory)
                    configureAgents(dataDirectory: directory, loaded: reads.agents)
                    startStallWatch(dataDirectory: directory)
                    do {
                        for host in try await HostStore(dataDirectory: directory).load() {
                            hostAliases[host.id] = host.alias
                            hostRecords[host.id] = host
                            if hosts[host.id] == nil { hosts[host.id] = makeConnection(.host(host.id)) }
                        }
                        hostsLoaded = true
                        attachTaskRows()
                        hostServices.restoreSavedHosts()
                    } catch { runtimeError = error.localizedDescription }
                    if let id = workspace.state.canvasScope.only, let projectID = UUID(uuidString: id) {
                        selectedProjectID = projectID
                    }
                }
                // After a stop, the previous process may take a moment to release the data folder.
                var attempt = 0
                var client: RuntimeClient! = existing
                while client == nil {
                    let candidate = try await (starting ?? Self.startRuntime(executable: executable, dataDirectory: directory)).value
                    starting = nil
                    do { try await candidate.handshake(); client = candidate }
                    catch {
                        attempt += 1
                        // A stopped runtime can take a few seconds to release the folder.
                        guard !firstLaunch, attempt < 7, current() else { throw error }
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                // A superseded attempt leaves everything to the newer one; a runtime it
                // started itself is released (and so terminated), a reused one kept.
                guard current() else { return }
                architectureMap.fallbackLog.connect { [weak client] line in client?.noteDiagnostic(line) }
                Task.detached(priority: .utility) { DataFolderBackup.exclude(dataDirectory: directory) }
                do { if importPreferences { try await self.importLegacy(using: client) } }
                catch { self.runtimeError = error.localizedDescription }
                guard current() else { return }
                local.start(client: client)
            } catch is CancellationError {
                if generation == self.connectionGeneration { self.connecting = false }
            } catch {
                guard generation == self.connectionGeneration else { return }
                self.connecting = false; self.reconnecting = false
                if !self.shuttingDown { self.runtimeError = error.localizedDescription }
            }
        }
    }


    func importLegacy(using client: RuntimeClient) async throws {
        let defaults = UserDefaults.standard
        let oldProjects = try defaults.data(forKey: projectsKey).map { try JSONDecoder().decode([AtlasProject].self, from: $0) } ?? []
        let oldDrafts = try defaults.data(forKey: draftsKey).map { try JSONDecoder().decode([TaskDraft].self, from: $0) } ?? []
        let projectValues: [JSONValue] = oldProjects.filter { !$0.isDemo }.map {
            .object(["id": .string($0.id.uuidString.lowercased()), "name": .string($0.name), "path": .string($0.path)])
        }
        let draftValues: [JSONValue] = oldDrafts.filter { $0.projectID != AtlasProject.demo.id }.map {
            .object(["id": .string($0.id.uuidString.lowercased()), "project_id": .string($0.projectID.uuidString.lowercased()), "title": .string($0.title), "provider": .string($0.provider), "created_at": .number($0.createdAt.timeIntervalSince1970 * 1000)])
        }
        _ = try await client.request("legacy.import", params: .object(["projects": .array(projectValues), "drafts": .array(draftValues)]), timeout: 60)
        // Original preferences, including demo drafts, remain intact as a migration backup.
    }
}
