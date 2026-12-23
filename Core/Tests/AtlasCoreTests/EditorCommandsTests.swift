@testable import AtlasCore
import Foundation
import Testing

// KB1: the editor's line commands. "|" is a cursor and "‹…›" a selection.

private struct Marked: Equatable, CustomStringConvertible {
    var text: String
    var selections: [NSRange]

    init(text: String, selections: [NSRange]) { self.text = text; self.selections = selections }
    init(_ marked: String) {
        let plain = NSMutableString()
        var selections: [NSRange] = [], open: Int?
        for character in marked {
            switch character {
            case "|": selections.append(NSRange(location: plain.length, length: 0))
            case "‹": open = plain.length
            case "›": selections.append(NSRange(location: open!, length: plain.length - open!)); open = nil
            default: plain.append(String(character))
            }
        }
        text = plain as String; self.selections = selections
    }
    var description: String {
        let marked = NSMutableString(string: text)
        for selection in selections.reversed() {
            if selection.length == 0 { marked.insert("|", at: selection.location) } else {
                marked.insert("›", at: NSMaxRange(selection)); marked.insert("‹", at: selection.location)
            }
        }
        return (marked as String).debugDescription
    }
    func editor(_ ending: String = "\n", excluded: @escaping (NSRange) -> [NSRange] = { _ in [] }) -> EditorText {
        EditorText(text as NSString, lines: LineStartIndex(text), lineEnding: ending, excluded: excluded)
    }
}

/// Runs a command on marked text and compares with marked text ("nil": nothing changes).
private func expect(_ before: String, _ after: String?, ending: String = "\n", _ comment: Comment? = nil,
                    sourceLocation: SourceLocation = #_sourceLocation, _ command: (EditorText, [NSRange]) -> EditorEdit?) {
    let marked = Marked(before)
    let edit = command(marked.editor(ending), marked.selections)
    guard let after else { #expect(edit == nil, comment, sourceLocation: sourceLocation); return }
    guard let edit else { Issue.record("nothing changed", sourceLocation: sourceLocation); return }
    #expect(Marked(text: edit.applied(to: marked.text), selections: edit.selections) == Marked(after), comment, sourceLocation: sourceLocation)
}

private let slashes = FileLanguage.swift.comments!

@Test func deletingLines() {
    expect("one\ntw|o\nthree", "one\nth|ree") { $0.deleteLines($1) }
    expect("one\ntwo\nth|ree", "one\ntw|o") { $0.deleteLines($1) }
    expect("one|", "|") { $0.deleteLines($1) }
    expect("long line|\nx\n", "x|\n") { $0.deleteLines($1) }
    expect("a\n‹b\nc\n›d", "a\n|d", "a selection ending before d leaves d") { $0.deleteLines($1) }
    expect("a\nb\n|", "a\n|b", "the empty last line goes with the break before it") { $0.deleteLines($1) }
    expect("a|\nb\nc|\nd", "b|\nd|") { $0.deleteLines($1) }
    expect("a\r\nb|\r\nc", "a\r\nc|", ending: "\r\n") { $0.deleteLines($1) }
    expect("|", nil) { $0.deleteLines($1) }
}

@Test func cuttingAndCopyingWholeLines() {
    let one = Marked("a\n  b|c\nd")
    #expect(one.editor().copied(one.selections).text == "  bc\n")
    #expect(one.editor().copied(one.selections).wholeLines)
    expect("a\n  b|c\nd", "a\n|d") { $0.cut($1) }
    let last = Marked("a\nd|")
    #expect(last.editor().copied(last.selections).text == "d\n", "the last line is copied with a break")
    expect("a\nd|", "a|") { $0.cut($1) }
    let selected = Marked("‹ab›c ‹d›")
    #expect(selected.editor().copied(selected.selections).text == "ab\nd")
    #expect(!selected.editor().copied(selected.selections).wholeLines)
    expect("‹ab›c ‹d›", "|c |") { $0.cut($1) }
}

@Test func pastedLinesTakeTheFilesBreaks() {
    expect("a|\r\nb\r\n", "x\r\ny\r\na|\r\nb\r\n", ending: "\r\n") { $0.insertWholeLines("x\ny\n", $1) }
    expect("a|\nb\n", "x\ny\na|\nb\n") { $0.insertWholeLines("x\r\ny\r\n", $1) }
}

@Test func copyingLinesUpAndDown() {
    expect("a|b\nc", "ab\na|b\nc") { $0.copyLines($1, down: true) }
    expect("a|b\nc", "a|b\nab\nc") { $0.copyLines($1, down: false) }
    expect("x\nl|ast", "x\nlast\nl|ast") { $0.copyLines($1, down: true) }
    expect("‹a\nb\n›c", "a\nb\n‹a\nb\n›c") { $0.copyLines($1, down: true) }
    expect("‹a\nb\n›c", "‹a\nb\n›a\nb\nc") { $0.copyLines($1, down: false) }
    expect("a|\nb|", "a\na|\nb\nb|") { $0.copyLines($1, down: true) }
    expect("a|\r\nb", "a\r\na|\r\nb", ending: "\r\n") { $0.copyLines($1, down: true) }
}

@Test func movingLines() {
    expect("a|\nb\nc", "b\na|\nc") { $0.moveLines($1, down: true) }
    expect("a\nb|\nc", "b|\na\nc") { $0.moveLines($1, down: false) }
    expect("a\nb|", "b|\na", "the last line has no break to bring") { $0.moveLines($1, down: false) }
    expect("a|\nb", "b\na|") { $0.moveLines($1, down: true) }
    expect("a|\nb", nil) { $0.moveLines($1, down: false) }
    expect("a\nb|", nil) { $0.moveLines($1, down: true) }
    expect("x\n‹a\nb\n›c\nd", "x\nc\n‹a\nb\n›d") { $0.moveLines($1, down: true) }
    expect("a|\nx\nb|\ny", "x\na|\ny\nb|") { $0.moveLines($1, down: true) }
    expect("x\na|\ny\nb|", "a|\nx\nb|\ny") { $0.moveLines($1, down: false) }
    expect("a|\r\nb", "b\r\na|", ending: "\r\n") { $0.moveLines($1, down: true) }
}

@Test func insertingLines() {
    expect("    a|b\nc", "    ab\n    |\nc") { $0.insertLine($1, below: true) }
    expect("x\n\ta|b", "x\n\t|\n\tab") { $0.insertLine($1, below: false) }
    expect("a|", "a\r\n|", ending: "\r\n") { $0.insertLine($1, below: true) }
    expect("a|\nb|", "a\n|\nb\n|") { $0.insertLine($1, below: true) }
    expect("|", "\n|") { $0.insertLine($1, below: true) }
}

@Test func indenting() {
    expect("|a", "    |a") { $0.indentLines($1, by: .spaces(4)) }
    expect("  a|", "    a|", "to the next level, not four more") { $0.indentLines($1, by: .spaces(4)) }
    expect("‹a\n\nb›", "‹  a\n\n  b›", "an empty line stays empty") { $0.indentLines($1, by: .spaces(2)) }
    expect("|", "\t|") { $0.indentLines($1, by: .tabs) }
    expect("\ta|", "\t\ta|") { $0.indentLines($1, by: .tabs) }
    expect("      a|", "    a|") { $0.indentLines($1, by: .spaces(4), outdent: true) }
    expect("\ta|", "a|") { $0.indentLines($1, by: .spaces(4), outdent: true) }
    expect("a|", nil) { $0.indentLines($1, by: .spaces(4), outdent: true) }
    expect("‹  a\n    b\n›c", "‹a\n  b\n›c") { $0.indentLines($1, by: .spaces(2), outdent: true) }
}

@Test func lineComments() {
    expect("  a|", "  // a|") { $0.lineComments($1, syntax: slashes) }
    expect("  // a|", "  a|") { $0.lineComments($1, syntax: slashes) }
    expect("  //a|", "  a|") { $0.lineComments($1, syntax: slashes) }
    expect("‹  a\n\n    b›", "‹  // a\n\n  //   b›", "one column, blank lines passed over") { $0.lineComments($1, syntax: slashes) }
    expect("‹// a\nb›", "‹// // a\n// b›", "one plain line comments them all") { $0.lineComments($1, syntax: slashes) }
    expect("  |", "  // |") { $0.lineComments($1, syntax: slashes) }
    expect("// a|", "// // a|") { $0.lineComments($1, syntax: slashes, .add) }
    expect("‹// a\nb›", "‹a\nb›") { $0.lineComments($1, syntax: slashes, .remove) }
    expect("a|", nil) { $0.lineComments($1, syntax: slashes, .remove) }
    let html = FileLanguage.html.comments!
    expect("  <p>|", "  <!-- <p>| -->") { $0.lineComments($1, syntax: html) }
    expect("  ‹<p>›", "  <!-- ‹<p>› -->") { $0.lineComments($1, syntax: html) }
    expect("  <!-- <p>| -->", "  <p>|") { $0.lineComments($1, syntax: html) }
    let css = FileLanguage.css.comments!
    for text in ["‹/* a */\n.x { }\n/* b */›", "/* a */ color: red; /* b */|"] {
        expect(text, nil, "two comments aren't one") { $0.lineComments($1, syntax: css) }
        expect(text, nil) { $0.lineComments($1, syntax: css, .remove) }
        expect(text, nil, "and none goes around another") { $0.lineComments($1, syntax: css, .add) }
    }
    expect("‹/* a\n.x { }\nb */›", "‹a\n.x { }\nb›") { $0.lineComments($1, syntax: css) }
    expect("x = 1|", "# x = 1|") { $0.lineComments($1, syntax: FileLanguage.python.comments!) }
}

@Test func blockComments() {
    expect("a ‹b› c", "a /* ‹b› */ c") { $0.blockComments($1, syntax: slashes) }
    expect("a /* ‹b› */ c", "a ‹b› c") { $0.blockComments($1, syntax: slashes) }
    expect("a ‹/* b */› c", "a ‹b› c") { $0.blockComments($1, syntax: slashes) }
    expect("a|b", "a/* | */b") { $0.blockComments($1, syntax: slashes) }
    expect("a/* | */b", "a|b") { $0.blockComments($1, syntax: slashes) }
    expect("/* a */ b| /* c */", "/* a */ b/* | */ /* c */", "between two comments is in neither") { $0.blockComments($1, syntax: slashes) }
    expect("‹a\nb›", "/* ‹a\nb› */") { $0.blockComments($1, syntax: slashes) }
    expect("a|", nil) { $0.blockComments($1, syntax: FileLanguage.yaml.comments!) }
}

@Test func trimmingWhitespace() {
    expect("a  \n\t\nb|\nc \t", "a\n\nb|\nc") { $0.trimTrailingWhitespace($1) }
    expect("a  |  \r\nb", "a|\r\nb", ending: "\r\n") { $0.trimTrailingWhitespace($1) }
    expect("a|\n", nil) { $0.trimTrailingWhitespace($1) }
}

@Test func selectingLines() {
    func select(_ before: String, times: Int = 1) -> String {
        let marked = Marked(before)
        var selections = marked.selections
        for _ in 0..<times { selections = marked.editor().selectLines(selections) }
        return Marked(text: marked.text, selections: selections).description
    }
    #expect(select("a\nb|c\nd") == Marked("a\n‹bc\n›d").description)
    #expect(select("a\nb|c\nd\ne", times: 2) == Marked("a\n‹bc\nd\n›e").description)
    #expect(select("a|", times: 3) == Marked("‹a›").description)
}

@Test func homeGoesToTheTextThenTheStart() {
    let editor = Marked("x\n    abc").editor()
    #expect(editor.home(9) == 6)
    #expect(editor.home(6) == 2)
    #expect(editor.home(4) == 2)
    #expect(editor.home(2) == 6)
    #expect(Marked("abc").editor().home(0) == 0)
}

@Test func jumpingBetweenBrackets() {
    let text = "f(a, [b]) { c } g(\")\")"
    let quoted = (text as NSString).range(of: "\")\"")
    let editor = Marked(text).editor { NSIntersectionRange($0, quoted).length > 0 ? [quoted] : [] }
    #expect(editor.bracketJump(1) == 8)
    #expect(editor.bracketJump(9) == 1, "after a bracket counts as on it")
    #expect(editor.bracketJump(3) == 8, "inside: the end of the brackets around it")
    #expect(editor.bracketJump(0) == 1, "outside: the next bracket")
    #expect(editor.bracketJump(17) == (text as NSString).length - 1, "a bracket in a string doesn't count")
    #expect(Marked("none").editor().bracketJump(2) == nil)
}

@Test func expandingTheSelection() {
    let text = "x {\n  call(one, two)\n}\n"
    let editor = Marked(text).editor()
    var selection = (text as NSString).range(of: "ne,")
    selection.length = 0
    var seen: [String] = []
    for _ in 0..<12 {
        let next = editor.expanded(selection)
        if next == selection { break }
        #expect(next.length > selection.length && next.location <= selection.location && NSMaxRange(next) >= NSMaxRange(selection))
        selection = next
        seen.append((text as NSString).substring(with: next))
    }
    #expect(seen == ["one", "one, two", "(one, two)", "call(one, two)", "  call(one, two)\n", "\n  call(one, two)\n", "{\n  call(one, two)\n}",
                     "x {\n  call(one, two)\n}", text])
}

@Test func selectionsThatMeetBecomeOne() {
    func range(_ location: Int, _ length: Int) -> NSRange { NSRange(location: location, length: length) }
    #expect(EditorText.merged([range(5, 0), range(1, 3), range(5, 0)]) == [range(1, 3), range(5, 0)])
    #expect(EditorText.merged([range(1, 3), range(4, 0)]) == [range(1, 3)])
    #expect(EditorText.merged([range(1, 3), range(4, 2)]) == [range(1, 3), range(4, 2)])
    #expect(EditorText.merged([range(1, 5), range(2, 1)]) == [range(1, 5)])
}

/// Any command on any text: the changes are in order and apart, never split a character or
/// a CRLF, and the selections stay inside the text, in order and apart.
@Test func noCommandBreaksTheText() {
    var random = SystemRandomNumberGenerator()
    let pieces = ["a", " ", "\t", "// ", "/* ", " */", "{", "}", "(", ")", "é", "e\u{301}", "👩🏽‍💻", "x = 1"]
    let commands: [(String, (EditorText, [NSRange]) -> EditorEdit?)] = [
        ("delete", { $0.deleteLines($1) }), ("cut", { $0.cut($1) }), ("copy down", { $0.copyLines($1, down: true) }),
        ("copy up", { $0.copyLines($1, down: false) }), ("move down", { $0.moveLines($1, down: true) }), ("move up", { $0.moveLines($1, down: false) }),
        ("insert below", { $0.insertLine($1, below: true) }), ("insert above", { $0.insertLine($1, below: false) }),
        ("indent", { $0.indentLines($1, by: .spaces(4)) }), ("outdent", { $0.indentLines($1, by: .spaces(3), outdent: true) }), ("tabs", { $0.indentLines($1, by: .tabs) }),
        ("comment", { $0.lineComments($1, syntax: slashes) }), ("uncomment", { $0.lineComments($1, syntax: slashes, .remove) }),
        ("css", { $0.lineComments($1, syntax: FileLanguage.css.comments!) }), ("block", { $0.blockComments($1, syntax: slashes) }),
        ("python block", { $0.blockComments($1, syntax: FileLanguage.python.comments!) }), ("trim", { $0.trimTrailingWhitespace($1) }),
    ]
    for round in 0..<1_500 {
        let ending = ["\n", "\r\n", "\r"][round % 3]
        var text = ""
        for _ in 0..<Int.random(in: 0...14, using: &random) {
            text += Int.random(in: 0...3, using: &random) == 0 ? ending : pieces.randomElement(using: &random)!
        }
        let string = text as NSString
        // Places between whole characters, as a cursor's are.
        var places = [0]
        var at = 0
        while at < string.length { 
            at = NSMaxRange(string.rangeOfComposedCharacterSequence(at: at))
            // A cursor is never between "\r" and "\n".
            if at < string.length, string.character(at: at) == 10, string.character(at: at - 1) == 13 { continue }
            places.append(at)
        }
        let picked = (0..<Int.random(in: 1...4, using: &random)).map { _ -> NSRange in
            let ends = [places.randomElement(using: &random)!, places.randomElement(using: &random)!].sorted()
            return NSRange(location: ends[0], length: Bool.random(using: &random) ? 0 : ends[1] - ends[0])
        }
        let selections = EditorText.merged(picked)
        let editor = EditorText(string, lines: LineStartIndex(text), lineEnding: ending)
        for (name, command) in commands {
            guard let edit = command(editor, selections) else { continue }
            let context = "\(name) on \(Marked(text: text, selections: selections))"
            var last = 0
            for change in edit.changes {
                #expect(change.range.location >= last && NSMaxRange(change.range) <= string.length, "\(context): changes overlap")
                for edge in [change.range.location, NSMaxRange(change.range)] { #expect(places.contains(edge), "\(context): split a character at \(edge)") }
                last = NSMaxRange(change.range)
            }
            let after = edit.applied(to: text) as NSString
            var end = 0
            #expect(!edit.selections.isEmpty, "\(context): no cursor left")
            for selection in edit.selections {
                #expect(selection.location >= end && NSMaxRange(selection) <= after.length, "\(context): \(edit.selections) in \(after.length)")
                end = NSMaxRange(selection)
            }
            // Line breaks stay the file's own.
            if ending == "\r\n" { #expect(loneBreaks(after) == 0, "\(context): a lone break") }
        }
    }
}
private func loneBreaks(_ text: NSString) -> Int {
    var count = 0
    for index in 0..<text.length {
        let unit = text.character(at: index)
        if unit == 10, index == 0 || text.character(at: index - 1) != 13 { count += 1 }
        if unit == 13, index + 1 == text.length || text.character(at: index + 1) != 10 { count += 1 }
    }
    return count
}

@Test func manyCursorsAndChangesAreOnePass() {
    let text = String(repeating: "let a = 1  \n", count: 50_000)
    let index = LineStartIndex(text)
    let editor = EditorText(text as NSString, lines: index)
    let carets = index.starts.map { NSRange(location: $0, length: 0) }
    let clock = ContinuousClock()
    let time = clock.measure {
        #expect(editor.trimTrailingWhitespace(carets)?.changes.count == 50_000)
        #expect(editor.lineComments(carets, syntax: slashes)?.changes.count == 50_000)
    }
    #expect(time < .seconds(10), "50,000 cursors took \(time)")
}

@Test func aSelectionMovesWithAnEditElsewhere() {
    // "abcdef" with "cd" selected.
    let selection = NSRange(location: 2, length: 2)
    func after(_ location: Int, _ inserted: Int, replacing gone: Int = 0) -> NSRange {
        selection.moved(byEdit: NSRange(location: location, length: inserted), delta: inserted - gone)
    }
    #expect(after(0, 3) == NSRange(location: 5, length: 2) && after(0, 0, replacing: 1) == NSRange(location: 1, length: 2))
    #expect(after(5, 3) == selection && after(3, 2) == NSRange(location: 2, length: 4))
    #expect(after(0, 1, replacing: 6) == NSRange(location: 1, length: 0) && after(3, 0, replacing: 2) == NSRange(location: 2, length: 1))
}
