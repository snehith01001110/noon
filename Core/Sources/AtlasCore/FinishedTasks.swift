import Foundation

/// NL5, NL6: a finished task whose workspace is still on the computer, as
/// `workspace.auto_free.get` lists it: one row a task, its copies counted with it.
public struct FinishedTask: Decodable, Equatable, Sendable, Identifiable {
    public let sessionID: String
    public let title: String
    public let projectID: String
    public let project: String
    /// The user removed it, or its project: nothing else shows it.
    public let removed: Bool
    /// The user deleted it and part of it is still going; Noon tries again by itself.
    public let deleting: Bool
    public let bytes: UInt64
    /// Nil when it couldn't be read.
    public let commits: Int?
    public let files: Int?
    /// What keeps it; nil when it is merged and may go.
    public let code: String?
    public let reason: String?
    /// The user said to leave it as it is.
    public let kept: Bool
    /// It stays for ever unless the user decides.
    public let asks: Bool
    public var id: String { sessionID }
    enum CodingKeys: String, CodingKey {
        case title, project, removed, deleting, bytes, commits, files, code, reason, kept, asks
        case sessionID = "session_id", projectID = "project_id"
    }
    public init(sessionID: String, title: String, projectID: String = "", project: String = "", removed: Bool = false, deleting: Bool = false,
                bytes: UInt64 = 0, commits: Int? = 0, files: Int? = 0, code: String? = nil, reason: String? = nil, kept: Bool = false, asks: Bool = false) {
        self.sessionID = sessionID; self.title = title; self.projectID = projectID; self.project = project
        self.removed = removed; self.deleting = deleting; self.bytes = bytes; self.commits = commits; self.files = files
        self.code = code; self.reason = reason; self.kept = kept; self.asks = asks
    }
}

/// The window of finished tasks (File → Workspace Cleanup) and the navigator's foot.
public enum FinishedTasksText {
    public static let intro = "Noon deletes a finished task’s workspace once its work is merged. These are still on your computer."
    public static let nothing = "Nothing to clean up"
    public static let nothingDetail = "Finished tasks’ workspaces are deleted by themselves once their work is merged."

    /// "3 finished tasks need your decision · 38 GB".
    public static func foot(_ tasks: [FinishedTask]) -> String? {
        let asking = tasks.filter(\.asks)
        guard !asking.isEmpty else { return nil }
        let size = asking.reduce(0) { $0 + $1.bytes }
        return "\(Plural.count(asking.count, "finished task")) \(asking.count == 1 ? "needs" : "need") your decision"
            + (size > 0 ? " · \(WorkspaceCleanupFormat.size(size))" : "")
    }

    /// "3 commits and 1 uncommitted file"; nil when it holds neither.
    public static func work(commits: Int, files: Int) -> String? {
        let held = [commits > 0 ? Plural.count(commits, "commit") : nil,
                    files > 0 ? Plural.count(files, "uncommitted file") : nil].compactMap { $0 }
        return held.isEmpty ? nil : held.joined(separator: " and ")
    }

    /// What a row says under its title.
    public static func holds(_ task: FinishedTask) -> String {
        if task.deleting { return "Removing… Noon finishes it by itself." }
        guard let code = task.code else { return "Merged. Noon deletes it by itself, unless Settings says otherwise." }
        let reason = (task.reason ?? "").replacingOccurrences(of: "'", with: "’")
        switch code {
        // A task without commits can have a copy in another project with some.
        case "unmerged_commits", "workspace_dirty", "no_commits":
            let commits = task.commits ?? 0, files = task.files ?? 0
            guard let work = work(commits: commits, files: files) else {
                if code == "no_commits" { return task.commits == nil || task.files == nil ? "Noon couldn’t check all of it" : "It made no commits" }
                break
            }
            return "\(work.prefix(1).uppercased())\(work.dropFirst()) \(commits + files == 1 ? "isn’t" : "aren’t") anywhere else"
                + (task.commits == nil || task.files == nil ? "; part of it couldn’t be read" : "")
        default: break
        }
        return reason.isEmpty ? "Noon couldn’t check it" : reason.prefix(1).uppercased() + reason.dropFirst()
    }

    /// The one question before `losses` are deleted, by task title.
    public static func question(_ losses: [(title: String, loss: TaskLoss)], bytes: UInt64) -> (title: String, message: String, button: String) {
        let whole = TaskLoss(workspaces: losses.flatMap(\.loss.workspaces))
        if losses.count == 1, let one = losses.first {
            return (TaskRemovalText.title(whole), TaskRemovalText.message(whole, name: one.title), TaskRemovalText.button(whole))
        }
        // What couldn't be checked first, then what holds the most; the rest as a total.
        let sorted = losses.sorted {
            $0.loss.unknown != $1.loss.unknown ? $0.loss.unknown : $0.loss.commits + $0.loss.files > $1.loss.commits + $1.loss.files
        }
        let rest = TaskLoss(workspaces: sorted.dropFirst(6).flatMap(\.loss.workspaces))
        let names = sorted.prefix(6).map { row in
            "• \(row.title)" + (work(commits: row.loss.commits, files: row.loss.files).map { ": \($0)" } ?? "")
                + (row.loss.unknown ? " (couldn’t be fully checked)" : "")
        }.joined(separator: "\n") + (losses.count > 6 ? "\nand \(losses.count - 6) more" + (work(commits: rest.commits, files: rest.files).map { ", with \($0)" } ?? "") : "")
        let held = whole.nothing ? "None has work that isn’t already in your projects."
            : (whole.unknown ? "Noon couldn’t check all of them, so there may be more. " : "") + "Work that isn’t anywhere else is deleted with them."
        return (whole.nothing ? "Remove \(losses.count) tasks?" : "Delete \(losses.count) tasks and their work?", // plural-ok: two or more
                names + "\n\n" + held + " Their workspaces, branches and history are deleted" + (bytes > 0 ? " (\(WorkspaceCleanupFormat.size(bytes)))" : "") + ". You can’t undo this.",
                TaskRemovalText.button(whole))
    }

    /// The first question about removing a project with `finished` tasks.
    public static func removal(_ name: String, finished: Int) -> String {
        guard finished > 0 else { return "Remove \(name) from Noon? The project’s files stay on disk." }
        return "Remove \(name) from Noon? Its \(Plural.count(finished, "finished task")) \(finished == 1 ? "goes" : "go") with it: workspaces, ignored files included, branches and history. You can’t undo this. If any holds work that isn’t anywhere else, Noon asks first. The project’s own files stay on disk."
    }

    /// Removing a project some of whose finished tasks (`losses`) hold work; `unchecked`
    /// weren't looked at, and stay if they hold any.
    public static func project(_ name: String, losses: [TaskLoss], unchecked: Int, bytes: UInt64) -> String {
        guard !losses.isEmpty else {
            return "Noon didn’t check \(Plural.count(unchecked, "finished task")) of \(name). Work in \(unchecked == 1 ? "it" : "them") is kept: File → Workspace Cleanup lists it until you decide.\n\nYour project folder stays as it is."
        }
        let whole = TaskLoss(workspaces: losses.flatMap(\.workspaces)), one = losses.count == 1
        let work = work(commits: whole.commits, files: whole.files)
        return Plural.count(losses.count, "finished task") + " of \(name) "
            + (work.map { "\(one ? "has" : "have") \($0) that \(whole.commits + whole.files == 1 ? "isn’t" : "aren’t") anywhere else" }
                ?? "couldn’t be fully read, so \(one ? "it" : "they") may hold work")
            + (bytes > 0 ? " (\(WorkspaceCleanupFormat.size(bytes)))" : "") + ". "
            + (work != nil && whole.unknown ? "Noon couldn’t read all of it, so there may be more. " : "")
            + "Delete that work, or keep it: File → Workspace Cleanup lists it until you decide."
            + (unchecked > 0 ? " \(Plural.count(unchecked, "other task")) \(unchecked == 1 ? "wasn’t" : "weren’t") checked and \(unchecked == 1 ? "is" : "are") kept too." : "")
            + "\n\nYour project folder stays as it is."
    }

    /// "Deleted 3 tasks (38 GB). 1 couldn’t be deleted: “Fix login”: it is in use by node (412)."
    public static func outcome(deleted: Int, bytes: UInt64, failed: [(title: String, why: String)]) -> String? {
        var parts: [String] = []
        if deleted > 0 { parts.append("Deleted \(Plural.count(deleted, "task"))" + (bytes > 0 ? " (\(WorkspaceCleanupFormat.size(bytes)))." : ".")) }
        if let first = failed.first {
            parts.append("\(failed.count) couldn’t be deleted: “\(first.title)”: \(AtlasIssue(first.why).message)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

extension RuntimeClient {
    /// Leaves a finished task as it is; it isn't asked about again until someone works in it.
    public func keepFinishedTask(sessionID: String, keep: Bool) async throws -> AutoFreeStatus {
        try await request("workspace.auto_free.keep", params: .object(["id": .string(sessionID), "keep": .bool(keep)])).decode(AutoFreeStatus.self)
    }
}
