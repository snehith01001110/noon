import AtlasCore
import AtlasTerminal
import Combine
import Foundation

@MainActor final class HostPickerModel: ObservableObject {
    enum Step { case computer, connecting, folders, setup }
    @Published private(set) var step = Step.computer
    @Published var address = ""
    @Published private(set) var suggestions: [SSHHost] = []
    @Published private(set) var host: SSHHost?
    @Published private(set) var status = ""
    @Published private(set) var error: String?
    @Published private(set) var columns: [HostFolders] = []
    @Published private(set) var selectedPath: String?
    @Published private(set) var selectedIsRepository = false
    @Published var path = ""
    @Published var showsHidden = false
    @Published private(set) var loading = false
    @Published private(set) var adding = false
    let setup = ProjectSetupModel()
    let store: AtlasStore
    var onAdded: (() -> Void)?
    private var changes: AnyCancellable?
    private var operation: Task<Void, Never>?
    private var progress: Task<Void, Never>?
    private var generation = 0
    private var listingGeneration = 0
    private var completed = false
    private var cancelsConnection = false
    init(store: AtlasStore, loadSuggestions: @escaping @Sendable () async -> [SSHHost] = {
        await Task.detached(priority: .utility) { SSHConfigReader.hosts() }.value
    }) {
        self.store = store
        setup.onDismiss = { [weak self] in
            if self?.step == .setup { self?.step = .folders }
        }
        if let id = store.addHostProjectHostID, let host = store.hostRecords[id] { address = host.alias }
        changes = store.$hostStates.sink { [weak self] states in
            guard let self, let host else { return }
            if let state = states[host.id] { update(state, alias: host.alias) }
        }
        Task { [weak self] in
            let configured = await loadSuggestions()
            guard let self else { return }
            var all = Dictionary(uniqueKeysWithValues: configured.map { ($0.id, $0) })
            for saved in store.hostRecords.values { all[saved.id] = saved }
            suggestions = all.values.sorted { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }
        }
    }
    var console: SSHAuthenticationConsole? { host.flatMap { store.hostServices.consoles[$0.id] } }
    var canAdd: Bool { step == .folders && selectedPath != nil && !adding && !loading }
    func connect(_ picked: SSHHost? = nil) {
        operation?.cancel(); progress?.cancel(); generation += 1
        let epoch = generation
        error = nil
        do { host = try picked ?? SSHHost.parse(address) }
        catch { self.error = error.localizedDescription; return }
        guard let host else { return }
        switch store.hostStates[host.id] ?? .idle {
        case .connecting, .reconnecting, .connected: cancelsConnection = false
        default: cancelsConnection = true
        }
        address = host.alias; status = "Connecting to \(host.alias)…"; step = .connecting
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try await store.hostServices.connect(host)
                guard current(epoch) else { return }
                if let state = store.hostStates[host.id] { update(state, alias: host.alias) }
            } catch { if current(epoch) { self.error = error.localizedDescription; status = "Couldn’t connect to \(host.alias)." } }
        }
    }
    private func current(_ epoch: Int) -> Bool { generation == epoch && !Task.isCancelled }
    private func update(_ state: HostConnectionState, alias: String) {
        status = HostText.status(state, alias: alias)
        if case .connecting(.install) = state {} else { progress?.cancel(); progress = nil }
        switch state {
        case .connected:
            guard step == .connecting, let host else { return }
            progress?.cancel(); progress = nil
            let epoch = generation
            operation?.cancel()
            operation = Task { [weak self] in
                guard let self else { return }
                let deadline = Date().addingTimeInterval(30)
                while current(epoch), store.hosts[host.id]?.ready != true {
                    if let detail = store.hosts[host.id]?.error { error = detail; return }
                    if Date() >= deadline { error = "Connected, but this computer isn’t ready yet. Try reconnecting."; return }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                guard current(epoch) else { return }
                step = .folders
                load(path: nil, keeping: 0)
            }
        case .connecting(.install):
            guard progress == nil, let id = host?.id, let manager = store.hostManagers[id] else { return }
            let epoch = generation
            progress = Task { [weak self] in
                while let self, current(epoch), step == .connecting {
                    let total = await manager.installTotalBytes, sent = await manager.installBytes
                    guard current(epoch) else { return }
                    if total > 0 {
                        let size = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
                        let copied = ByteCountFormatter.string(fromByteCount: Int64(sent), countStyle: .file)
                        status = "Installing Noon’s helper (\(copied) of \(size))…"
                    }
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
        case .failed(let detail): error = detail; progress?.cancel(); progress = nil
        case .connectedElsewhere: error = "This computer is connected to Noon on another Mac. Reconnect here to take over."; progress?.cancel(); progress = nil
        default: break
        }
    }
    func browse(_ folder: HostFolder, column: Int) {
        guard folder.readable else { error = "You don’t have permission to open this folder."; return }
        selectedPath = folder.path; selectedIsRepository = folder.gitRepository
        load(path: folder.path, keeping: column + 1)
    }
    func goToPath() { load(path: path, keeping: 0) }
    func reload() { load(path: columns.last?.path, keeping: max(0, columns.count - 1)) }
    func load(path requested: String?, keeping count: Int) {
        guard let host, let connection = store.hosts[host.id], connection.ready, let client = connection.client else {
            error = "Reconnect to this computer before choosing a folder."; return
        }
        listingGeneration += 1
        let listing = listingGeneration, epoch = generation, hidden = showsHidden
        loading = true; error = nil
        selectedPath = nil; selectedIsRepository = false
        operation?.cancel()
        operation = Task { [weak self] in
            guard let self else { return }
            defer { if listingGeneration == listing { loading = false } }
            do {
                let found = try await client.hostFolders(path: requested, hidden: hidden)
                guard current(epoch), listingGeneration == listing, store.hosts[host.id]?.client === client else { return }
                columns = Array(columns.prefix(count)) + [found]
                path = found.path
                selectedPath = found.path; selectedIsRepository = found.gitRepository == true
            } catch { if current(epoch), listingGeneration == listing { self.error = error.localizedDescription } }
        }
    }
    func add() {
        guard canAdd, let host, let selectedPath, let connection = store.hosts[host.id], connection.ready, let client = connection.client else { return }
        let epoch = generation
        adding = true; error = nil
        operation?.cancel()
        operation = Task { [weak self] in
            guard let self else { return }
            defer { adding = false }
            do {
                setup.onAdded = { [weak self] id in
                    Task { await self?.finish(id, connection: connection, client: client, epoch: epoch) }
                }
                if let id = try await setup.add(path: selectedPath, client: client) {
                    await finish(id, connection: connection, client: client, epoch: epoch)
                } else if current(epoch) {
                    guard setup.form != nil else { throw RuntimeFailure("Couldn’t add this project. Try again.") }
                    step = .setup
                }
            } catch { if current(epoch) { self.error = error.localizedDescription } }
        }
    }
    private func finish(_ id: UUID, connection: RuntimeConnection, client: RuntimeClient, epoch: Int) async {
        guard current(epoch) else { return }
        step = .folders
        guard let host, store.hosts[host.id] === connection, connection.client === client else {
            error = "The project was added. Reconnect to see it."; return
        }
        adding = true
        defer { adding = false }
        do {
            try await connection.refresh()
            guard current(epoch), connection.client === client else { return }
            store.selectedProjectID = id
            completed = true; onAdded?()
        } catch { if current(epoch) { self.error = error.localizedDescription } }
    }
    /// The subfolder notice, shown by the main window: this sheet is gone by then.
    func passNotice() {
        guard let notice = setup.notice else { return }
        setup.notice = nil; store.projectSetup.notice = notice
    }
    func cancel() {
        guard !setup.isRunning else { return }
        setup.dismiss()
        generation += 1; listingGeneration += 1
        operation?.cancel(); progress?.cancel(); operation = nil; progress = nil
        if !completed, cancelsConnection, step == .connecting, let host { Task { await store.hostServices.disconnect(host.id) } }
    }
}
