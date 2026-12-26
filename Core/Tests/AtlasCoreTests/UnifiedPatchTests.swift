import Foundation
import Testing
@testable import AtlasCore

// FV3: the new-side lines of a task's diff that Changes' File mode tints.

private let header = """
diff --git a/src/a.txt b/src/a.txt
index 1111111..2222222 100644
--- a/src/a.txt
+++ b/src/a.txt

"""

@Test func oneHunkAddsAndModifies() {
    let patch = header + """
    @@ -1,4 +1,5 @@
     one
    -two
    +TWO
    +two and a half
     three
    +three and a bit
     four

    """
    #expect(UnifiedPatch.highlights(patch) == [2: .modified, 3: .added, 5: .added])
}

@Test func headerLinesArentLines() {
    // "--- a/…" and "+++ b/…" come before the first hunk and tint nothing.
    #expect(UnifiedPatch.highlights(header).isEmpty)
    #expect(UnifiedPatch.highlights(header + "@@ -1 +1 @@\n-old\n+new\n") == [1: .modified])
}

@Test func multipleHunksStartAtTheirHeaders() {
    let patch = header + """
    @@ -1,3 +1,3 @@
     a
    -b
    +B
     c
    @@ -40,3 +40,4 @@ func context()
     x
    +y
     z
    @@ -100,2 +101,2 @@
    -p
    +P
     q

    """
    #expect(UnifiedPatch.highlights(patch) == [2: .modified, 41: .added, 101: .modified])
}

@Test func moreAdditionsThanRemovalsPairInOrder() {
    // Two removals pair with the first two additions; the third is new.
    let patch = header + "@@ -5,3 +5,4 @@\n ctx\n-a\n-b\n+A\n+B\n+C\n ctx\n"
    #expect(UnifiedPatch.highlights(patch) == [6: .modified, 7: .modified, 8: .added])
    // A context line ends the run: an addition after it pairs with nothing.
    let split = header + "@@ -1,3 +1,3 @@\n-a\n ctx\n+b\n"
    #expect(UnifiedPatch.highlights(split) == [2: .added])
}

@Test func deletionsOnlyTintNothing() {
    let patch = header + "@@ -1,5 +1,2 @@\n one\n-two\n-three\n-four\n five\n"
    #expect(UnifiedPatch.highlights(patch).isEmpty)
    let deleted = "diff --git a/x b/x\ndeleted file mode 100644\n--- a/x\n+++ /dev/null\n@@ -1,2 +0,0 @@\n-a\n-b\n"
    #expect(UnifiedPatch.highlights(deleted).isEmpty)
}

@Test func addedFileStartsAtLineOne() {
    let patch = "diff --git a/n b/n\nnew file mode 100644\n--- /dev/null\n+++ b/n\n@@ -0,0 +1,3 @@\n+a\n+b\n+c\n"
    #expect(UnifiedPatch.highlights(patch) == [1: .added, 2: .added, 3: .added])
}

@Test func truncatedPatchKeepsWhatItHas() {
    // Cut mid-hunk and mid-line (the runtime's 256 KiB limit): the counts in the
    // header aren't reached, and the last partial line still counts.
    let patch = header + "@@ -1,10 +1,12 @@\n a\n+b\n+c\n d\n-e\n+E par"
    #expect(UnifiedPatch.highlights(patch) == [2: .added, 3: .added, 5: .modified])
    // Cut inside the header: nothing.
    #expect(UnifiedPatch.highlights("diff --git a/x b/x\nindex 1..2\n--- a/x\n+++ b/").isEmpty)
    #expect(UnifiedPatch.highlights(header + "@@ -1,3 +1").isEmpty)
}

@Test func noNewlineMarkerIsntALine() {
    let patch = header + """
    @@ -1,2 +1,2 @@
     a
    -b
    \\ No newline at end of file
    +B
    \\ No newline at end of file

    """
    #expect(UnifiedPatch.highlights(patch) == [2: .modified])
}

@Test func untrackedFilePatchIsAllAdded() {
    // The runtime's synthesized patch (review.rs `untracked`): no hunk header.
    let patch = "New file: notes/todo.md\n+# Todo\n+\n+- one\n+- two\n\\ No newline at end of file\n"
    #expect(UnifiedPatch.highlights(patch) == [1: .added, 2: .added, 3: .added, 4: .added])
    // An empty untracked file: no lines.
    #expect(UnifiedPatch.highlights("New file: empty.txt\n").isEmpty)
    // "New file:" only means that on the first line.
    #expect(UnifiedPatch.highlights(header + " New file: x\n+y\n").isEmpty)
}

@Test func emptyAndBinaryPatchesTintNothing() {
    #expect(UnifiedPatch.highlights("").isEmpty)
    // The runtime sends binary files with an empty patch; git's own words, in case.
    #expect(UnifiedPatch.highlights("diff --git a/i.png b/i.png\nindex 1..2 100644\nBinary files a/i.png and b/i.png differ\n").isEmpty)
    #expect(UnifiedPatch.highlights("\u{0}\u{1}").isEmpty)
}

@Test func blankContextLineCounts() {
    // An editor or tool that trims trailing spaces leaves context lines empty.
    let patch = header + "@@ -1,3 +1,3 @@\n a\n\n-c\n+C\n"
    #expect(UnifiedPatch.highlights(patch) == [3: .modified])
}

@Test func malformedHunkHeaderStopsTinting() {
    let patch = header + "@@ garbage @@\n+a\n+b\n"
    #expect(UnifiedPatch.highlights(patch).isEmpty)
}

@Test func thirtyThousandLinePatchIsQuick() {
    // The runtime caps a patch at 256 KiB; 30,000 changed lines is about that.
    var patch = header + "@@ -1,15000 +1,30000 @@\n"
    for index in 0..<15_000 { patch += "-old \(index)\n+new \(index)\n+extra \(index)\n" }
    let clock = ContinuousClock()
    var result: [Int: LineHighlight] = [:]
    let elapsed = clock.measure { result = UnifiedPatch.highlights(patch) }
    #expect(result.count == 30_000)
    #expect(result[1] == .modified && result[2] == .added && result[29_999] == .modified && result[30_000] == .added)
    // Debug builds run it in tens of milliseconds; off the main actor in the app.
    #expect(elapsed < .seconds(1), "30,000-line patch took \(elapsed)")
}

// MARK: Selection of a project (FV3)

@Test func projectSelectionReconcilesWithItsProject() {
    var state = WorkspaceState()
    state.selection = .project("p")
    state.selectedPathByProjectID = ["p": "YQ==", "gone": "Yg=="]
    state.reconcile(projectIDs: ["p"], sessionIDs: [])
    #expect(state.selection == .project("p"))
    #expect(state.selectedPathByProjectID == ["p": "YQ=="])
    #expect(state.selection.mapProjectID == nil && state.selection.sessionID == nil)
    // New Task from a selected project starts in it.
    #expect(TaskCreationContext.resolve(selection: .project("p"), canvasScope: .allProjects).projectID == "p")
    state.reconcile(projectIDs: [], sessionIDs: [])
    #expect(state.selection == .none)
    #expect(state.selectedPathByProjectID.isEmpty)
}

@Test func filesRootAccessorsReadTheirOwnTables() {
    var state = WorkspaceState()
    state.setSelectedPath("YQ==", root: .session("s"))
    state.setSelectedPath("Yg==", root: .project("s"))
    // One row is selected in the whole Explorer.
    #expect(state.selectedPath(.session("s")) == nil && state.selectedPath(.project("s")) == "Yg==")
    state.setSelectedPath("YQ==", root: .session("s")); state.setSelectedPath(nil, root: .project("s"))
    #expect(state.selectedPath(.session("s")) == "YQ==" && state.selectedPath(.project("s")) == nil)
    state.setSelectedPath("Yg==", root: .session("t"))
    #expect(state.selectedPathBySessionID == ["t": "Yg=="])
    // The Explorer's folders (WB2) are the workbench's, per root, in the same way.
    var workbench = WorkbenchState()
    workbench.setExpanded("c3Jj", expanded: true, root: .project("s"))
    #expect(workbench.expandedDirs(.session("s")).isEmpty && workbench.expandedDirs(.project("s")) == ["c3Jj"])
    workbench.collapseAll(.project("s"))
    #expect(workbench.explorerExpanded["project:s"] == nil)
}

@Test func changesIDsMapToFilesIDsAndDeletedFilesHaveNoFile() throws {
    #expect(FilesNavigation.fileID(changesID: "untracked:YQ==") == "YQ==")
    #expect(FilesNavigation.fileID(changesID: "YQ==") == "YQ==")
    func file(_ status: String, index: String? = nil, worktree: String? = nil) throws -> ChangedFile {
        var fields = ["\"id\":\"YQ==\"", "\"path\":\"a\"", "\"status\":\"\(status)\"", "\"binary\":false"]
        if let index { fields.append("\"index_status\":\"\(index)\"") }
        if let worktree { fields.append("\"worktree_status\":\"\(worktree)\"") }
        return try JSONDecoder().decode(ChangedFile.self, from: Data("{\(fields.joined(separator: ","))}".utf8))
    }
    #expect(FilesNavigation.existsInWorkingTree(try file("M", worktree: "M")))
    #expect(FilesNavigation.existsInWorkingTree(try file("?")))
    #expect(!FilesNavigation.existsInWorkingTree(try file("D")))
    #expect(!FilesNavigation.existsInWorkingTree(try file("M", worktree: "D")))
    #expect(!FilesNavigation.existsInWorkingTree(try file("M", index: "D")))
    #expect(FilesNavigation.existsInWorkingTree(try file("A", index: "A", worktree: "M")))
}

@Test func evidenceKeepsItsRawPath() {
    let item = ArchitectureProofItem(evidenceID: "e", path: "a.swift", lines: 1...1, claim: nil, rawPath: Array("a.swift".utf8))
    #expect(item.rawPath == Array("a.swift".utf8))
}
