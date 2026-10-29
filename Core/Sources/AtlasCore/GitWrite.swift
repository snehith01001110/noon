import Foundation

/// The reply of `session.git.stage`, `session.git.discard` or `session.git.commit`
/// (GP1, capability `workspace_commit_v1`). `result` is `ok`, `refused` (nothing
/// changed) or `failed` (Git or a hook ran and failed); a result this app doesn't
/// know reads as `unknown`, which is never success.
public struct GitWriteResult: Decodable, Equatable, Sendable {
    public enum Outcome: String, Sendable {
        case ok, refused, failed, unknown
    }
    /// A path left alone, and why (`skipped` of a stage, `kept` of a discard).
    public struct PathReason: Decodable, Equatable, Sendable {
        public let path: String
        public let reason: String
        public init(path: String, reason: String) { self.path = path; self.reason = reason }
    }
    public var outcome: Outcome
    public var reason: String?
    public var detail: String?
    /// The last 64 KiB of Git's and its hooks' combined output.
    public var output: String?
    public var outputTruncated: Bool
    /// A commit that was made, but a hook that runs after it overran, was stopped or
    /// Git exited non-zero: `hook_timeout`, `cancelled` or `exit_status`.
    public var warning: String?
    // Commit.
    public var commit: String?
    public var summary: String?
    public var filesChanged: Int?
    // Stage.
    public var changed: Int?
    public var skipped: [PathReason]
    // Discard.
    public var restored: [String]
    public var removed: [String]
    public var kept: [PathReason]

    public var succeeded: Bool { outcome == .ok }

    enum CodingKeys: String, CodingKey {
        case result, reason, detail, output, warning, commit, summary, changed, skipped, restored, removed, kept
        case outputTruncated = "output_truncated", filesChanged = "files_changed"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outcome = Outcome(rawValue: try c.decode(String.self, forKey: .result)) ?? .unknown
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        output = try c.decodeIfPresent(String.self, forKey: .output)
        outputTruncated = try c.decodeIfPresent(Bool.self, forKey: .outputTruncated) ?? false
        warning = try c.decodeIfPresent(String.self, forKey: .warning)
        commit = try c.decodeIfPresent(String.self, forKey: .commit)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        filesChanged = try c.decodeIfPresent(Int.self, forKey: .filesChanged)
        changed = try c.decodeIfPresent(Int.self, forKey: .changed)
        skipped = try c.decodeIfPresent([PathReason].self, forKey: .skipped) ?? []
        restored = try c.decodeIfPresent([String].self, forKey: .restored) ?? []
        removed = try c.decodeIfPresent([String].self, forKey: .removed) ?? []
        kept = try c.decodeIfPresent([PathReason].self, forKey: .kept) ?? []
        // A commit claimed without its commit is not a commit.
        if outcome == .ok, c.contains(.commit) || c.contains(.summary), commit?.isEmpty != false { outcome = .unknown }
    }
    public init(outcome: Outcome, reason: String? = nil, detail: String? = nil, output: String? = nil,
                outputTruncated: Bool = false, warning: String? = nil, commit: String? = nil, summary: String? = nil,
                filesChanged: Int? = nil, changed: Int? = nil, skipped: [PathReason] = [], restored: [String] = [],
                removed: [String] = [], kept: [PathReason] = []) {
        self.outcome = outcome; self.reason = reason; self.detail = detail; self.output = output
        self.outputTruncated = outputTruncated; self.warning = warning; self.commit = commit; self.summary = summary
        self.filesChanged = filesChanged; self.changed = changed; self.skipped = skipped; self.restored = restored
        self.removed = removed; self.kept = kept
    }
}

/// The runtime's limits for Git writes in a task's workspace (GP1).
public enum GitWriteLimits {
    /// Paths per `session.git.stage`/`discard` request.
    public static let pathsPerRequest = 2000
    /// A request frame is 64 KiB; the paths may use this much of it (the rest is
    /// the method, the IDs and JSON punctuation).
    public static let pathBytesPerRequest = 60_000
    /// A commit message, in UTF-8 bytes.
    public static let messageBytes = 32 * 1024
    /// The runtime stops a stage or discard after 60 s and a commit after 300 s,
    /// then may take up to about 7 s more to end the process group (SIGINT, then
    /// SIGTERM after 5 s, SIGKILL after 2 s). The app waits a little longer, so a
    /// reply that is on its way is never reported as lost.
    public static let stageTimeout: TimeInterval = 75
    public static let commitTimeout: TimeInterval = 330

    /// Splits file IDs into requests the runtime accepts: at most
    /// `pathsPerRequest` each and, encoded as a JSON array of strings (Foundation
    /// escapes `/` as `\/`), at most `pathBytesPerRequest` bytes of paths each.
    /// Order is kept and duplicates removed.
    public static func batches(_ ids: [String], limit: Int = pathsPerRequest,
                               bytes budget: Int = pathBytesPerRequest) -> [[String]] {
        var seen = Set<String>()
        var result: [[String]] = []
        var current: [String] = []
        var used = 0
        for id in ids where seen.insert(id).inserted {
            // Quotes and the comma, plus one byte per escaped slash.
            let cost = id.utf8.count + 3 + id.utf8.reduce(0) { $0 + ($1 == UInt8(ascii: "/") ? 1 : 0) }
            if !current.isEmpty, current.count >= limit || used + cost > budget {
                result.append(current); current = []; used = 0
            }
            current.append(id); used += cost
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// True when a commit message is non-blank and fits the runtime's limit.
    public static func messageAccepted(_ message: String) -> Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.utf8.count <= messageBytes
    }
}

/// Stage, discard and commit in a task's workspace (GP1); `RuntimeClient` is the real
/// one, tests use fakes.
public protocol WorkspaceGitWriting: Sendable {
    func stage(sessionID: String, fileIDs: [String], unstage: Bool) async throws -> GitWriteResult
    func discard(sessionID: String, fileIDs: [String]) async throws -> GitWriteResult
    func commit(sessionID: String, message: String, skipHooks: Bool) async throws -> GitWriteResult
}

/// What Changes' commit controls (GP2) offer for a task's listed files.
public enum CommitPlan {
    /// Every unstaged or untracked file (unmerged ones excluded), for Stage All.
    public static func stageAllIDs(_ changes: WorkspaceChanges) -> [String] {
        changes.sections.filter { $0.kind == .unstaged || $0.kind == .untracked }.flatMap { $0.files.map(\.id) }
    }
    /// Something is staged, so Commit can run.
    public static func hasStaged(_ changes: WorkspaceChanges) -> Bool {
        changes.sections.contains { $0.kind == .staged }
    }
    /// The working tree has files to stage, discard or commit (`git status` lists any).
    public static func hasUncommitted(_ changes: WorkspaceChanges) -> Bool {
        changes.hasStatusDetail && !changes.workingTreeClean
    }
    /// Discarding this file deletes it: untracked, or only added in the index.
    public static func discardDeletes(_ file: ChangedFile) -> Bool {
        file.status == "?" || file.indexStatus == "A"
    }
    /// Staging or unstaging, and discarding, a file of this list. Unmerged paths and
    /// the branch's commits offer neither.
    public enum RowAction: Equatable, Sendable { case stage, unstage }
    public static func rowAction(_ kind: WorkspaceChanges.Section.Kind) -> RowAction? {
        switch kind {
        case .unstaged, .untracked: .stage
        case .staged: .unstage
        case .changes, .unmerged, .committed: nil
        }
    }
    public static func canDiscard(_ kind: WorkspaceChanges.Section.Kind) -> Bool {
        kind == .staged || kind == .unstaged || kind == .untracked
    }
    /// The task's state keeps Git writes away: the agent owns the index while it works,
    /// and a task that is preparing or stopping has no settled workspace.
    public static func blockedByAgent(_ session: SessionRecord) -> Bool {
        session.isWorking || session.state == .preparing || session.state == .stopping
    }
}

extension CommitPlan {
    /// What the commit controls need from a task's Changes, from one pass over its
    /// `git status` lists (each `sections` read sorts every file again).
    public struct Summary: Equatable, Sendable {
        public let uncommitted: Bool
        public let staged: Bool
        public let unmerged: Bool
        /// Stage All's file IDs: every unstaged and untracked file.
        public let stageAllIDs: [String]
        public init(_ changes: WorkspaceChanges) {
            let sections = changes.sections
            uncommitted = changes.hasStatusDetail && sections.contains { $0.kind != .committed }
            staged = sections.contains { $0.kind == .staged }
            unmerged = sections.contains { $0.kind == .unmerged }
            stageAllIDs = sections.filter { $0.kind == .unstaged || $0.kind == .untracked }.flatMap { $0.files.map(\.id) }
        }
    }
}

/// A Git write running in a task's workspace when Noon is asked to quit.
public struct GitWriteInProgress: Equatable, Sendable {
    public let title: String
    public let committing: Bool
    public init(title: String, committing: Bool) { self.title = title; self.committing = committing }
}
