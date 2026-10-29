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
            return "That folder isn’t a Git repository. Choose a folder that is one (with at least one commit), or run “git init” there and commit once."
        }
        if detail.contains("needs an initial Git commit") {
            return "That repository has no commits yet. Commit once (for example, “git commit --allow-empty -m Start”), then add it again."
        }
        // Any repository read (changes, diffs, merge checks, map evidence) past its local deadline.
        if detail.contains("Repository inspection"), detail.contains("timed out") {
            return "Reading the repository is taking longer than expected. Try again in a moment; your other tasks keep running."
        }
        if detail.contains("Repository directory is unavailable") {
            return "Noon can’t find the project folder. Restore it to its original location and try again. To work in a different repository, add it as a new project."
        }
        if detail.contains("Repository identity changed") {
            return "The folder at this project’s location has been replaced. Restore the original folder to continue its tasks, or add the replacement at a different location as a new project."
        }
        return detail
    }
}

/// Names a person recognizes for the map's analyzers and their coverage.
public enum ArchitectureCoverageText {
    public static func analyzer(_ adapter: String) -> String {
        switch adapter {
        case "structure": "Folders"
        case "npm": "npm packages"
        case "python": "Python packages"
        case "cargo": "Cargo packages"
        case "swiftpm": "Swift packages"
        case "xcode": "Xcode projects"
        case "compose": "Docker Compose"
        case "dockerfile": "Dockerfiles"
        case "traefik": "Traefik routes"
        case "catalog": "Technology catalog"
        case "fastapi": "FastAPI"
        case "binding": "Python settings"
        case "nextjs": "Next.js routes"
        case "express": "Express routes"
        case "fastify": "Fastify routes"
        case "openapi_client": "API client calls"
        case "web_imports": "JavaScript and TypeScript imports"
        case "python_imports": "Python imports"
        case "swift_references": "Swift type references"
        case "process_launch": "Bundled programs"
        case "kubernetes": "Kubernetes"
        case "cloudflare": "Cloudflare Workers"
        case "docker_image": "Standalone Dockerfiles"
        case "supabase": "Supabase"
        case "go_grpc": "Go gRPC calls"
        case "atlas": "Noon"
        default: adapter
        }
    }

    public static func status(_ status: ArchitectureCoverageStatus) -> String {
        switch status {
        case .supported: "no gaps found"
        case .partial: "partial"
        case .unsupported: "not analyzed"
        case .excluded: "excluded"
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
        return "Automatically reads repository files, up to \(ArchitectureMapStatus.grouped(limits.maxFiles)) files and \(size(limits.maxBytes)) of text, with up to \(size(limits.maxFileBytes)) per file. Ignored files stay excluded."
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

/// The Files tab's sentences (FV2).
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
