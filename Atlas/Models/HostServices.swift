import AppKit
import AtlasCore
import AtlasTerminal
import Combine
import Foundation

/// App lifetime ownership of SSH connections. Sheets present authentication;
/// navigation and sheet dismissal after Add do not own the host's tasks.
@MainActor final class HostServices {
    unowned let store: AtlasStore
    private var authenticationSessions: [HostID: UInt64] = [:]
    private var removing: Set<HostID> = []
    private(set) var consoles: [HostID: SSHAuthenticationConsole] = [:]
    struct Callbacks: Sendable {
        let output: @Sendable (Data) -> Void
        let changed: @Sendable (HostConnectionState) -> Void
    }
    typealias ManagerFactory = @MainActor (SSHHost, URL, Callbacks) throws -> HostConnection
    private let managerFactory: ManagerFactory
    private let persist: @Sendable ([SSHHost], URL) async throws -> Void
    private var operations: [HostID: Task<Void, Error>] = [:]
    private var persistence: Task<Void, Error>?
    private var intents: [HostID: UInt64] = [:]
    private var lifecycleObservers: Set<AnyCancellable> = []
    private var lifecycleTail: Task<Void, Never>?
    private var sleeping = false
    private var restored = false
    init(store: AtlasStore,
         persist: @escaping @Sendable ([SSHHost], URL) async throws -> Void = { hosts, directory in
             try await HostStore(dataDirectory: directory).save(hosts)
         }, managerFactory: ManagerFactory? = nil,
         lifecycleCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.store = store; self.persist = persist
        self.managerFactory = managerFactory ?? Self.defaultManager
        for (name, asleep) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            lifecycleCenter.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.queueSleep(asleep) }
            }.store(in: &lifecycleObservers)
        }
    }
    private static func defaultManager(_ host: SSHHost, _ directory: URL, _ callbacks: Callbacks) throws -> HostConnection {
        guard let resources = Bundle.main.resourceURL else { throw RuntimeFailure("Noon's helper is missing from this copy.") }
        return try HostConnection(host: host, dataDirectory: directory,
            bundle: RemoteRuntimeBundle(directory: resources.appendingPathComponent("remote")),
            terminalFactory: { SSHAuthenticationTransport() }, output: callbacks.output, changed: callbacks.changed)
    }
    private func nextIntent(_ id: HostID) -> UInt64 {
        let next = (intents[id] ?? 0) &+ 1; intents[id] = next; return next
    }
    private func run(_ id: HostID, cancellation: HostOperationCancellation? = nil,
                     _ operation: @escaping @MainActor () async throws -> Void) async throws {
        let previous = operations[id]
        let next = Task { @MainActor in
            _ = try? await previous?.value
            try Task.checkCancellation()
            try await operation()
        }
        operations[id] = next
        if let cancellation {
            try await withTaskCancellationHandler { try await next.value } onCancel: { cancellation.cancel(); next.cancel() }
        } else { try await next.value }
    }
    /// Read-modify-write and publication happen inside one shared writer. Host
    /// lifecycles stay independent; a slow removal doesn't delay another host.
    private func mutateHosts(_ directory: URL, valid: @escaping @MainActor () -> Bool = { true },
                             _ mutation: @escaping @MainActor (inout [HostID: SSHHost]) -> Void) async throws {
        let previous = persistence
        let next = Task { @MainActor [self] in
            _ = try? await previous?.value
            guard valid() else { throw CancellationError() }
            let before = store.hostRecords
            var records = before; mutation(&records)
            try await persist(records.values.sorted { $0.alias < $1.alias }, directory)
            if !valid() {
                do { try await persist(before.values.sorted { $0.alias < $1.alias }, directory) }
                catch {
                    store.hostRecords = records; store.hostAliases = records.mapValues(\.alias)
                    store.runtimeError = "SSH was cancelled, but Noon couldn't forget the saved computer. Remove it from the computer's menu."
                    throw error
                }
                throw CancellationError()
            }
            store.hostRecords = records; store.hostAliases = records.mapValues(\.alias)
        }
        persistence = next
        try await next.value
    }
    /// Called once after the saved-host load, independently of local runtime readiness.
    func restoreSavedHosts() {
        guard !restored, store.hostsLoaded, !store.shuttingDown else { return }
        restored = true
        for host in store.hostRecords.values {
            let intent = intents[host.id] ?? 0
            Task { [weak self] in
                guard let self, intents[host.id] ?? 0 == intent, store.hostRecords[host.id] == host else { return }
                do { try await connect(host, retryingInitialFailure: true) }
                catch is CancellationError {} catch { store.hostStates[host.id] = .failed(error.localizedDescription) }
            }
        }
    }
    private func queueSleep(_ asleep: Bool) {
        let previous = lifecycleTail
        lifecycleTail = Task { [weak self] in
            await previous?.value
            guard let self, !store.shuttingDown, sleeping != asleep else { return }
            sleeping = asleep
            for manager in store.hostManagers.values {
                if asleep { await manager.willSleep() } else { await manager.didWake() }
            }
        }
    }
    func reconnect(_ host: SSHHost) async throws { try await connect(host, force: true) }
    func connect(_ host: SSHHost, retryingInitialFailure: Bool = false, force: Bool = false) async throws {
        try Task.checkCancellation()
        guard !removing.contains(host.id), !store.shuttingDown else { throw RuntimeFailure("This computer is being removed or Noon is quitting.") }
        // Joining a prompt/retry must keep its master and buffered authentication.
        if !force, let state = store.hostStates[host.id] {
            switch state { case .connecting, .reconnecting: return; default: break }
        }
        let epoch = nextIntent(host.id), cancellation = HostOperationCancellation()
        try await run(host.id, cancellation: cancellation) { [self] in
            let current: @MainActor () -> Bool = { !cancellation.isCancelled && self.intents[host.id] == epoch && !self.removing.contains(host.id) && !self.store.shuttingDown }
            try await connectOwned(host, retryingInitialFailure: retryingInitialFailure, current: current)
        }
    }
    private func connectOwned(_ requested: SSHHost, retryingInitialFailure: Bool, current: @escaping @MainActor () -> Bool) async throws {
        guard current(), !Task.isCancelled else { throw CancellationError() }
        let host = try requested.validated()
        if let saved = store.hostRecords[host.id], saved != host {
            throw RuntimeFailure("A different computer named \(host.alias) is already saved. Use that connection or remove it first.")
        }
        if store.hosts[host.id]?.ready == true { return }
        guard store.hostsLoaded, let directory = store.runtimeLocation?.directory else {
            throw RuntimeFailure("Wait for Noon to finish starting, then try connecting again.")
        }
        let alreadySaved = store.hostRecords[host.id] != nil
        var published: HostConnection?
        do {
            try await mutateHosts(directory, valid: current) { $0[host.id] = host }
            guard current(), !Task.isCancelled else { throw CancellationError() }
            let manager: HostConnection
            if let existing = store.hostManagers[host.id] { manager = existing }
            else {
                let console = SSHAuthenticationConsole()
                manager = try managerFactory(host, directory, Callbacks(output: { [weak console] in console?.receive($0) },
                    changed: { [weak self] state in DispatchQueue.main.async { self?.changed(host.id, state: state) } }))
                consoles[host.id] = console
            }
            guard current(), !Task.isCancelled else { throw CancellationError() }
            store.hostManagers[host.id] = manager; published = manager
            if store.hosts[host.id] == nil { store.hosts[host.id] = store.makeConnection(.host(host.id)); store.attachTaskRows() }
            consoles[host.id]?.clearInput(); store.hostStates[host.id] = .connecting(.master)
            if sleeping { await manager.willSleep() }
            await manager.connect(retryingInitialFailure: retryingInitialFailure)
            guard current(), !Task.isCancelled else { throw CancellationError() }
        } catch {
            if let published, store.hostManagers[host.id] === published { await disconnectOwned(host.id) }
            if !current(), !alreadySaved, store.hostRecords[host.id] == host {
                do { try await mutateHosts(directory) { if $0[host.id] == host { $0[host.id] = nil } } }
                catch { store.runtimeError = "SSH was cancelled, but Noon couldn't forget the saved computer. Remove it from the computer's menu." }
            }
            throw error
        }
    }
    private func changed(_ id: HostID, state: HostConnectionState) {
        guard !removing.contains(id), let manager = store.hostManagers[id] else { return }
        Task { [weak self, manager] in
            guard let self, await manager.state == state, store.hostManagers[id] === manager, !removing.contains(id) else { return }
            if case .connecting(.master) = state, let console = consoles[id] {
                let session = await manager.authenticationSession
                guard store.hostManagers[id] === manager, !removing.contains(id) else { return }
                if authenticationSessions[id] != session { console.clearInput(); authenticationSessions[id] = session }
                console.onInput = { [weak manager] bytes in await manager?.sendAuthentication(bytes, session: session) }
                console.onResize = { [weak manager] columns, rows in await manager?.resizeAuthentication(columns: columns, rows: rows, session: session) }
            }
            if case .connected = state, let client = await manager.client, let host = store.hostRecords[id] {
                guard store.hostManagers[id] === manager, !removing.contains(id) else { return }
                store.setHostClient(client, host: host)
            } else {
                switch state {
                case .idle, .failed, .connectedElsewhere, .reconnecting:
                    await store.hosts[id]?.suspend(reason: HostText.status(state, alias: store.hostAliases[id] ?? id))
                case .connecting, .connected: break
                }
            }
            guard store.hostManagers[id] === manager, await manager.state == state, !removing.contains(id) else { return }
            store.hostStates[id] = state
        }
    }
    func disconnect(_ id: HostID) async {
        _ = nextIntent(id)
        try? await run(id) { await self.disconnectOwned(id) }
    }
    private func disconnectOwned(_ id: HostID) async {
        consoles[id]?.clearInput()
        await store.hostManagers[id]?.disconnect()
        await store.hosts[id]?.suspend(reason: "Disconnected from \(store.hostAliases[id] ?? id). Tasks continue on that computer.")
        store.hostStates[id] = .idle
    }
    func stopHelper(_ id: HostID) async throws {
        _ = nextIntent(id)
        try await run(id) { try await self.stopOwned(id) }
    }
    private func stopOwned(_ id: HostID) async throws {
        guard let manager = store.hostManagers[id] else { throw RuntimeFailure("Connect to this computer first.") }
        try await manager.stopHelper()
        await store.hosts[id]?.suspend(reason: "Noon's helper was stopped on \(store.hostAliases[id] ?? id).")
        store.hostStates[id] = .idle
    }
    func remove(_ id: HostID, removeFiles: Bool = false) async throws {
        guard !removing.contains(id) else { throw RuntimeFailure("This computer is already being removed.") }
        removing.insert(id); _ = nextIntent(id)
        defer { removing.remove(id) }
        try await run(id) { try await self.removeOwned(id, removeFiles: removeFiles) }
    }
    private func removeOwned(_ id: HostID, removeFiles: Bool) async throws {
        guard let directory = store.runtimeLocation?.directory else { throw RuntimeFailure("Noon's saved computers aren't available yet.") }
        if let connection = store.hosts[id], connection.ready { try await connection.refresh() }
        let snapshot = store.hosts[id]?.snapshot
        guard snapshot?.projects.isEmpty != false, snapshot?.sessions.contains(where: { $0.state.isActive }) != true else {
            let count = snapshot?.sessions.filter { $0.state.isActive }.count ?? 0
            throw RuntimeFailure("Remove this computer's projects and finish its \(count) active task\(count == 1 ? "" : "s") first.")
        }
        let previous = store.hosts[id]?.client
        if removeFiles {
            guard store.hosts[id]?.ready == true, let manager = store.hostManagers[id] else { throw RuntimeFailure("Connect to this computer before removing its files.") }
            try await manager.removeHelperData()
        }
        await disconnectOwned(id)
        let previousRecord = store.hostRecords[id]
        try await mutateHosts(directory) { $0[id] = nil }
        do { try await store.runtimeDirectory.forget(.host(id)) }
        catch {
            if let previousRecord { try? await mutateHosts(directory) { $0[id] = previousRecord } }
            throw error
        }
        await store.hosts[id]?.close()
        if let previous { store.terminalRegistry.dispose(client: previous) }
        consoles[id]?.clear(); consoles[id] = nil; authenticationSessions[id] = nil
        store.hosts[id] = nil; store.hostManagers[id] = nil; store.hostStates[id] = nil
        store.hostAliases[id] = nil; store.connectionBindings[.host(id)] = nil
        try store.batchTick { try store.applyConnections() }
        store.attachTaskRows()
    }
}

@MainActor enum HostText {
    static func status(_ state: HostConnectionState, alias: String) -> String {
        switch state {
        case .idle: "Disconnected"
        case .connecting(.master): "Connecting to \(alias)…"
        case .connecting(.probe): "Checking \(alias)…"
        case .connecting(.install): "Installing Noon's helper…"
        case .connecting(.attach): "Opening \(alias)…"
        case .connected(let build, let update):
            switch update {
            case .current: "Connected"
            case .waiting(let tasks) where tasks > 0:
                "Noon's helper on \(alias) is from \(build); it updates when its \(tasks) task\(tasks == 1 ? "" : "s") \(tasks == 1 ? "ends" : "end")."
            case .waiting: "Noon's helper on \(alias) is from \(build); it updates when this computer is idle."
            case .newer: "Noon's helper on \(alias) is newer (\(build)). Update Noon to match."
            case .manual: "Noon's helper on \(alias) is from \(build). Finish its tasks, then Stop Helper and reconnect to update."
            }
        case .reconnecting: "Reconnecting to \(alias)…"
        case .connectedElsewhere: "Connected elsewhere"
        case .failed(let reason): reason
        }
    }
}


private final class HostOperationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}
