import Foundation

/// SP6: the files Noon reads from its data folder at launch (the canvas layout, the
/// panes, the workbench's tabs and the agents' names), read together off the main
/// thread and applied on it. Each keeps its own error, as the separate reads did.
public struct LaunchReads: Sendable {
    public let layout: Result<WorkspaceLayoutPreferences, any Error>
    /// Whether the panes file exists (a first launch imports the legacy panes).
    public let presentationExists: Bool
    public let presentation: Result<WorkspacePresentationPreferences, any Error>
    public let workbench: Result<WorkbenchState, any Error>
    public let agents: Result<AgentRoster, any Error>

    public init(dataDirectory: URL) {
        layout = Result { try WorkspaceLayoutStorage(dataDirectory: dataDirectory).load() }
        let presentationStorage = WorkspacePresentationStorage(dataDirectory: dataDirectory)
        presentationExists = FileManager.default.fileExists(atPath: presentationStorage.fileURL.path)
        presentation = Result { try presentationStorage.load() }
        workbench = Result { try WorkbenchStorage(dataDirectory: dataDirectory).load() }
        agents = Result { try AgentIdentityStorage(dataDirectory: dataDirectory).load() }
    }

    /// Read on a background thread.
    public static func read(dataDirectory: URL) async -> LaunchReads {
        await Task.detached(priority: .userInitiated) { LaunchReads(dataDirectory: dataDirectory) }.value
    }
}

/// SP6: `tools.check` no longer waits for the login shell (up to 5 s at launch). A
/// reply made before it was read says `login_environment_pending`; once a snapshot
/// says `login_environment_ready`, the check is asked again, so an agent found only
/// on the profile's PATH appears then and is never left "not found".
public struct ToolsRecheck: Equatable, Sendable {
    /// No reply yet, or the latest one was made before the login shell was read.
    public private(set) var searching = true
    private var pending = false
    private var asked = false
    /// Rechecks that failed in a row; after 3 the next Rescan asks.
    private var failures = 0

    public init() {}

    /// A reply arrived (from any check: launch, Rescan, the recheck).
    public mutating func checked(_ status: ToolsStatus?) {
        pending = status?.loginEnvironmentPending == true
        searching = pending
        asked = false
        failures = 0
    }

    /// A check didn't answer. A recheck is asked again on a later snapshot, at most
    /// three times; a first check that failed leaves nothing being looked for.
    public mutating func failed() {
        if asked {
            asked = false
            failures += 1
            if failures >= 3 { pending = false; searching = false }
        } else if !pending {
            searching = false
        }
    }

    /// True once per pending reply, on the first snapshot whose login environment
    /// is ready: the check to send again.
    public mutating func shouldRecheck(loginEnvironmentReady: Bool?) -> Bool {
        guard isDue(loginEnvironmentReady: loginEnvironmentReady) else { return false }
        asked = true
        return true
    }

    /// `shouldRecheck` without marking it asked: an observed store checks this first,
    /// so a snapshot with nothing to recheck publishes nothing.
    public func isDue(loginEnvironmentReady: Bool?) -> Bool {
        pending && !asked && loginEnvironmentReady == true
    }
}
