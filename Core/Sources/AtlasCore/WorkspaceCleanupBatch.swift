import Foundation

/// One stored workspace in Workspace Cleanup (CL2). Presentation only: every
/// removal is still a separate runtime request that rechecks all evidence.
public struct WorkspaceCleanupItem: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        /// Waiting for, or running, its eligibility check.
        case checking
        /// The task's agent is still running.
        case running
        case ready(WorkspaceCleanupPreview)
        /// Not eligible; the preview says why.
        case kept(WorkspaceCleanupPreview)
        /// A task from an older Atlas: its ownership must be recorded first.
        case needsSetup(WorkspaceRecoveryOperation)
        /// An earlier cleanup stopped before finishing; its original request
        /// can be sent again (it never removes files that are still needed).
        case resumable(request: JSONValue, message: String)
        case cleaning
        case removed(String)
        /// An earlier cleanup was interrupted while deleting; files are kept.
        case attention(String)
        case failed(String)
    }
    public let id: String
    public var state: State
    /// The workspace's size on disk, when known.
    public var bytes: UInt64?

    public init(id: String, state: State, bytes: UInt64? = nil) {
        self.id = id; self.state = state; self.bytes = bytes
    }

    public var isReady: Bool { if case .ready = state { true } else { false } }
    public var isResumable: Bool { if case .resumable = state { true } else { false } }

    /// The state an existing cleanup record puts this workspace in, or nil
    /// when there is none and eligibility must be checked.
    public static func state(fromStatus status: JSONValue) -> State? {
        let message = status["message"].string ?? ""
        switch status["kind"].string {
        case "removed": return .removed(message.isEmpty ? "Workspace removed." : message)
        case "finishing", "requested":
            guard case .object = status["request"] else { return .attention(message) }
            return .resumable(request: status["request"], message: message)
        case "needs_attention", "retained": return .attention(message)
        default: return nil
        }
    }
}

public struct WorkspaceCleanupSummary: Sendable, Equatable {
    /// Workspaces one confirmation would clean (ready ones and unfinished ones).
    public let count: Int
    /// Space the ready ones take (unfinished ones have no files left).
    public let bytes: UInt64
    public let ignoredBytes: UInt64
    public let needsSetup: Int

    public init(_ items: [WorkspaceCleanupItem]) {
        var count = 0, bytes: UInt64 = 0, ignored: UInt64 = 0, setup = 0
        for item in items {
            switch item.state {
            case .ready(let preview):
                count += 1
                bytes += item.bytes ?? preview.workspaceBytes ?? 0
                ignored += preview.disposableBytes
            case .resumable: count += 1
            case .needsSetup: setup += 1
            default: break
            }
        }
        self.count = count; self.bytes = bytes; ignoredBytes = ignored; needsSetup = setup
    }
}

public enum WorkspaceCleanupFormat {
    /// "1.7 GB"; a near-empty size reads "under 1 KB" rather than "Zero KB".
    public static func size(_ bytes: UInt64) -> String {
        if bytes < 1024 { return "under 1 KB" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    /// The runtime bounds one cleanup at 15 minutes; the app waits a little
    /// longer so a large workspace isn't reported as uncertain while it works.
    public static let commitTimeout: TimeInterval = 960
}
