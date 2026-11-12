import AtlasCore
import Combine
import Darwin
import Foundation
import UserNotifications
@testable import Atlas

@MainActor private final class SilentDelivery: AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws { fatalError("No system notifications in a model benchmark") }
    func remove(_ identifiers: [String]) {}
}
private struct LoadInput: Decodable {
    struct Host: Decodable { let alias: String; let arguments: [String] }
    let dataDirectory: String; let hosts: [Host]; let seconds: Double; let tasks: Int; let disableInspections: Bool?
}
private func cpuSeconds() -> Double {
    var value = rusage(); getrusage(RUSAGE_SELF, &value)
    return Double(value.ru_utime.tv_sec + value.ru_stime.tv_sec) + Double(value.ru_utime.tv_usec + value.ru_stime.tv_usec) / 1_000_000
}
private func descriptors() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1 }
private func p95(_ values: [Double]) -> Double { let sorted = values.sorted(); return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))] }

@main private struct RemoteStoreLoad {
    @MainActor static func main() async throws {
        let input = try JSONDecoder().decode(LoadInput.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let root = URL(fileURLWithPath: input.dataDirectory)
        let suite = "noon-sh7-\(UUID().uuidString)", defaults: UserDefaults
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: AgentNotificationService.enabledKey)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: SilentDelivery(), defaults: defaults))
        store.hostsLoaded = true; store.agentStorage = AgentIdentityStorage(dataDirectory: root)
        var clients: [RuntimeClient] = []
        var errors: [String] = [], snapshots: [String: Int] = [:]
        var completedChanges: [String: Int] = [:], lastChanges: [String: Int64] = [:]
        var observations: Set<AnyCancellable> = []
        for entry in input.hosts {
            let client = try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/usr/bin/ssh"), arguments: entry.arguments,
                environment: ProcessInfo.processInfo.environment, dataDirectory: root, logName: entry.alias + ".log"))
            clients.append(client)
            let host = try SSHHost(alias: entry.alias)
            store.setHostClient(client, host: host)
            guard let connection = store.hosts[host.id] else { throw RuntimeFailure("Missing fixture connection") }
            let apply = connection.onSnapshot
            connection.onSnapshot = { snapshot, client in
                try apply?(snapshot, client); snapshots[host.id, default: 0] += 1
            }
            connection.$error.compactMap { $0 }.sink { errors.append($0) }.store(in: &observations)
            connection.inspections.$activityError.compactMap { $0 }.sink { errors.append($0) }.store(in: &observations)
            connection.reviews.$snapshots.sink { records in
                for (id, record) in records {
                    if let error = record.changesError { errors.append(error) }
                    if let at = record.changes?.observedAt, at > (lastChanges[id] ?? .min) {
                        completedChanges[id, default: 0] += 1; lastChanges[id] = at
                    }
                }
            }.store(in: &observations)
        }
        let deadline = Date().addingTimeInterval(60)
        while store.liveSessions.count != input.tasks || store.hosts.values.contains(where: { !$0.ready }) {
            guard Date() < deadline else {
                let diagnostic: [String: Any] = ["stage": "warmup", "sessions": store.liveSessions.count,
                    "errors": store.hosts.mapValues { $0.error ?? ($0.ready ? "ready" : "starting") }]
                try JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted]).write(to: output)
                await store.shutdown()
                throw RuntimeFailure("Multi-host store did not become ready; see the reported host errors")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        var outputPages = 0, inspections = 0, outputProgress: [String: Int] = [:]
        let baselineSnapshots = snapshots, baselineChanges = completedChanges
        let baselineActivity = store.hosts.mapValues { $0.inspections.activity.cursor }
        let outputs = store.hosts.values.flatMap { connection in connection.sessions.map { session in
            Task { @MainActor in
                var after: Int64 = 0
                while !Task.isCancelled {
                    do {
                        guard let client = connection.client else { return }
                        let page = try await client.request("session.output", params: .object(["id": .string(session.id), "after": .number(Double(after)), "wait_ms": .number(2000)]), timeout: 17, as: OutputPage.self)
                        guard !Task.isCancelled else { return }
                        if let newest = page.chunks.last?.seq, newest > after { outputProgress[session.id, default: 0] += 1 }
                        after = page.chunks.last?.seq ?? after; outputPages += 1
                    } catch { if !Task.isCancelled { errors.append(error.localizedDescription) }; return }
                }
            }
        } }
        let reviews = Task { @MainActor in
            while !Task.isCancelled {
                if input.disableInspections != true {
                    for connection in store.hosts.values {
                        for session in connection.sessions { connection.inspections.refreshReview(sessionID: session.id); inspections += 1 }
                    }
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        var lag: [Double] = [], fds = [descriptors()]
        let start = Date(), cpu = cpuSeconds()
        while Date().timeIntervalSince(start) < input.seconds {
            let due = Date().addingTimeInterval(0.1)
            try await Task.sleep(for: .milliseconds(100))
            lag.append(max(0, Date().timeIntervalSince(due) * 1000)); fds.append(descriptors())
        }
        let cpuPercent = (cpuSeconds() - cpu) / Date().timeIntervalSince(start) * 100
        reviews.cancel(); outputs.forEach { $0.cancel() }
        let retained = store.liveSessions.count == input.tasks && store.liveSessions.allSatisfy { $0.state == .running }
        let successfulChanges = completedChanges.map { id, count in (id, count - (baselineChanges[id] ?? 0)) }
        let changeCounts = Dictionary(uniqueKeysWithValues: successfulChanges)
        let minimum = max(1, Int(input.seconds / 6))
        let freshChanges = store.liveSessions.allSatisfy { (changeCounts[$0.id] ?? 0) >= minimum }
        let freshOutputs = store.liveSessions.allSatisfy { (outputProgress[$0.id] ?? 0) >= minimum }
        let healthy = store.hosts.allSatisfy { id, connection in
            connection.ready && connection.error == nil && connection.inspections.activityError == nil
                && snapshots[id, default: 0] - (baselineSnapshots[id] ?? 0) >= minimum
                && connection.inspections.activity.cursor != (baselineActivity[id] ?? nil)
                && connection.sessions.allSatisfy { connection.reviews.snapshot(sessionID: $0.id).changesError == nil }
        }
        let pass = errors.isEmpty && retained && freshChanges && freshOutputs && healthy && cpuPercent <= 6 && p95(lag) <= 25 && (lag.max() ?? 0) <= 250 && (fds.max() ?? 0) <= fds[0] + 8
        let result: [String: Any] = ["hosts": input.hosts.count, "tasks": input.tasks, "seconds": input.seconds,
            "process_cpu_percent": cpuPercent, "main_actor_lag_ms": ["p95": p95(lag), "max": lag.max() ?? 0],
            "descriptors": ["start": fds[0], "max": fds.max() ?? 0, "end": fds.last ?? 0],
            "output_pages": outputPages, "output_progress": outputProgress,
            "inspection_requests": inspections, "completed_changes": changeCounts, "snapshot_counts": snapshots.map { id, count in ["host": id, "completed": count - (baselineSnapshots[id] ?? 0)] }, "minimum_progress": minimum,
            "fresh_changes": freshChanges, "fresh_outputs": freshOutputs, "healthy_connections": healthy,
            "inspection_negative_control": input.disableInspections == true, "errors": errors, "retained_running_tasks": retained, "pass": pass,
            "scope": "Actual AtlasStore/RuntimeConnection/InspectionCoordinator plus all terminal waited polls. Process CPU bounds main-thread CPU above. No UI/compositing or visual acceptance measured."]
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output)
        await store.shutdown()
        for task in outputs { await task.value }
        if !pass { throw RuntimeFailure("SSH app-model load exceeded a reported bar") }
        print("PASS actual app models: \(input.hosts.count) computers, \(input.tasks) tasks; output, inspection, CPU, scheduling and descriptors bounded")
    }
}
