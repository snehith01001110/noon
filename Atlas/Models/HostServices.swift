import AppKit
import AtlasCore
import AtlasTerminal
import Foundation

/// App lifetime ownership of SSH connections. Sheets present authentication;
/// navigation and sheet dismissal after Add do not own the host's tasks.
@MainActor final class HostServices {
    unowned let store: AtlasStore
    private var authenticationSessions: [HostID: UInt64] = [:]
    private var removing: Set<HostID> = []
    private(set) var consoles: [HostID: SSHAuthenticationConsole] = [:]
    init(store: AtlasStore) { self.store = store }

    func connect(_ host: SSHHost) async throws {
        let host = try host.validated()
        if let saved = store.hostRecords[host.id], saved != host {
            throw RuntimeFailure("A different computer named \(host.alias) is already saved. Use that connection or remove it first.")
        }
        if let connection = store.hosts[host.id], connection.ready { return }
        guard let directory = store.runtimeLocation?.directory, let resources = Bundle.main.resourceURL else {
            throw RuntimeFailure("Wait for Noon to finish starting, then try connecting again.")
        }
        let manager: HostConnection
        if let existing = store.hostManagers[host.id] { manager = existing }
        else {
            let console = SSHAuthenticationConsole()
            manager = try HostConnection(host: host, dataDirectory: directory,
                bundle: RemoteRuntimeBundle(directory: resources.appendingPathComponent("remote")),
                terminalFactory: { SSHAuthenticationTransport() }, output: { [weak console] bytes in console?.receive(bytes) },
                changed: { [weak self] state in DispatchQueue.main.async { self?.changed(host.id, state: state) } })
            consoles[host.id] = console
        }
        var records = store.hostRecords; records[host.id] = host
        try await HostStore(dataDirectory: directory).save(records.values.sorted { $0.alias < $1.alias })
        store.hostRecords = records; store.hostAliases[host.id] = host.alias
        store.hostManagers[host.id] = manager
        if store.hosts[host.id] == nil { store.hosts[host.id] = store.makeConnection(.host(host.id)); store.attachTaskRows() }
        consoles[host.id]?.clearInput()
        store.hostStates[host.id] = .connecting(.master)
        await manager.connect()
    }
    private func changed(_ id: HostID, state: HostConnectionState) {
        guard !removing.contains(id), let manager = store.hostManagers[id] else { return }
        Task { [weak self] in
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
        consoles[id]?.clearInput()
        await store.hostManagers[id]?.disconnect()
        await store.hosts[id]?.suspend(reason: "Disconnected from \(store.hostAliases[id] ?? id).")
        store.hostStates[id] = .idle
    }
    func stopHelper(_ id: HostID) async throws {
        guard let manager = store.hostManagers[id] else { throw RuntimeFailure("Connect to this computer first.") }
        try await manager.stopHelper()
        await store.hosts[id]?.suspend(reason: "Noon's helper was stopped on \(store.hostAliases[id] ?? id).")
        store.hostStates[id] = .idle
    }
    func remove(_ id: HostID, removeFiles: Bool = false) async throws {
        guard let directory = store.runtimeLocation?.directory else { throw RuntimeFailure("Noon's saved computers aren't available yet.") }
        if let connection = store.hosts[id], connection.ready { try await connection.refresh() }
        let snapshot = store.hosts[id]?.snapshot
        guard snapshot?.projects.isEmpty != false, snapshot?.sessions.contains(where: { $0.state.isActive }) != true else {
            throw RuntimeFailure("Remove this computer's projects and finish its tasks first.")
        }
        removing.insert(id); defer { removing.remove(id) }
        let previous = store.hosts[id]?.client
        if removeFiles {
            guard store.hosts[id]?.ready == true, let manager = store.hostManagers[id] else { throw RuntimeFailure("Connect to this computer before removing its files.") }
            try await manager.removeHelperData()
        }
        await disconnect(id)
        var records = store.hostRecords; records[id] = nil
        try await HostStore(dataDirectory: directory).save(records.values.sorted { $0.alias < $1.alias })
        do { try await store.runtimeDirectory.forget(.host(id)) }
        catch {
            try? await HostStore(dataDirectory: directory).save(store.hostRecords.values.sorted { $0.alias < $1.alias })
            throw error
        }
        await store.hosts[id]?.close()
        if let previous { store.terminalRegistry.dispose(client: previous) }
        consoles[id]?.clear(); consoles[id] = nil; authenticationSessions[id] = nil
        store.hosts[id] = nil; store.hostManagers[id] = nil; store.hostStates[id] = nil
        store.hostRecords = records; store.hostAliases[id] = nil; store.connectionBindings[.host(id)] = nil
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
        case .connected: "Connected"
        case .reconnecting: "Reconnecting to \(alias)…"
        case .connectedElsewhere: "Connected on another Mac"
        case .failed(let reason): reason
        }
    }
}
