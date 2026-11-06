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

    /// TR1: nothing the runtime cut reads as clean.
    @Test func whatTheRuntimeCutIsSaidNeverLeftToReadAsClean() throws {
        let names: ([String]) -> String = { $0.map { $0.uppercased() }.joined(separator: " and ") }
        let value = try Coordination(json("""
            {"status": "complete", "tasks": [
               {"session": "a", "live": true, "overlay": {"files": 1}, "warnings": [], "warnings_total": 3,
                "pairs_unlisted": 2},
               {"session": "b", "live": true, "overlay": {"files": 1}, "warnings": [], "warnings_total": 0},
               {"session": "c", "live": true, "overlay": {"files": 1}, "warnings": [], "warnings_total": 0}],
             "pairs": [{"a": "a", "b": "b", "live": true, "paths": {"count": 1, "top": [], "delete_modify": 1}}],
             "truncated": true, "pairs_unlisted": 2,
             "unlisted_live": [{"a": "a", "b": "c", "forecast": {"result": "conflicts", "count": 2, "paths": [], "truncated": true}}],
             "dependencies_truncated": true}
            """))
        #expect(value?.task("a")?.pairsUnlisted == 2 && value?.dependenciesTruncated == true)
        // A's warnings were dropped for the budget: the pair's count still warns.
        let a = CoordinationNote(session: "a", partners: [:], coordination: value)
        #expect(a.deleteModifyWith == ["b": 1] && a.warns && a.deleteModify && !a.isEmpty && a.unchecked)
        // The cut pair's forecast (A and C) still says its conflict.
        #expect(a.forecastConflicts == ["c": 2])
        #expect(a.lines(names: names) == [
            "Merging with C is predicted to conflict in 2 files",
            "A file deleted by this task or B and changed by the other",
            "2 more warnings not shown",
            "What it has in common with 2 other tasks isn't listed (too many to list)",
            "Not every import was followed (too many changed files)",
        ])
        #expect(CoordinationNote(uncheckedOf: a).lines(names: names).count == 3)
        #expect(CoordinationNote(warningsOf: a).lines(names: names) == ["A file deleted by this task or B and changed by the other"])
        // C shares nothing listed, but the walk was cut: never empty; its cut
        // pair with A forecasts a conflict.
        let c = CoordinationNote(session: "c", partners: [:], coordination: value)
        #expect(!c.isEmpty && c.warns && c.lines(names: names) == [
            "Merging with A is predicted to conflict in 2 files", "Not every import was followed (too many changed files)"])
        // A task with no changes of its own isn't told about the walk's cut.
        let idle = try Coordination(json("""
            {"status": "complete", "tasks": [{"session": "d", "live": true, "overlay": {"files": 0}, "warnings": [],
              "warnings_total": 0}], "pairs": [], "truncated": false, "dependencies_truncated": true}
            """))
        #expect(CoordinationNote(session: "d", partners: [:], coordination: idle).isEmpty)
        // Warnings dropped with their pair cut too still warn.
        let dropped = try Coordination(json("""
            {"status": "complete", "tasks": [{"session": "e", "live": true, "overlay": {"files": 1}, "warnings": [],
              "warnings_total": 1}], "pairs": [], "truncated": true}
            """))
        let e = CoordinationNote(session: "e", partners: [:], coordination: dropped)
        #expect(e.warns && e.lines(names: names) == ["1 more warning not shown"])
        let links = CoordinationLink.between(["a", "b"], notes: ["a": a])
        #expect(links.first?.clash == true)
        // An older runtime's reply has none of these.
        let old = try Coordination(json(reply))
        #expect(old?.task("a")?.pairsUnlisted == 0 && old?.dependenciesTruncated == false)
        #expect(!CoordinationNote(session: "c", partners: [:], coordination: old).unchecked)
    }

    /// TR1b: a task's changed files whose imports weren't followed are said to it,
    /// and to the others with changes (their imports of it weren't followed).
    @Test func filesWhoseImportsWerentFollowedAreSaid() throws {
        let names: ([String]) -> String = { $0.map { $0.uppercased() }.joined(separator: " and ") }
        let value = try Coordination(json("""
            {"status": "complete", "tasks": [
               {"session": "a", "live": true, "overlay": {"files": 1500, "edges_unresolved": 476}, "warnings": [],
                "warnings_total": 0},
               {"session": "b", "live": true, "overlay": {"files": 2, "edges_unresolved": 0}, "warnings": [],
                "warnings_total": 0},
               {"session": "c", "live": true, "overlay": {"files": 0}, "warnings": [], "warnings_total": 0}],
             "pairs": [], "truncated": false, "dependencies_truncated": false}
            """))
        #expect(value?.task("a")?.edgesUnresolved == 476 && value?.task("c")?.edgesUnresolved == 0)
        let a = CoordinationNote(session: "a", partners: [:], coordination: value)
        #expect(a.unchecked && !a.warns && a.lines(names: names)
                == ["The imports of 476 changed files weren't followed (too many changed files)"])
        let b = CoordinationNote(session: "b", partners: [:], coordination: value)
        #expect(b.lines(names: names) == ["Not every import was followed (too many changed files)"])
        #expect(CoordinationNote(session: "c", partners: [:], coordination: value).isEmpty, "no changes of its own")
        #expect(CoordinationNote(uncheckedOf: a).unfollowedFiles == 476)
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

struct CoordinationForecastTests {
    @Test func forecastsDecodeAndComeFirst() throws {
        let value = try #require(try Coordination(json("""
            {"status": "complete", "truncated": false,
             "forecast": {"revision": 4, "stale": false, "computed_at": 1, "target_ref": "refs/heads/main", "target_commit": "abc"},
             "tasks": [{"session": "a", "live": true, "warnings": [],
                        "target_forecast": {"result": "conflicts", "count": 1, "paths": [{"path": "x.ts", "kinds": ["content"]}], "truncated": false}},
                       {"session": "b", "live": true, "warnings": [], "target_forecast": {"result": "clean"}},
                       {"session": "c", "live": true, "warnings": [], "target_forecast": {"result": "unavailable", "reason": "filtered_content"}}],
             "pairs": [{"a": "a", "b": "b", "live": true, "paths": {"count": 1, "top": ["x.ts"], "delete_modify": 0},
                        "forecast": {"result": "conflicts", "count": 2, "paths": [{"path": "x.ts", "kinds": ["content"]},
                                                                                  {"path": "y.ts", "kinds": ["content"]}], "truncated": false}},
                       {"a": "b", "b": "c", "live": true, "paths": {"count": 1, "top": ["z.ts"], "delete_modify": 0},
                        "forecast": {"result": "pending"}}]}
            """)))
        #expect(value.targetBranch == "main" && !value.forecastStale)
        #expect(value.task("a")?.targetForecast == .conflicts(count: 1, paths: ["x.ts"], truncated: false))
        #expect(value.task("c")?.targetForecast == .unavailable(reason: "filtered_content"))
        #expect(value.pairs[1].forecast == .pending && value.pairs[0].forecast?.conflicts == 2)
        let names: ([String]) -> String = { $0.map { $0.uppercased() }.joined(separator: " and ") }
        let a = CoordinationNote(session: "a", partners: ["f": ["b"]], coordination: value)
        #expect(a.lines(names: names) == ["Merging with B is predicted to conflict in 2 files",
                                          "Merging into 'main' is predicted to conflict in 1 file",
                                          "1 file also changed by B"])
        #expect(a.warns && !a.deleteModify)
        let c = CoordinationNote(session: "c", partners: [:], coordination: value)
        #expect(c.isEmpty, "a pending or unavailable forecast says nothing")
        // A predicted conflict makes the pair's link solid.
        let b = CoordinationNote(session: "b", partners: ["f": ["a"]], coordination: value)
        #expect(CoordinationLink.between(["a", "b"], notes: ["a": a, "b": b]).first?.clash == true)
        #expect(CoordinationNote(forecastsOf: a).lines(names: names).count == 2)
    }

    @Test func eachForecastSaysItselfInASentence() {
        #expect(Coordination.Forecast.clean.text == "Predicted to merge cleanly")
        #expect(Coordination.Forecast.pending.text == "Forecasting…")
        #expect(Coordination.Forecast.conflicts(count: 1, paths: [], truncated: false).text == "Predicted to conflict in 1 file")
        #expect(Coordination.Forecast.conflicts(count: 3, paths: [], truncated: false).text == "Predicted to conflict in 3 files")
        #expect(Coordination.Forecast.conflicts(count: 16, paths: [], truncated: true).text == "Predicted to conflict in at least 16 files")
        #expect(Coordination.Forecast.conflicts(count: 0, paths: [], truncated: false).text == "Predicted to conflict")
        #expect(Coordination.Forecast.unavailable(reason: "merge_driver_configured").text
                == "Not forecast: the repository configures a merge driver")
        #expect(Coordination.Forecast.unavailable(reason: "merge_failed: x").text == "Not forecast: Git couldn't compute it")
        #expect(Coordination.Forecast.unavailable(reason: "new_reason").text == "Not forecast: unavailable")
    }

    @Test func aMergeOrderDecodesAndSaysItself() throws {
        let value = try #require(try Coordination(json("""
            {"status": "complete", "tasks": [], "pairs": [], "truncated": false,
             "forecast": {"revision": 1, "stale": false, "computed_at": 1, "target_ref": "refs/heads/main", "target_commit": "x"},
             "merge_order": {"first": ["a", "c"], "unknown": ["e"],
                             "then": [{"session": "b", "conflicts": [{"with": "a", "count": 1}]},
                                      {"session": "d", "conflicts": [{"with": null, "count": 2}, {"with": "b", "count": 3}]}]}}
            """)))
        let order = try #require(value.mergeOrder)
        #expect(order.first == ["a", "c"] && order.unknown == ["e"] && order.then.count == 2)
        #expect(order.then[1].conflicts.first?.with == nil && order.then[1].conflicts.first?.count == 2)
        let names: ([String]) -> String = { $0.map { $0.uppercased() }.joined(separator: " and ") }
        #expect(CoordinationText.mergeOrder(order, branch: "main", names: names) == [
            "A and C first: they merge cleanly together",
            "Then B: conflicts with A in 1 file",
            "Then D: conflicts with 'main' in 2 files, B in 3 files",
            "Not forecast: E"])
        #expect(CoordinationText.mergeOrder(nil, branch: "main", names: names) == nil)
        // Nothing merges cleanly first, and a pair that couldn't be forecast.
        let rough = try #require(try Coordination(json("""
            {"status": "complete", "tasks": [], "pairs": [], "truncated": false,
             "merge_order": {"first": [], "unknown": [],
                             "then": [{"session": "a", "conflicts": [{"with": null, "count": 1}]},
                                      {"session": "b", "conflicts": [{"with": "a", "count": 0, "unknown": true}]}]}}
            """))?.mergeOrder)
        #expect(CoordinationText.mergeOrder(rough, branch: "main", names: names) == [
            "First A: conflicts with 'main' in 1 file",
            "Then B: may conflict with A (not forecast)"])
    }
}

struct FootprintTests {
    @Test func aFootprintDecodesAndSummarizesItsSystems() throws {
        let value = try #require(try SessionFootprint(json("""
            {"status": "complete", "session": "t", "revision": 3, "truncated": false, "next_cursor": null,
             "systems": [{"owner": "core", "added": 1, "modified": 1, "deleted": 0, "files_total": 2,
                          "files": [["core/a.ts", "modified"], ["core/new.ts", "added"]]},
                         {"owner": "web", "added": 1, "modified": 0, "deleted": 1, "files_total": 2, "files": []},
                         {"owner": null, "added": 2, "modified": 0, "deleted": 0, "files_total": 2, "files": []},
                         {"owner": "docs", "added": 1, "modified": 0, "deleted": 0, "files_total": 1, "files": []}]}
            """)))
        #expect(value.systems.map(\.owner) == ["core", "web", nil, "docs"] && value.systems[0].files == ["core/a.ts", "core/new.ts"])
        let name: (String?) -> String = { $0?.capitalized ?? "Other files" }
        #expect(FootprintText.summary(value, name: name) == "Core 2 · Web 2 · Other files 2 · +1 more")
        #expect(FootprintText.counts(value.systems[1]) == "1 added, 1 deleted")
        #expect(try SessionFootprint(json(#"{"status": "none", "session": "t", "systems": []}"#)) == nil)
        #expect(FootprintText.summary(nil, name: name) == nil)
        #expect(value.filesLimit == nil)
        // FU3: the files cut on its own, and a next page as "or more".
        let paged = try #require(try SessionFootprint(json("""
            {"status": "complete", "session": "t", "revision": 3, "truncated": true, "files_limit": 10000, "next_cursor": "3:4",
             "systems": [{"owner": "core", "added": 1, "modified": 0, "deleted": 0, "files_total": 1, "files": []},
                         {"owner": "web", "added": 1, "modified": 0, "deleted": 0, "files_total": 1, "files": []},
                         {"owner": "docs", "added": 1, "modified": 0, "deleted": 0, "files_total": 1, "files": []},
                         {"owner": "app", "added": 1, "modified": 0, "deleted": 0, "files_total": 1, "files": []}]}
            """)))
        #expect(paged.filesLimit == 10_000)
        #expect(FootprintText.summary(paged, name: name) == "Core 1 · Web 1 · Docs 1 · +1 or more")
    }

    @Test func definitionsBothChangedComeBeforeTheFiles() throws {
        let value = try #require(try Coordination(json("""
            {"status": "complete", "truncated": false,
             "tasks": [{"session": "a", "live": true, "warnings": []}, {"session": "b", "live": true, "warnings": []}],
             "pairs": [{"a": "a", "b": "b", "live": true, "paths": {"count": 1, "top": ["src/lib.py"], "delete_modify": 0},
                        "symbols": {"count": 2, "top": [{"path": "src/lib.py", "name": "alpha", "kind": "function"},
                                                         {"path": "src/lib.py", "name": "beta", "kind": "function"}]}}]}
            """)))
        #expect(value.pairs.first?.sharedSymbolCount == 2 && value.pairs.first?.sharedSymbols.map(\.name) == ["alpha", "beta"])
        let names: ([String]) -> String = { $0.map { $0.uppercased() }.joined(separator: " and ") }
        let a = CoordinationNote(session: "a", partners: ["f": ["b"]], coordination: value)
        #expect(a.lines(names: names) == ["2 definitions also changed by B: alpha, beta", "1 file also changed by B"])
        // A runtime before CO6 sends none.
        let old = try #require(try Coordination(json("""
            {"status": "complete", "truncated": false, "tasks": [],
             "pairs": [{"a": "a", "b": "b", "live": true, "paths": {"count": 1, "top": [], "delete_modify": 0}}]}
            """)))
        #expect(old.pairs.first?.sharedSymbolCount == 0 && old.pairs.first?.sharedSymbols.isEmpty == true)
    }

    /// FU1: a count the runtime's budget cut reads as a lower bound.
    @Test func definitionsPastTheBudgetReadAsAtLeast() throws {
        let value = try #require(try Coordination(json("""
            {"status": "complete", "truncated": false, "symbols_truncated": true,
             "tasks": [{"session": "a", "live": true, "warnings": []}, {"session": "b", "live": true, "warnings": []}],
             "pairs": [{"a": "a", "b": "b", "live": true, "paths": {"count": 1, "top": ["src/lib.py"], "delete_modify": 0},
                        "symbols": {"count": 2, "top": [{"path": "src/lib.py", "name": "alpha", "kind": "function"},
                                                         {"path": "src/lib.py", "name": "beta", "kind": "function"}]}}]}
            """)))
        #expect(value.symbolsTruncated)
        let names: ([String]) -> String = { $0.map { $0.uppercased() }.joined(separator: " and ") }
        let note = CoordinationNote(session: "a", partners: ["f": ["b"]], coordination: value)
        #expect(note.lines(names: names).first == "At least 2 definitions also changed by B: alpha, beta")
        #expect(CoordinationText.definitions(1, atLeast: false) == "one definition")
        #expect(CoordinationText.definitionsSentence(1, atLeast: true) == "At least one definition")
        #expect(CoordinationText.definitionsSentence(3, atLeast: false) == "3 definitions")
    }
}
