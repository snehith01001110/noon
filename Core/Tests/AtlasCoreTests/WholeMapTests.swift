import Foundation
import Testing
@testable import AtlasCore

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

@Test func wholeMapFilesDecodeColumnsRunsAndCursor() throws {
    let page = try WholeMapFiles(json("""
    {"status":"complete","generation":7,"publication_id":"sha256:p","head":"a","revision":12,"files_total":3,"first":0,
     "owners":["pkg:api","pkg:web"],"folders":["api","web/src"],"languages":["Python","TypeScript"],
     "runs":[[0,0,1],[1,1,1],[-1,2,1]],
     "files":[[0,"main.py",0,12,1],[1,"a.ts",1,40,2],[1,"notes.md",-1,9,-1]],
     "next_cursor":"12:3"}
    """))
    #expect(page.status == "complete" && page.revision == 12 && page.filesTotal == 3)
    #expect(page.runs == [.init(owner: 0, first: 0, count: 1), .init(owner: 1, first: 1, count: 1), .init(owner: nil, first: 2, count: 1)])
    #expect(page.files[1] == .init(folder: 1, name: "a.ts", language: 1, size: 40, lines: 2))
    #expect(page.files[2].language == nil && page.files[2].lines == nil)
    #expect(page.path(of: page.files[1]) == "web/src/a.ts")
    #expect(page.nextCursor == "12:3")
}

@Test func wholeMapFilesWithoutACodeGraphAndMalformedPages() throws {
    let none = try WholeMapFiles(json(#"{"status":"none"}"#))
    #expect(none.status == "none" && none.files.isEmpty && none.nextCursor == nil)
    // A folder index past the list, runs not covering the files, a bad cursor.
    for bad in [
        #"{"status":"complete","generation":1,"revision":1,"files_total":1,"first":0,"owners":[],"folders":[],"languages":[],"runs":[[-1,0,1]],"files":[[0,"a",-1,1,1]],"next_cursor":null}"#,
        #"{"status":"complete","generation":1,"revision":1,"files_total":1,"first":0,"owners":[],"folders":["x"],"languages":[],"runs":[],"files":[[0,"a",-1,1,1]],"next_cursor":null}"#,
        #"{"status":"complete","generation":1,"revision":1,"files_total":0,"first":0,"owners":[],"folders":[],"languages":[],"runs":[],"files":[],"next_cursor":7}"#,
    ] {
        #expect(throws: (any Error).self) { try WholeMapFiles(json(bad)) }
    }
}

@Test func wholeMapEdgesDecode() throws {
    let edges = try WholeMapEdges(json(#"{"revision":12,"edges":[[3,1,5,"exact"],[2,0,1,"likely"]],"truncated":true}"#))
    #expect(edges.revision == 12 && edges.truncated)
    #expect(edges.edges == [.init(source: 3, target: 1, count: 5, confidence: "exact"), .init(source: 2, target: 0, count: 1, confidence: "likely")])
    #expect(throws: (any Error).self) { try WholeMapEdges(json(#"{"revision":1,"edges":[[-1,0,1,"exact"]],"truncated":false}"#)) }
}

@Test func wholeMapFileSetsMergePagesTablesAndRuns() throws {
    let first = try WholeMapFiles(json("""
    {"status":"complete","generation":7,"publication_id":"sha256:p","revision":12,"files_total":4,"first":0,
     "owners":["pkg:api","pkg:web"],"folders":["api","web/src"],"languages":["Python","TypeScript"],
     "runs":[[0,0,1],[1,1,1]],
     "files":[[0,"main.py",0,12,1],[1,"a.ts",1,40,2]],
     "next_cursor":"12:2"}
    """))
    // The second page's tables differ: its own indexes are mapped onto the set's.
    let second = try WholeMapFiles(json("""
    {"status":"complete","generation":7,"revision":12,"files_total":4,"first":2,
     "owners":["pkg:web"],"folders":["web/src","docs"],"languages":["TypeScript"],
     "runs":[[0,2,1],[-1,3,1]],
     "files":[[0,"b.ts",0,8,1],[1,"notes.md",-1,9,-1]],
     "next_cursor":null}
    """))
    var set = try #require(WholeMapFileSet(first))
    #expect(!set.complete && set.publicationID == "sha256:p")
    let repeated = set.append(first), continued = set.append(second)
    #expect(!repeated, "a page that doesn't continue the set")
    #expect(continued && set.complete)
    #expect(set.folders == ["api", "web/src", "docs"] && set.languages == ["Python", "TypeScript"])
    #expect(set.runs == [.init(owner: "pkg:api", first: 0, count: 1), .init(owner: "pkg:web", first: 1, count: 2),
                         .init(owner: nil, first: 3, count: 1)], "a run split across pages is one run")
    #expect(set.files[2] == .init(folder: 1, name: "b.ts", language: 1, size: 8, lines: 1))
    #expect(set.path(of: 3) == "docs/notes.md")
    #expect(set.counts == ["pkg:api": 1, "pkg:web": 2])
    let past = set.append(second)
    #expect(!past, "nothing after the last page")

    // Another revision, or a later page first, never starts or continues a set.
    var moved = try #require(WholeMapFileSet(first))
    let other = try WholeMapFiles(json("""
    {"status":"complete","generation":7,"revision":13,"files_total":4,"first":2,"owners":[],"folders":[],"languages":[],
     "runs":[],"files":[],"next_cursor":null}
    """))
    let otherRevision = moved.append(other)
    #expect(!otherRevision && WholeMapFileSet(second) == nil)
    #expect(WholeMapFileSet(try WholeMapFiles(json(#"{"status":"none"}"#))) == nil)
}

@Test func wholeMapOverlaysDecodeAndTheFilesKeyIgnoresThem() throws {
    let live = try WholeMapLive(json("""
    {"status":"complete","revision":3,"sessions":[
      {"session":"s1","live":true,"revision":2,"overlay_digest":"x","tracking_limited":false,"listed_at":null,
       "files":[["src/a.ts","modified"],["src/new.ts","added"],["old.py","deleted"]],"truncated":false},
      {"session":"s2","live":false,"revision":0,"files":[],"truncated":true}]}
    """))
    #expect(live.sessions.count == 2 && live.sessions[0].files.map(\.change) == [.modified, .added, .deleted])
    #expect(live.sessions[1].truncated && !live.sessions[1].live)
    #expect(throws: (any Error).self) { try WholeMapLive(json(#"{"sessions":[{"session":"s","live":true,"revision":1,"files":[["a","renamed"]]}]}"#)) }
    let a = CodeGraphStatus(state: "complete", generation: 4, filesDone: 9, filesTotal: 9, overlays: 1)
    let b = CodeGraphStatus(state: "complete", generation: 4, filesDone: 9, filesTotal: 9, overlays: 5)
    #expect(a != b && a.filesKey == b.filesKey, "the overlays moving is no reason to read the files again")
}

@Test func wholeMapOverlayEdgesDecodeTheirInternedPaths() throws {
    // LM5d: `project.map.live_edges` pages.
    let page = try #require(try WholeMapLiveEdges(json("""
    {"status":"complete","session":"s1","revision":4,"stale":1,"paths":["src/a.ts","src/b.ts","src/new.ts"],
     "edges":[[0,1,2,"exact"],[0,2,1,"likely"],[2,1,1,"exact"]],"next_cursor":"4:3"}
    """)))
    #expect(page.session == "s1" && page.revision == 4 && page.stale == 1 && page.nextCursor == "4:3")
    #expect(page.edges.map { "\($0.source)>\($0.target)" } == ["src/a.ts>src/b.ts", "src/a.ts>src/new.ts", "src/new.ts>src/b.ts"])
    #expect(page.edges[0].count == 2 && !page.edges[0].likely && page.edges[1].likely)
    #expect(try WholeMapLiveEdges(json(#"{"status":"none"}"#)) == nil)
    // An index past the paths, a bad confidence or a short row is refused.
    for bad in [#"[[0,5,1,"exact"]]"#, #"[[0,0,1,"maybe"]]"#, #"[[0,0,1]]"#, #"[[0,0,0,"exact"]]"#] {
        #expect(throws: (any Error).self) {
            try WholeMapLiveEdges(json(#"{"status":"complete","session":"s","revision":1,"paths":["a"],"edges":"# + bad + "}"))
        }
    }
}
