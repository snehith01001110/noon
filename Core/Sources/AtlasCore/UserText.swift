import Foundation

/// Explains common failures in plain language, keeping the original diagnostic
/// available as technical details (UI4).
public struct AtlasIssue: Sendable {
    public let detail: String
    public init(_ detail: String) { self.detail = detail }

    /// The connection to the task service is gone.
    public var isDisconnected: Bool {
        detail.contains("Runtime disconnected") || detail.contains("Runtime is disconnected") || detail.contains("runtime is not connected")
            || detail.contains("hasn’t responded for")
    }

    /// The project reached iso-code's worktree limit: freeing finished task
    /// workspaces in Workspace Cleanup lets the task start. Older runtimes sent
    /// iso-code's own "rate limit exceeded: N worktrees" text.
    public var needsWorkspaceCleanup: Bool {
        detail.contains("Too many task workspaces.")
            || (detail.contains("rate limit exceeded:") && detail.contains("worktrees"))
    }

    public var message: String {
        // The runtime's backstop for the composer's limit (RG2).
        if detail.contains("task instructions must be nonempty and at most") {
            return "Instructions can be up to 32 KB. Shorten them, or commit the details to a file in the project and refer to it."
        }
        if needsWorkspaceCleanup {
            return "This project has too many worktrees to start another task. Free finished task workspaces in Workspace Cleanup, or remove other Git worktrees of this project, then start the task again."
        }
        // The Git reader's deadline: changes, diffs, merge checks, cleanup and the map.
        if detail.contains("Git inspection timed out") {
            return "Reading the repository took too long. Try again; your files and tasks are unchanged."
        }
        // A request sent and still to be applied, in order; or a repeated poll.
        if detail.contains("the runtime will still apply it") || detail.contains("still waiting for the runtime") {
            return "Noon’s task service is busy. It will finish this when it catches up; your other tasks keep running."
        }
        // Turned away, never sent.
        if detail.contains("Too many pending runtime requests") {
            return "Noon’s task service is busy and didn’t accept this request. Wait a moment, then try again; your other tasks keep running."
        }
        if detail.contains("isn’t connected to its task service yet") {
            return "Noon is still connecting to its task service. Try again in a moment."
        }
        if detail.contains("hasn’t responded for") {
            return "Noon’s task service stopped responding, so Noon disconnected from it. Your files and task history are kept. Click Reconnect, then check your tasks before starting another."
        }
        if detail.contains("timed out"), detail.contains("Runtime request") {
            return "Noon’s task service took too long to respond. Your files and task history are kept. Check the task list before trying again; a workspace may already have been created."
        }
        if detail.contains("Runtime disconnected") || detail.contains("Runtime is disconnected")
            || detail.contains("runtime is not connected") {
            return "Noon lost its connection to the task service. Your files and task history are kept. Click Reconnect when you’re ready, then check existing tasks before starting another."
        }
        // Adding a folder; a broken task workspace says "not a git repository: <path>".
        if detail.contains("not a git repository (or any of the parent directories)") {
            return "That folder isn’t a Git repository. Add the folder to review version-control setup, or run “git init” there and commit once."
        }
        if detail.contains("needs an initial Git commit") {
            return "That repository has no commits yet. Add the folder to review its first-commit setup, or make the initial commit yourself."
        }
        // Any repository read (changes, diffs, merge checks, map evidence) past its local deadline.
        if detail.contains("Repository inspection"), detail.contains("timed out") {
            return "Reading the repository is taking longer than expected. Try again in a moment; your other tasks keep running."
        }
        if detail.contains("Repository directory is unavailable") {
            return "Noon can’t find the project folder. Restore it to its original location and try again. To work in a different repository, add it as a new project. If you removed its .git folder, add the folder again and Noon will set it up anew."
        }
        // A map publication that fails to decode or validate (P0.6): a newer or
        // damaged map, or a bug; the log has the detail.
        if detail.hasPrefix("Noon can’t read this project’s map (") {
            return "Noon can’t read the map its task service made. If this keeps happening, update Noon, or send its log (Help → Reveal Logs)."
        }
        if detail.contains("Repository identity changed") {
            return "The folder at this project’s location has been replaced. Restore the original folder to continue its tasks, or add the replacement at a different location as a new project."
        }
        return detail
    }
}

/// Names a person recognizes for the map's analyzers and their coverage.
public enum ArchitectureCoverageText {
    /// The runtime's table (`Runtime/src/architecture/names.rs`, generated into
    /// `ArchitectureAnalyzerNames.swift`; EN3d), or the id itself.
    public static func analyzer(_ adapter: String) -> String {
        analyzerNames[adapter] ?? adapter
    }

    public static func status(_ status: ArchitectureCoverageStatus) -> String {
        switch status {
        case .supported: "no gaps found"
        case .partial: "partial"
        case .unsupported: "not analyzed"
        case .excluded: "excluded"
        // EN2: a newer schema's, as written.
        default: status.spokenName
        }
    }
}

extension ArchitectureCoverageText {
    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }

    /// The active reading limits, reported by the runtime rather than hard-coded.
    public static func readingDetail(_ settings: ArchitectureSettings) -> String? {
        guard let limits = settings.readEverything ? settings.everythingLimits : settings.defaultLimits else { return nil }
        return "Automatically reads repository files, up to \(ArchitectureMapStatus.grouped(limits.maxFiles)) files and \(size(limits.maxBytes)) of text, with up to \(size(limits.maxFileBytes)) per file. Ignored files stay excluded." // plural-ok: limits
    }

    /// The last full map's cost (SM27): "Last map: 4.2 s, 80 MB of memory".
    public static func lastRun(_ cost: ArchitectureRunCost) -> String {
        let seconds = String(format: "%.1f", Double(cost.milliseconds) / 1000)
        return "Last full map: \(seconds) s, \(size(cost.peakMemoryBytes)) of memory"
    }

    /// A deployment or build context's kind, as the map's context menu names it.
    public static func contextKind(_ kind: ArchitectureContextKind) -> String {
        switch kind {
        case .compose: "Docker Compose"
        case .kubernetes: "Kubernetes"
        case .kustomize: "Kustomize"
        case .skaffold: "Skaffold"
        case .cargo: "Cargo workspace"
        case .swiftpm: "Swift package"
        case .xcode: "Xcode project"
        case .npm: "npm workspace"
        case .python: "Python workspace"
        case .go: "Go"
        case .dockerfile: "Dockerfile"
        case .traefik: "Traefik"
        case .cloudflare: "Cloudflare Workers"
        case .supabase: "Supabase project"
        default: kind.spokenName
        }
    }
}

/// A stopped task's workspace, as the recovery inspection reports it.
public enum WorkspaceInspectionText {
    public static func kind(_ kind: WorkspaceInspection.Kind) -> String {
        switch kind {
        case .preparing: "Still being prepared"
        case .retained: "Verified"
        case .materialized: "Needs reconciling"
        case .incomplete: "Incomplete"
        case .legacy: "From an older version of Noon"
        case .conflict: "Needs attention"
        case .unavailable: "Unavailable"
        }
    }
}

/// What Workspace Cleanup's check found, in plain words with a next step. The
/// runtime's own text stays available as technical details.
public enum WorkspaceCleanupText {
    /// A few words for a Workspace Cleanup row: why it is kept, or what is
    /// happening to it. Nil for a ready workspace (its row shows its size).
    public static func shortReason(_ state: WorkspaceCleanupItem.State) -> String? {
        switch state {
        case .ready: return nil
        case .checking: return "Checking…"
        case .running: return "Still running"
        case .cleaning: return "Cleaning up…"
        case .removed: return "Removed"
        case .resumable: return "Finishes an earlier cleanup"
        case .needsSetup: return "From an older version of Noon: needs a check"
        case .requested, .interrupted, .attention: return "An earlier cleanup was interrupted"
        case .failed: return "Couldn’t check"
        case .kept(let preview):
            switch preview.reason {
            case "unmerged_commits": return "Has unmerged commits"
            case "workspace_dirty": return "Has uncommitted changes"
            case "untracked_content": return "Has new files that aren’t committed"
            case "disposable_uncertain": return "An ignored folder needs a look"
            case "git_operation": return "A Git operation is in progress"
            case "operation_busy": return "A merge is still finishing"
            case "target_invalid": return "Couldn’t find its branch"
            case "cleanup_intent_present": return "An earlier cleanup didn’t finish"
            case "content_uncertain": return "A tracked file is missing or changed"
            case "lfs_checking": return "Still checking Git LFS files"
            case "lfs_content_missing": return "Git LFS content isn’t stored locally"
            default: return preview.kind == .unavailable ? "Couldn’t check" : "Noon can’t check it safely"
            }
        }
    }

    public static func explanation(_ preview: WorkspaceCleanupPreview) -> String {
        explanation(kind: preview.kind, reason: preview.reason, target: preview.targetRef)
    }

    public static func explanation(kind: WorkspaceCleanupPreview.Kind, reason: String, target: String) -> String {
        let branch = target.hasPrefix("refs/heads/") ? String(target.dropFirst(11)) : target
        // Atlas locks each workspace it keeps, and a forced removal skips Git's own check
        // for modified and untracked files, so only the safe sequence is suggested.
        let yourself = " Noon won’t delete it. If you no longer need it, keep anything you want from it, then run “git worktree unlock” and “git worktree remove” on its folder (shown above), never with --force; Git refuses if anything is modified or untracked."
        if kind == .ready {
            return "Ready to clean up: the workspace has nothing uncommitted and its work is merged into \(branch)."
        }
        switch reason {
        case "unmerged_commits":
            return "Kept: this workspace has commits that aren’t merged into \(branch). Merge its work first, or check against the branch you merged it into."
        case "workspace_dirty":
            return "Kept: this workspace has uncommitted changes, or new files Git doesn’t ignore. Commit and merge what you want to keep, delete or discard the rest, then check again. (Ignored files such as build output don’t stop cleanup.)"
        case "disposable_uncertain":
            return "Kept: an ignored folder in this workspace holds another Git repository, a mounted volume or too many files to remove safely. Move anything you need out of it, delete that folder yourself, then check again."
        case "untracked_content":
            return "Kept: this workspace has untracked or ignored folders: new files the agent didn’t commit, or build output such as dist or __pycache__ (empty folders count too). Commit and merge anything you want to keep, delete the rest, then check again."
        case "filesystem_uncertain":
            return "Kept: files in this workspace that Git doesn’t ignore include symbolic links or hard-linked files, which Noon can’t check for cleanup. (Links inside ignored folders such as node_modules or .build are fine.) If the project itself tracks symbolic links, Noon can’t clean up this workspace." + yourself
        case "content_uncertain":
            return "Kept: a tracked file is missing or its permissions changed. Restore it, or commit and merge the change, then check again."
        case "git_operation":
            return "Kept: a Git operation or lock is in progress in this repository. Let it finish, then check again."
        case "operation_busy":
            return "Kept: a merge in Noon is still finishing. Wait for it, then check again."
        case "target_invalid":
            return "Noon couldn’t find the branch to check against. Enter a local branch name, such as main."
        case "cleanup_intent_present":
            return "An earlier cleanup of this workspace didn’t finish, so Noon won’t start another. Its remaining files are kept."
        case "branch_uncertain":
            return "Kept: this task’s branch was changed into a link to another branch." + yourself
        case "content_filter":
            return "Kept: a tracked file uses a Git filter other than Git LFS, which Noon can’t check safely." + yourself
        case "lfs_checking":
            return "Kept for now: Noon is still checking this workspace’s large Git LFS files. Check again to continue where it stopped."
        case "lfs_content_missing":
            return "Kept: a Git LFS file in this workspace holds content that isn’t in this repository’s Git LFS storage, so deleting the workspace could lose it." + yourself
        case "baseline_conflict":
            return "Kept: this workspace’s history was rewritten after Noon created it." + yourself
        case "index_uncertain":
            return "Kept: this workspace uses Git features Noon can’t check for cleanup, such as submodules, tracked symbolic links, or skipped or conflicted files." + yourself
        case "nested_repository":
            return "Kept: this workspace contains another Git repository." + yourself
        case "retention_lock_uncertain":
            return "Kept: the lock Noon keeps on this workspace is missing or was changed." + yourself
        default:
            return "Noon couldn’t check this workspace. Check that its folder still exists and that “\(branch)” is a branch of this project (for example main or master). Technical details has the exact reason; its files are kept."
        }
    }
}

/// The file sentences of the Explorer (WB2), the document viewer and Changes' File mode (FV2).
public enum FilesText {
    public static let emptyFolder = "This folder is empty."
    public static let tooLargeText = "This file is larger than 2 MiB; the first 2 MiB are shown."
    public static let tooLargeImage = "This image is larger than 4 MiB, too large to show here."
    public static let other = "Not a regular file"
    public static let folder = "This is a folder."
    public static let lossy = "Some bytes aren’t valid UTF-8 and are shown as �."
    public static let notFound = "This file no longer exists. It may have been moved or deleted; refresh the list."
    public static let folderNotFound = "This folder no longer exists. Refresh the list."
    public static let noFile = "Choose a file to view it."
    public static let unavailable = "This copy of Noon’s task service can’t browse files. Reinstall Noon from the download."
    /// Changes' File mode (FV3).
    public static let highlightsTruncated = "The diff is larger than 256 KiB; only lines in its first 256 KiB are tinted."
    public static let deletedNoFile = "This file was deleted in the workspace, so there’s no file to show. Diff shows what was removed."
    public static let fileModeHelp = "Diff shows the change; File shows the whole file with added lines green and changed lines amber."
    /// The Explorer (WB2).
    public static let explorerNoSections = "Add a project to browse its files here."
    public static let explorerReadLimit = "Noon shows up to six open sections at once. Close another section to see this one."
    public static let explorerPreparing = "Setting up the workspace…"
    public static func explorerNoMatch(_ filter: String) -> String { "No loaded file matches “\(filter)”." }

    public static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    public static func binary(size bytes: Int64?) -> String {
        bytes.map { "Binary file · \(size($0))" } ?? "Binary file"
    }
    public static func symlink(target: String) -> String { "Link to \(target)" }
    public static func truncatedListing(_ count: Int) -> String {
        "Showing the first \(count) \(count == 1 ? "entry" : "entries")"
    }
    /// A `files.list`/`files.read` failure in plain words; other failures go through `AtlasIssue`.
    public static func error(_ detail: String) -> String {
        if detail.contains("File not found") { return notFound }
        if detail.contains("Folder not found") { return folderNotFound }
        return AtlasIssue(detail).message
    }
}

/// Editing and saving a document (ED1, `files.write`): why a save was refused, what
/// "Changed on disk" means, and the close and quit questions.
public enum FileWriteText {
    public static let saving = "Saving…"
    public static let checking = "Checking whether the save landed…"
    public static let busy = "This file is still being saved, or a Git change is running in this workspace. Save again in a moment."
    public static let tooLarge = "Noon saves files up to 2 MiB. Open it in another editor to save it."
    public static let unavailable = "This copy of Noon’s task service can’t save files. Reinstall Noon from the download."
    /// A save whose reply never came, and a read afterwards that doesn't show the text.
    public static let uncertain = "Noon couldn’t confirm the save: the file on disk doesn’t hold your text yet. Your text is kept here; Check Again, or save again."
    public static let finishTyping = "Finish typing (the input method is still composing), then save."
    // Changed on disk.
    public static let changedOnDiskTitle = "Changed on disk"
    /// A poll found another version while the buffer had unsaved text.
    public static let changedOnDisk = "The file changed on disk since Noon read it. Your text isn’t saved; Reload shows the file as it is now, or keep yours and save to choose."
    /// A save was refused because the file changed.
    public static let changedOnDiskSave = "Not saved: the file changed on disk since Noon read it. Reload shows the file as it is now; Overwrite replaces it with your text."
    public static let deletedOnDisk = "Not saved: the file was deleted or replaced on disk. Overwrite saves your text as the file again."
    public static let reloadTitle = "Discard your changes and reload?"
    public static let reloadDetail = "Your unsaved text is replaced by the file as it is on disk. This can’t be undone."
    // Read-only documents.
    public static let readOnlyTruncated = "Read-only: Noon edits files up to 2 MiB."
    public static let readOnlyLossy = "Read-only: some bytes aren’t valid UTF-8, and saving would change them."
    public static let detached = "This task or project was removed from Noon. Your unsaved text stays here until you close the tab; copy it to keep it."
    public static let deletedTab = "(deleted)"

    /// The sentence for a refused save.
    public static func refusal(_ reason: FileWriteResult.Reason?, detail: String?) -> String {
        switch reason {
        case .agentWorking: return "The agent is working; wait until it stops, or stop the task."
        case .merging: return "A merge or workspace operation is running in this project. Save again when it finishes."
        case .repositoryOperating: return "A pull or branch switch is updating this checkout. Save again when it finishes."
        case .workspaceUnavailable: return "This task’s workspace was never created or was cleaned up, so there’s nowhere to save."
        case .readOnly:
            let base = "Noon can’t save over this file"
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return "\(base): \(detail.hasSuffix(".") ? String(detail.dropLast()) : detail)."
            }
            return "\(base): it is a link, locked, read-only, has other hard links, or is larger than 2 MiB."
        case .inTheWay: return "A folder in this file’s path is missing, is a link, or isn’t a folder, so Noon didn’t save. Noon never creates folders."
        case .caseConflict: return "A name in this file’s path is stored on disk in another letter case or Unicode form, so Noon didn’t save, to avoid replacing another file."
        case .pathInvalid: return "This file’s name can’t be saved to."
        case .changedOnDisk: return changedOnDiskSave
        case .unknown, nil:
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return "Not saved: \(detail.hasSuffix(".") ? detail : detail + ".")"
            }
            return "The file wasn’t saved."
        }
    }

    /// Closing a tab with unsaved text.
    public static func closeTitle(_ name: String) -> String { "Save changes to “\(name)”?" }
    public static let closeDetail = "Your changes are lost if you don’t save them."
    public static func closeDetachedTitle(_ name: String) -> String { "Close “\(name)” and lose its unsaved text?" }
    /// Quitting with unsaved documents.
    public static func quitTitle(_ count: Int) -> String {
        count == 1 ? "Save changes to the open file before quitting?" : "Save changes to \(count) open files before quitting?"
    }
    public static let quitDetail = "Noon never saves edits by itself. Discard Changes quits and loses them."
    public static let quitSaveAll = "Save All"
    public static let quitDiscard = "Discard Changes"
    /// A 21st tab when every open file has unsaved changes.
    public static let tabLimit = "Noon keeps up to 20 files open, and every open file has unsaved changes. Save or close one, then open this file."
    /// Remove All Noon Data with unsaved documents (its quit doesn't ask).
    public static func eraseUnsaved(_ count: Int) -> String {
        "Save or discard your unsaved files first: \(count == 1 ? "1 open file has" : "\(count) open files have") unsaved changes."
    }
    /// Workspace Cleanup keeps a workspace holding files with unsaved changes in Noon.
    public static func cleanupUnsaved(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
        return "Kept: Noon has unsaved changes to \(shown) in this workspace. Save or close \(names.count == 1 ? "it" : "them") first, then check again."
    }
    /// A save that found another version taking the name while it saved: both kept.
    public static func keptOtherVersion(_ name: String?) -> String {
        "The file changed on disk while saving. Your text has the file’s name; the other version is kept beside it"
            + (name.map { " as \($0)" } ?? "") + ". Compare them and delete the one you don’t need."
    }
    /// The name of the kept other version in the runtime's message, if it names one.
    public static func keptVersionName(in message: String) -> String? {
        guard let start = message.range(of: ".noon-write-") else { return nil }
        let stops = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,;)\"'"))
        var end = start.upperBound
        while end < message.endIndex, message[end].unicodeScalars.allSatisfy({ !stops.contains($0) }) { end = message.index(after: end) }
        return String(message[start.lowerBound..<end])
    }
}

/// A map system's files in its inspector (WB3, `project.architecture.files`).
public enum EntityFilesText {
    public static let loading = "Listing files…"
    public static let empty = "No files."
    public static let mapChanged = "The map changed since these files were listed. Try again to list them from the start."
    /// A source group of a full map lists the files a system inside it owns too (WB0).
    public static let includesSystems = "Files in this folder, including those a system inside it owns."
    public static let unavailable = "This copy of Noon’s task service can’t list a system’s files. Reinstall Noon from the download."
    public static func limit(_ count: Int) -> String {
        "Showing the first \(count) files. Use the Explorer or Go to File (⌘P) for the rest." // plural-ok: a page
    }
    public static func shown(_ count: Int, of total: Int?) -> String {
        guard let total, total > count else { return "\(count) \(count == 1 ? "file" : "files")" }
        return "\(count) of \(Plural.count(total, "file"))"
    }
    public static func failed(_ detail: String) -> String { "Couldn’t list this system’s files. \(AtlasIssue(detail).message)" }
    /// A refused or failed page in plain words.
    public static func error(code: String?, detail: String) -> String {
        switch code {
        case "no_publication": "The map isn’t ready yet. Try again once it has loaded."
        case "unknown_entity": "This system is no longer on the map. Refresh the map."
        case "stale_publication", "invalid_cursor": mapChanged
        default: failed(detail)
        }
    }
    /// Try Again starts from the first page after these.
    public static func restarts(code: String?) -> Bool { code == "stale_publication" || code == "invalid_cursor" }
}

/// Go to File (WB3, ⌘P, `files.find`).
public enum GoToFileText {
    public static let placeholder = "Search files by name"
    public static let searching = "Searching…"
    /// Return pressed before the search for the query typed was answered.
    public static let choosing = "Searching… the first match opens when it’s found."
    public static let recent = "Recently opened"
    public static let noRecents = "Type part of a file’s name or path."
    public static let hint = "Return opens · ⌘Return reveals in the Explorer · Esc closes"
    public static let unavailable = "This copy of Noon’s task service can’t search files. Reinstall Noon from the download."
    public static func noMatch(_ query: String) -> String { "No file matches “\(query)”." }
    public static func failed(_ detail: String) -> String { "Couldn’t search the files. \(AtlasIssue(detail).message)" }
    public static func summary(shown: Int, matched: Int?, truncated: Bool, scanned: Int) -> String {
        var text = matched.map { $0 > shown ? "\(shown) of \($0) matches" : "\($0) \($0 == 1 ? "match" : "matches")" }
            ?? "\(shown) \(shown == 1 ? "match" : "matches")"
        if truncated { text += " · searched the first \(scanned) files" } // plural-ok: a limit
        return text
    }
}

/// Committing in a task's Changes (GP2): the reasons Git writes are refused or fail,
/// and the result banner's sentences.
public enum GitWriteText {
    public static let agentWorking = "The agent is working; ask it to commit, or wait until it stops."
    public static let preparing = "The task's workspace is still being prepared."
    public static let committing = "Committing… (hooks are running)"
    public static let skipHooksHelp = "Commits with --no-verify: pre-commit and commit-msg hooks don't run. prepare-commit-msg and post-commit still do."
    public static let messageTooLong = "The message is longer than 32 KiB."
    public static let unmergedNote = "Resolve unmerged paths in a terminal, or ask the agent; Noon doesn't stage or discard them."

    /// The sentence for a refused or failed Git write. A reason this app doesn't know
    /// shows the runtime's own detail, or a general sentence.
    public static func reasonText(reason: String?, detail: String?) -> String {
        switch reason {
        case "agent_working": return "The agent is working, or the task is starting or stopping. Wait until it finishes its turn, or stop the task."
        case "merging": return "A merge or workspace operation is running in this project. Try again when it finishes."
        case "workspace_unavailable": return "This task's workspace was never created, or it was cleaned up."
        case "index_locked": return "Another Git process is using this workspace (its index.lock exists). Try again when it finishes; Noon never removes the lock."
        case "path_invalid": return "A file's path can't be used. Refresh Changes and try again."
        case "unmerged": return "The workspace has unresolved conflicts. Resolve them in a terminal, or ask the agent, before committing."
        case "nothing_staged": return "Nothing is staged. Stage files, then commit."
        case "identity_missing": return "Git doesn't know who you are. In Terminal, run git config --global user.name \"Your Name\" and git config --global user.email \"you@example.com\", then commit again."
        case "hook_failed": return "A commit hook failed, so nothing was committed. Its output is below; fix the problem, or commit with Skip hooks."
        case "signing_failed": return "Git couldn't sign the commit (commit.gpgsign is set), so nothing was committed. Check your signing key or agent."
        case "commit_failed": return "Git couldn't make the commit. Its output is below."
        case "hook_timeout": return "A commit hook ran for over 5 minutes and was stopped, so nothing was committed."
        case "timeout": return "Git didn't finish within a minute and was stopped."
        case "git_failed": return "Git refused the change. Its output is below."
        case "cancelled": return "Noon was shutting down, so the change was stopped."
        case "case_conflict": return "A file's name on disk differs in letter case from the one listed, so Noon left it alone."
        default:
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return detail.hasSuffix(".") ? detail : detail + "."
            }
            return "The Git change didn't complete."
        }
    }

    /// The runtime's own detail, when it adds what the sentence can't: where a stopped
    /// hook framework keeps set-aside changes, or that HEAD moved somewhere unexpected.
    public static func extraDetail(reason: String?, detail: String?) -> String? {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return nil }
        switch reason {
        case "hook_timeout", "cancelled": return detail
        case "commit_failed" where detail.hasPrefix("HEAD moved"): return detail
        default: return nil
        }
    }

    /// Why one file was left alone by a stage (`skipped`) or discard (`kept`).
    public static func pathReason(_ reason: String) -> String {
        switch reason {
        case "case_conflict": "its name on disk differs in case"
        case "missing": "it no longer exists"
        case "ignored": "Git ignores it"
        case "parent_link": "a folder in its path is a link"
        case "parent_not_folder": "a folder in its path is a file"
        case "folder": "it's a folder; discard its files one by one"
        case "submodule": "it's a submodule"
        case "not_changed": "it isn't a change Noon can discard"
        case "not_a_file": "it isn't a regular file"
        case "unremovable": "it couldn't be removed"
        case "git_failed": "Git refused"
        case "index_locked": "another Git process holds the index"
        case "timeout": "Git didn't finish in time"
        case "cancelled": "Noon was shutting down"
        default: reason.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// "Kept Readme.md: its name on disk differs in case", one line per path (at most
    /// `limit`, then a count of the rest).
    public static func pathLines(_ verb: String, _ items: [GitWriteResult.PathReason], limit: Int = 5) -> [String] {
        var lines = items.prefix(limit).map { "\(verb) \($0.path): \(pathReason($0.reason))" }
        if items.count > limit { lines.append("…and \(items.count - limit) more") }
        return lines
    }

    /// The sentence after a commit: "Committed 9c2e1f4 · Fix the parser", plus the
    /// warning when a hook after the commit overran or Git exited non-zero.
    public static func committed(_ result: GitWriteResult) -> String {
        let short = String((result.commit ?? "").prefix(7))
        let summary = (result.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var line = "Committed \(short)" + (summary.isEmpty ? "" : " · \(summary)")
        if let files = result.filesChanged { line += " (\(files) file\(files == 1 ? "" : "s"))" }
        return line
    }
    public static func warningText(_ warning: String?) -> String? {
        switch warning {
        case nil: nil
        case "hook_timeout": "A hook that runs after the commit (post-commit) didn't finish within 5 minutes and was stopped."
        case "cancelled": "Noon shut down while a hook that runs after the commit was still running."
        case "exit_status": "Git reported an error after committing; see its output."
        default: "Git reported a problem after committing; see its output."
        }
    }
    public static func staged(_ count: Int, unstage: Bool) -> String {
        "\(unstage ? "Unstaged" : "Staged") \(count) file\(count == 1 ? "" : "s")."
    }
    public static func discarded(restored: Int, removed: Int) -> String {
        switch (restored, removed) {
        case (0, 0): "Nothing was discarded."
        case (_, 0): "Restored \(restored) file\(restored == 1 ? "" : "s") to the last commit."
        case (0, _): "Deleted \(removed) untracked file\(removed == 1 ? "" : "s")."
        default: "Restored \(restored) file\(restored == 1 ? "" : "s") and deleted \(removed) untracked file\(removed == 1 ? "" : "s")."
        }
    }

    /// Asked before quitting while a Git write runs: quitting interrupts it (its hooks get
    /// Ctrl-C), and its outcome would never be shown. Nil when nothing runs.
    public static func quitAlert(_ writes: [GitWriteInProgress]) -> (title: String, detail: String)? {
        guard let first = writes.first else { return nil }
        let committing = writes.contains(where: \.committing)
        let title: String
        if writes.count == 1 {
            title = first.committing ? "A commit is running in “\(first.title)”" : "A Git change is running in “\(first.title)”"
        } else {
            title = "\(writes.count) Git changes are running in your tasks"
        }
        let detail = committing
            ? "Quitting stops its hooks, as Ctrl-C would, and the commit may not be made. A hook framework (pre-commit, lint-staged) can leave your unstaged changes set aside. Wait until it finishes, then quit."
            : "Quitting stops Git partway. Wait until it finishes, then quit."
        return (title, detail)
    }
    public static let quitWait = "Wait"
    public static let quitAnyway = "Quit Anyway"

    /// The discard confirmation: what is lost, for these files.
    public static func discardTitle(paths: [String]) -> String {
        paths.count == 1 ? "Discard changes to \(paths[0])?" : "Discard changes to \(paths.count) files?"
    }
    public static func discardMessage(paths: [String], untracked: Int) -> String {
        let listed = paths.prefix(8).joined(separator: "\n") + (paths.count > 8 ? "\n…and \(paths.count - 8) more" : "")
        let what: String
        if untracked == paths.count {
            what = paths.count == 1 ? "This untracked file is deleted permanently." : "These untracked files are deleted permanently."
        } else if untracked == 0 {
            what = "Tracked files return to the last commit; their staged and unstaged changes are lost."
        } else {
            what = "Untracked files are deleted permanently. Tracked files return to the last commit; their staged and unstaged changes are lost."
        }
        return (paths.count == 1 ? "" : listed + "\n\n") + what + " This can't be undone."
    }
}

/// UI5: a count with its noun, singular for one ("1 file", "3 files", "0 files").
public enum Plural {
    public static func count(_ value: Int, _ noun: String, plural: String? = nil) -> String {
        "\(value.formatted()) \(value == 1 ? noun : plural ?? noun + "s")"
    }
}

/// The Repository pane's sentences (GP4): each refusal and failure reason the runtime
/// reports (GP3), what a finished operation did, and the header's summaries. A reason
/// or state this app doesn't know shows the runtime's own detail, or a general sentence;
/// it never reads as success.
public enum RepositoryText {
    public static let unavailable = "This copy of Noon’s task service can’t show the repository. Reinstall Noon from the download."
    public static let operationsUnavailable = "This copy of Noon’s task service can’t fetch, pull or push. Reinstall Noon from the download."
    public static let busyHelp = "Another fetch, pull, push or switch is running in this project. Wait for it, or cancel it."
    public static let reading = "Reading the repository…"
    public static let detachedNote = "No branch is checked out (detached HEAD)."
    public static let updatingFiles = "Updating files… can’t be cancelled: stopping Git partway would leave them half-updated."
    public static let finishingAfterRestart = "Finishing after Noon restarted… Git is still updating the files; Noon shows the outcome when it ends."
    public static let pushNote = "Never forced. No tags or submodules are pushed. Pre-push hooks run."
    public static let pullNote = "Fast-forward only: never merges, rebases or stashes. Stops, changing nothing, if a file you haven’t committed would be overwritten."
    public static let mergeNeverPushes = "Merge never pushes; only Push does, and only when you click it."

    /// "1 commit", "3 commits".
    public static func count(_ value: Int, _ noun: String) -> String { Plural.count(value, noun) }

    /// The sentence for a refusal or failure.
    public static func reasonText(reason: String?, detail: String?) -> String {
        switch reason {
        case "busy": return busyHelp
        case "merging": return "A merge is running in this project. Try again when it finishes."
        case "workspace_operation": return "A workspace cleanup or recovery is running in this project. Try again when it finishes."
        case "not_confirmed": return "The operation wasn’t confirmed, so nothing ran."
        case "repository_unavailable": return "The project’s folder no longer exists."
        case "no_remote": return "There’s no remote to use: this branch has no upstream on a remote, and the repository has no remote named origin. Add one in Terminal first."
        case "detached": return "No branch is checked out (detached HEAD). Switch to a branch first."
        case "no_commits": return "This branch has no commits yet."
        case "no_upstream": return "This branch has no upstream to pull from. Push it first, or set one in Terminal."
        case "dirty": return "The project has uncommitted changes. Commit or discard them first; Noon never stashes them."
        case "would_overwrite": return "Untracked or ignored files would be overwritten or removed, so nothing was changed. Move them aside, then try again."
        case "index_locked": return "Another Git process is using the project (its index.lock exists). Try again when it finishes; Noon never removes the lock."
        case "already_current": return "That branch is already checked out."
        case "branch_not_found": return "No local branch has exactly that name. Noon switches only to existing local branches."
        case "checked_out_elsewhere": return "That branch is checked out in another worktree, such as a task’s workspace. Git allows a branch in one worktree at a time."
        case "auth_failed": return "The remote needs credentials Noon can’t ask for. Set up a credential helper (such as the macOS keychain) or an SSH key in ssh-agent, check that git fetch works in Terminal, then try again."
        case "rejected": return "The remote has commits this branch doesn’t have, so it refused the push. Pull first; Noon never force-pushes."
        case "remote_rejected": return "The remote refused the push (a protected branch or a server hook). Its output says why."
        case "remote_unreachable": return "Noon couldn’t reach the remote: the host, the connection or the repository wasn’t found. Check your network and the remote’s address."
        case "diverged": return "This branch and its upstream both have new commits, so it can’t fast-forward. Nothing was changed; merge or rebase in Terminal."
        case "upstream_gone": return "The upstream branch no longer exists on the remote."
        case "branch_changed": return "The project has another branch checked out than the one you confirmed, so nothing was changed. Look again, then confirm."
        case "head_moved": return "The branch has moved since you confirmed (a new commit, or a reset), so nothing was changed. Look again, then confirm."
        case "upstream_changed": return "The branch’s upstream changed since you confirmed, so nothing was changed. Look again, then confirm."
        case "lost_after_restart": return "Noon’s task service restarted while this ran, so its outcome is unknown. Check the project in Terminal (git status, git log @{u})."
        case "timeout": return "Git didn’t finish in time and was stopped."
        case "cancelled": return "Cancelled."
        case "interrupted_update": return "The update stopped partway, so the project’s files may be partly updated."
        case "unexpected_head": return "HEAD moved somewhere unexpected. Check the project’s history in Terminal before changing anything."
        case "git_failed": return "Git failed. Its output says why."
        default:
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return detail.hasSuffix(".") ? detail : detail + "."
            }
            return "The repository operation didn’t complete."
        }
    }

    /// The runtime's own detail, where it adds what the sentence can't: a path, what to
    /// run to finish an update, how a cancel or a stop ended.
    public static func extraDetail(reason: String?, detail: String?) -> String? {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return nil }
        switch reason {
        case "checked_out_elsewhere", "interrupted_update", "unexpected_head", "cancelled", "no_remote", "no_upstream",
             "branch_changed", "head_moved", "upstream_changed",
             "git_failed", "timeout", "upstream_gone", "exit_status", "tracking_not_updated", "finished_after_restart":
            return detail.hasSuffix(".") ? detail : detail + "."
        default: return nil
        }
    }

    /// "Pulling…" while an operation runs.
    public static func running(_ operation: RepositoryOperationKind, branch: String? = nil) -> String {
        switch operation {
        case .fetch: "Fetching…"
        case .pull: "Pulling…"
        case .push: "Pushing…"
        case .switch: branch.map { "Switching to \($0)…" } ?? "Switching…"
        case .unknown: "Running…"
        }
    }
    /// The noun, for the quit alert: "a push".
    static func noun(_ operation: RepositoryOperationKind) -> String {
        switch operation {
        case .fetch: "fetch"
        case .pull: "pull"
        case .push: "push"
        case .switch: "branch switch"
        case .unknown: "repository operation"
        }
    }

    /// What a finished operation did, or why it didn't. `status` is the repository as
    /// read after it (for a pull's commit count).
    public static func banner(_ operation: RepositoryOperation, status: RepositoryStatus?) -> RepositoryBanner {
        var details: [String] = []
        let tone: RepositoryBanner.Tone
        let headline: String
        switch operation.state {
        case .succeeded:
            headline = succeeded(operation, status: status)
            if let extra = extraDetail(reason: operation.reason, detail: operation.detail) { details.append(extra) }
            else if let reason = operation.reason, reason != "finished_after_restart" { details.append(reasonText(reason: reason, detail: operation.detail)) }
            tone = operation.reason == nil || operation.reason == "finished_after_restart" ? .success : .notice
        case .cancelled:
            headline = "Cancelled the \(noun(operation.operation))."
            if let extra = extraDetail(reason: "cancelled", detail: operation.detail) { details.append(extra) }
            tone = .notice
        case .failed, .refused:
            headline = reasonText(reason: operation.reason, detail: operation.detail)
            if let extra = extraDetail(reason: operation.reason, detail: operation.detail) { details.append(extra) }
            tone = .failure
        case .running, .runningDetached:
            headline = running(operation.operation, branch: operation.branch)
            tone = .notice
        case .unknown where operation.reason == "lost_after_restart":
            headline = "Noon’s task service restarted while this \(noun(operation.operation)) ran, so its outcome is unknown. Check the project in Terminal (git status, git log @{u})."
            tone = .failure
        case .unknown:
            headline = "Noon doesn’t recognize how this \(noun(operation.operation)) ended. Check the project in Terminal."
            if let extra = operation.detail, !extra.isEmpty { details.append(extra) }
            tone = .failure
        }
        return RepositoryBanner(tone: tone, headline: headline, details: details, paths: operation.paths,
                                output: operation.output?.isEmpty == false ? operation.output : nil,
                                outputTruncated: operation.outputTruncated, operationID: operation.operationID)
    }

    /// A refusal from `operate` itself (nothing ran and nothing was recorded).
    public static func refusal(reason: String?, detail: String?, paths: [String], path: String?) -> RepositoryBanner {
        var details: [String] = []
        if let extra = extraDetail(reason: reason, detail: detail) { details.append(extra) }
        if let path, !details.contains(where: { $0.contains(path) }) { details.append(path) }
        return RepositoryBanner(tone: .failure, headline: reasonText(reason: reason, detail: detail), details: details, paths: paths)
    }

    static func succeeded(_ operation: RepositoryOperation, status: RepositoryStatus?) -> String {
        let changed = operation.changed
        switch operation.operation {
        case .fetch:
            let upstream = status?.upstream?.ref
            if let upstream, let before = changed?.upstreamBefore, let after = changed?.upstreamAfter {
                return before == after ? "Fetched. Nothing new on \(upstream)." : "Fetched. \(upstream) has new commits."
            }
            return "Fetched."
        case .pull:
            guard let before = changed?.headBefore, let after = changed?.headAfter else { return "Pulled." }
            if before == after { return "Already up to date." }
            if let count = RepositoryHistory.newCommits(from: after, to: before, in: status?.commits ?? []) {
                return "Pulled \(RepositoryText.count(count, "commit"))."
            }
            return "Pulled. HEAD is now at \(after.prefix(7))."
        case .push:
            let branch = status?.branch ?? "the branch"
            let target = status?.upstream?.ref ?? "the remote"
            return "Pushed \(branch) to \(target)."
        case .switch:
            return "Switched to \(operation.branch ?? changed?.branchAfter ?? "the branch")."
        case .unknown:
            return "Done."
        }
    }

    /// "Fetched 3 min ago" from `last_fetch` (Unix milliseconds).
    public static func fetched(_ lastFetch: Int64?, now: Date = Date()) -> String {
        guard let lastFetch else { return "Not fetched yet" }
        return "Fetched " + relative(milliseconds: lastFetch, now: now)
    }
    /// "just now", "3 min ago", "2 h ago", "yesterday", "5 days ago", or a date.
    public static func relative(milliseconds: Int64, now: Date = Date()) -> String {
        relative(Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000), now: now)
    }
    public static func relative(seconds: Int64, now: Date = Date()) -> String {
        relative(Date(timeIntervalSince1970: TimeInterval(seconds)), now: now)
    }
    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 { return "just now" }
        if elapsed < 3600 { return "\(Int(elapsed / 60)) min ago" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3600)) h ago" }
        let days = Int(elapsed / 86_400)
        if days == 1 { return "yesterday" }
        if days < 30 { return "\(days) days ago" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now) ? "MMM d" : "MMM d, yyyy"
        return formatter.string(from: date)
    }

    /// "2 staged · 1 changed · 4 untracked", or "No uncommitted changes".
    public static func dirtySummary(_ dirty: RepositoryStatus.Dirty) -> String {
        var parts: [String] = []
        if dirty.staged > 0 { parts.append("\(dirty.staged) staged") }
        if dirty.unstaged > 0 { parts.append("\(dirty.unstaged) changed") }
        if dirty.unmerged > 0 { parts.append("\(dirty.unmerged) conflicted") }
        if let untracked = dirty.untracked {
            if untracked > 0 { parts.append("\(untracked)\(dirty.untrackedTruncated ? "+" : "") untracked") }
        } else {
            parts.append("untracked files not counted")
        }
        return parts.isEmpty ? "No uncommitted changes" : parts.joined(separator: " · ")
    }

    /// "⇡2 ⇣0" for a branch with an upstream; nil without counts.
    public static func aheadBehind(ahead: Int?, behind: Int?) -> String? {
        guard let ahead, let behind else { return nil }
        return "⇡\(ahead) ⇣\(behind)"
    }
    /// "⇡2", "⇣1" or "⇡2 ⇣1"; nil in step with the upstream, or without one.
    public static func syncSummary(ahead: Int?, behind: Int?) -> String? {
        let parts = [(ahead ?? 0) > 0 ? "⇡\(ahead ?? 0)" : nil, (behind ?? 0) > 0 ? "⇣\(behind ?? 0)" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    /// A task's `atlas/<uuid>` branch with its id cut to eight letters; others unchanged.
    public static func branchLabel(_ name: String) -> String {
        guard name.hasPrefix("atlas/"), UUID(uuidString: String(name.dropFirst(6))) != nil else { return name }
        return String(name.prefix(14))
    }
    /// A commit's refs as pills: "HEAD -> main" is "main", and a remote's HEAD says nothing.
    /// A branch of yours that happens to end in /HEAD stays.
    public static func commitPills(_ refs: [String], remotes: [String]) -> [String] {
        let remoteHeads = Set(remotes.map { "\($0)/HEAD" })
        var pills: [String] = []
        for ref in refs {
            let name = ref.hasPrefix("HEAD -> ") ? String(ref.dropFirst(8)) : ref
            if name != "HEAD", !remoteHeads.contains(name), !pills.contains(name) { pills.append(name) }
        }
        return pills
    }
    public static let removedTaskHelp = "This task was removed from Noon. Its branch is still in the repository."
    /// "2 commits to push, 1 to pull".
    public static func aheadBehindHelp(ahead: Int, behind: Int) -> String {
        "\(count(ahead, "commit")) to push, \(behind) to pull"
    }

    /// The quit check (GP2's, extended): Git writes in tasks and repository operations.
    /// Quitting stops a fetch or push, and a pull before it updates files; an update
    /// already writing files finishes on its own.
    public static func quitAlert(writes: [GitWriteInProgress], operations: [RepositoryOperationInProgress]) -> (title: String, detail: String)? {
        guard let first = operations.first else { return GitWriteText.quitAlert(writes) }
        if !writes.isEmpty || operations.count > 1 {
            let total = writes.count + operations.count
            let parts = (writes.isEmpty ? [] : [GitWriteText.quitAlert(writes)?.detail ?? ""]) + operations.map(sentence)
            return ("\(total) Git operations are running", parts.joined(separator: " "))
        }
        let title = first.updatingFiles
            ? "A \(noun(first.operation)) is updating files in “\(first.project)”"
            : "A \(noun(first.operation)) is running in “\(first.project)”"
        return (title, sentence(first) + (first.updatingFiles ? " You can quit now, or wait." : " Wait until it finishes, then quit."))
    }
    private static func sentence(_ operation: RepositoryOperationInProgress) -> String {
        if operation.updatingFiles {
            return "Git finishes updating “\(operation.project)” on its own if you quit, and Noon reports the outcome when you open it again."
        }
        switch operation.operation {
        case .push: return "Quitting stops the push in “\(operation.project)” partway; the remote may or may not have received it."
        case .fetch: return "Quitting stops the fetch in “\(operation.project)”; your files don’t change."
        case .pull, .switch: return "Quitting stops the \(noun(operation.operation)) in “\(operation.project)” before it changes any files."
        case .unknown: return "Quitting stops the operation in “\(operation.project)”."
        }
    }
}

/// A finished (or refused) repository operation's banner.
public struct RepositoryBanner: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case success, notice, failure }
    public let tone: Tone
    public let headline: String
    public var details: [String]
    /// Files the outcome names, one line each.
    public var paths: [String]
    public var output: String?
    public var outputTruncated: Bool
    /// The operation it describes; nil for a refusal nothing recorded.
    public var operationID: String?
    public init(tone: Tone, headline: String, details: [String] = [], paths: [String] = [], output: String? = nil,
                outputTruncated: Bool = false, operationID: String? = nil) {
        self.tone = tone; self.headline = headline; self.details = details; self.paths = paths; self.output = output
        self.outputTruncated = outputTruncated; self.operationID = operationID
    }
}

/// FD3: Add Project's sentences: the panel, the "Set up version control" sheet, each
/// `project.inspect` refusal and `project.setup` failure reason, with the way out.
public enum ProjectSetupText {
    public static let panelTitle = "Add a project to Noon"
    public static let panelMessage = "Choose your project folder. It does not need to use Git yet."
    public static let explanation = "Noon keeps each agent’s work in its own copy of your project and merges it back with Git. This folder doesn’t use Git yet. Noon can set it up: it creates a hidden .git folder here and records the current files as the first commit. Setup happens on the computer that holds this folder. No Git remote is added and nothing is pushed."
    public static let unbornExplanation = "This repository has no commits yet. Noon can record the current files as the first one."
    public static let hooksNote = "Your repository’s Git hooks run, as they would for your own first commit."
    public static let leaveOut = "Leave out of version control:"
    public static let identityPrompt = "Git records a name and email with each commit. Noon saves them in this folder’s repository only."
    public static let finishing = "Finishing the first commit…"
    public static let unexpected = "Noon couldn’t tell what that folder is. Try again, or choose the folder that holds your code."
    public static let pick = " Choose the folder that holds your code."
    public static let inspectBusy = "Noon is still looking at another folder. Try again in a moment."

    public static func title(_ folder: String) -> String { "Set up version control for “\(folder)”" }
    /// "12,400 files, 410 MB"; "At least …" when the count stopped at its deadline.
    public static func summary(_ plan: ProjectSetupPlan) -> String {
        (plan.truncated ? "At least " : "") + Plural.count(plan.entries, "file") + ", " + FilesText.size(plan.bytes)
    }
    /// "node_modules (12,400 files, 410 MB)"; every `.DS_Store` as one pattern.
    public static func heavy(_ folder: ProjectSetupPlan.HeavyFolder) -> String {
        if folder.pattern { return ".DS_Store files (\(Plural.count(folder.entries, "file")))" }
        return "\(folder.path) (\(Plural.count(folder.entries, "file")), \(FilesText.size(folder.bytes)))"
    }
    /// One amber line per warning: a long first commit, past the map's limit, a synced folder.
    public static func warnings(_ plan: ProjectSetupPlan) -> [String] {
        var lines: [String] = []
        if plan.warnings.contains("very_large") {
            lines.append("This will take a few minutes, and Noon’s map draws at most 250,000 files.") // plural-ok: a limit
        } else if plan.warnings.contains("large") {
            lines.append("This will take a few minutes.")
        }
        if plan.warnings.contains("synced") || plan.syncedLocation != nil {
            let service = switch plan.syncedLocation {
            case "icloud": "iCloud Drive"
            case "dropbox": "Dropbox"
            default: "a cloud service"
            }
            lines.append("This folder is synced by \(service). Git and syncing don’t mix well; a copy outside it is safer.")
        }
        return lines
    }
    public static func addedRoot(_ root: String) -> String { "Added \(root), which holds that folder." }

    /// The running step, in words.
    public static func step(_ operation: ProjectSetupOperation) -> String {
        switch operation.state {
        case .checking: return "Checking the folder…"
        case .initializing: return "Creating the .git folder…"
        case .writingGitignore: return "Writing .gitignore…"
        case .adding: return operation.entries.map { "Recording \(Plural.count($0, "file"))…" } ?? "Recording the files…"
        case .committing: return finishing
        case .registering: return "Adding the project…"
        case .done: return "Done."
        case .failed, .cancelled, .refused, .unknown: return failure(operation)
        }
    }

    /// An ended setup that didn't add the project: what happened, and what Noon took back or left.
    public static func failure(_ operation: ProjectSetupOperation) -> String {
        var text = operation.state == .cancelled ? "Cancelled. Nothing in your files changed."
            : reasonText(operation.reason, detail: operation.detail)
        if !operation.removed.isEmpty, operation.state != .refused {
            text += " Noon removed what it had created (\(operation.removed.joined(separator: ", ")))."
        }
        if !operation.left.isEmpty {
            let named = operation.left.map { $0 == "index" ? "what was staged" : $0 }.joined(separator: ", ")
            text += operation.left == ["index"] ? " Noon couldn’t put back what was staged; check it with “git status” in that folder."
                : " Noon left \(named) in place: it couldn’t tell for certain that it made them. Delete them yourself if you don’t want them."
        }
        return text
    }

    public static func gitUnavailable(_ reason: String?) -> String {
        reason == "command_line_tools_missing"
            ? "Noon needs Git from Apple’s Command Line Tools to set up and use a project. Install them (Noon’s first screen has the button), then add the folder again."
            : "Git didn’t run on the computer that holds this folder. Install or repair Git there, then add the folder again."
    }

    /// Each refusal and failure reason (`docs/PROTOCOL.md`); an unknown one shows its detail.
    public static func reasonText(_ reason: String?, detail: String?) -> String {
        switch reason {
        case "not_a_folder": return "That isn’t a folder Noon can open." + pick
        case "unreadable": return "Noon can’t read that folder. Check its permissions on the computer that holds it, then try again."
        case "home": return "That’s your home folder." + pick
        case "volume_root": return "That’s a whole disk." + pick
        case "system_folder": return "That’s a protected system or account folder (such as Desktop, Documents or Downloads), not a project." + pick
        case "unwritable": return "Noon can’t write in that folder, so it can’t set up version control there. Check its permissions on that computer, or copy it somewhere you can write."
        case "too_many_entries", "too_large": return "That folder holds over 1,000,000 files and folders, more than Noon can set up." + pick
        case "git_error": return "Git can’t read that folder" + (detail.map { ": \($0)" } ?? ".") + pick
        case "git_unavailable": return gitUnavailable(detail)
        case "repository": return "That folder already uses Git with a commit, so it needs no setup. Add it again and Noon adds it as it is."
        case "busy": return "Noon is already setting up another folder. Wait for it to finish, then add this one."
        case "exclude_not_allowed", "invalid_exclude": return "The folder changed since Noon looked at it. Add it again to see what Noon would do now."
        case "identity_missing": return "Git needs a name and email for the first commit. Add the folder again and fill them in."
        case "hook_failed": return "A Git hook in this repository refused the first commit. Nothing was committed and what you had staged is as it was. Its output is below."
        case "git_failed": return "Git couldn’t finish setting up version control. Your files are unchanged. Git’s output is below."
        case "timeout": return "Setting up took more than 10 minutes, so Noon stopped. Your files are unchanged. Leave large folders out, or set up Git yourself and add the folder again."
        case "journal_failed": return "Noon couldn’t note what it was about to do, so it didn’t start. Nothing was written. Try again."
        case "register_failed": return "The first commit is made, but Noon couldn’t add the project. Add the folder again."
        case "interrupted": return "Noon quit while setting up this folder."
        case "cancelled": return "Cancelled. Nothing in your files changed."
        default: return detail.map { "Setting up version control didn’t finish: \($0)" } ?? "Setting up version control didn’t finish."
        }
    }
}
