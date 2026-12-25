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
        alert.messageText = "Save diagnostics?"
        alert.informativeText = "Noon saves a zip of its logs and map summaries to attach to a problem report. Errors in it can name a file or folder. File contents, instructions, terminal output and transcripts are never included."
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Include each project’s map (folder and file names)"
        alert.suppressionButton?.state = .off
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() /* modal: from the Save Diagnostics menu item */ == .alertFirstButtonReturn else { return }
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
        guard panel.runModal() /* modal: from the Save Diagnostics menu item */ == .OK, let destination = panel.url else { return }
        Task {
            let failure = await writeDiagnostics(includeMaps: includeMaps, to: destination)
            if let failure {
                let alert = NSAlert()
                alert.messageText = "Couldn’t save diagnostics"
                alert.informativeText = failure
                _ = await AlertSheet.ask(alert)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            }
        }
    }

    /// Save Diagnostics' zip, written to `destination` (PL23: feedback attaches the same
    /// zip); the failure, if any.
    func writeDiagnostics(includeMaps: Bool, to destination: URL) async -> String? {
        let directory = runtimeLocation?.directory ?? (try? AtlasLaunchConfiguration.resolve(
        bundleIdentifier: Bundle.main.bundleIdentifier, environment: ProcessInfo.processInfo.environment,
        applicationSupportDirectory: {
            try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        }))?.dataDirectory
        let mapped = projectIDs(onComputer: nil)
        let states = local.inspections.architecture
        let client = self.local.client
        let remoteConnections = hosts.keys.sorted().compactMap { hosts[$0] }
        let remoteIDs = Set(mapScopeProjects.filter { $0.computer != nil }.map(\.id))
        var hosts: [DiagnosticsBundle.Host] = []
        for connection in remoteConnections {
            guard let id = connection.endpoint.hostID else { continue }
            let logName = hostRecords[id]?.socketName ?? "unknown"
            let helper: String
            var health: JSONValue?
            if let relay = connection.client, connection.ready {
                helper = (try? await relay.request("logs.tail", params: .object(["bytes": .number(262144)]), timeout: 3)["text"].string) ?? "This computer's helper log was unavailable."
                // TP0: where its time goes and how fast its disk is (an older helper has none).
                health = try? await relay.request("runtime.health", params: .object([:]), timeout: 3)
            } else { helper = "This computer was disconnected; its helper log was unavailable." }
            hosts.append(DiagnosticsBundle.Host(id: logName, alias: hostAliases[id] ?? id, home: connection.home,
                helperLog: helper, projectIDs: connection.snapshot?.projects.map(\.id) ?? [], health: health))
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
        bundle.runtimeHealth = try? await client?.request("runtime.health", params: .object([:]), timeout: 3)
        bundle.remoteProjectIDs = remoteIDs
        #if arch(x86_64)
        bundle.architecture = "x86_64"
        #endif
        return await Task.detached {
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("noon-diagnostics-\(UUID().uuidString)")
                .appendingPathComponent(destination.deletingPathExtension().lastPathComponent)
            defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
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
    }

    /// PL23: "Noon 0.5.0 (6) · runtime 0.5.0 · macOS 27.0.1 · arm64", for feedback and issues.
    var versionsLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "Noon \(version) (\(build)) · macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion) · arm64"
    }

    /// PL23: crash reports macOS wrote for Noon or its background service since it was
    /// last opened, offered once at this opening.
    func offerCrashReports() async {
        let key = "noon.lastOpened"
        let last = UserDefaults.standard.object(forKey: key) as? Date
        UserDefaults.standard.set(Date(), forKey: key)
        guard let last else { return }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        // Only reports of processes Noon started (a test run's runtime started from
        // Terminal is another coalition).
        let reports = CrashReports.find(in: folder, since: last, coalition: Bundle.main.bundleIdentifier)
        guard !reports.isEmpty else { return }
        while true {
            let alert = NSAlert()
            alert.messageText = "\(CrashReports.who(reports)) quit unexpectedly. Send the report?"
            alert.informativeText = "The report shows where it stopped. It’s sent to \(FeedbackDestination.supportAddress) only if you click Send."
            alert.addButton(withTitle: "Send…")
            alert.addButton(withTitle: "Don’t Send")
            alert.addButton(withTitle: "Show Report")
            switch await AlertSheet.ask(alert) {
            case .alertFirstButtonReturn: feedbackRequest = FeedbackRequest(crashes: reports); return
            case .alertThirdButtonReturn: NSWorkspace.shared.activateFileViewerSelecting(reports)
            default: return
            }
        }
    }
}
