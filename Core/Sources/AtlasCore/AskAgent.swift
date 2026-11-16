import Foundation

/// PL11: a task that has fallen behind or would conflict has a next step in one click.
/// Noon does itself what is mechanical and certain (Update from 'main': a clean merge
/// of the project's branch into the task's, `session.git.update`) and hands the agent
/// what needs judgement as a message the user sends: prepared here, editable, pasted
/// into the agent's input, never sent for them.
public enum AskAgentText {
    /// The message asking the agent to resolve a conflict with the project's branch.
    /// For a task's copy of another project (XP9), `copy` names it and its folder: the
    /// agent works in its own workspace, so "this branch" would be the wrong one.
    public static func resolve(target: String, files: [String], copy: (project: String, path: String)? = nil) -> String {
        let listed = files.prefix(20).map { "- \($0)" }.joined(separator: "\n")
            + (files.count > 20 ? "\n- …and \(files.count - 20) more" : "")
        let place = copy.map { "In your copy of \($0.project) at `\($0.path)`, merge `\(target)` into its branch" }
            ?? "Merge `\(target)` into this branch"
        return place + " and resolve the conflicts in these files, keeping what both sides intended:\n"
            + listed + "\nRun the tests if you can, commit, and tell me what you chose."
    }
    public static let updated = "Updated from"
}

/// When Update and Ask Agent to Resolve are offered, and why not.
public enum UpdateOffer {
    /// Nil when Update can run now, else why not. Offered at all only when the task's
    /// branch is behind the project's (`changes.behind`).
    public static func updateRefusal(agent: SessionRecord, changes: WorkspaceChanges) -> String? {
        if CommitPlan.blockedByAgent(agent) || (agent.state == .running && agent.agentState == "approval") {
            return "The agent is working; update once it finishes its turn."
        }
        let uncommitted = changes.sections.contains { [.staged, .unstaged, .untracked, .unmerged].contains($0.kind) && !$0.files.isEmpty }
        if uncommitted { return "Commit the uncommitted files first: only a clean workspace is updated." }
        if changes.targetCommit == nil || changes.targetRef == nil { return "The project's branch isn't known yet." }
        return nil
    }
    public static func offersUpdate(_ changes: WorkspaceChanges) -> Bool { (changes.behind ?? 0) > 0 && changes.targetRef != nil }

    /// Nil when the message can be pasted now (an ended agent is resumed first), else why not.
    public static func askRefusal(agent: SessionRecord) -> String? {
        if agent.state == .running {
            switch agent.agentState {
            case "approval": return "The agent is waiting for an approval; answer it in its terminal first."
            case "working": return "The agent is working; ask once it finishes its turn."
            case "connecting": return "The agent is starting; ask once it's ready."
            default: return nil
            }
        }
        if agent.state.isActive { return "The agent is starting or stopping." }
        return agent.canResume ? nil : "This agent can't be resumed in its workspace; start a new task to resolve it."
    }
}
