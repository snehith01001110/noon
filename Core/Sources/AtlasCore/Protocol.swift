import Foundation

public enum JSONValue: Codable, Sendable, Equatable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), bool(Bool), null
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode([String: JSONValue].self) { self = .object(value) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    public subscript(_ key: String) -> JSONValue { if case .object(let v) = self { return v[key] ?? .null }; return .null }
    public var string: String? { if case .string(let v) = self { return v }; return nil }
    public func decode<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: JSONEncoder().encode(self)) }
    public static func encode<T: Encodable>(_ value: T) throws -> JSONValue { try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value)) }
}

public struct RuntimeFailure: Error, LocalizedError, Sendable {
    public let message: String
    public let code: String?
    public init(_ message: String, code: String? = nil) { self.message = message; self.code = code }
    public var errorDescription: String? { message }
    /// A request over the 64 KiB frame, refused before it was sent.
    public static let requestTooLarge = "request_too_large"
}
struct RPCRequest: Encodable { let version = 1; let id: String; let method: String; let params: JSONValue }
struct RPCResponse: Decodable {
    struct Failure: Decodable { let code: String; let message: String }
    let version: Int; let id: String; let result: JSONValue?; let error: Failure?
    enum CodingKeys: String, CodingKey { case version, id, result, error }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(String.self, forKey: .id)
        // `"result": null` is a reply (`project.repository.operation` with none known);
        // only a missing result is empty.
        result = c.contains(.result) ? try c.decode(JSONValue.self, forKey: .result) : nil
        error = try c.decodeIfPresent(Failure.self, forKey: .error)
    }
}

/// Binary-safe newline framing. No UTF-8 conversion occurs until a whole frame exists.
/// Each append searches only the bytes it added (HL0 review: rescanning the whole
/// pending line per 8 KiB read made a multi-MiB reply quadratic, seconds on the
/// client's queue).
public struct LineFramer: Sendable {
    private var pending = Data()
    /// Bytes at the start of `pending` already known to hold no newline.
    private var scanned = 0
    public let limit: Int
    public init(limit: Int = 8 * 1024 * 1024) { self.limit = limit }
    public mutating func append(_ data: Data) throws -> [Data] {
        pending.append(data)
        var frames: [Data] = []
        while let length = Self.newline(in: pending, from: scanned) {
            guard length <= limit else { throw RuntimeFailure("Runtime response exceeds framing limit") }  // user-text: internal
            let start = pending.startIndex
            frames.append(Data(pending[start..<(start + length)]))
            pending.removeSubrange(start...(start + length))
            scanned = 0
        }
        scanned = pending.count
        guard pending.count <= limit else { throw RuntimeFailure("Runtime response exceeds framing limit") }  // user-text: internal
        return frames
    }
    /// The offset of the first newline at or after `offset`, if any.
    private static func newline(in data: Data, from offset: Int) -> Int? {
        guard offset < data.count else { return nil }
        return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Int? in
            guard let base = buffer.baseAddress else { return nil }
            guard let found = memchr(base + offset, 10, buffer.count - offset) else { return nil }
            return base.distance(to: UnsafeRawPointer(found))
        }
    }
}

public enum SessionState: String, Codable, Sendable {
    case preparing, running, stopping, stopped, exited, failed, interrupted
    public var isActive: Bool { self == .preparing || self == .running || self == .stopping }
    public var displayName: String {
        switch self {
        case .preparing: "Preparing workspace"
        case .running: "Terminal open"
        case .stopping: "Stopping"
        case .stopped: "Stopped"
        case .exited: "Process exited"
        case .failed: "Launch failed"
        case .interrupted: "Interrupted"
        }
    }
}
public struct ProjectRecord: Codable, Identifiable, Sendable {
    public let id: String; public let name: String; public let path: String
    public let requiresFolderConfirmation: Bool?
    public let folderPresent: Bool?
    public init(id: String, name: String, path: String, requiresFolderConfirmation: Bool? = nil, folderPresent: Bool? = nil) {
        self.id = id; self.name = name; self.path = path
        self.requiresFolderConfirmation = requiresFolderConfirmation; self.folderPresent = folderPresent
    }
    enum CodingKeys: String, CodingKey {
        case id, name, path
        case requiresFolderConfirmation = "requires_folder_confirmation", folderPresent = "folder_present"
    }
}
public struct DraftRecord: Codable, Identifiable, Sendable {
    public let id: String; public let projectID: String; public let title: String; public let provider: String; public let createdAt: Int64
    public let requestedScope: TaskScope?
    public let requestedContext: ArchitectureTaskContext?
    public init(id: String, projectID: String, title: String, provider: String, createdAt: Int64, requestedScope: TaskScope? = nil,
                requestedContext: ArchitectureTaskContext? = nil) {
        self.id = id; self.projectID = projectID; self.title = title; self.provider = provider; self.createdAt = createdAt; self.requestedScope = requestedScope
        self.requestedContext = requestedContext
    }
    enum CodingKeys: String, CodingKey { case id, title, provider; case projectID = "project_id", createdAt = "created_at", requestedScope = "requested_scope", requestedContext = "requested_context" }
}
public struct SessionRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String; public let projectID: String; public let title: String; public let provider: String
    public let program: String; public let args: [String]; public let workspace: String; public let branch: String
    public let state: SessionState; public let createdAt: Int64; public let exitCode: UInt32?; public let error: String?; public let attention: Bool
    public let baseCommit: String?; public let draftID: String?
    public let integration: String?; public let agentState: String?
    public let archived: Bool?
    public let requestedScope: TaskScope?
    public let requestedContext: ArchitectureTaskContext?
    public let effectivePrompt: String?
    /// How many times its agent was resumed after it ended (`session.resume`); nil before.
    public var resumes: Int? = nil
    /// The snapshot carries the first 4 KiB of longer instructions, without the
    /// effective prompt that repeats them (RG2); the agent received them whole.
    public var instructionsTruncated: Bool? = nil
    /// XP6: the task this record is a copy for (its own copy of another project).
    public var copyOf: String? = nil
    /// PL6: the title the agent gave its conversation (cleaned by the runtime), and
    /// where it was read (`terminal`). Nil until it gives one, and from older runtimes.
    public var agentTitle: String? = nil
    public var agentTitleSource: String? = nil
    /// PL7: the user's own name for the task (Rename Task…), and when it last ended
    /// (Unix ms; nil while it runs and for tasks that ended before PL7).
    public var userTitle: String? = nil
    public var endedAt: Int64? = nil
    /// PL12: where its branch is pushed (`session.branch.push`).
    public struct PushTarget: Codable, Equatable, Sendable { public let remote: String; public let branch: String }
    public var pushTarget: PushTarget? = nil
    /// The model and effort its agent last switched to in its own terminal, and when
    /// (Unix ms on the task's computer); nil until it does, and from older runtimes.
    public var agentModel: String? = nil
    public var agentEffort: String? = nil
    public var agentChoiceAt: Int64? = nil
    /// AT1: the files it was given when it started; nil for none, and from older runtimes.
    public var attachments: [TaskAttachment]? = nil
    public var isArchived: Bool { archived == true }
    /// PL7: the name the task goes by everywhere (its row, the map's card, the
    /// Attention list, notifications): the user's name for it, else its agent's
    /// title, else the first line of its instructions.
    public var headline: String { TaskTitle.resolve(user: userTitle, agent: agentTitle, instructions: title) }
    /// The first line of its instructions, whatever it is called.
    public var instructionsHeadline: String { TaskInstructions.headline(title) }
    public var statusLabel: String {
        guard state == .running else { return state.displayName }
        let observedProvider = integration == "codex_hooks" ? "Codex" : "Claude"
        switch agentState {
        // AG-R4b: short and true whatever the reason (see `statusHelp`).
        case "connecting": return "Waiting for \(observedProvider)"
        case "ready": return "\(observedProvider) ready"
        case "working": return "Working"
        case "background": return "Running in background"
        case "approval": return "Needs approval"
        case "input": return "Needs input"
        case "review": return "Response finished"
        case "error": return "Agent error"
        default: return state.displayName
        }
    }
    /// AG-R4b: what a state can't say in a few words, for tooltips and VoiceOver:
    /// why Noon hasn't heard from the agent yet (nil for the other states).
    public var statusHelp: String? {
        guard state == .running, agentState == "connecting" else { return nil }
        let provider = integration == "codex_hooks" ? "Codex" : "Claude"
        return integration == "codex_hooks"
            ? "Noon isn’t hearing from Codex. Check its terminal: it may be asking you to trust the folder or its hooks."
            : "Noon isn’t hearing from \(provider). Check its terminal: it may be asking whether you trust the folder."
    }
    enum CodingKeys: String, CodingKey { case id, title, provider, program, args, workspace, branch, state, error, attention, integration, archived, attachments; case projectID = "project_id", createdAt = "created_at", exitCode = "exit_code", baseCommit = "base_commit", draftID = "draft_id", agentState = "agent_state", requestedScope = "requested_scope", requestedContext = "requested_context", effectivePrompt = "effective_prompt", resumes, instructionsTruncated = "instructions_truncated", copyOf = "copy_of", agentTitle = "agent_title", agentTitleSource = "agent_title_source", userTitle = "user_title", endedAt = "ended_at", pushTarget = "push_target", agentModel = "agent_model", agentEffort = "agent_effort", agentChoiceAt = "agent_choice_at" }
}
extension SessionRecord {
    /// SK2b: what a task whose workspace waits its turn for the project's lock
    /// says; the lock may be another task's checkout, a merge or a cleanup.
    public static let waitingForWorkspaceTurn = "Waiting for another task, merge or cleanup to finish…"
    /// The same record with its attention cleared, so an acknowledgement shows at once,
    /// before the runtime's next snapshot confirms it.
    public func acknowledged() -> SessionRecord {
        SessionRecord(id: id, projectID: projectID, title: title, provider: provider, program: program, args: args,
                      workspace: workspace, branch: branch, state: state, createdAt: createdAt, exitCode: exitCode,
                      error: error, attention: false, baseCommit: baseCommit, draftID: draftID, integration: integration,
                      agentState: agentState, archived: archived, requestedScope: requestedScope,
                      requestedContext: requestedContext, effectivePrompt: effectivePrompt, resumes: resumes,
                      instructionsTruncated: instructionsTruncated, copyOf: copyOf, agentTitle: agentTitle, agentTitleSource: agentTitleSource,
                      userTitle: userTitle, endedAt: endedAt, pushTarget: pushTarget, agentModel: agentModel,
                      agentEffort: agentEffort, agentChoiceAt: agentChoiceAt, attachments: attachments)
    }
    /// An ended Claude Code or Codex task whose agent can start again in its workspace,
    /// continuing its conversation (`session.resume`).
    public var canResume: Bool {
        guard [.stopped, .exited, .interrupted].contains(state), !isArchived, baseCommit != nil, args.isEmpty else { return false }
        switch integration {
        case "claude_hooks": return provider == "Claude Code"
        case "codex_hooks", "codex_terminal": return provider == "Codex"
        default: return false
        }
    }
    /// The agent waits for an answer in its terminal (an approval or input), whether or
    /// not its attention was acknowledged.
    public var awaitsUser: Bool { state == .running && (agentState == "approval" || agentState == "input") }
    /// The agent is working on a turn, or its reply ended while commands it started
    /// still run (`background`: tests, a build, a dev server); observed agents only.
    public var isWorking: Bool { state == .running && (agentState == "working" || agentState == "background") }
    /// The agent looks busy (AM5): an observed agent working on a turn, or, with no
    /// provider state yet (a terminal task, or hooks that never reported, such as Codex
    /// hooks not trusted), one whose files changed recently (`liveTouch`: from AG-R3 the
    /// runtime's `busy`, a write while its terminal printed, both within 5 s; before, a
    /// write within `ArchitectureTouch.liveWindow` on the map). An observed agent that
    /// finished its turn never glows from a late write.
    public func isBusy(liveTouch: Bool) -> Bool {
        isWorking || (state == .running && (agentState == nil || agentState == "connecting") && liveTouch)
    }
}

/// Acknowledgements the app sent that a snapshot may not show yet. A snapshot requested
/// before the runtime confirmed one still shows that task's attention as cleared; a
/// snapshot requested after it is authoritative (new attention shows again).
public struct AttentionAcknowledgements: Sendable {
    /// Per task, the first refresh that reflects its acknowledgement (`Int.max` while
    /// the request is in flight).
    private var floors: [String: Int] = [:]
    private var serial = 0
    public init() {}
    /// A refresh is about to request a snapshot; its serial goes to `apply`.
    public mutating func beginRefresh() -> Int { serial += 1; return serial }
    public mutating func sent(_ sessionID: String) { floors[sessionID] = .max }
    public mutating func confirmed(_ sessionID: String) { floors[sessionID] = serial + 1 }
    /// The runtime refused it: the next snapshot shows the attention again.
    public mutating func failed(_ sessionID: String) { floors[sessionID] = nil }
    public func isPending(_ sessionID: String) -> Bool { floors[sessionID] == .max }
    public var needsRefresh: Bool { !floors.isEmpty }
    /// A refresh's sessions, with attention its snapshot may predate cleared.
    public mutating func apply(_ sessions: [SessionRecord], serial: Int) -> [SessionRecord] {
        let result = sessions.map { session in
            session.attention && (floors[session.id].map { serial < $0 } ?? false) ? session.acknowledged() : session
        }
        let present = Set(sessions.map(\.id))
        floors = floors.filter { serial < $0.value && present.contains($0.key) }
        return result
    }
}
public struct ChangedFile: Decodable, Identifiable, Equatable, Sendable {
    public let id: String; public let path: String; public let status: String
    public let additions: Int?; public let deletions: Int?; public let binary: Bool
    /// `git diff <base> HEAD`, `git diff --cached` and `git diff` for this path; absent from
    /// runtimes that report only `status` (against the starting commit).
    public var headStatus: String? = nil; public var indexStatus: String? = nil; public var worktreeStatus: String? = nil
    enum CodingKeys: String, CodingKey {
        case id, path, status, additions, deletions, binary
        case headStatus = "head_status", indexStatus = "index_status", worktreeStatus = "worktree_status"
    }
    /// The two letters `git status --short` prints: the index, then the working tree.
    public var shortStatus: String {
        switch status {
        case "U": "UU"
        case "?": "??"
        default: (indexStatus ?? " ") + (worktreeStatus ?? " ")
        }
    }
    public var statusLabel: String {
        switch status {
        case "?": "New file"
        case "A": "Added"
        case "D": "Deleted"
        case "T": "Type changed"
        case "U": "Conflict"
        default: "Modified"
        }
    }
}
public struct WorkspaceChanges: Decodable, Sendable {
    public let sessionID: String; public let baseCommit: String; public let headCommit: String
    public let files: [ChangedFile]; public let observedAt: Int64
    /// The branch checked out in the project (`refs/heads/…`) and how the task's HEAD
    /// compares with it, as `git status` reports; absent from older runtimes, nil when the
    /// project is detached, on a remote ref, on the task's own branch, or shares no history.
    public var targetRef: String? = nil; public var targetCommit: String? = nil
    public var ahead: Int? = nil; public var behind: Int? = nil
    /// A file listed for a working-tree change uses a configured Git filter,
    /// which the runtime reads with filters off (RG5), and couldn't be checked:
    /// Git LFS files are compared with their pointers (LF1); absent from older runtimes.
    public var contentFilter: Bool? = nil
    /// OG8: the target's upstream as last fetched (the runtime fetches it while a pushed task waits); absent from
    /// older runtimes, nil with no upstream, a local one or a gone one.
    public var targetUpstream: TargetUpstream? = nil
    enum CodingKeys: String, CodingKey {
        case files, ahead, behind
        case sessionID = "session_id", baseCommit = "base_commit", headCommit = "head_commit", observedAt = "observed_at"
        case targetRef = "target_ref", targetCommit = "target_commit", contentFilter = "content_filter"
        case targetUpstream = "target_upstream"
    }
    /// OG8: the remote-tracking branch the target follows ("origin/main"), how many
    /// commits the target lacks of it, whether the task's HEAD is in it, and whether
    /// work of the task's own is (a commit its branch made that the target lacks; a
    /// task that only caught up with the upstream made none).
    public struct TargetUpstream: Decodable, Equatable, Sendable {
        public let ref: String; public let name: String; public let commit: String
        public let targetBehind: Int; public let containsHead: Bool; public let containsOwn: Bool?
        enum CodingKeys: String, CodingKey {
            case ref, name, commit
            case targetBehind = "target_behind", containsHead = "contains_head", containsOwn = "contains_own"
        }
        public init(ref: String, name: String, commit: String, targetBehind: Int, containsHead: Bool, containsOwn: Bool) {
            self.ref = ref; self.name = name; self.commit = commit; self.targetBehind = targetBehind
            self.containsHead = containsHead; self.containsOwn = containsOwn
        }
    }
    /// OG8: the task's own commits are in the target's upstream but not in the target
    /// (merged on GitHub, `main` not pulled since): ahead of the target, its HEAD in the
    /// upstream and work of its own there.
    public var mergedUpstream: TargetUpstream? {
        guard let upstream = targetUpstream, upstream.containsHead, upstream.containsOwn == true, (ahead ?? 0) > 0,
              headCommit != baseCommit else { return nil }
        return upstream
    }
    /// "Merged into origin/main. main is 21 commits behind it; pull main to bring it in."
    public var mergedUpstreamNote: String? {
        guard let upstream = mergedUpstream else { return nil }
        let target = targetName ?? "The project’s branch"
        let n = upstream.targetBehind
        return "Merged into \(upstream.name). \(target) is \(n) commit\(n == 1 ? "" : "s") behind it; pull \(targetName ?? "it") to bring it in."
    }
    /// What Changes says when a listed file uses a Git filter.
    public var filterNote: String? {
        contentFilter == true
            ? "This repository uses a Git filter such as Git LFS, so some files may show as changed when they aren’t."
            : nil
    }
    /// The same files and commits, whenever observed. Any head change differs, so
    /// keeping the older observation can't hide a moved source from a merge check.
    public func sameContent(as other: WorkspaceChanges) -> Bool {
        sessionID == other.sessionID && baseCommit == other.baseCommit && headCommit == other.headCommit && files == other.files
            && targetRef == other.targetRef && targetCommit == other.targetCommit && ahead == other.ahead && behind == other.behind
            && contentFilter == other.contentFilter && targetUpstream == other.targetUpstream
    }

    // MARK: As `git status` says it

    public var targetName: String? { targetRef.map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : $0 } }
    /// `git status`'s second line, in its words, or nil without a branch to compare with.
    public var branchStatus: String? {
        guard let target = targetName, let ahead, let behind else { return nil }
        let commits = { (n: Int) in "\(n) commit\(n == 1 ? "" : "s")" }
        switch (ahead, behind) {
        case (0, 0): return "Your branch is up to date with '\(target)'."
        case (_, 0): return "Your branch is ahead of '\(target)' by \(commits(ahead))."
        case (0, _): return "Your branch is behind '\(target)' by \(commits(behind)), and can be fast-forwarded."
        default: return "Your branch and '\(target)' have diverged, and have \(ahead) and \(behind) different commits each, respectively."
        }
    }
    /// Whether the runtime reported where each change stands (index, working tree, commits).
    public var hasStatusDetail: Bool { files.contains { $0.headStatus != nil || $0.indexStatus != nil || $0.worktreeStatus != nil } || ahead != nil }
    /// True when `git status` would print "nothing to commit, working tree clean".
    public var workingTreeClean: Bool {
        !files.contains { $0.indexStatus != nil || $0.worktreeStatus != nil || $0.status == "?" || $0.status == "U" }
    }
    /// Distinct files in `sections`: what the Changes tab counts.
    public var listedCount: Int { Set(sections.flatMap { $0.files.map(\.id) }).count }
    public struct Section: Equatable, Sendable {
        /// `git status`'s own heading, or "Ahead of '<target>'" for the branch's commits.
        public let title: String
        public let files: [ChangedFile]
        /// Which column's letter to show: `shortStatus` for the working tree, `headStatus` for commits.
        public let committed: Bool
        /// Which `git status` list this is, for the actions its files offer (GP2).
        public var kind: Kind = .changes
        public enum Kind: Sendable { case changes, unmerged, staged, unstaged, untracked, committed }
    }
    /// The file list in `git status` order, then what the branch's commits changed. Without
    /// status detail (an older runtime), one section with every change since the task began.
    public var sections: [Section] {
        guard hasStatusDetail else {
            return files.isEmpty ? [] : [Section(title: "Changes", files: files, committed: false)]
        }
        var result: [Section] = []
        let unmerged = files.filter { $0.status == "U" }
        let staged = files.filter { $0.status != "U" && $0.indexStatus != nil }
        let unstaged = files.filter { $0.status != "U" && $0.status != "?" && $0.worktreeStatus != nil }
        let untracked = files.filter { $0.status == "?" }
        // The runtime lists commits against the merge base with the target, so these are
        // what it lacks; with nothing ahead there's nothing to list.
        let committed = ahead == 0 ? [] : files.filter { $0.headStatus != nil }
        if !unmerged.isEmpty { result.append(Section(title: "Unmerged paths", files: unmerged, committed: false, kind: .unmerged)) }
        if !staged.isEmpty { result.append(Section(title: "Changes to be committed", files: staged, committed: false, kind: .staged)) }
        if !unstaged.isEmpty { result.append(Section(title: "Changes not staged for commit", files: unstaged, committed: false, kind: .unstaged)) }
        if !untracked.isEmpty { result.append(Section(title: "Untracked files", files: untracked, committed: false, kind: .untracked)) }
        // git status's own words: "Your branch is ahead of 'main' by …".
        if !committed.isEmpty {
            result.append(Section(title: targetName.map { "Ahead of '\($0)'" } ?? "Committed", files: committed, committed: true, kind: .committed))
        }
        return result
    }
}
public struct FileDiff: Decodable, Sendable {
    public let sessionID: String; public let fileID: String; public let path: String
    public let patch: String; public let binary: Bool; public let truncated: Bool; public let observedAt: Int64
    /// PL8: syntax spans on the patch (byte offsets into it), asked with `highlight`.
    public var highlights: [HighlightSpan]? = nil
    enum CodingKeys: String, CodingKey { case path, patch, binary, truncated, highlights; case sessionID = "session_id", fileID = "file_id", observedAt = "observed_at" }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID); fileID = try c.decode(String.self, forKey: .fileID)
        path = try c.decode(String.self, forKey: .path); patch = try c.decode(String.self, forKey: .patch)
        binary = try c.decode(Bool.self, forKey: .binary); truncated = try c.decode(Bool.self, forKey: .truncated)
        observedAt = try c.decode(Int64.self, forKey: .observedAt)
        highlights = (try? c.decodeIfPresent(HighlightSpans.self, forKey: .highlights))?.spans
    }
    public func sameContent(as other: FileDiff) -> Bool {
        sessionID == other.sessionID && fileID == other.fileID && path == other.path && patch == other.patch
            && binary == other.binary && truncated == other.truncated
    }
}
/// Read-only `session.integration.preflight` answer, bound to the commits it reports.
/// Advisory only: it is never authority for a later merge.
public struct IntegrationPreflight: Decodable, Sendable {
    public enum Outcome: String, Decodable, Sendable {
        case clean, conflicts, stale, unavailable
        case upToDate = "up_to_date", noCommits = "no_commits"
    }
    public enum Checkout: String, Decodable, Sendable {
        case none, projectRoot = "project_root", linkedWorktree = "linked_worktree", atlasWorkspace = "atlas_workspace"
    }
    public struct Conflict: Decodable, Identifiable, Sendable {
        public let id: String; public let path: String; public let kinds: [String]
    }
    public let sessionID: String; public let sourceRef: String; public let sourceCommit: String?
    public let baseCommit: String; public let targetRef: String?; public let targetCommit: String?
    public let targetCheckout: Checkout; public let targetWorktree: String?; public let mergeBase: String?
    /// Advisory, for clean checks: the target worktree has uncommitted tracked changes, so a
    /// merge would be refused. Absent from older runtimes; `nil` when it cannot be known.
    public let targetWorktreeDirty: Bool?
    /// With `untracked_in_target`: paths the merge would write over files Git doesn't
    /// track in the target worktree (ignored files such as `.env`), at most 20.
    public let targetUntracked: [String]?
    public let workspaceOnSessionBranch: Bool; public let excludedUncommitted: Int?
    public let result: Outcome; public let reason: String?
    public let conflicts: [Conflict]; public let conflictsTruncated: Bool; public let observedAt: Int64

    public var targetName: String? { targetRef.map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : $0 } }
    public var summary: String {
        let target = targetName ?? "the target"
        switch result {
        case .clean: return "Merges into \(target) with no text conflicts"
        case .conflicts: return "\(conflicts.count)\(conflictsTruncated ? "+" : "") conflicting \(conflicts.count == 1 && !conflictsTruncated ? "file" : "files") with \(target)"
        case .upToDate: return "\(target) already contains these commits"
        case .noCommits: return "No commits to merge yet"
        case .stale: return "A branch moved during the check. Check again."
        case .unavailable: return reasonText
        }
    }
    public var reasonText: String {
        switch reason {
        case "target_detached": "No branch is checked out in the project"
        case "target_not_local_branch": "The project is on \(targetRef ?? "a ref"), not a local branch"
        case "target_missing": "Branch \(targetName ?? "") doesn’t exist"
        case "target_unborn": "The target branch has no commits"
        case "target_is_session_branch": "The target is this task’s own branch"
        case "source_missing": "This task’s branch is missing"
        case "no_merge_base": "This task’s branch and the target share no history"
        case "merge_driver_configured": "The repository uses a custom merge driver, which Noon doesn’t run"
        case "filtered_content": "Changed files use a Git filter (such as Git LFS), so the check isn’t reliable"
        case "untracked_in_target":
            "The merge would replace \(targetUntracked?.first ?? "a file") in \(targetWorktree ?? "your checkout"), which Git doesn’t track. Move it aside, then check again"
        default: "Merge check unavailable"
        }
    }
    /// True when a newer workspace review shows the session branch at another commit than this
    /// check used, so the displayed result no longer describes the session's work.
    public func sourceMoved(workspaceHead: String?, observedAt: Int64?) -> Bool {
        guard workspaceOnSessionBranch, let sourceCommit, let workspaceHead, let observedAt,
              observedAt > self.observedAt else { return false }
        return workspaceHead != sourceCommit
    }
    /// A clean check of a checked-out local branch is the only state a merge can start
    /// from; the runtime re-checks the exact commits before writing anything.
    public var canMerge: Bool {
        result == .clean && sourceCommit != nil && targetCommit != nil && targetRef != nil
            && (targetCheckout == .projectRoot || targetCheckout == .linkedWorktree) && targetWorktreeDirty != true
    }
    /// Notes that change what a merge would include, shown alongside any result.
    public var notes: [String] {
        var notes: [String] = []
        if let excluded = excludedUncommitted, excluded > 0 {
            notes.append("\(excluded) uncommitted \(excluded == 1 ? "file isn’t" : "files aren’t") included; only commits merge.")
        } else if excludedUncommitted == nil {
            notes.append(reason == "source_missing"
                ? "Uncommitted files couldn’t be counted: the task’s branch has no commit."
                : "Uncommitted files couldn’t be counted.")
        }
        if !workspaceOnSessionBranch { notes.append("The workspace switched away from its task branch; its other commits aren’t included.") }
        if targetCheckout == .atlasWorkspace { notes.append("The target branch is checked out in another agent’s workspace.") }
        if targetWorktreeDirty == true {
            notes.append("\(targetWorktree ?? "The target checkout") has uncommitted changes. Commit or stash them, then check again.")
        }
        return notes
    }
    enum CodingKeys: String, CodingKey {
        case result, reason, conflicts
        case sessionID = "session_id", sourceRef = "source_ref", sourceCommit = "source_commit", baseCommit = "base_commit"
        case targetRef = "target_ref", targetCommit = "target_commit", targetCheckout = "target_checkout", targetWorktree = "target_worktree", mergeBase = "merge_base"
        case targetWorktreeDirty = "target_worktree_dirty", targetUntracked = "target_untracked"
        case workspaceOnSessionBranch = "workspace_on_session_branch", excludedUncommitted = "excluded_uncommitted"
        case conflictsTruncated = "conflicts_truncated", observedAt = "observed_at"
    }
}
public struct RuntimeSnapshot: Decodable, Sendable {
    public let projects: [ProjectRecord]; public let drafts: [DraftRecord]; public let sessions: [SessionRecord]
    /// Recent merge attempts without their output; absent before G13-B runtimes.
    public let integrations: [IntegrationAttempt]
    /// Every (session, target) with a completed merge, beyond the recent attempts; `nil` from
    /// runtimes before this field, which then derive labels from `integrations` alone.
    public let integrated: [IntegratedTarget]?
    /// AG-R2: each task's newest touched file, kept by the runtime beside the activity
    /// journal, so a task whose records the journal (or the app's 512) no longer holds
    /// still stands where it last worked. `nil` from runtimes before it.
    public private(set) var lastTouches: [String: SessionLastTouch]?
    /// AG-R3: running tasks with no provider state (a terminal provider, or hooks not
    /// reporting yet) that wrote in their workspace while their terminal printed, both
    /// within the last 5 s. `nil` from runtimes before it.
    public let busy: [String]?
    /// SK2b: tasks whose workspace waits its turn for the project's lock (behind
    /// other tasks' checkouts, a merge or a cleanup). `nil` from runtimes before it.
    public let queued: [String]?
    /// N10: each task's work in another checkout of its repository (counts and the
    /// newest time, no paths). `nil` from runtimes before it.
    public let outside: [String: SessionOutside]?
    /// SP6: the runtime has read the login shell's environment (or given up on it);
    /// a `tools.check` made before is asked again. `nil` from runtimes before it.
    public let loginEnvironmentReady: Bool?
    /// PL1: what each starting task is doing (`checkout`, `copies`, `agent`). `nil`
    /// from runtimes before it.
    public let starting: [String: String]?
    /// PL3: starting tasks whose setup failed and waits for an answer. `nil` from
    /// runtimes before it.
    public let setup: [String: TaskSetupFailure]?
    /// PL22: each running task's commands in sessions of their own, which Stop also
    /// ends; and what a Stop couldn't end ("name (pid)"). `nil` from runtimes before it.
    public let commands: [String: Int]?
    public let leftAfterStop: [String: [String]]?
    /// PA5: tasks waiting for another to be merged. `nil` from runtimes before it.
    public let waiting: [WaitingTask]?
    /// MG10: which tasks' agents messaged each other, the newest first. `nil` from
    /// runtimes before it.
    public let messages: [AgentMessages]?
    /// MG11: its computer has more work than it can do; `nil` while it hasn't.
    public let machineLoad: MachineLoad?
    public struct IntegratedTarget: Decodable, Sendable, Equatable {
        public let sessionID: String; public let targetRef: String
        public init(sessionID: String, targetRef: String) { self.sessionID = sessionID; self.targetRef = targetRef }
        public var targetName: String { targetRef.hasPrefix("refs/heads/") ? String(targetRef.dropFirst(11)) : targetRef }
        enum CodingKeys: String, CodingKey { case sessionID = "session_id", targetRef = "target_ref" }
    }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decode([ProjectRecord].self, forKey: .projects)
        drafts = try container.decode([DraftRecord].self, forKey: .drafts)
        sessions = try container.decode([SessionRecord].self, forKey: .sessions)
        integrations = try container.decodeIfPresent([IntegrationAttempt].self, forKey: .integrations) ?? []
        integrated = try container.decodeIfPresent([IntegratedTarget].self, forKey: .integrated)
        // Entry by entry: one bad touch costs only its agent's place, never the snapshot.
        lastTouches = try container.decodeIfPresent([String: Lenient<SessionLastTouch>].self, forKey: .lastTouches)?
            .compactMapValues(\.value)
        busy = try container.decodeIfPresent([Lenient<String>].self, forKey: .busy)?.compactMap(\.value)
        queued = try container.decodeIfPresent([Lenient<String>].self, forKey: .queued)?.compactMap(\.value)
        outside = try container.decodeIfPresent([String: Lenient<SessionOutside>].self, forKey: .outside)?
            .compactMapValues(\.value)
        loginEnvironmentReady = try? container.decodeIfPresent(Bool.self, forKey: .loginEnvironmentReady)
        starting = (try? container.decodeIfPresent([String: Lenient<String>].self, forKey: .starting))??
            .compactMapValues(\.value)
        setup = (try? container.decodeIfPresent([String: Lenient<TaskSetupFailure>].self, forKey: .setup))??
            .compactMapValues(\.value)
        commands = (try? container.decodeIfPresent([String: Int].self, forKey: .commands)) ?? nil
        leftAfterStop = (try? container.decodeIfPresent([String: [String]].self, forKey: .leftAfterStop)) ?? nil
        waiting = try container.decodeIfPresent([Lenient<WaitingTask>].self, forKey: .waiting)?.compactMap(\.value)
        messages = (try? container.decodeIfPresent([Lenient<AgentMessages>].self, forKey: .messages))??.compactMap(\.value)
        machineLoad = try? container.decodeIfPresent(MachineLoad.self, forKey: .machineLoad)
    }
    public func replacingLastTouches(with touches: [String: SessionLastTouch]?) -> RuntimeSnapshot {
        var updated = self
        updated.lastTouches = touches
        return updated
    }
    enum CodingKeys: String, CodingKey {
        case projects, drafts, sessions, integrations, integrated, busy, queued, outside, starting, setup, commands, waiting, messages
        case machineLoad = "machine_load"
        case leftAfterStop = "left_after_stop"
        case lastTouches = "last_touches", loginEnvironmentReady = "login_environment_ready"
    }
}

/// A value decoded where it can be, nil where it can't.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// N10: a task's reads, searches and edits in another checkout of its repository, and
/// the newest one's time (Unix ms). The map can't place them; the card says so.
public struct SessionOutside: Decodable, Equatable, Sendable {
    public let reads: Int; public let searches: Int; public let edits: Int; public let at: Int64
    /// XP4: the project and checkout of the newest record that named a file (optional).
    public let project: String?; public let checkout: String?
    public init(reads: Int, searches: Int, edits: Int, at: Int64, project: String? = nil, checkout: String? = nil) {
        self.reads = reads; self.searches = searches; self.edits = edits; self.at = at
        self.project = project; self.checkout = checkout
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reads = try c.decodeIfPresent(Int.self, forKey: .reads) ?? 0
        searches = try c.decodeIfPresent(Int.self, forKey: .searches) ?? 0
        edits = try c.decodeIfPresent(Int.self, forKey: .edits) ?? 0
        at = try c.decode(Int64.self, forKey: .at)
        project = try? c.decodeIfPresent(String.self, forKey: .project)
        checkout = try? c.decodeIfPresent(String.self, forKey: .checkout)
    }
    /// Recent enough to say: within `window` of `now` (both Unix ms).
    public func isRecent(now: Int64, window: Int64 = 10 * 60 * 1000) -> Bool { at > 0 && now - at <= window }
    /// "Working outside its workspace (3 edits, 1 min ago)"; `ago` names the time.
    public func sentence(ago: String) -> String {
        let parts = [(edits, "edit", "edits"), (reads, "read", "reads"), (searches, "search", "searches")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }
        return "Working outside its workspace (" + (parts + [ago]).joined(separator: ", ") + ")"
    }
    enum CodingKeys: String, CodingKey { case reads, searches, edits, at, project, checkout }
}

/// A task's newest read, search or edit of a file, as the runtime keeps it (AG-R2), by
/// the rule `ArchitectureOverlaySession.observedFiles` applies to the records.
public struct SessionLastTouch: Decodable, Equatable, Sendable {
    public let fileID: String; public let kind: String; public let at: Int64; public let seq: Int64
    /// XP4: a touch of a file in another imported project (`fileID` relative to that checkout).
    public let place: ActivityPlace?
    public init(fileID: String, kind: String, at: Int64, seq: Int64, place: ActivityPlace? = nil) {
        self.fileID = fileID; self.kind = kind; self.at = at; self.seq = seq; self.place = place
    }
    /// As the overlay's touch, in its place (XP5); nil for an unsafe file ID or an
    /// unknown kind.
    public var touch: ArchitectureTouch? {
        let kinds: [String: ArchitectureTouchKind] = ["read": .read, "search": .search, "edit": .edit]
        guard let kind = kinds[kind], let path = ArchitectureOverlaySession.path(fileID: fileID), seq > 0 else { return nil }
        return ArchitectureTouch(path: path, seq: seq, at: at, kind: kind, place: place.map(TouchPlace.init))
    }
    /// The snapshot's touches of the given tasks, as the overlay's.
    public static func touches(_ wire: [String: SessionLastTouch]?, of sessions: Set<String>) -> [String: ArchitectureTouch] {
        (wire ?? [:]).reduce(into: [:]) { result, entry in
            if sessions.contains(entry.key), let touch = entry.value.touch { result[entry.key] = touch }
        }
    }
    enum CodingKeys: String, CodingKey { case kind, at, seq, place; case fileID = "file_id" }
}

/// One journaled `session.integration.merge` attempt. Merges run on the runtime's merge
/// worker; the app polls `session.integration.status` until the state is final.
public struct IntegrationAttempt: Decodable, Identifiable, Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        case requested, merging, completed, failed, rejected, abandoned, unknown
        case needsAttention = "needs_attention"
        public var isPending: Bool { self == .requested || self == .merging }
    }
    public var id: String { requestID }
    public let requestID: String; public let sessionID: String; public let projectID: String
    public let targetRef: String; public let expectedSource: String; public let expectedTarget: String
    public let skipHooks: Bool; public let worktree: String?
    /// Unrecognized states decode as `.unknown`, which the app shows as "inspect in Git".
    public let state: State
    public let reason: String?; public let detail: String?
    public let resultCommit: String?; public let treeMatchesPreflight: Bool?
    public let output: String?; public let outputTruncated: Bool
    public let createdAt: Int64; public let updatedAt: Int64

    public var targetName: String { targetRef.hasPrefix("refs/heads/") ? String(targetRef.dropFirst(11)) : targetRef }
    public var summary: String {
        switch state {
        case .requested: "Waiting to merge into \(targetName)…"
        case .merging: skipHooks ? "Merging into \(targetName)…" : "Merging into \(targetName) (running hooks)…"
        case .completed: "Merged into \(targetName)\(resultCommit.map { " as \($0.prefix(10))" } ?? "")"
        case .failed: "Merge into \(targetName) stopped; \(targetName) is unchanged"
        case .rejected: "Not merged"
        case .abandoned: "Merge into \(targetName) didn’t start; nothing was merged"
        case .needsAttention: "Merge into \(targetName) needs your attention"
        case .unknown: "Merge outcome unknown; check \(targetName) in Git"
        }
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try c.decode(String.self, forKey: .requestID); sessionID = try c.decode(String.self, forKey: .sessionID)
        projectID = try c.decode(String.self, forKey: .projectID); targetRef = try c.decode(String.self, forKey: .targetRef)
        expectedSource = try c.decode(String.self, forKey: .expectedSource); expectedTarget = try c.decode(String.self, forKey: .expectedTarget)
        skipHooks = try c.decode(Bool.self, forKey: .skipHooks); worktree = try c.decodeIfPresent(String.self, forKey: .worktree)
        state = State(rawValue: try c.decode(String.self, forKey: .state)) ?? .unknown
        reason = try c.decodeIfPresent(String.self, forKey: .reason); detail = try c.decodeIfPresent(String.self, forKey: .detail)
        resultCommit = try c.decodeIfPresent(String.self, forKey: .resultCommit)
        treeMatchesPreflight = try c.decodeIfPresent(Bool.self, forKey: .treeMatchesPreflight)
        output = try c.decodeIfPresent(String.self, forKey: .output)
        outputTruncated = try c.decodeIfPresent(Bool.self, forKey: .outputTruncated) ?? false
        createdAt = try c.decode(Int64.self, forKey: .createdAt); updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
    }
    enum CodingKeys: String, CodingKey {
        case worktree, state, reason, detail, output
        case requestID = "request_id", sessionID = "session_id", projectID = "project_id", targetRef = "target_ref"
        case expectedSource = "expected_source", expectedTarget = "expected_target", skipHooks = "skip_hooks"
        case resultCommit = "result_commit", treeMatchesPreflight = "tree_matches_preflight"
        case outputTruncated = "output_truncated", createdAt = "created_at", updatedAt = "updated_at"
    }
}
public struct ProviderDescriptor: Decodable, Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String; public let program: String?; public let capabilities: [String]; public let structuredAttention: Bool; public let resume: Bool
    /// Why a found agent can't start a task (UI2): an interpreter that isn't
    /// available, or a version Atlas hasn't checked. Absent from older runtimes.
    public let problem: String?
    /// Model IDs from the installed Codex catalog. Absent from older runtimes.
    public let models: [String]?
    enum CodingKeys: String, CodingKey { case name, program, capabilities, resume, problem, models; case structuredAttention = "structured_attention" }
}
public struct OutputPage: Decodable, Sendable {
    public struct Chunk: Decodable, Sendable { public let seq: Int64; public let data: String }
    public let chunks: [Chunk]; public let firstAvailable: Int64?; public let retentionBytes: Int; public let truncated: Bool
    /// Whether later output is already stored. Older runtimes send at most 32
    /// chunks a page and no flag, so a full page means there may be more.
    public let more: Bool?
    /// A compact SSH preview can start inside its first chunk. An explicit
    /// history read still returns the full chunk at that sequence.
    public let omittedPrefixBytes: Int?
    /// True when the reply is a visual preview separate from the requested cursor.
    public let catchUpPreview: Bool?
    public var hasMore: Bool { more ?? (chunks.count >= 32) }
    enum CodingKeys: String, CodingKey {
        case chunks, truncated, more
        case firstAvailable = "first_available", retentionBytes = "retention_bytes", omittedPrefixBytes = "omitted_prefix_bytes"
        case catchUpPreview = "catch_up_preview"
    }
}

/// PL7: which title a task goes by.
public enum TaskTitle {
    public static func resolve(user: String?, agent: String?, instructions: String) -> String {
        for candidate in [user, agent] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return TaskInstructions.headline(instructions)
    }
}
