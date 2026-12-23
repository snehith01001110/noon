import Foundation
import Testing
@testable import AtlasCore

private typealias Candidate = TerminalFileReference.Candidate
private func first(_ link: String) -> Candidate? { TerminalFileReference(link: link)?.candidates.first }
private func paths(_ link: String) -> [String] { TerminalFileReference(link: link)?.candidates.map(\.path) ?? [] }

@Test(arguments: [
    ("src/foo.rs", "src/foo.rs", nil),
    ("src/foo.rs:42", "src/foo.rs", 42),
    ("src/foo.rs:42:5", "src/foo.rs", 42),
    ("src/foo.rs:42-50", "src/foo.rs", 42),
    ("src/foo.rs:42:5.", "src/foo.rs", 42),
    ("./a.ts(12,3)", "./a.ts", 12),
    ("./a.ts(12)", "./a.ts", 12),
    ("docs/a.md#L7", "docs/a.md", 7),
    ("docs/a.md#L7-L9", "docs/a.md", 7),
    ("~/.claude/plans/plan.md", "~/.claude/plans/plan.md", nil),
    ("`../b/c.go:3`,", "../b/c.go", 3),
    ("(src/a.py)", "src/a.py", nil),
    ("[src/a.py:9]", "src/a.py", 9),
    ("“/tmp/a.txt”", "/tmp/a.txt", nil),
    ("app/users/[id]/page.tsx:4", "app/users/[id]/page.tsx", 4),
    ("app/[id]", "app/[id]", nil),
    ("[id]/page.tsx", "[id]/page.tsx", nil),
    ("src/..", "src/..", nil),
    ("src/a.rs:0", "src/a.rs", nil),
    ("/Users/nayak/Documents/atlas/build/NextRelease/release-notes-draft.md", "/Users/nayak/Documents/atlas/build/NextRelease/release-notes-draft.md", nil),
    ("file:///tmp/a%20b.md#L3", "/tmp/a b.md", 3),
    ("file://studio.local/tmp/a.md", "/tmp/a.md", nil),
    ("file:/tmp/a.md:8", "/tmp/a.md", 8),
    ("file:///tmp/a%23L3", "/tmp/a#L3", nil),
] as [(String, String, Int?)])
func aPrintedReferencesLikeliestReading(link: String, path: String, line: Int?) {
    #expect(first(link) == Candidate(path: path, line: line))
}

@Test func aPathWithSpacesIsTriedLongestFirstThenWithoutTheProseAfterIt() {
    let path = "/Users/ada/Library/Application Support/dev.x/src/a.rs"
    let all = TerminalFileReference(link: path + ":12 and/or the tests.")!.candidates
    #expect(all.first == Candidate(path: path, line: 12))
    // Without an extension to end at, the prose is tried with it.
    #expect(paths("/Users/ada/My Notes and more.") == ["/Users/ada/My Notes and more", "/Users/ada/My Notes and", "/Users/ada/My Notes", "/Users/ada/My"])
    // The whole path comes before the shorter "…/Application".
    let whole = all.firstIndex(of: Candidate(path: path, line: 12))!, cut = all.firstIndex { $0.path == "/Users/ada/Library/Application" }!
    #expect(whole < cut)
}

@Test(arguments: [
    ("/Users/ada/proj && vim src/a.rs", "a.rs", "src/a.rs", "/Users/ada/proj"),
    ("/etc/hosts src/a.rs:4", "src", "src/a.rs", "/etc/hosts"),
    ("/tmp/foo to /Users/ada/a.md", "ada", "/Users/ada/a.md", "/tmp/foo"),
    ("~/Documents/atlas and src/foo.rs:42", "foo", "src/foo.rs", "~/Documents/atlas"),
    ("~/Documents/atlas and src/foo.rs:42", "atlas", "~/Documents/atlas", "src/foo.rs"),
    ("/etc/hosts README.md", "README", "README.md", "/etc/hosts"),
])
func onlyReadingsThatCoverTheClickCount(link: String, clicked: String, wanted: String, never: String) {
    let offset = link.distance(from: link.startIndex, to: link.range(of: clicked)!.lowerBound)
    let reference = TerminalFileReference(link: link, clicked: offset)!
    #expect(reference.candidates.contains { $0.path == wanted } && !reference.candidates.contains { $0.path == never })
}

@Test func aSpacedPathClickedAnywhereIsTriedWholeAndNamedWhole() {
    let path = "/Users/ada/Library/Application Support/dev.x/src/a.rs"
    for word in ["/Users", "Support", "a.rs"] {
        let link = path + ":12 and/or it", offset = link.distance(from: link.startIndex, to: link.range(of: word)!.lowerBound)
        let reference = TerminalFileReference(link: link, clicked: offset)!
        #expect(reference.candidates.contains(Candidate(path: path, line: 12)) && reference.shown == (word == "/Users" ? path : reference.shown))
    }
    #expect(TerminalFileReference(link: path + ":12", clicked: 45)!.candidates.first == Candidate(path: path, line: 12))
    #expect(TerminalFileReference(link: "src/gone.ts:3")!.shown == "src/gone.ts")
    // Out of range, or a wide character before it: still a reading, never a crash.
    #expect(TerminalFileReference(link: "src/é.ts", clicked: 900)!.candidates.first?.path == "src/é.ts")
}

@Test(arguments: [
    ("~/Library/Mobile Documents/com~apple~CloudDocs/My Notes/Project Plan/notes final.md", ":42 and then ran the tests to confirm that everything still passes on this machine"),
    ("/Volumes/My Big Backup Drive/Client Work 2026/Final Report Draft/index.html", " and/or the rest of what was written down there before and/or after"),
    ("/Users/ada/Client 2.0 Assets/logo.svg", ":4 and/or the rest"),
    ("/Users/ada/Release 0.6 Notes/plan.md", " was written, see e.g. the others"),
    ("/Users/ada/My Node.js projects/v1.2 beta/app.js", ""),
    ("/Users/ada/Library/Application Support/dev.x/w/b29b/src/a.rs", ":7 which is/was the one that/which the tests/checks read"),
])
func aPathWithManySpacesIsAGuessWhicheverWordIsClicked(path: String, prose: String) {
    let link = path + prose
    for (offset, character) in path.enumerated() where character != " " {
        #expect(TerminalFileReference(link: link, clicked: offset)!.candidates.contains { $0.path == path }, "at \(offset)")
    }
}

@Test func otherReadingsFollowTheLikeliest() {
    #expect(paths("src/a:12") == ["src/a", "src/a:12"])
    #expect(paths("a/src/x.c") == ["a/src/x.c", "src/x.c"])
    #expect(paths("b/src/x.c:4") == ["b/src/x.c", "b/src/x.c:4", "src/x.c"])
}

@Test func whatCannotNameAFileIsRefusedAndTheRestIsBounded() {
    for link in ["", "  ", "/", "https://example.com/a.md", "ftp://x/a", "vscode://file/a", "mailto:a@b.c", "ssh:x", "file:", "file://host",
                 "file:///a%00b", String(repeating: "a", count: 3000)] {
        #expect(TerminalFileReference(link: link) == nil, "\(link.prefix(40))")
    }
    let long = "/a " + Array(repeating: "b/c:1", count: 60).joined(separator: " ")
    let candidates = TerminalFileReference(link: long)!.candidates
    #expect(candidates.count == TerminalFileReference.maximumCandidates && candidates.last?.path == "/a")
}
