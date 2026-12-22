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

    /// PL15: the section of Noon Help that explains this, for "Learn More".
    public var helpAnchor: String? {
        if needsWorkspaceCleanup { return "cleaning-up-workspaces" }
        if detail.contains("not a git repository (or any of the parent directories)") || detail.contains("needs an initial Git commit") {
            return "folders-without-git"
        }
        if isDisconnected || detail.contains("Runtime request") || detail.contains("Git inspection timed out")
            || detail.contains("still waiting for the runtime") || detail.contains("Too many pending runtime requests") {
            return "if-something-goes-wrong"
        }
        return nil
    }

    public var message: String {
        // The runtime's backstop for the composer's limit (RG2).
        if detail.contains("task instructions must be nonempty and at most") {
            return "Instructions can be up to 32 KB. Shorten them, or put the details in a file and refer to it."
        }
        if needsWorkspaceCleanup {
            return "This project has too many workspaces. Free finished ones in Workspace Cleanup, then try again."
        }
        // The Git reader's deadline: changes, diffs, merge checks, cleanup and the map.
        if detail.contains("Git inspection timed out") {
            return "Reading the repository took too long. Try again."
        }
        // A request sent and still to be applied, in order; or a repeated poll.
        if detail.contains("the runtime will still apply it") || detail.contains("still waiting for the runtime") {
            return "Noon is busy. It will finish this shortly."
        }
        // Turned away, never sent.
        if detail.contains("Too many pending runtime requests") {
            return "Noon is busy. Try again in a moment."
        }
        // A task service of another version, or a reply Noon can't read (PL16: the
        // client's own words for these are only the technical details).
        if detail.contains("Unsupported Noon runtime") || detail.contains("Incompatible runtime protocol") {
            return "Noon and its helper are different versions. Quit and reopen Noon. On a remote computer, the helper updates once no task runs there."
        }
        if detail.contains("exceeds framing limit") || detail.contains("returned an empty response") || detail.contains("Runtime write failed") {
            return "Noon couldn’t read a reply from its helper. Click Reconnect."
        }
        if detail.contains("does not support this workspace action") {
            return "This computer’s helper is too old to do that. It updates once no task runs there."
        }
        if detail.contains("isn’t connected to its task service yet") {
            return "Noon is still connecting. Try again in a moment."
        }
        if detail.contains("hasn’t responded for") {
            return "Noon’s helper stopped responding. Click Reconnect."
        }
        if detail.contains("timed out"), detail.contains("Runtime request") {
            return "Noon took too long to respond. Check your tasks before trying again."
        }
        if detail.contains("Runtime disconnected") || detail.contains("Runtime is disconnected")
            || detail.contains("runtime is not connected") {
            return "Noon lost its connection. Click Reconnect."
        }
        // Adding a folder; a broken task workspace says "not a git repository: <path>".
        if detail.contains("not a git repository (or any of the parent directories)") {
            return "This folder isn’t a Git repository. Add it again to set one up."
        }
        if detail.contains("needs an initial Git commit") {
            return "This repository has no commits yet. Add it again to make the first one."
        }
        // Any repository read (changes, diffs, merge checks, map evidence) past its local deadline.
        if detail.contains("Repository inspection"), detail.contains("timed out") {
            return "Reading the repository is taking longer than expected. Try again in a moment."
        }
        if detail.contains("Repository directory is unavailable") {
            return "Noon can’t find the project folder. Move it back, or add it again."
        }
        // A map publication that fails to decode or validate (P0.6): a newer or
        // damaged map, or a bug; the log has the detail.
        if detail.hasPrefix("Noon can’t read this project’s map (") {
            return "Noon can’t read this project’s map. If this keeps happening, update Noon."
        }
        if detail.contains("Repository identity changed") {
            return "This project’s folder was replaced. Restore the original, or add the new folder as a new project."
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
        return "Reads up to \(ArchitectureMapStatus.grouped(limits.maxFiles)) files and \(size(limits.maxBytes)) of text, \(size(limits.maxFileBytes)) per file. Ignored files are skipped." // plural-ok: limits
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
        case .preparing: "Preparing"
        case .retained: "Verified"
        case .materialized: "Needs a check"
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
    /// Workspace Cleanup's subtitle: what a workspace is and when it can go.
    public static let intro = "Each task works in its own copy of your project. Once its work is merged, that copy can be deleted to free space."

    /// The explanation without its leading verdict ("Kept: it has…" → "It has…"),
    /// for where the verdict is already shown beside it.
    public static func reason(_ preview: WorkspaceCleanupPreview) -> String { withoutVerdict(explanation(preview)) }

    public static func withoutVerdict(_ text: String) -> String {
        for verdict in ["Kept for now: ", "Kept: "] where text.hasPrefix(verdict) {
            let rest = text.dropFirst(verdict.count)
            return rest.prefix(1).uppercased() + rest.dropFirst()
        }
        return text
    }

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
        case .needsSetup: return "Needs a check"
        case .requested, .interrupted: return "An earlier cleanup was interrupted"
        // Unsaved text in Noon, or an older version's cleanup: its sentence says which.
        case .attention: return "Needs attention"
        case .failed: return "Needs another check"
        case .kept(let preview):
            switch preview.reason {
            case "unmerged_commits": return "Has unmerged commits"
            case "workspace_dirty": return "Has uncommitted changes"
            case "untracked_content": return "Has uncommitted files"
            case "disposable_uncertain": return "An ignored folder needs a look"
            case "git_operation": return "A Git operation is in progress"
            case "operation_busy": return "A merge is still finishing"
            case "target_invalid": return "Couldn’t find its branch"
            case "cleanup_intent_present": return "An earlier cleanup didn’t finish"
            case "content_uncertain": return "A tracked file is missing or changed"
            case "lfs_checking": return "Still checking Git LFS files"
            case "lfs_content_missing": return "Git LFS content is missing"
            default: return preview.kind == .unavailable ? "Couldn’t check" : "Can’t be checked safely"
            }
        }
    }

    /// What one Free did: "Freed 1.8 GB from 2 workspaces.", with how many it couldn't
    /// clean up (Workspace Cleanup marks those rows; Remove All Data lists them); nil
    /// when it did nothing.
    public static func outcome(cleaned: Int, freed: UInt64, failed: Int) -> String? {
        var parts: [String] = []
        if cleaned > 0 {
            parts.append(freed > 0 ? "Freed \(WorkspaceCleanupFormat.size(freed)) from \(Plural.count(cleaned, "workspace"))."
                                   : "Cleaned up \(Plural.count(cleaned, "workspace")).")
        }
        if failed > 0 { parts.append("Couldn’t clean up \(Plural.count(failed, "workspace")).") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The window's line under its headline: "2 ready · 1 kept · 4 running · checking 3".
    public static func counts(ready: Int, kept: Int, running: Int, checking: Int) -> String {
        [ready > 0 ? "\(ready) ready" : nil, kept > 0 ? "\(kept) kept" : nil,
         running > 0 ? "\(running) running" : nil, checking > 0 ? "checking \(checking)…" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    public static func explanation(_ preview: WorkspaceCleanupPreview) -> String {
        explanation(kind: preview.kind, reason: preview.reason, target: preview.targetRef)
    }

    public static func explanation(kind: WorkspaceCleanupPreview.Kind, reason: String, target: String) -> String {
        let branch = target.hasPrefix("refs/heads/") ? String(target.dropFirst(11)) : target
        // Atlas locks each workspace it keeps, and a forced removal skips Git's own check
        // for modified and untracked files, so only the safe sequence is suggested.
        let yourself = " To remove it yourself, run “git worktree unlock”, then “git worktree remove” (without --force) on its folder."
        if kind == .ready {
            return "Its work is merged into \(branch), so its workspace isn’t needed anymore."
        }
        switch reason {
        case "unmerged_commits":
            return "Kept: it has commits not merged into \(branch). Merge them, or check against the branch you merged into."
        case "workspace_dirty":
            return "Kept: it has uncommitted changes. Commit and merge them, or discard them, then check again."
        case "disposable_uncertain":
            return "Kept: an ignored folder in it holds a worktree of another repository, a mounted volume or too many files. Delete that folder yourself, then check again."
        case "untracked_content":
            return "Kept: it has new files or folders, such as build output. Commit or delete them, then check again."
        case "filesystem_uncertain":
            return "Kept: it has hard links or special files Noon can’t check." + yourself
        case "content_uncertain":
            return "Kept: a file is missing or its permissions changed. Restore or commit it, then check again."
        case "git_operation":
            return "Kept: a Git operation is in progress. Let it finish, then check again."
        case "operation_busy":
            return "Kept: a merge is still finishing. Check again when it’s done."
        case "target_invalid":
            return "Noon couldn’t find that branch. Enter a local branch name, such as main."
        case "cleanup_intent_present":
            return "An earlier cleanup of this workspace didn’t finish. Its remaining files are kept."
        case "branch_uncertain":
            return "Kept: its branch now points to another branch." + yourself
        case "content_filter":
            return "Kept: a file uses a Git filter Noon can’t check." + yourself
        case "lfs_checking":
            return "Kept for now: Noon is still checking its Git LFS files. Check again to continue."
        case "lfs_content_missing":
            return "Kept: a Git LFS file’s content isn’t stored in the repository and could be lost." + yourself
        case "baseline_conflict":
            return "Kept: its history was rewritten after Noon created it." + yourself
        case "index_uncertain":
            return "Kept: it uses Git features Noon can’t check, such as submodules or conflicts." + yourself
        case "nested_repository":
            return "Kept: it contains another Git repository." + yourself
        case "retention_lock_uncertain":
            return "Kept: Noon’s lock on it is missing or changed." + yourself
        default:
            return "Noon couldn’t check this workspace. " + (branch.isEmpty ? "Its folder may be missing."
                : "Make sure its folder exists and “\(branch)” is a branch of this project.")
        }
    }
}

/// The file sentences of the Explorer (WB2), the document viewer and Changes' File mode (FV2).
public enum FilesText {
    public static let emptyFolder = "This folder is empty."
    public static let tooLargeText = "Only the first 2 MB of this file is shown."
    public static let tooLargeImage = "This image is too large to show."
    public static let other = "Not a regular file"
    public static let folder = "This is a folder."
    public static let lossy = "Some characters can’t be shown and appear as �."
    public static let notFound = "This file no longer exists. Refresh the list."
    public static let folderNotFound = "This folder no longer exists. Refresh the list."
    public static let noFile = "Choose a file to view it."
    public static let unavailable = "This version of Noon can’t browse files. Reinstall Noon."
    /// Changes' File mode (FV3).
    public static let highlightsTruncated = "This diff is large, so only its first part is highlighted."
    public static let deletedNoFile = "This file was deleted. Diff shows what was removed."
    public static let fileModeHelp = "Diff shows the change; File shows the whole file with changes highlighted."
    /// The Explorer (WB2).
    public static let explorerNoSections = "Add a project to browse its files here."
    public static let explorerReadLimit = "Up to six sections can be open. Close one to see this one."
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
    public static let checking = "Checking the save…"
    public static let busy = "This workspace is busy. Save again in a moment."
    public static let tooLarge = "Noon can save files up to 2 MB. Use another editor for this one."
    public static let unavailable = "This version of Noon can’t save files. Reinstall Noon."
    /// A save whose reply never came, and a read afterwards that doesn't show the text.
    public static let uncertain = "Noon couldn’t confirm the save. Your text is kept; click Check Again or save again."
    /// TL2: a file outside every project and task.
    public static let outsideProjects = "Outside your projects. Read-only."
    public static let finishTyping = "Finish typing, then save."
    // Changed on disk.
    public static let changedOnDiskTitle = "Changed on disk"
    /// A poll found another version while the buffer had unsaved text.
    public static let changedOnDisk = "The file changed on disk. Reload it, or save to keep your text."
    /// A save was refused because the file changed.
    public static let changedOnDiskSave = "Not saved: the file changed on disk. Reload it, or Overwrite it with your text."
    public static let deletedOnDisk = "Not saved: the file was deleted or replaced. Overwrite saves your text again."
    public static let reloadTitle = "Discard your changes and reload?"
    public static let reloadDetail = "Your unsaved changes will be lost."
    // Read-only documents.
    public static let readOnlyTruncated = "Read-only: Noon edits files up to 2 MB."
    public static let readOnlyLossy = "Read-only: saving would change some characters."
    public static let detached = "This task or project was removed. Copy your unsaved text to keep it."
    public static let deletedTab = "(deleted)"

    /// The sentence for a refused save.
    public static func refusal(_ reason: FileWriteResult.Reason?, detail: String?) -> String {
        switch reason {
        case .agentWorking: return "The agent is working. Wait until it stops, or stop the task."
        case .merging: return "A merge is running in this project. Save again when it finishes."
        case .repositoryOperating: return "This checkout is being updated. Save again when it finishes."
        case .workspaceUnavailable: return "This task’s workspace no longer exists, so there’s nowhere to save."
        case .readOnly:
            let base = "Noon can’t save over this file"
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return "\(base): \(detail.hasSuffix(".") ? String(detail.dropLast()) : detail)."
            }
            return "\(base): it’s a link, locked, read-only or too large."
        case .inTheWay: return "Not saved: a folder in this file’s path is missing or isn’t a folder."
        case .caseConflict: return "Not saved: a file with a similar name but different capitalization is in the way."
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
    public static let quitDetail = "If you don’t save, your changes are lost."
    public static let quitSaveAll = "Save All"
    public static let quitDiscard = "Discard Changes"
    /// A 21st tab when every open file has unsaved changes.
    public static let tabLimit = "Up to 20 files can be open, and all have unsaved changes. Save or close one first."
    /// Remove All Noon Data with unsaved documents (its quit doesn't ask).
    public static func eraseUnsaved(_ count: Int) -> String {
        "Save or discard your unsaved files first: \(count == 1 ? "1 open file has" : "\(count) open files have") unsaved changes."
    }
    /// Workspace Cleanup keeps a workspace holding files with unsaved changes in Noon.
    public static func cleanupUnsaved(_ names: [String]) -> String {
        let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
        return "Kept: unsaved changes to \(shown) in Noon. Save or close \(names.count == 1 ? "it" : "them") first, then check again."
    }
    /// A save that found another version taking the name while it saved: both kept.
    public static func keptOtherVersion(_ name: String?) -> String {
        "The file changed while saving, so both versions are kept"
            + (name.map { " (the other is \($0))" } ?? "") + ". Delete the one you don’t need."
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
    public static let mapChanged = "The map changed. Try again."
    /// A source group of a full map lists the files a system inside it owns too (WB0).
    public static let includesSystems = "Includes files of systems inside this folder."
    public static let unavailable = "This version of Noon can’t list a system’s files. Reinstall Noon."
    public static func limit(_ count: Int) -> String {
        "Showing the first \(count) files. Use Go to File (⌘P) for the rest." // plural-ok: a page
    }
    public static func shown(_ count: Int, of total: Int?) -> String {
        guard let total, total > count else { return "\(count) \(count == 1 ? "file" : "files")" }
        return "\(count) of \(Plural.count(total, "file"))"
    }
    public static func failed(_ detail: String) -> String { "Couldn’t list this system’s files. \(AtlasIssue(detail).message)" }
    /// A refused or failed page in plain words.
    public static func error(code: String?, detail: String) -> String {
        switch code {
        case "no_publication": "The map isn’t ready yet. Try again shortly."
        case "unknown_entity": "This system is no longer on the map. Refresh the map."
        case "stale_publication", "invalid_cursor": mapChanged
        default: failed(detail)
        }
    }
    /// Try Again starts from the first page after these.
    public static func restarts(code: String?) -> Bool { code == "stale_publication" || code == "invalid_cursor" }
}

/// TL3: a file reference ⌘-clicked in a terminal that opened nothing.
public enum TerminalLinkText {
    public static func missing(_ path: String) -> String { "No file at \(shortened(path))" }
    public static func folder(_ path: String) -> String { "\(shortened(path)) is a folder outside your projects" }
    public static func special(_ path: String) -> String { "\(shortened(path)) isn’t a file Noon can show" }
    public static func notConnected(host: String?) -> String {
        host.map { "Reconnecting to \($0)…" } ?? "Noon isn’t connected. Click Reconnect."
    }
    public static func unavailable(host: String?) -> String {
        host.map { "Files open from here once Noon’s helper on \($0) updates" } ?? "This version of Noon can’t open files from a terminal. Reinstall Noon."
    }
    static func shortened(_ path: String) -> String { path.count <= 120 ? path : path.prefix(50) + "…" + path.suffix(69) }
}

/// Go to File (WB3, ⌘P, `files.find`).
public enum GoToFileText {
    public static let placeholder = "Search files by name"
    public static let searching = "Searching…"
    /// Return pressed before the search for the query typed was answered.
    public static let choosing = "Searching… the first match will open."
    public static let recent = "Recently opened"
    public static let noRecents = "Type part of a file’s name or path."
    public static let hint = "Return opens · ⌘Return reveals in the Explorer · Esc closes"
    public static let unavailable = "This version of Noon can’t search files. Reinstall Noon."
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
    public static let agentWorking = "The agent is working. Ask it to commit, or wait until it stops."
    public static let preparing = "The workspace is still being prepared."
    public static let committing = "Committing…"
    public static let skipHooksHelp = "Commit without running pre-commit and commit-msg hooks (--no-verify)."
    public static let messageTooLong = "The message is too long (32 KB at most)."
    public static let unmergedNote = "Resolve conflicts in a terminal, or ask the agent."

    /// The sentence for a refused or failed Git write. A reason this app doesn't know
    /// shows the runtime's own detail, or a general sentence.
    public static func reasonText(reason: String?, detail: String?) -> String {
        switch reason {
        case "agent_working": return "The agent is working. Wait until it finishes, or stop the task."
        case "merging": return "A merge is running in this project. Try again when it finishes."
        case "workspace_unavailable": return "This task’s workspace no longer exists."
        case "index_locked": return "Another Git process is using this workspace. Try again when it finishes."
        case "path_invalid": return "A file’s path can’t be used. Refresh Changes and try again."
        case "unmerged": return "The workspace has unresolved conflicts. Resolve them first, or ask the agent."
        case "nothing_staged": return "Nothing is staged. Stage files, then commit."
        case "identity_missing": return "Git needs your name and email. In Terminal, run git config --global user.name \"Your Name\" and git config --global user.email \"you@example.com\"."
        case "hook_failed": return "A commit hook failed, so nothing was committed. See its output below, or commit with Skip hooks."
        case "signing_failed": return "Git couldn’t sign the commit, so nothing was committed. Check your signing key."
        case "commit_failed": return "Git couldn’t make the commit. See its output below."
        case "hook_timeout": return "A commit hook ran over 5 minutes and was stopped. Nothing was committed."
        case "timeout": return "Git took over a minute and was stopped."
        case "git_failed": return "Git refused the change. See its output below."
        case "cancelled": return "Noon was quitting, so the change was stopped."
        case "case_conflict": return "A file’s name differs in capitalization on disk, so Noon left it alone."
        default:
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return detail.hasSuffix(".") ? detail : detail + "."
            }
            return "The Git change didn’t complete."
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
        case "hook_timeout": "A post-commit hook ran over 5 minutes and was stopped."
        case "cancelled": "Noon quit while a post-commit hook was running."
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
            ? "Quitting now may stop the commit and leave unstaged changes set aside by its hooks. Wait until it finishes."
            : "Quitting now stops Git partway. Wait until it finishes."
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
            what = "Tracked files go back to the last commit."
        } else {
            what = "Untracked files are deleted permanently, and tracked files go back to the last commit."
        }
        return (paths.count == 1 ? "" : listed + "\n\n") + what + " This can’t be undone."
    }
}

/// UI5: a count with its noun, singular for one ("1 file", "3 files", "0 files").
public enum Plural {
    public static func count(_ value: Int, _ noun: String, plural: String? = nil) -> String {
        "\(value.formatted()) \(value == 1 ? noun : plural ?? noun + "s")"
    }
}

/// FD3: Add Project's sentences: the panel, the "Set up version control" sheet, each
/// `project.inspect` refusal and `project.setup` failure reason, with the way out.
public enum ProjectSetupText {
    public static let panelTitle = "Add a project to Noon"
    public static let panelMessage = "Choose your project folder. It doesn’t need Git yet."
    public static let explanation = "Noon uses Git to give each agent its own copy of your project. This folder doesn’t use Git yet, so Noon will create a repository here and commit the current files. Nothing is pushed."
    public static let unbornExplanation = "This repository has no commits yet. Noon will commit the current files as the first one."
    public static let hooksNote = "Your Git hooks run, as for any commit."
    public static let leaveOut = "Leave out of version control:"
    public static let identityPrompt = "Git records a name and email with each commit. They’re saved in this repository only."
    public static let finishing = "Finishing the first commit…"
    public static let unexpected = "Noon couldn’t tell what that folder is. Choose the folder that holds your code."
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
            lines.append("This will take a few minutes, and the map shows at most 250,000 files.") // plural-ok: a limit
        } else if plan.warnings.contains("large") {
            lines.append("This will take a few minutes.")
        }
        if plan.warnings.contains("synced") || plan.syncedLocation != nil {
            let service = switch plan.syncedLocation {
            case "icloud": "iCloud Drive"
            case "dropbox": "Dropbox"
            default: "a cloud service"
            }
            lines.append("This folder syncs with \(service), which can conflict with Git. A copy outside it is safer.")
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
            text += " Noon undid its changes (\(operation.removed.joined(separator: ", ")))."
        }
        if !operation.left.isEmpty {
            let named = operation.left.map { $0 == "index" ? "what was staged" : $0 }.joined(separator: ", ")
            text += operation.left == ["index"] ? " Noon couldn’t restore what was staged; check “git status” in that folder."
                : " Noon left \(named) in place. Delete them if you don’t need them."
        }
        return text
    }

    public static func gitUnavailable(_ reason: String?) -> String {
        if reason == "git_too_old" {
            return "Git on that computer is too old. Update it to 2.39 or later, then add the folder again."
        }
        return reason == "command_line_tools_missing"
            ? "Noon needs Apple’s Command Line Tools. Install them, then add the folder again."
            : "Git didn’t run on that computer. Install or repair Git, then add the folder again."
    }

    /// Each refusal and failure reason (`docs/PROTOCOL.md`); an unknown one shows its detail.
    public static func reasonText(_ reason: String?, detail: String?) -> String {
        switch reason {
        case "not_a_folder": return "That isn’t a folder Noon can open." + pick
        case "unreadable": return "Noon can’t read that folder. Check its permissions, then try again."
        case "home": return "That’s your home folder." + pick
        case "volume_root": return "That’s a whole disk." + pick
        case "system_folder": return "That’s a system folder (such as Desktop or Documents), not a project." + pick
        case "unwritable": return "Noon can’t write in that folder. Check its permissions, or copy it somewhere you can write."
        case "too_many_entries", "too_large": return "That folder has over 1,000,000 files, more than Noon can set up." + pick
        case "git_error": return "Git can’t read that folder" + (detail.map { ": \($0)" } ?? ".") + pick
        case "git_unavailable": return gitUnavailable(detail)
        case "repository": return "That folder already uses Git and needs no setup. Add it again."
        case "busy": return "Noon is already setting up another folder. Try again when it’s done."
        case "exclude_not_allowed", "invalid_exclude": return "The folder changed. Add it again."
        case "identity_missing": return "Git needs a name and email for the first commit. Add the folder again and fill them in."
        case "hook_failed": return "A Git hook refused the first commit, so nothing was committed. See its output below."
        case "git_failed": return "Git couldn’t finish the setup. Your files are unchanged. See its output below."
        case "timeout": return "Setup took over 10 minutes and was stopped. Your files are unchanged. Leave out large folders, or set up Git yourself."
        case "journal_failed": return "Noon couldn’t start the setup. Nothing was changed. Try again."
        case "register_failed": return "The first commit was made, but Noon couldn’t add the project. Add the folder again."
        case "interrupted": return "Noon quit while setting up this folder."
        case "cancelled": return "Cancelled. Nothing in your files changed."
        default: return detail.map { "Setup didn’t finish: \($0)" } ?? "Setup didn’t finish."
        }
    }
}

/// What the map shows: its controls' words (XP1, XP2).
public enum MapScopeText {
    public static let allProjects = "All projects"
    public static let allProjectsCommand = "All Projects"
    public static let thisMac = "This Mac"
    public static func count(_ shown: Int) -> String { Plural.count(shown, "project") }
    public static func allOn(_ computer: String) -> String { "All on \(computer)" }
    public static func show(_ name: String) -> String { "Show \(name) on the map" }
    public static func hide(_ name: String) -> String { "Hide \(name) from the map" }
    public static let showOnly = "Show Only This Project"
    public static let addComputer = "Add These Projects to the Map"
    public static func showComputer(_ computer: String) -> String { "Show only \(computer)’s projects on the map" }
    public static let lastShown = "The map always shows at least one project."
    public static let pickerHelp = "Choose which projects to show on the map"
}

/// XP5: where a task's agent is when not in its own workspace, for its row and card.
public enum TaskWhereText {
    /// The line and whether it warns (a project's own folder, not a copy); nil in the
    /// task's own workspace or before any touch. `name` gives a project's name.
    public static func line(_ whereabouts: TaskWhereabouts?, ownProject: String, name: (String) -> String) -> (text: String, warns: Bool)? {
        guard let whereabouts else { return nil }
        let other = whereabouts.projectID != ownProject, project = name(whereabouts.projectID)
        switch (whereabouts.checkout, other) {
        case (.own, false): return nil
        case (.own, true): return ("in \(project)", false)
        case (.folder, true): return ("in \(project)’s own folder, not a copy", true)
        case (.other, true): return ("in another task’s copy of \(project)", false)
        case (.folder, false): return ("in this project’s own folder, not its copy", true)
        case (.other, false): return ("in another task’s copy", false)
        }
    }
    /// The timeline's line for an `outside` record that names its file and project.
    public static func timeline(agent: String, value: String, file: String, project: String) -> String {
        let did = ["read": "read", "search": "searched", "edit": "edited"][value] ?? value
        return "\(agent) \(did) \(file) in \(project)"
    }
}

/// XP9: a task that works in several projects, in the app's words.
public enum TaskCopiesText {
    public static let alsoWorksIn = "Also works in"
    public static let none = "None"
    public static let help = "The agent gets its own copy of each project."
    /// The quick composer's chip for the remembered projects ("+ backend, ui").
    public static func chip(_ names: [String]) -> String { "+ " + names.joined(separator: ", ") }
    /// A task row's meta part ("also in backend, ui").
    public static func alsoIn(_ names: [String]) -> String { "also in " + names.joined(separator: ", ") }
    /// A resumed task whose copy was cleaned up, on its card.
    public static func copyRemoved(_ name: String) -> String { "Its copy of \(name) was removed." }
}
