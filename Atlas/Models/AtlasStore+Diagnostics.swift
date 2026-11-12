import AppKit
import AtlasCore
import Foundation

@MainActor extension AtlasStore {
    /// Help → Save Diagnostics… (P0.9): a zip for a problem report, which the user
    /// sends themselves. It holds Noon's versions, the task service's log and
    /// freeze samples, and each project's map job, runs and coverage; each
    /// project's map (its folder and file names) only when asked. Never file
    /// contents, instructions, terminal output or transcripts (`DiagnosticsBundle`).
    func saveDiagnostics() {
        let alert = NSAlert()
        alert.messageText = "Save diagnostics for a problem report?"
        alert.informativeText = "Noon saves a zip you can attach to your report: its versions, its task service’s log and any freeze samples, and each project’s map runs and a summary of what its map covers. Error messages in the log and runs can name a file or folder involved. File contents, task instructions, terminal output and transcripts are never included, and your home folder is written “~”."
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Include each project’s map and full coverage (folder, file, package and service names)"
        alert.suppressionButton?.state = .off
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let includeMaps = alert.suppressionButton?.state == .on
        let stamp: String = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            return formatter.string(from: Date())
        }()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Noon Diagnostics \(stamp).zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let directory = runtimeLocation?.directory ?? (try? AtlasLaunchConfiguration.resolve(
            bundleIdentifier: Bundle.main.bundleIdentifier, environment: ProcessInfo.processInfo.environment,
            applicationSupportDirectory: {
                try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            }))?.dataDirectory
        let mapped = projects.filter { !$0.isDemo && $0.hostID == nil }.map { $0.id.uuidString.lowercased() }
        let states = local.inspections.architecture
        let client = self.local.client
        let remoteConnections = hosts.keys.sorted().compactMap { hosts[$0] }
        let remoteIDs = Set(self.projects.filter { $0.hostID != nil }.map { $0.id.uuidString.lowercased() })
        Task {
            var hosts: [DiagnosticsBundle.Host] = []
            for connection in remoteConnections {
                guard let id = connection.endpoint.hostID else { continue }
                let logName = hostRecords[id]?.socketName ?? "unknown"
                let helper: String
                if let relay = connection.client, connection.ready {
                    helper = (try? await relay.request("logs.tail", params: .object(["bytes": .number(262144)]), timeout: 3)["text"].string) ?? "This computer's helper log was unavailable."
                } else { helper = "This computer was disconnected; its helper log was unavailable." }
                hosts.append(DiagnosticsBundle.Host(id: logName, alias: hostAliases[id] ?? id, home: connection.home,
                    helperLog: helper, projectIDs: connection.snapshot?.projects.map(\.id) ?? []))
            }
            var projects: [DiagnosticsBundle.Project] = []
            let runsAvailable = await client?.supportsArchitectureRuns() ?? false
            for id in mapped {
                let state = states[id]
                // A short wait each: a busy task service mustn't hold the save for long.
                let runs = runsAvailable ? try? await client?.architectureRuns(projectID: id, timeout: 3) : nil
                let job = state?.read.map { read -> JSONValue in
                    var fields: [String: JSONValue] = ["generation": .number(Double(read.job.generation)), "state": .string(read.job.state)]
                    if let reason = read.job.reason { fields["reason"] = .string(reason) }
                    if let tier = read.job.tierRunning { fields["tier_running"] = .string(tier) }
                    if let error = state?.error { fields["app_error"] = .string(error) }
                    return .object(fields)
                }
                projects.append(DiagnosticsBundle.Project(
                    id: id, job: job, runs: runs ?? nil, coverage: state?.publication?.coverage ?? [],
                    map: state?.publication.map { ($0.generation, $0.tier) }))
            }
            let info = Bundle.main.infoDictionary
            var bundle = DiagnosticsBundle(
                createdAt: Date(), appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                appBuild: info?["CFBundleVersion"] as? String ?? "unknown", runtimeVersion: await client?.runtimeVersion(),
                system: ProcessInfo.processInfo.operatingSystemVersionString, architecture: "arm64",
                dataDirectory: directory, projects: projects, includeMaps: includeMaps, home: NSHomeDirectory())
            bundle.hosts = hosts
            bundle.remoteProjectIDs = remoteIDs
            #if arch(x86_64)
            bundle.architecture = "x86_64"
            #endif
            let failure: String? = await Task.detached {
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("noon-diagnostics-\(UUID().uuidString)")
                    .appendingPathComponent(destination.deletingPathExtension().lastPathComponent)
                defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
                do {
                    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                    try bundle.write(to: staging)
                    try? FileManager.default.removeItem(at: destination)
                    let zip = Process()
                    zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    zip.arguments = ["-c", "-k", "--norsrc", "--keepParent", staging.path, destination.path]
                    try zip.run()
                    zip.waitUntilExit()
                    return zip.terminationStatus == 0 ? nil : "ditto ended with status \(zip.terminationStatus)."
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure {
                let alert = NSAlert()
                alert.messageText = "Couldn’t save diagnostics"
                alert.informativeText = failure
                alert.runModal()
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            }
        }
    }

}
