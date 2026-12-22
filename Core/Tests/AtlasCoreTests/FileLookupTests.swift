import Foundation
import Testing
@testable import AtlasCore

// WB3: the map inspector's paged "Files (N)" and Go to File's rows and scopes.

private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
private func page(_ paths: [String], publication: String = "pub", entity: String = "e", next: String? = nil) throws -> ArchitectureEntityFiles {
    try JSONValue.object([
        "publication_id": .string(publication), "entity_id": .string(entity),
        "files": .array(paths.map { .object(["id": .string(id($0)), "path": .string($0), "kind": .string("file"), "source": .bool(true)]) }),
        "next_cursor": next.map(JSONValue.string) ?? .null, "truncated": .bool(false), "observed_at": .number(1),
    ]).decode(ArchitectureEntityFiles.self)
}
private func session(_ id: String, state: SessionState = .running, created: Int64 = 1, archived: Bool = false) throws -> SessionRecord {
    try JSONValue.object([
        "id": .string(id), "project_id": .string("p"), "title": .string("Task"), "provider": .string("Shell"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/" + id),
        "branch": .string("atlas/" + id), "state": .string(state.rawValue), "created_at": .number(Double(created)),
        "attention": .bool(false), "draft_id": .null, "agent_state": .null, "archived": .bool(archived),
    ]).decode(SessionRecord.self)
}

@Test func entityFilesPageThroughWithTheFirstPagesPublication() throws {
    var listing = EntityFilesListing(projectID: "p", publicationID: "pub", entityID: "e")
    let first = try #require(listing.requested)
    #expect(first == EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "e", cursor: nil))
    #expect(listing.isLoading && !listing.canLoadMore && listing.count(fileCount: nil) == nil)
    let step1 = listing.loadMore()
    #expect(!step1, "a second request while one is waiting")
    let step2 = listing.apply(try page(["a/b.swift", "a/c.swift"], next: "c1"), for: first)
    #expect(step2)
    #expect(listing.files.map(\.path) == ["a/b.swift", "a/c.swift"] && listing.canLoadMore && !listing.isComplete)
    #expect(listing.count(fileCount: 4) == 4 && listing.count(fileCount: nil) == nil)
    let step3 = listing.loadMore()
    #expect(step3)
    let second = try #require(listing.requested)
    #expect(second.cursor == "c1" && second.publicationID == "pub" && second.entityID == "e")
    // A late reply for the first page changes nothing.
    let step4 = listing.apply(try page(["x"]), for: first)
    #expect(!step4)
    // A repeated file is listed once.
    let step5 = listing.apply(try page(["a/c.swift", "a/d.swift"]), for: second)
    #expect(step5)
    #expect(listing.files.map(\.path) == ["a/b.swift", "a/c.swift", "a/d.swift"] && listing.isComplete && !listing.canLoadMore)
    #expect(listing.count(fileCount: nil) == 3)
}

@Test func entityFilesFailuresAndRetry() throws {
    var listing = EntityFilesListing(projectID: "p", publicationID: "pub", entityID: "e")
    let first = try #require(listing.requested)
    let step6 = listing.fail(code: "operation_failed", detail: "Git inspection timed out", for: first)
    #expect(step6)
    #expect(listing.error?.hasPrefix("Couldn’t list this system’s files.") == true && !listing.isLoading)
    let step7 = listing.retry()
    #expect(step7 && listing.requested == first && listing.error == nil)
    let step8 = listing.apply(try page(["a"], next: "c1"), for: first)
    #expect(step8)
    let step9 = listing.loadMore()
    #expect(step9)
    let second = try #require(listing.requested)
    // The map changed under the cursor: Try Again starts again from the first page.
    let step10 = listing.fail(code: "stale_publication", detail: "stale", for: second)
    #expect(step10)
    #expect(listing.error == EntityFilesText.mapChanged && listing.restartOnRetry)
    let step11 = listing.retry()
    #expect(step11 && listing.requested?.cursor == nil && listing.files.isEmpty && listing.pagesRead == 0)
    // Another failed page keeps what was read and asks for the same page again.
    let again = try #require(listing.requested)
    let step12 = listing.apply(try page(["a"], next: "c1"), for: again)
    #expect(step12)
    let step13 = listing.loadMore()
    #expect(step13)
    let next = try #require(listing.requested)
    let step14 = listing.fail(code: nil, detail: "Runtime disconnected", for: next)
    #expect(step14)
    let step15 = listing.retry()
    #expect(step15 && listing.requested == next && listing.files.count == 1)
    // A page of another publication or entity says the map changed.
    let step16 = listing.apply(try page(["b"], publication: "other"), for: next)
    #expect(step16)
    #expect(listing.error == EntityFilesText.mapChanged && listing.files.count == 1)
    // A cursor that doesn't advance stops.
    let step17 = listing.retry()
    #expect(step17)
    let restarted = try #require(listing.requested)
    let step18 = listing.apply(try page(["a"], next: nil), for: restarted)
    #expect(step18 && listing.isComplete)
    var stuck = EntityFilesListing(projectID: "p", publicationID: "pub", entityID: "e")
    let stuckFirst = try #require(stuck.requested)
    let step19 = stuck.apply(try page(["a"], next: "c"), for: stuckFirst)
    let more = stuck.loadMore()
    #expect(step19 && more)
    let stuckNext = try #require(stuck.requested)
    let step20 = stuck.apply(try page([], next: "c"), for: stuckNext)
    #expect(step20 && stuck.error != nil)
    #expect(EntityFilesText.error(code: "unknown_entity", detail: "") .contains("no longer on the map"))
    #expect(EntityFilesText.error(code: "no_publication", detail: "").contains("isn’t ready"))
}

@Test func entityFilesStopAtTheirBound() throws {
    var listing = EntityFilesListing(projectID: "p", publicationID: "pub", entityID: "e")
    var serial = 0
    while let request = listing.requested {
        let paths = (0..<EntityFilesListing.pageSize).map { "f\(serial + $0)" }
        serial += paths.count
        let step21 = listing.apply(try page(paths, next: "c\(serial)"), for: request)
        #expect(step21)
        if !listing.loadMore() { break }
    }
    #expect(listing.files.count == EntityFilesListing.maximumFiles && listing.reachedLimit && !listing.canLoadMore)
    #expect(EntityFilesText.limit(listing.files.count).contains("Go to File"))
}

@Test func goToFileRowsMergeRecentDocuments() throws {
    let root = FilesRoot.project("p")
    let recents: [WorkbenchDocument] = [.file(root, fileID: id("src/z.swift")), .file(.session("s"), fileID: id("src/app.js")),
                                        .file(root, fileID: id("src/app.js"))]
    // No query: the recent documents, any root, most recent first.
    let empty = GoToFileList.rows(query: "  ", root: root, matches: [], recents: recents)
    #expect(empty.map(\.path) == ["src/z.swift", "src/app.js", "src/app.js"] && empty.map(\.root) == [root, .session("s"), root])
    #expect(empty.allSatisfy(\.recent) && empty[0].name == "z.swift" && empty[0].folder == "src")
    // Files outside every project aren't listed, nor do they use up rows (TL2).
    let outside = (0..<GoToFileList.limit).map { WorkbenchDocument.file(.computer(""), fileID: id("tmp/\($0)")) }
    #expect(GoToFileList.rows(query: "", root: root, matches: [], recents: outside + recents) == empty)
    // A query: matches best first, recent ones of the same root first (most recent first).
    let matches = [FileFindMatch(id: id("src/app.ts"), path: "src/app.ts", score: 90), FileFindMatch(id: id("src/app.js"), path: "src/app.js", score: 80),
                   FileFindMatch(id: id("lib/a.py"), path: "lib/a.py", score: 70), FileFindMatch(id: id("src/z.swift"), path: "src/z.swift", score: 10),
                   FileFindMatch(id: id("src/app.ts"), path: "src/app.ts", score: 90)]
    let rows = GoToFileList.rows(query: "a", root: root, matches: matches, recents: recents)
    #expect(rows.map(\.path) == ["src/z.swift", "src/app.js", "src/app.ts", "lib/a.py"])
    #expect(rows.map(\.recent) == [true, true, false, false] && rows.allSatisfy { $0.root == root })
    // In a task's workspace, the project's recent files don't count.
    let task = GoToFileList.rows(query: "a", root: .session("s"), matches: matches, recents: recents)
    #expect(task.map(\.path) == ["src/app.js", "src/app.ts", "lib/a.py", "src/z.swift"])
    #expect(GoToFileList.rows(query: "a", root: root, matches: (0..<40).map { FileFindMatch(id: id("f\($0)"), path: "f\($0)", score: 1) },
                              recents: []).count == GoToFileList.limit)
    #expect(GoToFileList.rows(query: "a", root: nil, matches: matches, recents: recents).isEmpty)
    let top = GoToFileList.Row(root: root, fileID: id("README"), path: "README", recent: false)
    #expect(top.name == "README" && top.folder == "")
    // The arrow keys stay inside the list.
    #expect(GoToFileList.move(nil, by: 1, in: rows) == rows[0].id)
    #expect(GoToFileList.move(rows[0].id, by: 1, in: rows) == rows[1].id)
    #expect(GoToFileList.move(rows[0].id, by: -1, in: rows) == rows[0].id)
    #expect(GoToFileList.move(rows[3].id, by: 1, in: rows) == rows[3].id)
    #expect(GoToFileList.move("gone", by: 1, in: rows) == rows[0].id && GoToFileList.move(nil, by: 1, in: []) == nil)
}

@Test func goToFileScopesPreferTheSelectedTask() throws {
    let sessions = [try session("old", created: 1), try session("new", created: 2), try session("ended", state: .exited),
                    try session("prep", state: .preparing), try session("gone", state: .exited), try session("arch", archived: true)]
    var found = GoToFileScopes.roots(scope: .allProjects, projectIDs: ["P", "q"], sessions: sessions, selectedSessionID: "ended", cleaned: ["gone"])
    #expect(found.roots == [.project("p"), .project("q"), .session("old"), .session("new"), .session("ended")])
    #expect(found.preferred == .session("ended"))
    found = GoToFileScopes.roots(scope: .project("q"), projectIDs: ["p", "q"], sessions: sessions, selectedSessionID: nil, cleaned: [])
    #expect(found.preferred == .project("q") && !found.roots.contains(.session("ended")))
    found = GoToFileScopes.roots(scope: .allProjects, projectIDs: ["p", "q"], sessions: [], selectedSessionID: "gone", cleaned: ["gone"])
    #expect(found.preferred == .project("p") && found.roots == [.project("p"), .project("q")])
    found = GoToFileScopes.roots(scope: .allProjects, projectIDs: [], sessions: [], selectedSessionID: "prep", cleaned: [])
    #expect(found.preferred == nil && found.roots.isEmpty)
    #expect(GoToFileText.summary(shown: 20, matched: 31, truncated: true, scanned: 250_000) == "20 of 31 matches · searched the first 250000 files")
    #expect(GoToFileText.summary(shown: 1, matched: 1, truncated: false, scanned: 3) == "1 match")
}

@Test func newTerminalStartsInAProjectFolderNeverATaskWorkspace() throws {
    let sessions = [try session("t1"), try session("arch", archived: true)]
    // A selected task: its project's folder, not its workspace, even when another project is scoped.
    #expect(GoToFileScopes.terminalRoot(scope: .project("q"), projectIDs: ["P", "q"], sessions: sessions, selectedSessionID: "t1") == .project("p"))
    #expect(GoToFileScopes.terminalRoot(scope: .allProjects, projectIDs: ["p", "q"], sessions: sessions, selectedSessionID: "arch") == .project("p"))
    // No task selected (or one unknown, or of a project not listed): the scoped project, else the first.
    #expect(GoToFileScopes.terminalRoot(scope: .project("Q"), projectIDs: ["p", "q"], sessions: sessions, selectedSessionID: nil) == .project("q"))
    #expect(GoToFileScopes.terminalRoot(scope: .project("q"), projectIDs: ["q"], sessions: sessions, selectedSessionID: "t1") == .project("q"))
    #expect(GoToFileScopes.terminalRoot(scope: .allProjects, projectIDs: ["p", "q"], sessions: [], selectedSessionID: "gone") == .project("p"))
    #expect(GoToFileScopes.terminalRoot(scope: .allProjects, projectIDs: [], sessions: sessions, selectedSessionID: "t1") == nil)
}

@Test func goToFileNarrowsAnOlderReplyLikeTheRuntime() {
    #expect(GoToFileList.stillMatches(query: "appdel", path: "Sources/AppDelegate.swift"))
    #expect(GoToFileList.stillMatches(query: "src app", path: "src/app.js"))
    #expect(!GoToFileList.stillMatches(query: "appdelegate", path: "src/app.js"))
    #expect(!GoToFileList.stillMatches(query: "ba", path: "ab"))
    #expect(GoToFileList.stillMatches(query: "", path: "anything"))
}
