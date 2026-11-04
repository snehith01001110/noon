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
