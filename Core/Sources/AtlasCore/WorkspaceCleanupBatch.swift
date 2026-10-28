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
        /// The files are gone but removing the Git bookkeeping didn't finish;
        /// sending the original request again finishes it.
        case resumable(request: JSONValue, message: String)
        /// An earlier cleanup was confirmed but stopped before deleting
        /// anything: every file is still there. Retrying deletes them all, so
        /// it is confirmed on its own, never in a batch.
        case requested(request: JSONValue, message: String)
        case cleaning
        case removed(String)
        /// An earlier cleanup was interrupted while deleting; files are kept.
        /// Finish Interrupted Cleanup (CL8) puts the workspace back, or
        /// forgets it if its folder is gone; confirmed on its own.
        case interrupted(String)
        /// Kept for another recorded reason (an older version's cleanup).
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

    /// Where Workspace Cleanup lists this workspace. Only `freeable` rows can
    /// be cleaned by the window's one button (the same set as its
    /// confirmation); everything else is kept or hidden.
    public enum Section: Sendable, Equatable { case freeable, kept, checking, running, removed }
    public var section: Section {
        switch state {
        case .ready, .resumable, .cleaning: .freeable
        case .checking: .checking
        case .running: .running
        case .removed: .removed
        case .kept, .needsSetup, .requested, .interrupted, .attention, .failed: .kept
        }
    }

    public var isReady: Bool { if case .ready = state { true } else { false } }
    public var isResumable: Bool { if case .resumable = state { true } else { false } }

    /// The state an existing cleanup record puts this workspace in, or nil
    /// when there is none and eligibility must be checked.
    public static func state(fromStatus status: JSONValue) -> State? {
        let message = status["message"].string ?? ""
        switch status["kind"].string {
        case "removed": return .removed(message.isEmpty ? "Workspace removed." : message)
        case "finishing":
            guard case .object = status["request"] else { return .attention(message) }
            return .resumable(request: status["request"], message: message)
        case "requested":
            guard case .object = status["request"] else { return .attention(message) }
            return .requested(request: status["request"], message: message)
        case "needs_attention" where status["finishable"] == .bool(true): return .interrupted(message)
        case "needs_attention", "retained", "files_removed": return .attention(message)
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
    /// Ready workspaces whose size couldn't be measured.
    public let unknownSizes: Int

    public init(_ items: [WorkspaceCleanupItem]) {
        var count = 0, bytes: UInt64 = 0, ignored: UInt64 = 0, setup = 0, unknown = 0
        for item in items {
            switch item.state {
            case .ready(let preview):
                count += 1
                if let size = item.bytes ?? preview.workspaceBytes { bytes += size } else { unknown += 1 }
                ignored += preview.disposableBytes
            case .resumable: count += 1
            case .needsSetup: setup += 1
            default: break
            }
        }
        self.count = count; self.bytes = bytes; ignoredBytes = ignored; needsSetup = setup; unknownSizes = unknown
    }

    /// "1.7 GB", or "at least 1.7 GB" when some sizes are unknown.
    public var sizeText: String {
        if unknownSizes == count, count > 0 { return "an unknown amount" }
        return (unknownSizes > 0 ? "at least " : "") + WorkspaceCleanupFormat.size(bytes)
    }
}

public extension RuntimeFailure {
    /// Refused before anything happened (the runtime was busy, or the client
    /// never sent it), so the same request can safely be sent again.
    var safeToRepeat: Bool { code == "busy" || code == "not_sent" }
}

public enum WorkspaceCleanupFormat {
    /// "1.7 GB"; a near-empty size reads "under 1 KB" rather than "Zero KB".
    public static func size(_ bytes: UInt64) -> String {
        if bytes < 1024 { return "under 1 KB" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    /// The largest ignored and settings files these cleanups delete, for a
    /// confirmation: "build (1.6 GB), .env (1 KB) and 3 more", or nil.
    public static func ignoredList(_ previews: [WorkspaceCleanupPreview], limit: Int = 5) -> String? {
        let entries = previews.flatMap(\.disposable).sorted { $0.bytes > $1.bytes }
        let omitted = previews.reduce(0) { $0 + $1.disposableOmitted }
        guard !entries.isEmpty else { return nil }
        let shown = entries.prefix(limit).map { "\($0.path) (\(size($0.bytes)))" }
        let more = entries.count - shown.count + omitted
        return shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }

    /// The runtime bounds one cleanup at 15 minutes; the app waits a little
    /// longer so a large workspace isn't reported as uncertain while it works.
    public static let commitTimeout: TimeInterval = 960
}
