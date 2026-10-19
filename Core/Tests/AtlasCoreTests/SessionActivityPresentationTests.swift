import Foundation
import Testing
@testable import AtlasCore

private func session(_ integration: String? = "codex_hooks", archived: Bool = false) throws -> SessionRecord {
    try JSONValue.object(["id": .string("s"), "project_id": .string("p"), "title": .string("Demo"),
        "provider": .string("Same display name"), "integration": integration.map(JSONValue.string) ?? .null,
        "program": .string("/fixture"), "args": .array([]), "workspace": .string("/fixture/worktree"),
        "branch": .string("fixture"), "state": .string("running"), "created_at": .number(1),
        "attention": .bool(false), "archived": .bool(archived)]).decode(SessionRecord.self)
}

private func observation(_ seq: Int, _ source: String, _ kind: String, _ value: String,
                         project: String = "p", owner: String = "s", file: Data? = nil) throws -> ActivityObservation {
    var fields: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string(owner),
        "project_id": .string(project), "at": .number(Double(seq * 1000)),
        "source": .string(source), "kind": .string(kind), "value": .string(value)]
    if let file { fields["file_id"] = .string(file.base64EncodedString()) }
    return try JSONValue.object(fields).decode(ActivityObservation.self)
}

@Test func sessionPresentationKeepsExactProviderOwnerWithoutInventingFileEdits() throws {
    let owner = try session()
    let events = try [observation(1, "codex_hooks", "tool_finished", "apply_patch"),
        observation(2, "claude_hooks", "edit", "Edit", file: Data("file".utf8)),
        observation(3, "codex_hooks", "tool_failed", "Bash", project: "other"),
        observation(4, "codex_hooks", "tool_failed", "Bash", owner: "other"),
        observation(5, "codex_hooks", "edit", "apply_patch", file: Data("file".utf8))]
    let value = SessionActivityPresentation(session: owner, observations: events)
    #expect(value.rows.map(\.id) == [1])
    #expect(value.providerSummary.contains("apply_patch finished"))
    #expect(!value.fileActivityObserved, "the card shows the latest tool instead")
    #expect(value.fileSummary == "No file activity observed", "Codex never claims an edit; Claude's belongs to another integration")
    #expect(owner.agentState == nil && !owner.attention)
    #expect(AgentMapActivity.observed(events.prefix(1).map { $0 }, sessions: [owner]).editedFiles.isEmpty)
    #expect(SessionActivityPresentation(session: try session(nil), observations: events).rows.isEmpty)
    #expect(SessionActivityPresentation(session: try session(archived: true), observations: events).rows.isEmpty)
}

@Test func aTerminalTaskCountsWorkspaceWritesAndSaysReadsNeedHooks() throws {
    let file = Data("README.md".utf8)
    let events = try [observation(1, "workspace_watch", "observer_state", "available"),
        observation(2, "workspace_watch", "edit", "write", file: file),
        observation(3, "workspace_watch", "edit", "write", file: file),
        observation(4, "workspace_watch", "observer_gap", "tracking_limit")]
    let terminal = SessionActivityPresentation(session: try session(nil), observations: events)
    #expect(terminal.fileSummary == "Edited 1" && terminal.fileActivityObserved)
    #expect(terminal.fileActivityNote == "Edits are observed from the workspace; reads need hooks")
    #expect(terminal.rows.map(\.title) == ["Workspace activity incomplete: more activity than Atlas can track",
                                           "Workspace: file written", "Workspace: file written", "Workspace writes observed"])
    #expect(terminal.rows[1].detail == "\"README.md\"")
    // With hooks there is no note, and the watcher's writes count too.
    let hooked = SessionActivityPresentation(session: try session("claude_hooks"), observations: events)
    #expect(hooked.fileActivityNote == nil && hooked.fileSummary == "Edited 1")
}

@Test func gitCleanTransitionsRemainFileHistoryAndNeverWholeWorkspaceStatus() throws {
    let file = Data("src/main.js".utf8)
    let events = try [observation(1, "git_status", "observer_state", "available"),
        observation(2, "git_status", "file_state", "MM", file: file),
        observation(3, "git_trace2", "git_operation", "commit:started"),
        observation(4, "git_trace2", "git_operation", "commit:finished"),
        observation(5, "git_status", "file_state", "clean", file: file)]
    let value = SessionActivityPresentation(session: try session(nil), observations: events)
    #expect(value.gitStatusSummary == "Git status sampled")
    #expect(!value.gitSummary.contains("clean"))
    #expect(value.rows.first?.title == "Git file became clean")
    #expect(value.rows.first?.detail == "\"src/main.js\"")
    // Without hooks, file activity comes from the workspace watcher only (AM5).
    #expect(value.fileSummary == "No file activity observed")
    #expect(value.fileActivityNote == "Edits are observed from the workspace; reads need hooks")
    let trimmed = SessionActivityPresentation(session: try session(), observations: [events[4]], historyTruncated: true)
    #expect(trimmed.gitStatusSummary == "No Git status sample retained")
    #expect(!trimmed.notices.isEmpty)
    #expect(!trimmed.gitSummary.contains("clean"))
}

@Test func unavailableGapsAndFeedRecoveryAreVisibleWithoutRevivingOperations() throws {
    let events = try [observation(1, "git_trace2", "git_operation", "merge:started"),
        observation(2, "git_status", "observer_state", "unavailable"),
        observation(3, "git_trace2", "observer_gap", "queue_pressure")]
    let value = SessionActivityPresentation(session: try session(), observations: events,
        historyTruncated: true, hasMore: true, feedError: "offline")
    #expect(value.gitSummary == "Git status unavailable")
    #expect(value.gitCommandSummary == "Observed: git merge started")
    #expect(value.notices.count == 4)
    let reset = SessionActivityPresentation(session: try session(), observations: [])
    #expect(reset.rows.isEmpty && reset.gitCommandSummary == "No Git command observed")
    let preserved = SessionActivityPresentation(session: try session(), observations:
        [try observation(1, "git_trace2", "observer_state", "preserved_target")])
    #expect(preserved.gitCommandSummary.contains("existing tracing preserved"))
}

@Test func presentationUsesSequenceNotWallClockOrInputOrderAndBoundsHistory() throws {
    let events = try (1...600).map { try observation($0, "codex_hooks", "tool_started", "tool_\($0)") }
    let value = SessionActivityPresentation(session: try session(), observations: events)
    #expect(value.rows.count == 20 && value.rows.first?.id == 600 && value.rows.last?.id == 581)
    #expect(!value.notices.isEmpty)
    let reordered = SessionActivityPresentation(session: try session(), observations: [events[599], events[0], events[20]])
    #expect(reordered.rows.map(\.id) == [600, 21, 1])
    #expect(reordered.providerSummary.contains("tool_600 started"))
}

@Test func gitPathDisplayEscapesControlsWithoutLosingRecordIdentity() throws {
    let a = Data([0xff, 0x0a, 0x09]), b = Data([0xfe, 0x0a, 0x09])
    let events = try [observation(1, "git_status", "file_state", "??", file: a),
        observation(2, "git_status", "file_state", "D.+??", file: b),
        observation(3, "git_status", "file_state", "UU", file: Data("conflict".utf8)),
        observation(4, "git_trace2", "git_operation", "commit -m secret")]
    let value = SessionActivityPresentation(session: try session(nil), observations: events)
    #expect(value.rows.map(\.id) == [3, 2, 1])
    #expect(value.rows[0].title.contains("conflicted"))
    #expect(value.rows[1].title.contains("staged deletion + untracked"))
    #expect(value.rows[1].detail?.contains("\\n\\t") == true)
    #expect(value.rows[1].detail?.contains("\n") == false)
    #expect(events[0].fileID != events[1].fileID)
}

@Test func claudeReadOnlyHistoryRemainsDistinctFromGitAndBaselineChanges() throws {
    let events = try [observation(1, "claude_hooks", "read", "Read", file: Data("README.md".utf8)),
        observation(2, "git_status", "file_state", "M.", file: Data("README.md".utf8)),
        observation(3, "claude_hooks", "tool_finished", "Read")]
    let value = SessionActivityPresentation(session: try session("claude_hooks"), observations: events)
    #expect(value.fileSummary == "Read 1")
    #expect(value.providerSummary == "Observed: Read finished")
    #expect(value.rows.count == 3)
    let providerMap = AgentMapActivity.observed(events, sessions: [try session("claude_hooks")])
    #expect(providerMap.readFiles.count == 1 && providerMap.editedFiles.isEmpty)
}

@Test func aReplyThatLeftCommandsRunningSaysSoNotThatTheProviderReportedIt() throws {
    let events = try [observation(1, "codex_hooks", "provider_state", "background"),
                      observation(2, "codex_hooks", "provider_state", "review")]
    let value = SessionActivityPresentation(session: try session(), observations: events)
    #expect(value.rows.map(\.title) == ["Codex reported review", "Codex left commands running"],
            "Atlas finds Codex's commands in its process tree; Codex doesn't report them")
}
