import Foundation
import Testing
@testable import AtlasCore

// KB5: several cursors. "¦" is a cursor; "[" and "]" hold a selection (its head at "]", or
// at "[" when the "]" is doubled: "[abc]]").

private func text(_ string: String, ending: String = "\n") -> EditorText {
    EditorText(string as NSString, lines: LineStartIndex(string), lineEnding: ending)
}
/// Reads cursors out of marked text.
private func marked(_ string: String) -> (text: String, cursors: EditorCursors) {
    var plain = "", cursors: [EditorCursor] = [], open: Int?
    var rest = Substring(string)
    while let character = rest.first {
        rest.removeFirst()
        let at = plain.utf16.count
        switch character {
        case "¦": cursors.append(EditorCursor(at: at))
        case "[": open = at
        case "]":
            if rest.first == "]" { rest.removeFirst(); cursors.append(EditorCursor(anchor: at, head: open!)) } else { cursors.append(EditorCursor(anchor: open!, head: at)) }
            open = nil
        default: plain.append(character)
        }
    }
    return (plain, EditorCursors(cursors))
}
private func show(_ string: String, _ cursors: EditorCursors) -> String {
    let result = NSMutableString(string: string)
    for cursor in cursors.sorted.reversed() {
        if cursor.isCaret { result.insert("¦", at: cursor.head); continue }
        result.insert(cursor.head < cursor.anchor ? "]]" : "]", at: NSMaxRange(cursor.range))
        result.insert("[", at: cursor.range.location)
    }
    return result as String
}
private func apply(_ changes: [TextChange], to string: String) -> String { EditorEdit(changes: changes, selections: []).applied(to: string) }
private func type(_ typed: String, _ string: String) -> String {
    let (plain, cursors) = marked(string), edit = CursorEdit(cursors, typing: typed)
    return show(apply(edit.changes, to: plain), edit.cursors)
}

@Test func cursorsThatMeetAreOne() {
    // The older of two stays, and the main one is the first made.
    let cursors = EditorCursors([EditorCursor(at: 9), EditorCursor(at: 2), EditorCursor(anchor: 5, head: 3), EditorCursor(at: 2), EditorCursor(anchor: 4, head: 9)])
    #expect(cursors.all == [EditorCursor(anchor: 9, head: 3), EditorCursor(at: 2)])
    #expect(cursors.main.range == NSRange(location: 3, length: 6) && cursors.newest == EditorCursor(at: 2) && cursors.ranges.map(\.location) == [2, 3])
    // Selections side by side stay two; a cursor at a selection's edge joins it, whichever way it faces.
    #expect(EditorCursors(ranges: [NSRange(location: 0, length: 3), NSRange(location: 3, length: 3)]).all.count == 2)
    #expect(EditorCursors([EditorCursor(at: 3), EditorCursor(anchor: 3, head: 0)]).all == [EditorCursor(anchor: 3, head: 0)])
    #expect(EditorCursors([]).all == [EditorCursor(at: 0)])
    #expect(EditorCursors((0..<12_000).map { EditorCursor(at: $0 * 2) }).all.count == EditorCursors.limit)
    // The goal of ↑ ↓ stays only with a cursor that stays as it was.
    #expect(EditorCursors([EditorCursor(anchor: 1, head: 1, goal: 40), EditorCursor(anchor: 1, head: 1, goal: 9)]).all[0].goal == 40)
    let three = EditorCursors([EditorCursor(at: 8), EditorCursor(at: 1), EditorCursor(anchor: 3, head: 6)])
    #expect(three.touching(NSRange(location: 4, length: 1)) == [EditorCursor(anchor: 3, head: 6)] && three.touching(NSRange(location: 6, length: 2)).count == 2)
    #expect(three.touching(NSRange(location: 0, length: 0)).isEmpty && three.touching(NSRange(location: 0, length: 99)).count == 3)
    #expect(three.removing(at: 4)?.all.count == 2 && three.removing(at: 8)?.main == EditorCursor(at: 1) && three.removing(at: 7) == nil)
    #expect(EditorCursors(ranges: [NSRange(location: 1, length: 0)]).removing(at: 1) == nil)
}

@Test func typingAtEveryCursor() {
    #expect(type("x", "a¦b¦\n¦c") == "ax¦bx¦\nx¦c")
    #expect(type("🙂", "[one] [two]] ¦") == "🙂¦ 🙂¦ 🙂¦")
    #expect(type("", "[one] t[w]o ¦x") == "¦ t¦o ¦x")
    // Side by side: each has its own.
    #expect(type("-", "[ab][cd]") == "-¦-¦")
    // Pieces beyond the selections, overlapping: one deletion, one cursor.
    let (plain, cursors) = marked("one w¦or¦d ¦")
    let edit = CursorEdit(cursors, pieces: [NSRange(location: 4, length: 1), NSRange(location: 4, length: 3), NSRange(location: 8, length: 1)], texts: ["", "", ""])
    #expect(show(apply(edit.changes, to: plain), edit.cursors) == "one ¦d¦")
    // Nothing to delete at the start of the text: that cursor stays.
    let start = CursorEdit(marked("¦ab¦").cursors, pieces: [NSRange(location: 0, length: 0), NSRange(location: 1, length: 1)], texts: ["", ""])
    #expect(start.changes.count == 1 && show("a", start.cursors) == "¦a¦")
}

@Test func onePieceOfUndoForARunOfKeys() {
    // Random keys at random cursors: undoing a run gives the text before, redoing the text after.
    var random = SystemRandomNumberGenerator()
    for _ in 0..<300 {
        let before = String((0..<Int.random(in: 5...60, using: &random)).map { _ in "ab \n🙂é".randomElement(using: &random)! })
        var string = before
        func whole(_ offset: Int) -> Int { offset < (string as NSString).length ? (string as NSString).rangeOfComposedCharacterSequence(at: offset).location : offset }
        let length = (string as NSString).length
        var cursors = EditorCursors((0..<Int.random(in: 1...6, using: &random)).map { _ in
            let a = whole(Int.random(in: 0...length, using: &random)), b = whole(Int.random(in: 0...length, using: &random))
            return Bool.random(using: &random) ? EditorCursor(at: a) : EditorCursor(anchor: a, head: b)
        })
        let kind = [EditorRun.Kind.typing, .deletingBackward, .deletingForward].randomElement(using: &random)!
        var run: EditorRun?
        for _ in 0..<Int.random(in: 1...8, using: &random) {
            let now = string as NSString
            let pieces = cursors.sorted.map { cursor -> NSRange in
                guard cursor.isCaret, kind != .typing else { return cursor.range }
                if kind == .deletingBackward { return cursor.head > 0 ? now.rangeOfComposedCharacterSequence(at: cursor.head - 1) : cursor.range }
                return cursor.head < now.length ? now.rangeOfComposedCharacterSequence(at: cursor.head) : cursor.range
            }
            let edit = CursorEdit(cursors, pieces: pieces, texts: pieces.map { _ in kind == .typing ? ["x", "🙂", "\r\n"].randomElement(using: &random)! : "" })
            guard !edit.changes.isEmpty else { continue }
            if run == nil { run = EditorRun(edit.changes, in: now, kind: kind) } else if run?.extend(edit.changes, in: now, kind: kind) != true { break }
            string = apply(edit.changes, to: string); cursors = edit.cursors
        }
        guard let run else { continue }
        #expect(apply(run.undo, to: string) == before && apply(run.redo, to: before) == string)
    }
    // Typing goes on in the run; another kind, or another place, is a new one.
    let (plain, cursors) = marked("a¦ b¦"), first = CursorEdit(cursors, typing: "x")
    var run = EditorRun(first.changes, in: plain as NSString, kind: .typing)
    let second = CursorEdit(first.cursors, typing: "y")
    #expect(run.extend(second.changes, in: "ax bx", kind: .typing) && run.undo.map(\.range) == [NSRange(location: 1, length: 2), NSRange(location: 5, length: 2)])
    #expect(!run.extend(CursorEdit(cursors, typing: "z").changes, in: "axy bxy", kind: .typing) && !run.extend(second.changes, in: "ax bx", kind: .other))
}

@Test func pastingAndLineEnds() {
    #expect(text("").pasted("a\nb", at: 2) == ["a", "b"] && text("").pasted("a\nb\n", at: 2) == ["a", "b"] && text("").pasted("a\nb", at: 3) == ["a\nb", "a\nb", "a\nb"])
    #expect(text("", ending: "\r\n").pasted("a\nb", at: 2) == ["a", "b"] && text("", ending: "\r\n").pasted("a\nb", at: 1) == ["a\r\nb"])
    func ends(_ string: String) -> String { let (plain, cursors) = marked(string); return show(plain, text(plain).lineEnds(cursors)) }
    #expect(ends("o[ne\ntwo\nth]ree") == "one¦\ntwo¦\nth¦ree" && ends("[one\ntwo\n]three") == "one¦\ntwo¦\nthree")
    #expect(ends("[one] t¦wo") == "one¦ t¦wo" && ends("[a\r\nb]") == "a¦\r\nb¦" && ends("[\n]") == "¦\n")
}

@Test func theNextOneAndAll() throws {
    /// ⌘D pressed `times`.
    func press(_ string: String, _ times: Int, _ options: TextFindOptions = TextFindOptions(), moving: Bool = false) -> String {
        var (plain, cursors) = marked(string), search: OccurrenceSearch?
        let editor = text(plain)
        for _ in 0..<times {
            if let search, let next = editor.addingNext(search, to: cursors, moving: moving) { cursors = next; continue }
            guard search == nil, let found = editor.occurrences(of: cursors, like: options) else { continue }
            if found.selected != cursors { cursors = found.selected; search = found.search; continue }
            search = found.search
            if let search, let next = editor.addingNext(search, to: cursors, moving: moving) { cursors = next }
        }
        return show(plain, cursors)
    }
    // From a cursor: the word first, then whole words in the same case.
    #expect(press("fo¦o foobar Foo foo", 1) == "[foo] foobar Foo foo" && press("fo¦o foobar Foo foo", 2) == "[foo] foobar Foo [foo]")
    #expect(press("foo fo¦o foo", 3) == "[foo] [foo] [foo]" && press("foo fo¦o foo", 9) == "[foo] [foo] [foo]")
    // From a selection: as the find bar's switches say.
    #expect(press("[fo]o foobar Foo", 2) == "[fo]o [fo]obar [Fo]o" && press("[fo]o foobar Foo", 2, TextFindOptions(caseSensitive: true)) == "[fo]o [fo]obar Foo")
    // ⌘K ⌘D leaves one out.
    #expect(press("[a] a a", 1, moving: true) == "a [a] a")
    // Several with different texts: their words, and no more.
    #expect(press("o¦ne tw¦o one", 1) == "[one] [two] one" && press("o¦ne tw¦o one", 3) == "[one] [two] one")
    #expect(press(" ¦ ", 2) == " ¦ ")

    let (plain, cursors) = marked("one fo¦o foo FOO foot foo"), editor = text(plain)
    let found = try #require(editor.occurrences(of: cursors, like: TextFindOptions())), search = try #require(found.search)
    let all = try #require(editor.selectingAll(search, from: found.selected))
    #expect(show(plain, all) == "one [foo] [foo] FOO foot [foo]" && all.main.range == NSRange(location: 4, length: 3))
    // Itself, whatever its signs mean in an expression.
    let sign = text("a.b axb a.b"), dotted = try #require(sign.occurrences(of: EditorCursors(ranges: [NSRange(location: 0, length: 3)]), like: TextFindOptions(regex: true))?.search)
    #expect(sign.selectingAll(dotted, from: EditorCursors([EditorCursor(at: 0)]))?.all.count == 2)
}

@Test func boxes() {
    func box(_ string: String, _ from: (Int, Int), _ to: (Int, Int)) -> String {
        show(string, text(string).cursors(in: EditorBox(from: .init(line: from.0, column: from.1), to: .init(line: to.0, column: to.1))))
    }
    #expect(box("abcd\nabcd\nabcd", (0, 1), (2, 3)) == "a[bc]d\na[bc]d\na[bc]d" && box("abcd\nabcd", (1, 3), (0, 1)) == "a[bc]]d\na[bc]]d")
    // A short line has none; a line that ends inside has what there is; without a width all have one.
    #expect(box("abcd\na\nabc\n", (0, 2), (2, 4)) == "ab[cd]\na\nab[c]\n" && box("abcd\na\nabcd", (0, 2), (2, 2)) == "ab¦cd\na¦\nab¦cd")
    // Past every line: their ends.
    #expect(box("ab\nabc\n", (0, 9), (2, 12)) == "ab¦\nabc¦\n¦")
    // A tab goes to its stop, a wide letter takes two, CRLF stays outside.
    #expect(box("\tab\r\n    ab\r\n漢字ab", (0, 4), (2, 5)) == "\t[a]b\r\n    [a]b\r\n漢字[a]b")
    let editor = text("ab\n\tlonger\n🙂b")
    #expect(editor.corner(at: 4) == EditorBox.Corner(line: 1, column: 4) && editor.corner(at: 13) == EditorBox.Corner(line: 2, column: 2))
    let start = EditorBox(from: .init(line: 0, column: 1), to: .init(line: 0, column: 1))
    #expect(editor.moved(start, lines: 1).to == EditorBox.Corner(line: 1, column: 1) && editor.moved(start, lines: 9).to.line == 2 && editor.moved(start, lines: -9).to.line == 0)
    #expect(editor.moved(start, columns: 1).to.column == 2 && editor.moved(editor.moved(start, columns: 1), columns: 1).to.column == 2 && editor.moved(start, columns: -5).to.column == 0)
    #expect(editor.moved(editor.moved(start, lines: 1), columns: 9).to.column == 10)
}
