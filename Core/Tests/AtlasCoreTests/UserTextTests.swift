import Foundation
import Testing
@testable import AtlasCore

@Test func busyAndHungRuntimesAreExplainedPlainly() {
    let busy = AtlasIssue("Runtime request 'session.stop' is taking longer than expected; the runtime will still apply it, in order. Other terminals remain available.")
    #expect(busy.message.contains("busy") && busy.message.contains("other tasks keep running"))
    // A launch's own message is already plain, and the launch can still fail.
    let launch = "Starting the task is taking longer than expected. It will appear in Tasks when ready, or Noon will say why it couldn’t start."
    #expect(AtlasIssue(launch).message == launch)
    // A refused request was never sent, so it must not promise to finish.
    let refused = AtlasIssue("Too many pending runtime requests").message
    #expect(refused.contains("didn’t accept") && !refused.contains("will finish"))
    #expect(AtlasIssue("The runtime hasn’t responded for 120 seconds. Connection closed; workspaces retained.").message.contains("stopped responding"))
    #expect(AtlasIssue("Runtime is disconnected. Restart Noon to reconnect.").message.contains("lost its connection"))
    #expect(AtlasIssue("Noon isn’t connected to its task service yet.").message.contains("still connecting"))
    #expect(AtlasIssue("Repository identity changed at /x").message.contains("replaced"))
    #expect(AtlasIssue("choose an installed executable").message == "choose an installed executable")
}

@Test func aWorkspaceLimitPointsToWorkspaceCleanup() {
    let current = AtlasIssue("Too many task workspaces. This project already has 20 worktrees, and Noon creates at most 20. Free finished task workspaces in Workspace Cleanup, then start the task again.")
    let older = AtlasIssue("atlas-runtime: rate limit exceeded: 20 worktrees, maximum is 20")
    for issue in [current, older] {
        #expect(issue.needsWorkspaceCleanup)
        #expect(issue.message.contains("Workspace Cleanup") && !issue.message.contains("rate limit"))
    }
    #expect(!AtlasIssue("Too many pending runtime requests").needsWorkspaceCleanup)
    #expect(!AtlasIssue("rate limit exceeded by the provider").needsWorkspaceCleanup)
}

@Test func coverageUsesNamesPeopleRecognize() {
    #expect(ArchitectureCoverageText.analyzer("web_imports") == "JavaScript and TypeScript imports")
    #expect(ArchitectureCoverageText.analyzer("python_imports") == "Python imports")
    #expect(ArchitectureCoverageText.analyzer("swift_references") == "Swift type references")
    #expect(ArchitectureCoverageText.analyzer("go_grpc") == "Go gRPC calls")
    #expect(ArchitectureCoverageText.analyzer("docker_image") == "Standalone Dockerfiles")
    #expect(ArchitectureCoverageText.analyzer("supabase") == "Supabase")
    #expect(ArchitectureCoverageText.contextKind(.supabase) == "Supabase project")
    let settings = ArchitectureSettings(.object(["read_everything": .bool(false), "limits": .object([
        "default": .object(["max_files": .number(50_000), "max_kept_file_bytes": .number(1_048_576), "max_kept_bytes": .number(67_108_864)]),
        "everything": .object(["max_files": .number(250_000), "max_kept_file_bytes": .number(8_388_608), "max_kept_bytes": .number(268_435_456)])])]))!
    #expect(ArchitectureCoverageText.readingDetail(settings) == "Automatically reads repository files, up to 50,000 files and 64 MB of text, with up to 1 MB per file. Ignored files stay excluded.")
    let cost = ArchitectureRunCost(.object(["milliseconds": .number(4_250), "peak_memory_bytes": .number(83_886_080), "profile": .string("everything")]))!
    #expect(ArchitectureCoverageText.lastRun(cost) == "Last full map: 4.2 s, 80 MB of memory")
    // A damaged record is left out rather than trapping.
    #expect(ArchitectureRunCost(.object(["milliseconds": .number(1e300), "peak_memory_bytes": .number(1), "profile": .string("default")])) == nil)
    // An older runtime reports neither.
    #expect(ArchitectureSettings(.object([:])) == nil)
    #expect(ArchitectureCoverageText.analyzer("future_adapter") == "future_adapter")
    #expect(ArchitectureCoverageText.status(.supported) == "no gaps found" && ArchitectureCoverageText.status(.unsupported) == "not analyzed")
}

@Test func firstRunAndPaneErrorsReadPlainly() {
    #expect(AtlasIssue("Git: fatal: not a git repository (or any of the parent directories): .git").message.contains("isn’t a Git repository"))
    #expect(AtlasIssue("project needs an initial Git commit: Git: fatal: Needed a single revision").message.contains("no commits yet"))
    #expect(AtlasIssue("Repository inspection 'session.changes' timed out; waiting for its response. Terminal controls remain available.").message.contains("taking longer than expected"))
    #expect(AtlasIssue("Runtime is disconnected. Click Reconnect.").message.contains("Click Reconnect"))
    #expect(ArchitectureMapStatus.readFailed("Runtime is disconnected. Click Reconnect.").message == "Couldn’t refresh the map: Noon lost its connection to its task service. Showing the last map.")
    // The runtime's real timeout strings get neutral advice wherever they appear.
    let gitTimeout = AtlasIssue("Git inspection timed out; refresh to try again").message
    #expect(gitTimeout.contains("Reading the repository took too long") && !gitTimeout.contains("map"))
    let evidence = AtlasIssue("Repository inspection 'project.architecture.evidence' timed out; waiting for its response. Terminal controls remain available.").message
    #expect(evidence.contains("Reading the repository") && !evidence.contains("changes"))
    // A broken task workspace isn't the add-a-folder case.
    let broken = "Git: fatal: not a git repository: /w/.git/worktrees/x"
    #expect(AtlasIssue(broken).message == broken)
    #expect(WorkspaceInspectionText.kind(.materialized) == "Needs reconciling" && WorkspaceInspectionText.kind(.retained) == "Verified")
    #expect(ArchitectureCoverageText.contextKind(.compose) == "Docker Compose")
    #expect(ArchitectureProjection.kindLabel(.sourceGroup) == "Folder")
}

@Test func cleanupExplanationsGiveNextSteps() {
    let target = "refs/heads/main"
    #expect(WorkspaceCleanupText.explanation(kind: .ready, reason: "clean_integrated_owned", target: target).hasPrefix("Ready to clean up"))
    #expect(!WorkspaceCleanupText.explanation(kind: .ready, reason: "clean_integrated_owned", target: target).contains("does not authorize"))
    #expect(WorkspaceCleanupText.explanation(kind: .refused, reason: "unmerged_commits", target: target).contains("merged into main"))
    // CL1: ignored build output no longer keeps a workspace; say so where people would wonder.
    #expect(WorkspaceCleanupText.explanation(kind: .refused, reason: "workspace_dirty", target: target).contains("Ignored files such as build output don’t stop cleanup"))
    // Untracked folders may be the agent's uncommitted work: commit first, then delete the rest.
    #expect(WorkspaceCleanupText.explanation(kind: .refused, reason: "untracked_content", target: target).contains("Commit and merge anything you want to keep"))
    let links = WorkspaceCleanupText.explanation(kind: .refused, reason: "filesystem_uncertain", target: target)
    // Dependency folders can be deleted; a project that tracks links needs the manual step.
    #expect(links.contains("node_modules") && links.contains("tracks symbolic links") && links.contains("git worktree unlock"))
    // Atlas's lock makes a plain remove fail, and Git then suggests forcing; never suggest that.
    let manual = WorkspaceCleanupText.explanation(kind: .refused, reason: "nested_repository", target: target)
    #expect(manual.contains("git worktree unlock") && manual.contains("never with --force"))
    // Not a refusal: the branch may not exist (a master repository) or the folder is gone.
    #expect(WorkspaceCleanupText.explanation(kind: .unavailable, reason: "evidence_unavailable", target: "refs/heads/main").contains("main or master"))
    // Every refusal the runtime sends has its own explanation.
    for reason in ["unmerged_commits", "workspace_dirty", "untracked_content", "content_uncertain", "git_operation", "operation_busy",
                   "target_invalid", "cleanup_intent_present", "content_filter", "baseline_conflict", "index_uncertain",
                   "filesystem_uncertain", "nested_repository", "retention_lock_uncertain", "branch_uncertain", "disposable_uncertain"] {
        #expect(!WorkspaceCleanupText.explanation(kind: .refused, reason: reason, target: target).hasPrefix("Noon couldn’t check"), "\(reason)")
    }
}

@Test func aMissingProjectFolderReplacesRetry() {
    #expect(ArchitectureMapStatus.folderMissing(.unavailable("The analysis stopped unexpectedly."), path: "/gone", exists: { _ in false }))
    #expect(!ArchitectureMapStatus.folderMissing(.unavailable("The analysis stopped unexpectedly."), path: "/here", exists: { _ in true }))
    // Only a state that offers Retry is replaced.
    #expect(!ArchitectureMapStatus.folderMissing(.complete, path: "/gone", exists: { _ in false }))
    #expect(ArchitectureMapStatus.folderMissingMessage(path: "/gone").contains("/gone"))
}

@Test func unchangedReadsCompareEqual() throws {
    let file = ChangedFile(id: "f", path: "a.swift", status: "M", additions: 1, deletions: 0, binary: false)
    let json: (Int64, String) -> JSONValue = { observed, head in
        .object(["session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string(head),
                 "files": .array([.object(["id": .string(file.id), "path": .string(file.path), "status": .string("M"),
                                           "additions": .number(1), "deletions": .number(0), "binary": .bool(false)])]),
                 "observed_at": .number(Double(observed))])
    }
    let first = try json(1, "h1").decode(WorkspaceChanges.self)
    // Observed again later with nothing changed: the same content.
    #expect(first.sameContent(as: try json(2, "h1").decode(WorkspaceChanges.self)))
    // A moved head is never the same content.
    #expect(!first.sameContent(as: try json(2, "h2").decode(WorkspaceChanges.self)))
}

/// PL16: the task service's raw failures (marked `user-text: internal`) never reach the
/// window as they are: each is replaced by plain words.
@Test func theTaskServicesRawFailuresAreAlwaysReplaced() {
    let raw = [
        "Incompatible runtime protocol 2", "Unsupported Noon runtime", "Runtime returned an empty response",
        "Runtime response exceeds framing limit", "Runtime write failed: Broken pipe", "Runtime is disconnected. Click Reconnect.",
        "The runtime hasn’t responded for 15 seconds. Connection closed; workspaces retained.",
        "The previous 'snapshot' request is still waiting for the runtime.", "This runtime does not support this workspace action.",
        "Too many pending runtime requests", "Runtime request 'snapshot' timed out; waiting for its response.",
        "Runtime request 'snapshot' is taking longer than expected; the runtime will still apply it, in order. Other terminals remain available.",
        "Runtime request 'snapshot' timed out; connection closed and workspaces retained.",
    ]
    let banned = #/(?i)\b(providers?|observations?|evidence|retained|membership|runtime)\b/#
    for detail in raw {
        let message = AtlasIssue(detail).message
        #expect(message != detail, "\(detail)")
        #expect(message.firstMatch(of: banned) == nil, "\(detail) → \(message)")
    }
}

/// PL25: a computer's Git older than Noon supports is named with its version.
@Test func aGitOlderThanNoonSupportsIsNamed() {
    let old = GitStatus(available: false, version: "git version 2.34.1", reason: "git_too_old", minimum: "2.39")
    #expect(AgentLaunch.gitProblem(old) == "This computer’s Git is 2.34.1; Noon needs Git 2.39 or later. Update Git there, then click Rescan.")
    #expect(ProjectSetupText.gitUnavailable("git_too_old").contains("2.39 or later"))
}

/// PL26: while a new version's index builds beside the last one, its files can be
/// read, and once (the update's progress is no new base).
@Test func anUpdatesFilesAreReadFromTheLastIndexOnce() throws {
    let json = #"{"state":"building","generation":3,"files_done":4100,"files_total":31435,"updating":true}"#
    let status = try JSONDecoder().decode(CodeGraphStatus.self, from: Data(json.utf8))
    #expect(status.finished)
    let later = CodeGraphStatus(state: "building", generation: 3, filesDone: 9000, filesTotal: 31435, updating: true)
    #expect(status.filesKey == later.filesKey)
    // Waiting its turn or paused, it is the same update: its files aren't read again.
    for state in ["queued", "paused"] {
        let other = CodeGraphStatus(state: state, generation: 3, updating: true)
        #expect(other.finished && other.filesKey == status.filesKey)
    }
    #expect(!CodeGraphStatus(state: "building", generation: 3, filesDone: 1, filesTotal: 2).finished)
}
