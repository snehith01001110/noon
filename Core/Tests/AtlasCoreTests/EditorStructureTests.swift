import Foundation
import Testing
@testable import AtlasCore

private func starts(_ text: String) -> [Int] { LineStartIndex(text).starts }
private func levels(_ text: String, unit: Int = 2) -> [Int] {
    let starts = starts(text)
    return EditorStructure.guideLevels(lines: 1...starts.count, in: text as NSString, starts: starts, unit: unit)
}

@Test func indentationIsLearnedFromTheText() {
    func found(_ text: String) -> EditorIndentation { EditorStructure.indentation(of: text as NSString, starts: starts(text)) }
    #expect(found("a {\n  b {\n    c\n  }\n}\n") == .spaces(2))
    #expect(found("a:\n    b:\n        c\n    d\n") == .spaces(4))
    #expect(found("a {\n\tb {\n\t\tc\n\t}\n}\n") == .tabs)
    // Nothing indented, and an empty file.
    #expect(found("a\nb\n") == .spaces(4) && found("") == .spaces(4))
    // A block comment's stars aren't a step.
    #expect(found("/**\n * one\n * two\n */\nf {\n    x\n}\n") == .spaces(4))
    #expect(EditorIndentation.spaces(2).title == "Spaces: 2" && EditorIndentation.tabs.title == "Tab Size: 4")
}

@Test func guidesRunThroughBlankLines() {
    #expect(levels("a {\n  b {\n\n    c\n\n  }\n\n}\n\nz\n") == [0, 1, 2, 2, 2, 1, 1, 0, 0, 0])
    // A tab counts to its stop.
    #expect(levels("a\n\tb\n \tc\n", unit: 4) == [0, 1, 1])
    // Asking for a blank line alone looks at the lines around it.
    let text = "a {\n    b\n\n\n    c\n}\n"
    #expect(EditorStructure.guideLevels(lines: 4...4, in: text as NSString, starts: starts(text), unit: 4) == [1])
}

@Test func theActiveGuideIsTheCaretsBlock() throws {
    // 1 a{  2 b{  3 c  4 }  5 }
    let found = levels("a {\n  b {\n    c\n  }\n}")
    #expect(found == [0, 1, 2, 1, 0])
    let inner = try #require(EditorStructure.activeGuide(caretLine: 3, levels: found, firstLine: 1))
    #expect(inner.level == 2 && inner.lines == 3...3)
    // On the line that opens or closes the block, the block's.
    #expect(EditorStructure.activeGuide(caretLine: 2, levels: found, firstLine: 1)?.level == 2)
    #expect(EditorStructure.activeGuide(caretLine: 5, levels: found, firstLine: 1)?.lines == 2...4)
    #expect(EditorStructure.activeGuide(caretLine: 9, levels: found, firstLine: 1) == nil)
    #expect(EditorStructure.activeGuide(caretLine: 1, levels: [0, 0], firstLine: 1) == nil)
}

@Test func theCaretsBlockIsFoundWhole() throws {
    let text = "a {\n" + String(repeating: "  b\n\n", count: 100) + "}\nz\n", lines = starts(text)
    func guide(_ line: Int, in text: String, _ lines: [Int]) -> (level: Int, lines: ClosedRange<Int>)? {
        EditorStructure.activeGuide(caretLine: line, in: text as NSString, starts: lines, unit: 2)
    }
    #expect(guide(1, in: text, lines)?.lines == 2...201 && guide(90, in: text, lines)?.lines == 2...201 && guide(203, in: text, lines) == nil)
    // A block longer than is looked through ends where the looking did.
    let long = "a {\n" + String(repeating: "  b\n", count: 5_000) + "}\n", many = starts(long)
    let found = try #require(guide(2_500, in: long, many))
    #expect(found.level == 1 && found.lines == (2_500 - EditorStructure.guideScan)...(2_500 + EditorStructure.guideScan))
}

@Test func bracketsMatchOutsideStringsAndComments() throws {
    let text = "f(a, [b], \")\") // )\n" as NSString
    // Without spans the string's bracket is taken; with them it is skipped.
    let plain = try #require(EditorStructure.matchingBrackets(at: 1, in: text))
    #expect(plain == (1, 11))
    let string = text.range(of: "\")\""), comment = text.range(of: "// )")
    func excluded(_ range: NSRange) -> [NSRange] { [string, comment].filter { NSIntersectionRange($0, range).length > 0 } }
    let coded = try #require(EditorStructure.matchingBrackets(at: 1, in: text, excluded: excluded))
    #expect(coded == (1, 13))
    // Just after a bracket counts too, from either end.
    #expect(try #require(EditorStructure.matchingBrackets(at: 14, in: text, excluded: excluded)) == (1, 13))
    #expect(try #require(EditorStructure.matchingBrackets(at: 8, in: text, excluded: excluded)) == (5, 7))
    // Inside the string, away from brackets, and an unmatched one.
    #expect(EditorStructure.matchingBrackets(at: 11, in: text, excluded: excluded) == nil)
    #expect(EditorStructure.matchingBrackets(at: 3, in: text, excluded: excluded) == nil)
    #expect(EditorStructure.matchingBrackets(at: 0, in: "(()" as NSString) == nil)
    #expect(EditorStructure.matchingBrackets(at: 0, in: "" as NSString) == nil)
    // Across several chunks, both ways; past the bound it gives up.
    let long = ("{" + String(repeating: "x{}\n", count: 5_000) + "}") as NSString
    #expect(try #require(EditorStructure.matchingBrackets(at: 0, in: long)) == (0, long.length - 1))
    #expect(try #require(EditorStructure.matchingBrackets(at: long.length, in: long)) == (0, long.length - 1))
    let endless = ("{" + String(repeating: "x", count: EditorStructure.bracketScan + 10_000) + "}") as NSString
    #expect(EditorStructure.matchingBrackets(at: 0, in: endless) == nil)
}

@Test func enclosingLinesStayPinned() {
    let text = """
    class A {
      func f(
        x: Int
      ) {
        if x {
          one

          two
        } else {
          three
        }
      }
      func g() {}
    }
    """
    let lines = starts(text), string = text as NSString
    func enclosing(_ line: Int) -> [Int] { EditorStructure.enclosingLines(ofLine: line, in: string, starts: lines) }
    // `) {` stands for the line its header began on.
    #expect(enclosing(6) == [1, 2, 5] && enclosing(7) == [1, 2, 5] && enclosing(10) == [1, 2, 9])
    #expect(enclosing(13) == [1] && enclosing(1).isEmpty && enclosing(99).isEmpty)
    func sticky(_ top: Int, limit: Int = 5) -> [Int] { EditorStructure.stickyLines(topLine: top, in: string, starts: lines, limit: limit) }
    #expect(sticky(1).isEmpty)
    // Pinned lines have all scrolled away, outermost first.
    for top in 1...lines.count {
        let pinned = sticky(top)
        #expect(pinned == pinned.sorted() && pinned.enumerated().allSatisfy { $1 < top + $0 }, "top \(top): \(pinned)")
    }
    #expect(sticky(6) == [1, 2] || sticky(6) == [1, 2, 5])
    #expect(sticky(6, limit: 1) == [1])
}

@Test func theCaretCanBeOnTheEmptyLastLine() {
    func caret(_ offset: Int, _ text: String) -> [Int] {
        let found = EditorStructure.caretLine(at: offset, in: text as NSString, lines: LineStartIndex(text))
        return [found.line, found.start]
    }
    #expect(caret(4, "ab\nc\n") == [2, 3] && caret(5, "ab\nc\n") == [3, 5])
    #expect(caret(4, "ab\nc") == [2, 3] && caret(0, "") == [1, 0] && caret(4, "ab\r\n") == [2, 4])
}

@Test func columnsCountCharactersAndTabStops() {
    let text = "ab\t😀x\n\ty" as NSString
    #expect(EditorStructure.column(of: 0, lineStart: 0, in: text) == 1)
    #expect(EditorStructure.column(of: 3, lineStart: 0, in: text) == 5) // the tab ends at column 4
    #expect(EditorStructure.column(of: 5, lineStart: 0, in: text) == 6) // one emoji, two units
    #expect(EditorStructure.column(of: 8, lineStart: 7, in: text) == 5)
}
