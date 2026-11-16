import Foundation
import Testing
@testable import AtlasCore

// PL11: when Update and Ask Agent to Resolve are on, and the message's words.

private func session(state: String = "running", agent: String? = "review", integration: String = "claude_hooks") throws -> SessionRecord {
    try JSONValue.object([
        "id": .string("s"), "project_id": .string("p"), "title": .string("Fix it"), "provider": .string("Claude Code"),
        "program": .string("/usr/bin/claude"), "args": .array([]), "workspace": .string("/w"), "branch": .string("atlas/s"),
        "state": .string(state), "created_at": .number(1), "attention": .bool(false), "base_commit": .string("b"),
        "integration": .string(integration), "agent_state": agent.map { .string($0) } ?? .null,
    ]).decode(SessionRecord.self)
}
private func changes(behind: Int, untracked: Bool = false) throws -> WorkspaceChanges {
    let files: [JSONValue] = untracked ? [.object(["id": .string("untracked:eA=="), "path": .string("x"), "status": .string("?"),
                                                   "binary": .bool(false), "additions": .null, "deletions": .null])] : []
    return try JSONValue.object([
        "session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"), "files": .array(files),
        "observed_at": .number(1), "target_ref": .string("refs/heads/main"), "target_commit": .string("c"),
        "ahead": .number(1), "behind": .number(Double(behind)),
    ]).decode(WorkspaceChanges.self)
}

@Test func updateIsOfferedWhenBehindAndRunsOnlyAtRestWithNothingUncommitted() throws {
    let behind = try changes(behind: 2), even = try changes(behind: 0), dirty = try changes(behind: 2, untracked: true)
    let rest = try session(), working = try session(agent: "working"), ended = try session(state: "exited", agent: nil)
    #expect(UpdateOffer.offersUpdate(behind) && !UpdateOffer.offersUpdate(even))
    #expect(UpdateOffer.updateRefusal(agent: rest, changes: behind) == nil)
    #expect(UpdateOffer.updateRefusal(agent: working, changes: behind)?.contains("working") == true)
    #expect(UpdateOffer.updateRefusal(agent: rest, changes: dirty)?.contains("Commit") == true)
    #expect(UpdateOffer.updateRefusal(agent: ended, changes: behind) == nil)
    #expect(UpdateOffer.updateRefusal(agent: try session(agent: "approval"), changes: behind) != nil, "an approval is mid-turn")
}

@Test func askingIsOffAsAnApprovalWaitsAndAnEndedAgentIsResumedFirst() throws {
    let rest = try session(), input = try session(agent: "input"), approval = try session(agent: "approval")
    let working = try session(agent: "working"), ended = try session(state: "exited", agent: nil)
    let shell = try session(state: "exited", agent: nil, integration: "none")
    #expect(UpdateOffer.askRefusal(agent: rest) == nil, "at rest after its turn")
    #expect(UpdateOffer.askRefusal(agent: input) == nil, "waiting for the user's words")
    #expect(UpdateOffer.askRefusal(agent: approval)?.contains("approval") == true)
    #expect(UpdateOffer.askRefusal(agent: working)?.contains("working") == true)
    #expect(UpdateOffer.askRefusal(agent: ended) == nil, "resumed first")
    #expect(UpdateOffer.askRefusal(agent: shell)?.contains("resumed") == true)
    let message = AskAgentText.resolve(target: "main", files: ["src/a.ts", "src/b.ts"])
    #expect(message == "Merge `main` into this branch and resolve the conflicts in these files, keeping what both sides intended:\n- src/a.ts\n- src/b.ts\nRun the tests if you can, commit, and tell me what you chose.")
    #expect(AskAgentText.resolve(target: "main", files: (1...25).map { "f\($0)" }).contains("…and 5 more"))
    // A copy's message names the copy's project and folder.
    #expect(AskAgentText.resolve(target: "main", files: ["a"], copy: ("backend", "/w/copy")).hasPrefix("In your copy of backend at `/w/copy`, merge `main` into its branch"))
}
