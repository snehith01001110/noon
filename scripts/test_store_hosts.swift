import AppKit
import Combine
import AtlasCore
import Foundation
import UserNotifications
@testable import Atlas

@MainActor private final class NoNotifications: AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws { fatalError("A CLI fixture must never deliver a notification") }
    func remove(_ identifiers: [String]) {}
}
private func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw RuntimeFailure(message) }
}
@main private struct StoreHostsFixture {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let defaultsName = "noon-sh4-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        defaults.set(false, forKey: AgentNotificationService.enabledKey)
        let store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: NoNotifications(), defaults: defaults))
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
        try require(store.projects.filter { !$0.isDemo }.count == 2, "A host snapshot pruned another computer's projects")
        try require(store.liveSessions.count == 2, "A host snapshot pruned another computer's tasks")
        try require(store.connection(forSession: remoteID)?.endpoint == .host(host.id), "Remote task routing was lost")
        await store.agentPublishTask?.value
        store.renameAgent(sessionID: remoteID, to: "Fixture remote")
        await store.agentPublishTask?.value
        let saved = try store.agentStorage!.load()
        try require(saved[remoteID]?.name == "Fixture remote" && saved[localID] != nil, "The Mac's global roster lost another computer's names")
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
        picker.add(); try await wait { added }
        picker.cancel()
        try require(store.selectedProjectID.uuidString.lowercased() == remoteID, "The SSH picker didn't select its added project")
        store.workspace.select(.session(localID))
        store.fileLookup.open(root: .project(remoteID)); store.fileLookup.setQuery("fixture")
        try await wait { store.fileLookup.result != nil }
        try require(store.fileLookup.result?.rootPath == "/fixture/remote", "Go to File searched on the displayed computer")
        try require(store.fileLookup.root == .project(remoteID), "A local snapshot pruned the remote search root")
        store.fileLookup.setRoot(.project(localID))
        try await wait { store.fileLookup.result?.rootPath == "/fixture/local" }
        store.fileLookup.close()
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
        try Data().write(to: root.appendingPathComponent(remoteID + "-no-project"))
        try await store.hosts[host.id]?.refresh()
        try require(store.connection(forSession: remoteID)?.endpoint == .host(host.id), "Removing the project lost a retained task's owner")
        try require(store.client(forProject: remoteID) == nil, "An unknown project fell back to the local connection")
        remote.disconnect()
        try await wait { store.hosts[host.id]?.ready == false }
        try require(store.liveSessions.first { $0.id == remoteID }?.state == .running, "An outage inferred that a remote task ended")
        store.control("session.input", id: remoteID)
        try await wait { !store.busy }
        try require(store.runtimeError != nil, "Input during reconnect was silently discarded")
        let replacement = try client("remote-again", id: remoteID)
        defer { replacement.disconnect() }
        store.setHostClient(replacement, host: host)
        try await wait { store.hosts[host.id]?.ready == true }
        try require(store.liveSessions.count == 2, "Reconnect lost another computer's task")
        try require(store.agent(remoteID)?.name == "Fixture remote", "Reconnect changed the agent's saved identity")
        store.control("session.input", id: remoteID)
        try await wait { !store.busy }
        try require(try String(contentsOf: root.appendingPathComponent("remote-again-calls"), encoding: .utf8).contains("session.input"), "Reconnect kept routing to the old relay")
        store.runtimeLocation = (URL(fileURLWithPath: "/fixture/not-launched"), root)
        var refused = false
        do { try await store.hostServices.remove(host.id) } catch { refused = true }
        try require(refused && store.hosts[host.id] != nil, "Remove Host forgot a computer with a running task")
        try Data().write(to: root.appendingPathComponent(remoteID + "-stopped"))
        try await store.hosts[host.id]?.refresh()
        try await store.hostServices.remove(host.id)
        try require(store.hosts[host.id] == nil && store.liveSessions.count == 1, "Removing an empty host lost another computer's tasks")
        await store.shutdown()
        try require(!(try String(contentsOf: root.appendingPathComponent("remote-again-calls"), encoding: .utf8)).contains("shutdown"), "Quit shut down the remote helper")
        print("PASS actual AtlasStore: two computers, owned actions/search, SSH picker/add, guarded paths, names, reconnect, safe host removal and local-only shutdown")
    }
    @MainActor private static func wait(_ ready: () -> Bool) async throws {
        let end = Date().addingTimeInterval(20)
        while !ready() { if Date() >= end { throw RuntimeFailure("Store fixture timed out") }; try await Task.sleep(for: .milliseconds(20)) }
    }
}
