import AtlasCore
import Combine
import Foundation

/// Stage, unstage, discard and commit in a task's Changes (GP2). Each write is one
/// async request (a commit's hooks may run for minutes, on the runtime's own worker),
/// so the window stays responsive; one write per task at a time. After every write,
/// `onWrite` refreshes the task's Changes, and Merge follows through its preflight.
@MainActor final class WorkspaceCommitModel: ObservableObject {
    enum Activity: Equatable {
        case staging, unstaging, discarding, committing
        var label: String {
            switch self {
            case .staging: "Staging…"
            case .unstaging: "Unstaging…"
            case .discarding: "Discarding…"
            case .committing: GitWriteText.committing
            }
        }
    }
    /// The last write's outcome, shown under the commit controls until the next one.
    struct Banner: Equatable {
        enum Tone: Equatable { case success, notice, failure }
        let tone: Tone
        let headline: String
        /// A warning, or where a stopped hook framework keeps set-aside changes.
        var details: [String] = []
        /// Files left alone, one line each ("Kept Readme.md: …").
        var paths: [String] = []
        var output: String? = nil
        var outputTruncated = false
        var outputTitle = "Git output"
        /// Every line, in order.
        var lines: [String] { [headline] + details + paths }
    }

    /// The runtime offers `workspace_commit_v1`.
    @Published private(set) var available = false
    @Published private(set) var activities: [String: Activity] = [:]
    @Published private(set) var banners: [String: Banner] = [:]
    /// Each task's commit message draft, kept while switching tasks. Not published:
    /// the field keeps its own copy, so typing redraws only the field; `revisions`
    /// tells it when the model itself changed a draft (cleared after a commit).
    private(set) var messages: [String: String] = [:]
    @Published private(set) var revisions: [String: Int] = [:]
    @Published private(set) var skipHooks: [String: Bool] = [:]
    private var writer: (any WorkspaceGitWriting)?
    /// Replies from an earlier connection are dropped.
    private var connection = 0
    /// Called after every write (whatever its outcome) with the task's ID.
    var onWrite: ((String) -> Void)?

    init(writer: (any WorkspaceGitWriting)? = nil, available: Bool = false) {
        self.writer = writer; self.available = available && writer != nil
    }

    func connect(writer: any WorkspaceGitWriting, available: Bool) {
        connection += 1
        self.writer = available ? writer : nil
        self.available = available
        activities.removeAll()
    }
    func disconnect() {
        connection += 1
        writer = nil; available = false
        activities.removeAll()
    }
    /// Forgets tasks no longer listed.
    func reconcile(sessionIDs: Set<String>) {
        for key in Set(messages.keys).union(banners.keys).union(skipHooks.keys).union(revisions.keys) where !sessionIDs.contains(key) {
            messages[key] = nil; banners[key] = nil; skipHooks[key] = nil; revisions[key] = nil
        }
    }

    func activity(_ sessionID: String) -> Activity? { activities[sessionID] }
    func banner(_ sessionID: String) -> Banner? { banners[sessionID] }
    func message(_ sessionID: String) -> String { messages[sessionID] ?? "" }
    func revision(_ sessionID: String) -> Int { revisions[sessionID] ?? 0 }
    func setMessage(_ message: String, sessionID: String) {
        guard messages[sessionID, default: ""] != message else { return }
        messages[sessionID] = message.isEmpty ? nil : message
    }
    func skipsHooks(_ sessionID: String) -> Bool { skipHooks[sessionID] ?? false }
    func setSkipHooks(_ skip: Bool, sessionID: String) {
        guard skipsHooks(sessionID) != skip else { return }
        skipHooks[sessionID] = skip ? true : nil
    }
    func dismissBanner(_ sessionID: String) { banners[sessionID] = nil }

    /// Commit runs only with something staged, an accepted message, and no other write.
    func canCommit(sessionID: String, hasStaged: Bool, message: String) -> Bool {
        available && activities[sessionID] == nil && hasStaged && GitWriteLimits.messageAccepted(message)
    }
    /// The writes still running, by task: quitting interrupts them (`applicationShouldTerminate` asks first).
    var running: [(sessionID: String, activity: Activity)] {
        activities.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // MARK: Writes

    func stageAll(sessionID: String, changes: WorkspaceChanges) {
        stage(sessionID: sessionID, fileIDs: CommitPlan.stageAllIDs(changes), unstage: false)
    }
    func stageAll(sessionID: String, fileIDs: [String]) {
        stage(sessionID: sessionID, fileIDs: fileIDs, unstage: false)
    }

    /// Stages or unstages files, in requests of at most 2,000 paths.
    func stage(sessionID: String, fileIDs: [String], unstage: Bool) {
        let batches = GitWriteLimits.batches(fileIDs)
        guard let writer, available, activities[sessionID] == nil, !batches.isEmpty else { return }
        begin(unstage ? .unstaging : .staging, sessionID: sessionID) { [writer] in
            var changed = 0
            var skipped: [GitWriteResult.PathReason] = []
            for (index, batch) in batches.enumerated() {
                let result: GitWriteResult
                do { result = try await writer.stage(sessionID: sessionID, fileIDs: batch, unstage: unstage) }
                catch { return Self.failure(error, partial: index > 0) }
                guard result.succeeded else { return Self.failure(result) }
                changed += result.changed ?? 0
                skipped += result.skipped
            }
            // A clean stage needs no sentence: the lists move.
            guard !skipped.isEmpty else { return nil }
            return Banner(tone: .notice, headline: GitWriteText.staged(changed, unstage: unstage),
                          paths: GitWriteText.pathLines("Skipped", skipped))
        }
    }

    /// Restores tracked files and deletes untracked ones, once the user confirmed.
    func discard(sessionID: String, fileIDs: [String]) {
        let batches = GitWriteLimits.batches(fileIDs)
        guard let writer, available, activities[sessionID] == nil, !batches.isEmpty else { return }
        begin(.discarding, sessionID: sessionID) { [writer] in
            var restored = 0, removed = 0
            var kept: [GitWriteResult.PathReason] = []
            var output: String?
            var truncated = false
            for (index, batch) in batches.enumerated() {
                let result: GitWriteResult
                do { result = try await writer.discard(sessionID: sessionID, fileIDs: batch) }
                catch { return Self.failure(error, partial: index > 0) }
                guard result.succeeded else { return Self.failure(result) }
                restored += result.restored.count; removed += result.removed.count
                kept += result.kept
                if let more = result.output, !more.isEmpty { output = (output.map { $0 + "\n" } ?? "") + more; truncated = truncated || result.outputTruncated }
            }
            return Banner(tone: kept.isEmpty ? .success : .notice, headline: GitWriteText.discarded(restored: restored, removed: removed),
                          paths: GitWriteText.pathLines("Kept", kept), output: output, outputTruncated: truncated)
        }
    }

    /// Commits what is staged with this message (the task's draft); clears the draft
    /// on success.
    func commit(sessionID: String, message: String) {
        setMessage(message, sessionID: sessionID)
        guard let writer, available, activities[sessionID] == nil, GitWriteLimits.messageAccepted(message) else { return }
        let skip = skipsHooks(sessionID)
        begin(.committing, sessionID: sessionID) { [writer, weak self] in
            let result: GitWriteResult
            do { result = try await writer.commit(sessionID: sessionID, message: message, skipHooks: skip) }
            catch { return Self.failure(error, partial: false) }
            guard result.succeeded else { return Self.failure(result, outputTitle: "Hook output") }
            // Cleared only if unchanged: the field is disabled while committing.
            if let self, self.messages[sessionID] == message {
                self.messages[sessionID] = nil
                self.revisions[sessionID, default: 0] += 1
            }
            let warning = GitWriteText.warningText(result.warning)
            return Banner(tone: warning == nil ? .success : .notice, headline: GitWriteText.committed(result),
                          details: warning.map { [$0] } ?? [],
                          output: warning == nil ? nil : result.output, outputTruncated: result.outputTruncated,
                          outputTitle: "Hook output")
        }
    }

    private func begin(_ activity: Activity, sessionID: String, _ work: @escaping @MainActor () async -> Banner?) {
        activities[sessionID] = activity
        banners[sessionID] = nil
        let generation = connection
        Task { [weak self] in
            let banner = await work()
            guard let self, generation == self.connection else { return }
            self.activities[sessionID] = nil
            self.banners[sessionID] = banner
            self.onWrite?(sessionID)
        }
    }

    private static func failure(_ result: GitWriteResult, outputTitle: String = "Git output") -> Banner {
        Banner(tone: .failure, headline: GitWriteText.reasonText(reason: result.reason, detail: result.detail),
               details: GitWriteText.extraDetail(reason: result.reason, detail: result.detail).map { [$0] } ?? [],
               output: result.output?.isEmpty == false ? result.output : nil, outputTruncated: result.outputTruncated,
               outputTitle: outputTitle)
    }
    private static func failure(_ error: any Error, partial: Bool) -> Banner {
        let message = AtlasIssue(error.localizedDescription).message
        return Banner(tone: .failure, headline: message,
                      details: partial ? ["Some files were changed before this; Changes shows where they stand."] : [])
    }
}
