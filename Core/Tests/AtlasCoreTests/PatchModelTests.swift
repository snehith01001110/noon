import Foundation
import Testing
@testable import AtlasCore

// PL8: one file's patch parsed for Changes, on patches real Git printed
// (scripts/make_patch_corpus.sh, with the runtime's diff arguments).

private func corpus(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "patch", subdirectory: "Fixtures/Patches"))
    return try String(contentsOf: url, encoding: .utf8)
}

@Test func twoHunksFarApartKeepTheirNumbersAndTheGapsBetween() throws {
    let file = PatchFile.parse(try corpus("long-txt"))
    #expect(file.oldPath == "long.txt" && file.newPath == "long.txt" && !file.isNew && !file.isBinary)
    #expect(file.hunks.count == 2 && file.added == 2 && file.removed == 2)
    let first = file.hunks[0]
    #expect(first.oldStart == 2 && first.oldCount == 7 && first.newStart == 2 && first.newCount == 7 && first.section == "line 1")
    #expect(first.lines.first == PatchLine(kind: .context, old: 2, new: 2, text: "line 2"))
    let changed = first.lines.filter { $0.kind != .context }
    #expect(changed.map(\.kind) == [.removed, .added] && changed[0].old == 5 && changed[0].new == nil && changed[1].new == 5)
    // The words that changed: "5" became "five, changed".
    #expect(changed[0].marks == [5..<6])
    #expect(changed[1].marks.map { Array(changed[1].text.utf8)[$0].count } == [13])
    // One line before the first hunk, 38 between the two (lines 9–46).
    #expect(file.gap(before: 0) == PatchGap(hunk: 0, newStart: 1, count: 1, oldStart: 1))
    #expect(file.gap(before: 1) == PatchGap(hunk: 1, newStart: 9, count: 38, oldStart: 9))
    #expect(file.lineCount == 16)
}

@Test func newDeletedModeRenameBinaryNoNewlineAndCRLFAreRead() throws {
    let added = PatchFile.parse(try corpus("added-txt"))
    #expect(added.isNew && added.oldPath == nil && added.newPath == "added.txt" && added.newMode == "100644")
    #expect(added.hunks.count == 1 && added.added == 2 && added.hunks[0].lines.allSatisfy { $0.kind == .added && $0.old == nil })
    #expect(added.gap(before: 0) == nil)
    let deleted = PatchFile.parse(try corpus("deleted-txt"))
    #expect(deleted.isDeleted && deleted.newPath == nil && deleted.removed == 2 && deleted.gap(before: 0) == nil)
    let mode = PatchFile.parse(try corpus("script-sh"))
    #expect(mode.modeChange == "100644 → 100755" && mode.hunks.isEmpty)
    let rename = PatchFile.parse(try corpus("rename"))
    #expect(rename.isRename && rename.oldPath == "old-name.txt" && rename.newPath == "new-name.txt" && rename.hunks.isEmpty)
    let binary = PatchFile.parse(try corpus("blob-bin"))
    #expect(binary.isBinary && binary.hunks.isEmpty)
    let tail = PatchFile.parse(try corpus("tail-txt"))
    #expect(tail.hunks[0].lines.map(\.noNewline) == [true, true])
    #expect(tail.hunks[0].lines[1].marks.count == 1, "\"the\" was added")
    let crlf = PatchFile.parse(try corpus("crlf-txt"))
    let lines = crlf.hunks[0].lines
    #expect(lines.allSatisfy(\.crlf) && lines.map(\.text) == ["one", "two", "TWO", "three"])
    // A whole word replaced: no shared word, so no marks (two different lines).
    #expect(lines[1].marks.isEmpty && lines[2].marks.isEmpty)
}

@Test func syntaxSpansOnThePatchLandOnEachLinesText() throws {
    let patch = try corpus("main-rs")
    // The runtime's spans are byte offsets into the patch: colour every "let".
    var spans: [HighlightSpan] = []
    var search = patch.utf8.startIndex
    while let found = patch[search...].range(of: "let") {
        let start = patch.utf8.distance(from: patch.utf8.startIndex, to: found.lowerBound)
        spans.append(HighlightSpan(start: start, end: start + 3, kind: .keyword))
        search = found.upperBound
    }
    let file = PatchFile.parse(patch, spans: spans)
    let lets = file.hunks.flatMap(\.lines).filter { $0.text.contains("let") }
    #expect(lets.count == 3)
    for line in lets {
        let range = try #require(line.syntax.first).range
        #expect(String(decoding: Array(line.text.utf8)[range], as: UTF8.self) == "let" && line.syntax.first?.kind == .keyword)
    }
    #expect(file.hunks.flatMap(\.lines).filter { !$0.text.contains("let") }.allSatisfy { $0.syntax.isEmpty })
}

@Test func untrackedFilesAndLimitsOnWordMarks() {
    let file = PatchFile.parse("New file: notes.md\n+one\n+two\n\\ No newline at end of file\n")
    #expect(file.isNew && file.newPath == "notes.md" && file.hunks.count == 1 && file.hunks[0].newCount == 2)
    #expect(file.hunks[0].lines.map(\.new) == [1, 2] && file.hunks[0].lines[1].noNewline)
    // Past 2,000 characters a line, no marks.
    let long = String(repeating: "a ", count: 1_001)
    let marked = PatchFile.parse("@@ -1 +1 @@\n-\(long)x\n+\(long)y\n")
    #expect(marked.hunks[0].lines.allSatisfy { $0.marks.isEmpty })
    // Within it, the one changed word.
    let (old, new) = WordMarks.marks("let total = price * count;", "let total = price * amount;")
    #expect(old == [20..<25] && new == [20..<26])
    // A truncated patch keeps what it has.
    let cut = PatchFile.parse("@@ -1,5 +1,5 @@\n a\n-b\n+c\n", truncated: true)
    #expect(cut.truncated && cut.hunks[0].lines.count == 3)
}

// PL9: side by side.
@Test func sideBySidePairsRemovedWithAddedLinesAndContextWithItself() throws {
    let hunk = PatchFile.parse("@@ -1,6 +1,6 @@\n a\n-b\n-c\n+B\n d\n+e\n+f\n-g\n").hunks[0]
    let rows = hunk.pairs.map { ($0.left?.text, $0.left?.old, $0.right?.text, $0.right?.new) }
    #expect(rows.count == 7)
    #expect(rows[0] == ("a", 1, "a", 1))
    #expect(rows[1] == ("b", 2, "B", 2) && rows[2] == ("c", 3, nil, nil), "two removed, one added: the extra faces nothing")
    #expect(rows[3] == ("d", 4, "d", 3))
    #expect(rows[4] == (nil, nil, "e", 4) && rows[5] == (nil, nil, "f", 5), "added with nothing removed before")
    #expect(rows[6] == ("g", 5, nil, nil), "a removal after them stands alone")
    // A removal after them stands alone on the left.
    let tail = PatchFile.parse("@@ -1,2 +1,1 @@\n a\n-g\n").hunks[0].pairs
    #expect(tail.count == 2 && tail[1].left?.text == "g" && tail[1].right == nil)
    // On the corpus, every line appears once on its side, in order.
    let file = PatchFile.parse(try corpus("main-rs"))
    for hunk in file.hunks {
        #expect(hunk.pairs.compactMap(\.left).map(\.old) == hunk.lines.filter { $0.kind != .added }.map(\.old))
        #expect(hunk.pairs.compactMap(\.right).map(\.new) == hunk.lines.filter { $0.kind != .removed }.map(\.new))
    }
}
