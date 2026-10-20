import AtlasCore
import Testing

/// The Changes panel says what `git status` would say, from `session.changes` fields.
private func changes(ahead: Int?, behind: Int?, target: String? = "refs/heads/main", files: [JSONValue] = []) throws -> WorkspaceChanges {
    try JSONValue.object(["session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"),
                          "observed_at": .number(1), "files": .array(files),
                          "target_ref": target.map(JSONValue.string) ?? .null, "target_commit": target == nil ? .null : .string("t"),
                          "ahead": ahead.map { .number(Double($0)) } ?? .null, "behind": behind.map { .number(Double($0)) } ?? .null])
        .decode(WorkspaceChanges.self)
}
private func file(_ path: String, status: String = "M", head: String? = nil, index: String? = nil, worktree: String? = nil) -> JSONValue {
    var fields: [String: JSONValue] = ["id": .string(path), "path": .string(path), "status": .string(status), "binary": .bool(false)]
    if let head { fields["head_status"] = .string(head) }
    if let index { fields["index_status"] = .string(index) }
    if let worktree { fields["worktree_status"] = .string(worktree) }
    return .object(fields)
}

@Test func branchStatusUsesGitsWording() throws {
    #expect(try changes(ahead: 0, behind: 0).branchStatus == "Your branch is up to date with 'main'.")
    #expect(try changes(ahead: 1, behind: 0).branchStatus == "Your branch is ahead of 'main' by 1 commit.")
    #expect(try changes(ahead: 3, behind: 0).branchStatus == "Your branch is ahead of 'main' by 3 commits.")
    #expect(try changes(ahead: 0, behind: 2).branchStatus == "Your branch is behind 'main' by 2 commits, and can be fast-forwarded.")
    #expect(try changes(ahead: 3, behind: 2).branchStatus
            == "Your branch and 'main' have diverged, and have 3 and 2 different commits each, respectively.")
    // Detached, a remote ref or no shared history: nothing to compare with.
    #expect(try changes(ahead: nil, behind: nil, target: nil).branchStatus == nil)
    #expect(try changes(ahead: nil, behind: nil).branchStatus == nil)
}

@Test func sectionsFollowGitStatusOrderAndCommittedFilesComeLast() throws {
    let value = try changes(ahead: 1, behind: 0, files: [
        file("committed.swift", head: "M"),
        file("both.swift", head: "M", worktree: "M"),
        file("staged.swift", status: "A", index: "A"),
        file("new.txt", status: "?"),
        file("conflict.txt", status: "U", worktree: "U"),
    ])
    #expect(value.hasStatusDetail)
    #expect(!value.workingTreeClean)
    #expect(value.sections.map(\.title) == ["Unmerged paths", "Changes to be committed", "Changes not staged for commit", "Untracked files", "Ahead of 'main'"])
    #expect(value.sections.map { $0.files.map(\.path) } == [["conflict.txt"], ["staged.swift"], ["both.swift"], ["new.txt"], ["committed.swift", "both.swift"]])
    #expect(value.sections.last?.committed == true)
    #expect(value.listedCount == 5)
    let files = Dictionary(uniqueKeysWithValues: value.files.map { ($0.path, $0) })
    #expect(files["both.swift"]?.shortStatus == " M")
    #expect(files["staged.swift"]?.shortStatus == "A ")
    #expect(files["new.txt"]?.shortStatus == "??")
    #expect(files["conflict.txt"]?.shortStatus == "UU")
}

@Test func mergedWorkIsCleanAndUpToDate() throws {
    // After a merge into main, the files are still changed since the task began, but
    // git would say: up to date, nothing to commit, and list nothing.
    let value = try changes(ahead: 0, behind: 0, files: [file("done.swift", head: "M")])
    #expect(value.workingTreeClean)
    #expect(value.branchStatus == "Your branch is up to date with 'main'.")
    #expect(value.sections.isEmpty && value.listedCount == 0)
}

@Test func olderRuntimesWithoutStatusDetailKeepOneList() throws {
    let value = try JSONValue.object(["session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"),
                                      "observed_at": .number(1), "files": .array([file("a.swift")])]).decode(WorkspaceChanges.self)
    #expect(!value.hasStatusDetail)
    #expect(value.branchStatus == nil)
    #expect(value.sections.map(\.title) == ["Changes"] && value.sections.first?.files == value.files && value.sections.first?.committed == false)
    // A moved target branch is new content, so the view updates.
    let before = try changes(ahead: 1, behind: 0), after = try changes(ahead: 0, behind: 0)
    #expect(!before.sameContent(as: after))
    #expect(before.sameContent(as: try changes(ahead: 1, behind: 0)))
}

@Test func aListedFileUnderAGitFilterGetsOnePlainSentence() throws {
    let fields: [String: JSONValue] = ["session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"),
                                       "observed_at": .number(1), "files": .array([file("model.bin")])]
    let filtered = try JSONValue.object(fields.merging(["content_filter": .bool(true)]) { $1 }).decode(WorkspaceChanges.self)
    #expect(filtered.filterNote == "This repository uses a Git filter such as Git LFS. Atlas reads files without it, so filtered files can show as changed when they aren’t.")
    let plain = try JSONValue.object(fields.merging(["content_filter": .bool(false)]) { $1 }).decode(WorkspaceChanges.self)
    let older = try JSONValue.object(fields).decode(WorkspaceChanges.self)
    #expect(plain.filterNote == nil && older.filterNote == nil && older.contentFilter == nil)
    // The note appearing is new content, so the view updates.
    #expect(!filtered.sameContent(as: plain))
}
