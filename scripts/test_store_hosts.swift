import AppKit
import Combine
import AtlasCore
import Foundation
import UserNotifications
@testable import Atlas

@MainActor private final class NoNotifications: AgentNotificationDelivering {
    var requests: [UNNotificationRequest] = []
    func authorization() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws { requests.append(request) }
    func remove(_ identifiers: [String]) {}
}
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw RuntimeFailure(message) }
}
@main private struct StoreHostsFixture {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let defaultsName = "noon-sh5-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        defaults.set(false, forKey: AgentNotificationService.enabledKey)
        let delivery = NoNotifications()
        let store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: delivery, defaults: defaults))
        let host = try SSHHost(alias: "fixture")
        store.agentStorage = AgentIdentityStorage(dataDirectory: root)
        store.hostsLoaded = true
        let localID = "00000000-0000-0000-0000-000000000001", remoteID = "00000000-0000-0000-0000-000000000002"
        func client(_ name: String, id: String) throws -> RuntimeClient {
            try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [root.appendingPathComponent("relay.py").path, root.path, name, id], environment: [:], dataDirectory: root, logName: "\(name).log"))
        }
        let local = try client("local", id: localID), remote = try client("remote", id: remoteID)
        defer { local.disconnect(); remote.disconnect() }
        store.local.start(client: local); store.setHostClient(remote, host: host)
        try await wait { store.local.ready && store.hosts[host.id]?.ready == true }
        if let connection = store.hosts[host.id] {
            let snapshotApplied = connection.onSnapshot
            var applications = 0
            var rejectNext = false
            connection.onSnapshot = { snapshot, client in
                if rejectNext {
                    rejectNext = false
                    throw RuntimeFailure("Fixture snapshot apply refused")
                }
                applications += 1
                try snapshotApplied?(snapshot, client)
            }
            let log = root.appendingPathComponent("remote-calls")
            try await wait { (try? String(contentsOf: log, encoding: .utf8).contains("snapshot-unchanged")) == true }
            try require(applications == 0, "An unchanged SSH snapshot was applied again")
            try await connection.refresh()
            try require(applications == 1, "An explicit refresh did not apply a fresh SSH snapshot")
            let changed = root.appendingPathComponent(remoteID + "-needs-input")
            try Data().write(to: changed)
            try await wait { connection.sessions.first(where: { $0.id == remoteID })?.attention == true }
            try require(applications == 2, "A changed SSH snapshot was skipped")
            try FileManager.default.removeItem(at: changed)
            try await wait { connection.sessions.first(where: { $0.id == remoteID })?.attention == false }
            let beforeRetry = applications
            rejectNext = true
            do {
                try await connection.refresh()
                throw RuntimeFailure("The fixture should have refused the explicit snapshot")
            } catch let failure as RuntimeFailure where failure.message == "Fixture snapshot apply refused" {}
            try await wait { applications > beforeRetry }
            let touch = root.appendingPathComponent(remoteID + "-touch")
            try Data(#"{"file_id":"YS50eHQ=","kind":"edit","at":42,"seq":3}"#.utf8).write(to: touch, options: .atomic)
            try await wait { connection.snapshot?.lastTouches?[remoteID]?.seq == 3 }
            try require(try String(contentsOf: log, encoding: .utf8).contains("snapshot-touches"), "The fixture did not send a touch-only reply")
            try require(connection.snapshot?.projects.first?.id == remoteID && connection.sessions.count == 2,
                        "A touch-only update replaced the host's inventory")
            try FileManager.default.removeItem(at: touch)
            try await wait { connection.snapshot?.lastTouches?.isEmpty == true }
            connection.onSnapshot = snapshotApplied
        }
        try require(store.projects.filter { !$0.isDemo }.count == 2, "A host snapshot pruned another computer's projects")
        try require(store.liveSessions.count == 2, "A host snapshot pruned another computer's tasks")
        // XP9: a host's task with a copy: one row; the copy beside its task, routed to the host.
        let copyID = "00000000-0000-0000-0000-0000000000c0"
        try require(!store.liveSessions.contains { $0.id == copyID } && store.taskCopies.copies[remoteID]?.map(\.id) == [copyID],
                    "A copy was listed as a task of its own")
        try require(store.connection(forSession: copyID)?.endpoint == .host(host.id), "A copy's requests didn't route to its host")
        // XP9 review: a copy is found by id, selected as its task at the copy's Changes (which the
        // inspection queue follows), and never counted as a running task.
        try require(store.record(copyID)?.workspace == "/remote/copy" && store.rootPath(.session(copyID)) == "/remote/copy",
                    "A copy's record wasn't found by its id")
        try require(store.recordTitle(copyID) == "fixture · remote", "A copy wasn't titled TASK · PROJECT")
        try require(store.hosts[host.id]?.sessions.activeTaskCount == 1, "A copy was counted as a running task")
        store.workspace.select(.session(copyID))
        try require(store.workspace.state.selection == .session(remoteID) && store.workspace.shownChanges(task: remoteID) == copyID,
                    "Selecting a copy didn't select its task at the copy's Changes")
        store.syncConnections()
        try require(store.hosts[host.id]?.inspections.selectedSessionID == copyID && store.hosts[host.id]?.inspections.selectedTaskID == remoteID,
                    "The inspection queue didn't follow the copy's Changes")
        store.workspace.showChanges(task: remoteID, record: remoteID)
        store.syncConnections()
        try require(store.hosts[host.id]?.inspections.selectedSessionID == remoteID, "Back to the task's own Changes, the queue stayed on the copy")
        store.workspace.select(.none)
        // XP2: a host's projects and this Mac's are listed apart, and the map's scope controls use them.
        try require(store.projectIDs(onComputer: nil) == [localID] && store.projectIDs(onComputer: host.id) == [remoteID],
                    "A computer's projects were listed with another's")
        try require(store.projectIDs(onComputer: "no-such-host").isEmpty, "A host with no projects listed some")
        store.showOnlyComputer(host.id)
        try require(store.workspace.state.canvasScope == .project(remoteID) && store.mapScopeTitle == "remote", "All on HOST didn't show the host's project")
        store.showOnlyComputer("no-such-host")
        try require(store.workspace.state.canvasScope == .project(remoteID), "A host with no projects changed the map")
        store.addComputerToMap(nil)
        try require(store.workspace.state.canvasScope == .allProjects, "Adding this Mac's projects didn't show both computers")
        store.setShownOnMap(localID, false)
        try require(store.workspace.state.canvasScope == .project(remoteID), "Hiding a project didn't leave the other")
        store.setShownOnMap(remoteID, false)
        try require(store.workspace.state.canvasScope == .project(remoteID), "The map was left showing nothing")
        store.showProjectOnMap(localID)
        try require(store.workspace.state.canvasScope == .allProjects && store.mapScopeTitle == "All projects", "Show on Map didn't add the project")
        print("PASS XP2: each computer's projects apart; All on HOST, add a computer, eye ticks, Show on Map adds; never nothing")
        try require(store.connection(forSession: remoteID)?.endpoint == .host(host.id), "Remote task routing was lost")
        let helperNotice = HostConnectionState.connected(build: "0.6.0-12+fixture", update: .waiting(tasks: 1, terminals: 2))
        store.hostStates[host.id] = helperNotice
        try require(HostText.status(helperNotice, alias: host.alias).contains("its 1 task ends and its 2 terminals close"),
                    "The host status lost its task or terminal count")
        try require(store.connection(forSession: localID)?.endpoint == .local, "A remote update notice changed this Mac’s task route")
        await store.agentPublishTask?.value
        // An agent name saved before one name per task: the remote helper here can't
        // rename (no session_rename_v1), so the name is kept for later, never dropped.
        guard let remoteSlot = store.agent(remoteID)?.slot else { throw RuntimeFailure("The remote task has no agent") }
        store.agents = AgentRoster(store.agents.identities.values.filter { $0.sessionID != remoteID }
                                   + [AgentIdentity(sessionID: remoteID, slot: remoteSlot, name: "Fixture remote")])
        store.carryOverAgentNames(store.liveSessions)
        await store.agentPublishTask?.value
        try require(store.agent(remoteID)?.name == "Fixture remote", "A task that can't be renamed lost its earlier agent name")
        // The local helper can: one session.rename carries the name, sent once per launch.
        guard let localSlot = store.agent(localID)?.slot else { throw RuntimeFailure("The local task has no agent") }
        store.agents = AgentRoster(store.agents.identities.values.filter { $0.sessionID != localID }
                                   + [AgentIdentity(sessionID: localID, slot: localSlot, name: "Fixture local")])
        store.carryOverAgentNames(store.liveSessions)
        store.carryOverAgentNames(store.liveSessions)
        let renames = { ((try? String(contentsOf: root.appendingPathComponent("local-calls"), encoding: .utf8)) ?? "")
            .components(separatedBy: "\n").filter { $0 == "session.rename" }.count }
        try await wait { renames() == 1 }
        try await Task.sleep(for: .milliseconds(200))
        try require(renames() == 1 && !store.busy, "An earlier agent name was sent more than once, or held the store busy")
        let saved = try store.agentStorage!.load()
        try require(saved[remoteID] != nil && saved[localID] != nil, "The Mac's global roster lost another computer's agents")
        let remoteNames = try String(contentsOf: root.appendingPathComponent("remote-names"), encoding: .utf8)
        try require(remoteNames.contains(remoteID) && !remoteNames.contains(localID), "A remote helper received another computer's agent names")
        try require(store.isLocalRoot(.project(localID)), "A local root lost Finder/editor access")
        try require(!store.isLocalRoot(.project(remoteID)), "A remote root acquired local path actions")
        try require(!store.isLocalRoot(.project("unknown")), "An unknown root defaulted to local path actions")
        let samePath = URL(fileURLWithPath: "/same/path")
        try require(FileActions.pathText(samePath, root: .project(remoteID), store: store) == "fixture:/same/path", "Copy Path lost the computer prefix")
        try require(FileActions.pathText(samePath, root: .project(localID), store: store) == "/same/path", "Copy Path changed the local path")
        store.hostStates[host.id] = .connected(build: "fixture")
        let picker = HostPickerModel(store: store, loadSuggestions: { [] })
        var added = false; picker.onAdded = { added = true }
        picker.connect(host)
        try await wait { picker.step == .folders && !picker.columns.isEmpty }
        picker.path = "/fixture/remote/repo"; picker.goToPath()
        try await wait { picker.canAdd }
        picker.path = "/missing"; picker.goToPath()
        try await wait { !picker.loading && picker.error != nil }
        try require(!picker.canAdd && picker.selectedPath == nil, "A failed remote browse retained mutation authority for another folder")
        picker.path = "/fixture/remote/repo"; picker.goToPath()
        try await wait { picker.canAdd }
        picker.add(); try await wait { added }
        picker.cancel()
        try require(store.selectedProjectID.uuidString.lowercased() == remoteID, "The SSH picker didn't select its added project")
        // Remote plain folders and unborn repositories use remote setup, only after consent.
        for remotePath in ["/remote/plain folder ' quoted", "/remote/unborn"] {
            let paramsFile = root.appendingPathComponent("remote-setup-params")
            try? FileManager.default.removeItem(at: paramsFile)
            let folderPicker = HostPickerModel(store: store, loadSuggestions: { [] })
            var folderAdded = false; folderPicker.onAdded = { folderAdded = true }
            folderPicker.setup.pollInterval = .milliseconds(10)
            folderPicker.connect(host)
            try await wait { folderPicker.step == .folders && !folderPicker.loading }
            folderPicker.path = remotePath; folderPicker.goToPath()
            try await wait { folderPicker.canAdd && folderPicker.selectedPath == remotePath }
            folderPicker.add()
            try await wait { folderPicker.step == .setup }
            try require(folderPicker.setup.form?.root == remotePath, "Remote setup reinterpreted a path on the Mac")
            try require(!FileManager.default.fileExists(atPath: paramsFile.path), "Inspection mutated a remote folder before consent")
            folderPicker.setup.start()
            try await wait { folderAdded }
            let params = try JSONSerialization.jsonObject(with: Data(contentsOf: paramsFile)) as! [String: Any]
            try require(params["path"] as? String == remotePath, "Setup used another computer's folder")
            try require(store.selectedProjectID.uuidString.lowercased() == remoteID, "Setup selected a local project")
            folderPicker.cancel()
        }
        let hold = root.appendingPathComponent("remote-setup-hold")
        try Data().write(to: hold)
        let cancelled = HostPickerModel(store: store, loadSuggestions: { [] })
        var cancelledAdded = false; cancelled.onAdded = { cancelledAdded = true }
        cancelled.setup.pollInterval = .milliseconds(10)
        cancelled.connect(host)
        try await wait { cancelled.step == .folders && !cancelled.loading }
        cancelled.path = "/remote/plain-cancel"; cancelled.goToPath()
        try await wait { cancelled.canAdd && cancelled.selectedPath == "/remote/plain-cancel" }
        cancelled.add(); try await wait { cancelled.step == .setup }
        cancelled.setup.start(); try await wait { cancelled.setup.operation?.canCancel == true }
        cancelled.setup.cancel(); try await wait { cancelled.setup.ended }
        try require(!cancelledAdded, "Cancelled remote setup added a project")
        cancelled.setup.dismiss()
        try require(cancelled.step == .folders, "Closing remote setup didn't return to the host browser")
        cancelled.cancel(); try FileManager.default.removeItem(at: hold)
        let localSetupCalls = try String(contentsOf: root.appendingPathComponent("local-calls"), encoding: .utf8)
        try require(!localSetupCalls.contains("project.setup") && !localSetupCalls.contains("project.inspect"), "Remote setup fell back to the local runtime")
        store.workspace.select(.session(localID))
        store.fileLookup.open(root: .project(remoteID)); store.fileLookup.setQuery("fixture")
        try await wait { store.fileLookup.result != nil }
        try require(store.fileLookup.result?.rootPath == "/fixture/remote", "Go to File searched on the displayed computer")
        try require(store.fileLookup.root == .project(remoteID), "A local snapshot pruned the remote search root")
        store.fileLookup.setRoot(.project(localID))
        try await wait { store.fileLookup.result?.rootPath == "/fixture/local" }
        store.fileLookup.close()
        try await terminalLinks(store: store, root: root, localID: localID, remoteID: remoteID)
        let priorLocal = try String(contentsOf: root.appendingPathComponent("local-calls"), encoding: .utf8).components(separatedBy: "project.architecture.refresh").count
        let priorRemote = try String(contentsOf: root.appendingPathComponent("remote-calls"), encoding: .utf8).components(separatedBy: "project.architecture.refresh").count
        for project in store.projects where !project.isDemo { store.refreshProjectMap(project.id.uuidString.lowercased()) }
        try await wait {
            let l = (try? String(contentsOf: root.appendingPathComponent("local-calls"), encoding: .utf8)) ?? ""
            let r = (try? String(contentsOf: root.appendingPathComponent("remote-calls"), encoding: .utf8)) ?? ""
            return l.components(separatedBy: "project.architecture.refresh").count > priorLocal && r.components(separatedBy: "project.architecture.refresh").count > priorRemote
        }
        store.workspace.select(.session(remoteID))
        var localObserved = false
        let observation = store.hostInspectionChanges.sink { localObserved = true }
        store.local.files.objectWillChange.send()
        try require(localObserved, "The Explorer cannot observe local changes while a host is selected")
        withExtendedLifetime(observation) {}
        store.workspace.select(.session(localID))
        store.control("session.input", id: remoteID)
        try await wait { !store.busy }
        let remoteCalls = try String(contentsOf: root.appendingPathComponent("remote-calls"), encoding: .utf8)
        let localCalls = try String(contentsOf: root.appendingPathComponent("local-calls"), encoding: .utf8)
        try require(remoteCalls.contains("session.input"), "Input followed selection instead of its task")
        try require(!localCalls.contains("session.input"), "Remote input reached the local runtime")
        try require(store.localActiveSessionCount == 1 && store.remoteTasksQuitMessage.contains("fixture"), "Quit doesn't distinguish local and remote tasks")
        try require(store.folderMissing(.notMapped, projectID: remoteID) == false, "The Mac statted a remote folder")
        // The task box on a host's project while this Mac's task is shown: the agent is the
        // host's own, and a task started with this Mac's agent still carries the host's path
        // (a Mac path made the host refuse "choose an installed executable…").
        try await wait { store.local.agentChoices.first?.program == "/local/bin/claude"
            && store.hosts[host.id]?.agentChoices.first?.program == "/remote/bin/claude" }
        try require(store.displayedConnection.endpoint == .local, "The fixture didn't show this Mac's task")
        try require(store.taskAgent(projectID: remoteID).program == "/remote/bin/claude", "The task box offered this Mac's agent for a host's project")
        try require(store.taskAgent(projectID: localID).program == "/local/bin/claude", "The task box offered a host's agent for this Mac's project")
        try require(store.taskConnection(projectID: remoteID).endpoint == .host(host.id), "The task box's computer wasn't its project's")
        guard let macAgent = store.local.agentChoices.first(where: { $0.name == "Claude Code" && $0.available }) else {
            throw RuntimeFailure("This Mac's fixture agent wasn't available")
        }
        let remoteStart = root.appendingPathComponent("remote-start-params")
        // `runtimeError` is the whole app's: on a busy Mac something else's may land during the
        // start. Asked again then; an error of the start's own is there every time.
        var startErrors: [String] = []
        for _ in 0..<3 {
            try? FileManager.default.removeItem(at: remoteStart)
            store.runTask(agent: macAgent, title: "Fixture task", projectID: UUID(uuidString: remoteID))
            try await wait { !store.busy && (store.runtimeError != nil || FileManager.default.fileExists(atPath: remoteStart.path)) }
            guard let error = store.runtimeError else { startErrors = []; break }
            startErrors.append(error)
        }
        try require(startErrors.isEmpty, "A host's task start failed: \(startErrors)")
        let start = try JSONSerialization.jsonObject(with: Data(contentsOf: remoteStart)) as! [String: Any]
        try require(start["program"] as? String == "/remote/bin/claude" && start["provider"] as? String == "Claude Code",
                    "A host's task was started with another computer's agent path")
        try require(!FileManager.default.fileExists(atPath: root.appendingPathComponent("local-start-params").path),
                    "A host's task start reached this Mac")
        store.workspace.select(.session(localID))
        print("PASS task box: a host's project starts the host's own agent, whichever computer is shown")
        try Data().write(to: root.appendingPathComponent(remoteID + "-no-project"))
        try await store.hosts[host.id]?.refresh()
        try require(store.connection(forSession: remoteID)?.endpoint == .host(host.id), "Removing the project lost a retained task's owner")
        try require(store.client(forProject: remoteID) == nil, "An unknown project fell back to the local connection")
        defaults.set(true, forKey: AgentNotificationService.enabledKey)
        try Data().write(to: root.appendingPathComponent(remoteID + "-needs-input"))
        try await store.hosts[host.id]?.refresh()
        try await wait { delivery.requests.count == 1 }
        try FileManager.default.removeItem(at: root.appendingPathComponent(remoteID + "-no-project"))
        try await store.hosts[host.id]?.refresh()
        remote.disconnect()
        try await wait { store.hosts[host.id]?.ready == false }
        store.hostStates[host.id] = .idle
        try require(store.taskHostProblem(projectID: UUID(uuidString: remoteID)) == "Connect to \(host.alias) to start a task.",
                    "A disconnected task project did not name its computer")
        store.hostStates[host.id] = .reconnecting(attempt: 1, nextAt: .distantFuture)
        try require(store.taskHostProblem(projectID: UUID(uuidString: remoteID)) == "Reconnecting to \(host.alias)…",
                    "A reconnecting task project did not explain the wait")
        try require(store.taskHostProblem(projectID: UUID(uuidString: localID)) == nil,
                    "A host outage appeared on a project on this Mac")
        try require(store.liveSessions.first { $0.id == remoteID }?.state == .running, "An outage inferred that a remote task ended")
        // Its terminal's failed poll would report an error of its own.
        store.terminalRegistry.dispose(client: remote)
        store.control("session.input", id: remoteID)
        try await wait { !store.busy }
        try require(store.runtimeError != nil, "Input during reconnect was silently discarded")
        let replacement = try client("remote-again", id: remoteID)
        defer { replacement.disconnect() }
        store.setHostClient(replacement, host: host)
        try await wait { store.hosts[host.id]?.ready == true }
        try require(store.liveSessions.count == 2, "Reconnect lost another computer's task")
        try require(store.taskHostProblem(projectID: UUID(uuidString: remoteID)) == nil,
                    "Reconnect left a warning on the host's task project")
        try Data().write(to: root.appendingPathComponent(remoteID + "-no-project"))
        try await store.hosts[host.id]?.refresh()
        try await Task.sleep(for: .milliseconds(100))
        try require(delivery.requests.count == 1, "Reconnect duplicated a task notification")
        defaults.set(false, forKey: AgentNotificationService.enabledKey)
        try require(store.agent(remoteID)?.slot == remoteSlot, "Reconnect changed the agent's saved identity")
        store.control("session.input", id: remoteID)
        try await wait { !store.busy }
        try require(try String(contentsOf: root.appendingPathComponent("remote-again-calls"), encoding: .utf8).contains("session.input"), "Reconnect kept routing to the old relay")
        store.runtimeLocation = (URL(fileURLWithPath: "/fixture/not-launched"), root)
        var refused = false
        do { try await store.hostServices.remove(host.id) } catch { refused = true }
        try require(refused && store.hosts[host.id] != nil, "Remove Host forgot a computer with a running task")
        try Data().write(to: root.appendingPathComponent(remoteID + "-stopped"))
        try await store.hosts[host.id]?.refresh()
        try await store.hostServices.remove(host.id, removeFiles: false)
        try require(store.hosts[host.id] == nil && store.liveSessions.count == 1, "Removing an empty host lost another computer's tasks")
        await store.shutdown()
        try await hostLifecycleChecks(root: root.appendingPathComponent("lifecycle"), defaults: defaults)
        try require(!(try String(contentsOf: root.appendingPathComponent("remote-again-calls"), encoding: .utf8)).contains("shutdown"), "Quit shut down the remote helper")
        print("PASS actual AtlasStore: two computers, owned actions/search, SSH picker/add, guarded paths, names, reconnect, safe host removal and local-only shutdown")
    }
    @MainActor private static func wait(_ ready: () -> Bool) async throws {
        let end = Date().addingTimeInterval(20)
        while !ready() { if Date() >= end { throw RuntimeFailure("Store fixture timed out") }; try await Task.sleep(for: .milliseconds(20)) }
    }
}


private actor HostPersistenceGate {
    private var hold = false
    private var continuation: CheckedContinuation<Void, Never>?
    var blocked: Bool { continuation != nil }
    func holdNext() { hold = true }
    func release() { continuation?.resume(); continuation = nil }
    func save(_ hosts: [SSHHost], _ directory: URL) async throws {
        if hold { hold = false; await withCheckedContinuation { continuation = $0 } }
        try await HostStore(dataDirectory: directory).save(hosts)
    }
}
@MainActor private final class HostFactoryCalls { var ids: [String] = [] }
@MainActor private final class NoProcessMaster: SSHMasterTerminal {
    func start(executable: URL, arguments: [String], environment: [String: String], output: @escaping @Sendable (Data) -> Void,
               exited: @escaping @Sendable (Int32?) -> Void) throws { exited(255) }
    func send(_ data: Data) {}
    func resize(columns: Int, rows: Int) {}
    func terminate() {}
}
@MainActor private func hostLifecycleChecks(root: URL, defaults: UserDefaults) async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: NoNotifications(), defaults: defaults))
    store.hostsLoaded = true; store.runtimeLocation = (URL(fileURLWithPath: "/fixture/not-launched"), root)
    let gate = HostPersistenceGate(), calls = HostFactoryCalls()
    let lifecycle = NotificationCenter()
    let bundleURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ATLAS_PRIVATE_REMOTE"]!)
    let services = HostServices(store: store, persist: { hosts, directory in try await gate.save(hosts, directory) },
        managerFactory: { host, directory, callbacks in
            calls.ids.append(host.id)
            var config = SSHConnectionConfiguration(); config.executable = URL(fileURLWithPath: "/fixture/never-executed")
            config.pollInterval = .milliseconds(5); config.monitorInterval = .milliseconds(20)
            return try HostConnection(host: host, dataDirectory: directory, bundle: RemoteRuntimeBundle(directory: bundleURL),
                configuration: config, terminalFactory: { NoProcessMaster() },
                execute: { _ in SSHCommandResult(status: 1) }, output: callbacks.output, changed: callbacks.changed)
        }, lifecycleCenter: lifecycle)
    store.hostServices = services
    let a = try SSHHost(alias: "probe-a"), b = try SSHHost(alias: "probe-b"), c = try SSHHost(alias: "probe-c")
    // Exact picker-before-operation-start cancellation: no persistence or manager.
    let picker = HostPickerModel(store: store, loadSuggestions: { [] })
    picker.connect(a); picker.cancel()
    for _ in 0..<10 { await Task.yield() }
    try require(calls.ids.isEmpty && store.hostRecords.isEmpty, "An immediately cancelled picker started SSH")
    // Hold the actual save suspension, cancel both its caller and a queued caller.
    await gate.holdNext()
    let cancelled = Task { try await services.connect(a) }
    try await lifecycleWait { await gate.blocked }
    let queued = Task { try await services.connect(b) }
    cancelled.cancel(); queued.cancel(); await gate.release()
    _ = try? await cancelled.value; _ = try? await queued.value
    let empty = try await HostStore(dataDirectory: root).load()
    try require(calls.ids.isEmpty && empty.isEmpty && store.hostRecords.isEmpty, "Cancellation during persistence published or started a computer")
    // Independent hosts can request adds together; the writer merges after await.
    await gate.holdNext()
    let addA = Task { try await services.connect(a) }
    try await lifecycleWait { await gate.blocked }
    let addB = Task { try await services.connect(b) }
    await gate.release(); try await addA.value; try await addB.value
    var saved = try await HostStore(dataDirectory: root).load()
    try require(Set(saved.map(\.id)) == [a.id,b.id] && Set(store.hostRecords.keys) == [a.id,b.id], "Concurrent connects lost a saved computer")
    // Removal reserves its intent before the save; another host's add is retained,
    // and the removed host cannot reconnect behind that removal.
    var filesRemovalRefused = false
    do { try await services.remove(a.id) } catch { filesRemovalRefused = true }
    try require(filesRemovalRefused && store.hostRecords[a.id] != nil,
                "Default Remove Host forgot an unreachable computer")
    await gate.holdNext()
    let removeA = Task { try await services.remove(a.id, removeFiles: false) }
    try await lifecycleWait { await gate.blocked }
    let addC = Task { try await services.connect(c) }
    var refused = false
    do { try await services.connect(a) } catch { refused = true }
    await gate.release(); try await removeA.value; try await addC.value
    saved = try await HostStore(dataDirectory: root).load()
    try require(refused && calls.ids.filter { $0 == a.id }.count == 1, "A removed computer restarted from a racing connect")
    try require(Set(saved.map(\.id)) == [b.id,c.id] && Set(store.hostRecords.keys) == [b.id,c.id], "Concurrent add/remove lost a computer or restored the removed one")
    await services.disconnect(b.id); await services.disconnect(c.id)
    // Launch restores every saved computer, including initially offline hosts.
    services.restoreSavedHosts(); services.restoreSavedHosts()
    try await lifecycleWait {
        for id in [b.id, c.id] {
            guard let manager = store.hostManagers[id], case .reconnecting = await manager.state else { return false }
        }
        return true
    }
    try require(calls.ids.filter { $0 == b.id }.count == 1 && calls.ids.filter { $0 == c.id }.count == 1, "Restore duplicated a host manager")
    lifecycle.post(name: NSWorkspace.willSleepNotification, object: nil)
    try await lifecycleWait {
        for id in [b.id, c.id] {
            guard let manager = store.hostManagers[id], case .reconnecting(_, let next) = await manager.state, next == .distantFuture else { return false }
        }
        return true
    }
    let sessionBefore = await store.hostManagers[c.id]!.authenticationSession
    try await Task.sleep(for: .milliseconds(150))
    let sessionAsleep = await store.hostManagers[c.id]!.authenticationSession
    try require(sessionBefore == sessionAsleep, "A sleeping host attempted SSH")
    // Opening/dismissing authentication joins a saved connection, preserving it.
    let joining = HostPickerModel(store: store, loadSuggestions: { [] })
    joining.connect(c); for _ in 0..<10 { await Task.yield() }; joining.cancel()
    try await Task.sleep(for: .milliseconds(50))
    try require(store.hostStates[c.id] != .idle, "Dismissing a joined prompt disconnected the saved host")
    await services.disconnect(b.id)
    lifecycle.post(name: NSWorkspace.didWakeNotification, object: nil)
    try await lifecycleWait { await store.hostManagers[c.id]!.authenticationSession > sessionAsleep }
    let disconnected = await store.hostManagers[b.id]!.state
    try require(disconnected == .idle, "Wake restarted an explicitly disconnected host")
    await services.disconnect(c.id); await store.shutdown()
    print("PASS injected lifecycle: all saved hosts retry offline; sleep pauses; wake restores wanted hosts; joined prompt cancel preserves connection")
    print("PASS controlled host lifecycle: picker/queued/save cancellation, concurrent add/add and add/remove, removal rejects reconnect")
}
@MainActor private func lifecycleWait(_ ready: @MainActor () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(20)
    while !(await ready()) { if Date() >= deadline { throw RuntimeFailure("Controlled host lifecycle probe timed out") }; try await Task.sleep(for: .milliseconds(10)) }
}
