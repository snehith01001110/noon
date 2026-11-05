import Foundation
import Testing
@testable import AtlasCore

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

/// A reply as `project.coordination.read` gives it (CO1, CO2): A and B both
/// changed `src/shared.ts`; B deleted `src/gone.ts`, which A changed; B's
/// `src/b.ts` imports A's `src/a.ts` through `src/mid.ts`.
private let reply = """
{"status": "complete", "project_id": "p", "base_revision": 3, "depth": 2,
 "tasks": [
   {"session": "a", "live": true, "overlay": {"files": 3, "added": 0, "modified": 3, "deleted": 0, "stale": 0,
     "tracking_limited": false, "revision": 4},
    "warnings": [{"kind": "delete_modify", "other": "b", "count": 1, "deleted": 0, "paths": ["src/gone.ts"]}],
    "warnings_total": 1},
   {"session": "b", "live": true, "overlay": {"files": 3, "added": 0, "modified": 2, "deleted": 1, "stale": 1,
     "tracking_limited": false, "revision": 6},
    "warnings": [{"kind": "delete_modify", "other": "a", "count": 1, "deleted": 1, "paths": ["src/gone.ts"]}],
    "warnings_total": 1},
   {"session": "c", "live": false, "overlay": {"files": 1, "added": 1, "modified": 0, "deleted": 0, "stale": 0,
     "tracking_limited": false, "revision": 1}, "warnings": [], "warnings_total": 0}
 ],
 "pairs": [
   {"a": "a", "b": "b", "live": true, "paths": {"count": 2, "top": ["src/gone.ts", "src/shared.ts"], "delete_modify": 1},
    "dependencies": {"count": 1, "a_depends": 0, "b_depends": 1, "top": [
      {"dependent": "b", "file": "src/b.ts", "changed_by": "a", "depends_on": "src/a.ts",
       "via": ["src/b.ts", "src/mid.ts", "src/a.ts"]}]}}
 ],
 "truncated": false, "dependencies_truncated": false}
"""

struct CoordinationTests {
    @Test func aReplyDecodesItsTasksPairsAndDependencies() throws {
        let value = try #require(try Coordination(json(reply)))
        #expect(value.tasks.map(\.session) == ["a", "b", "c"])
        #expect(value.task("b")?.stale == 1 && value.task("c")?.live == false)
        #expect(value.task("b")?.warnings == [.init(kind: "delete_modify", other: "a", count: 1, deleted: 1, paths: ["src/gone.ts"])])
        let pair = try #require(value.pairs.first)
        #expect(pair.sharedCount == 2 && pair.deleteModify == 1 && pair.aDepends == 0 && pair.bDepends == 1)
        #expect(pair.dependencies.first?.via == ["src/b.ts", "src/mid.ts", "src/a.ts"])
        #expect(value.pairs(of: "c").isEmpty && pair.other(than: "a") == "b" && pair.other(than: "c") == nil)
    }

    @Test func noCodeGraphIsNoCoordination() throws {
        #expect(try Coordination(json(#"{"status": "none", "tasks": [], "pairs": []}"#)) == nil)
        #expect(throws: (any Error).self) { try Coordination(json(#"{"status": "complete"}"#)) }
    }

    /// A runtime before CO2 sends no dependencies: none are shown.
    @Test func aPairWithoutDependenciesHasNone() throws {
        let value = try #require(try Coordination(json("""
            {"status": "complete", "tasks": [], "pairs": [{"a": "a", "b": "b", "live": true,
              "paths": {"count": 1, "top": ["x"], "delete_modify": 0}}], "truncated": false}
            """)))
        #expect(value.pairs.first?.dependencyCount == 0 && value.pairs.first?.dependencies.isEmpty == true)
    }

    @Test func eachTaskSaysWhatItDidAgainstTheOther() throws {
        let value = try Coordination(json(reply))
        let names: ([String]) -> String = { $0.map { $0.uppercased() }.joined(separator: " and ") }
        // The app's own overlaps: A's shared.ts and gone.ts were changed by B too.
        let a = CoordinationNote(session: "a", partners: ["f1": ["b"], "f2": ["b"]], coordination: value)
        #expect(a.lines(names: names) == ["Changed a file B deleted", "2 files also changed by B", "Its changes are imported by B"])
        #expect(a.warns && a.deleteModifyPaths == ["b": ["src/gone.ts"]])
        let b = CoordinationNote(session: "b", partners: ["f1": ["a"]], coordination: value)
        #expect(b.lines(names: names) == ["Deleted a file A changed", "1 file also changed by A", "Imports changes by A"])
        #expect(b.dependencies.count == 1)
        let c = CoordinationNote(session: "c", partners: [:], coordination: value)
        #expect(c.isEmpty && c.lines(names: names).isEmpty && !c.warns)
        // Without the runtime's coordination only the shared files are said.
        // One file B and C changed too is one file (CO4a review).
        let alone = CoordinationNote(session: "a", partners: ["f1": ["b", "c"]], coordination: nil)
        #expect(alone.lines(names: names) == ["1 file also changed by B and C"])
        let two = CoordinationNote(session: "a", partners: ["f1": ["b", "c"], "f2": ["c", "a"]], coordination: nil)
        #expect(two.lines(names: names) == ["2 files also changed by B and C"] && two.shared == ["b": 1, "c": 2])
    }

    @Test func aChainIsSaidByFileNameAndTheCardSplitsWarningsFromImports() throws {
        let value = try Coordination(json(reply))
        let b = CoordinationNote(session: "b", partners: ["f1": ["a"]], coordination: value)
        #expect(CoordinationText.chain(try #require(b.dependencies.first)) == "b.ts → mid.ts → a.ts")
        let names: ([String]) -> String = { $0.joined(separator: ", ") }
        #expect(CoordinationNote(warningsOf: b).lines(names: names) == ["Deleted a file a changed"])
        #expect(CoordinationNote(importsOf: b).lines(names: names) == ["Imports changes by a"])
    }
}

struct CoordinationLinkTests {
    @Test func tokensOfTasksWhoseChangesMeetAreLinked() throws {
        let value = try Coordination(json(reply))
        let notes = Dictionary(uniqueKeysWithValues: ["a", "b", "c"].map { session in
            (session, CoordinationNote(session: session, partners: session == "c" ? [:] : ["f1": [session == "a" ? "b" : "a"]],
                                       coordination: value))
        })
        let links = CoordinationLink.between(["a", "b", "c"], notes: notes)
        #expect(links == [CoordinationLink(a: "a", b: "b", files: 1, clash: true, imports: true)])
        // Either note alone says it; a task without a note links nothing of its own.
        #expect(CoordinationLink.between(["b", "a"], notes: ["b": notes["b"]!]) ==
                [CoordinationLink(a: "b", b: "a", files: 1, clash: true, imports: true)])
        #expect(CoordinationLink.between(["c", "a"], notes: ["c": notes["c"]!]).isEmpty)
        // The earlier task without a note: the later one's still links them (CO4b review).
        #expect(CoordinationLink.between(["a", "b"], notes: ["b": notes["b"]!]) ==
                [CoordinationLink(a: "a", b: "b", files: 1, clash: true, imports: true)])
        // Only shared files: a link without a clash or imports.
        let shared = ["x": CoordinationNote(session: "x", partners: ["f": ["y"], "g": ["y"]], coordination: nil)]
        #expect(CoordinationLink.between(["x", "y"], notes: shared) ==
                [CoordinationLink(a: "x", b: "y", files: 2, clash: false, imports: false)])
    }
}
