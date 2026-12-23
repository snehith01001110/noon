import Foundation
import Testing
@testable import AtlasCore

// KB6: folding.

private func text(_ string: String) -> EditorText { EditorText(string as NSString, lines: LineStartIndex(string)) }
/// The regions as "first-last", lines from 1 as the editor numbers them.
private func regions(_ string: String, offSide: Bool = false) -> [String] {
    text(string).foldRegions(offSide: offSide).map { "\($0.lowerBound + 1)-\($0.upperBound + 1)" }
}
/// What stays in sight, folds marked "⋯".
private func shown(_ string: String, _ folds: EditorFolds) -> String {
    let result = NSMutableString(string: string)
    for range in folds.hidden.reversed() { result.replaceCharacters(in: range, with: "⋯") }
    return result as String
}
private let code = """
struct A {
    func one() {
        if x {
            y()
        }

        z()
    }

    let b = [
        1,
    ]
}
let c = 2

"""

@Test func linesFoldByIndentation() {
    #expect(regions(code) == ["1-12", "2-7", "3-4", "10-11"])
    #expect(regions("") == [] && regions("a") == [] && regions("a\nb\n") == [] && regions("\n\n") == [])
    // To the end of the text; the empty line after its last break stays.
    #expect(regions("a\n  b\n") == ["1-2"] && regions("a\n  b") == ["1-2"] && regions("a\r\n\tb\r\n\r\n") == ["1-3"])
    // Without closing lines, the empty lines after a block aren't its own.
    let python = "def a():\n    b\n\n    c\n\n\ndef d():\n    e\n"
    #expect(regions(python) == ["1-6", "7-8"] && regions(python, offSide: true) == ["1-4", "7-8"])
    // A tab goes to the next stop of 4.
    #expect(regions("  a\n\tb\n   c\n") == ["1-3"])
}

@Test func markedRegionsFoldToTheirEnd() {
    #expect(regions("// #region One\na\n  b\nc\n// #endregion\nd\n") == ["1-5", "2-3"])
    #expect(regions("a {\n  //#region\n  b\n  //#region\n  c\n  //#endregion\n  //#endregion\n}\n") == ["1-7", "2-7", "4-6"])
    for (open, close) in [("#region", "#endregion"), ("# region x", "# endregion"), ("#pragma region", "#pragma endregion"), ("<!-- #region -->", "<!-- #endregion -->"),
                          ("/* #region */", "/* #endregion */"), ("-- #region", "-- #endregion"), ("//   #region", "//#endregion")] {
        #expect(regions("\(open)\na\n\(close)\nb\n") == ["1-3"], "\(open)")
    }
    // Words like it, and one without its other half, are lines like any other.
    for line in ["// region", "#regions", "region", "// see #region", "#region_a"] { #expect(regions("\(line)\na\n#endregion\n") == [], "\(line)") }
    #expect(regions("// #region\na\n  b\n") == ["2-3"])
}

/// The same found another way: line by line, each looking down for where it ends.
@Test func regionsAreWhatEachLineFindsBelowIt() {
    var random = SystemRandomNumberGenerator()
    for _ in 0..<400 {
        let lines = (0..<Int.random(in: 1...30, using: &random)).map { _ in
            Int.random(in: 0...4, using: &random) == 0 ? [("", nil), ("  ", nil)].randomElement(using: &random)! : { ($0 == 0 ? "x" : String(repeating: " ", count: $0) + "x", $0) }(Int.random(in: 0...6, using: &random)) as (String, Int?)
        }
        for offSide in [false, true] {
            var found: [String] = []
            for (line, (_, indent)) in lines.enumerated() {
                guard let indent else { continue }
                let below = lines.indices.dropFirst(line + 1), next = below.first { lines[$0].1.map { $0 <= indent } ?? false } ?? lines.count
                var last = next - 1
                if offSide { while last > line, lines[last].1 == nil { last -= 1 } }
                if below.contains(where: { $0 < next && lines[$0].1 != nil }) { found.append("\(line + 1)-\(last + 1)") }
            }
            let string = lines.map(\.0).joined(separator: "\n") + "\n"
            #expect(regions(string, offSide: offSide) == found, "\(string.debugDescription)")
        }
    }
}

private func press(_ commands: [FoldCommand], at line: Int, in string: String = code) -> String {
    let text = text(string), regions = text.foldRegions()
    var folds = EditorFolds()
    for command in commands { folds = text.folds(folds, command, at: [NSRange(location: text.start(line - 1), length: 0)], regions: regions) }
    return shown(string, folds)
}

@Test func theShortcutsFoldAsVSCodeDoes() {
    let all = "struct A {⋯\n}\nlet c = 2\n"
    let one = code.replacingOccurrences(of: "\n        if x {\n            y()\n        }\n\n        z()", with: "⋯")
    let inner = code.replacingOccurrences(of: "\n            y()", with: "⋯")
    #expect(press([.fold], at: 4) == inner && press([.fold], at: 5) == one && press([.fold], at: 2) == one && press([.fold], at: 14) == code)
    // Again: what that is in.
    #expect(press([.fold, .fold], at: 4) == one && press([.fold, .fold, .fold], at: 4) == all && press([.fold, .fold, .fold, .fold], at: 4) == all)
    // Opened from its line only; what is folded inside stays so.
    #expect(press([.fold, .fold, .unfold], at: 5) == all && press([.fold, .unfold], at: 2) == code)
    #expect(press([.foldWithin, .unfold], at: 2) == inner && press([.foldWithin, .unfoldWithin], at: 2) == code)
    #expect(press([.foldAll], at: 14) == all && press([.foldAll, .unfoldAll], at: 1) == code)
    #expect(press([.foldAll, .unfold], at: 1) == "struct A {\n    func one() {⋯\n    }\n\n    let b = [⋯\n    ]\n}\nlet c = 2\n")
    #expect(press([.toggle], at: 3) == inner && press([.toggle, .toggle], at: 3) == code && press([.toggle], at: 7) == one)
    #expect(press([.level(1)], at: 14) == all && press([.level(3)], at: 14) == inner)
    // Not what the cursor is in.
    #expect(press([.level(1)], at: 4) == code && press([.level(2)], at: 4) == code.replacingOccurrences(of: "\n        1,", with: "⋯"))
}

@Test func foldsMoveWithTheText() {
    let text = text("a\nb {\n  c\n  d\n}\ne\n"), fold = text.fold(1...3)
    #expect(fold == EditorFold(start: 5, end: 13))
    func after(_ location: Int, _ length: Int, _ new: Int, breaks: Bool = false, joined: Bool = false) -> (EditorFold?, Bool) {
        var folds = EditorFolds([fold])
        folds.edited(NSRange(location: location, length: length), length: new, breaks: breaks, joined: joined)
        return (folds.all.first, folds.isStale)
    }
    #expect(after(0, 1, 3) == (EditorFold(start: 7, end: 15), false) && after(0, 1, 3, breaks: true) == (EditorFold(start: 7, end: 15), false))
    // At the end of the line that stays; a new line there would be its own.
    #expect(after(5, 0, 2) == (EditorFold(start: 7, end: 15), false) && after(5, 0, 2, breaks: true) == (nil, true))
    // All of that line went, with the break before it: another is above. Or only that break.
    #expect(after(1, 4, 0, joined: true) == (nil, true) && after(1, 1, 0, joined: true) == (EditorFold(start: 4, end: 12), false))
    // Inside, after, across either edge, and all of it.
    #expect(after(8, 1, 4) == (EditorFold(start: 5, end: 16), true) && after(14, 1, 9) == (fold, true) && after(16, 1, 9) == (fold, false))
    #expect(after(4, 2, 0) == (nil, true) && after(5, 1, 0) == (nil, true) && after(12, 3, 0) == (nil, true) && after(13, 1, 0) == (nil, true))
    #expect(after(2, 12, 0) == (nil, true) && after(5, 8, 0) == (nil, true))
    // What is to be laid out again moves on with later edits.
    var folds = EditorFolds([fold])
    folds.edited(NSRange(location: 13, length: 1), length: 0, breaks: false, joined: true)
    folds.edited(NSRange(location: 0, length: 0), length: 2, breaks: false, joined: false)
    #expect(folds.takeStale() == [NSRange(location: 7, length: 9)] && folds.takeStale().isEmpty)
    folds.change(to: EditorFolds([fold]))
    #expect(folds.takeStale() == [fold.range] && folds.open(at: [6]) && folds.takeStale() == [fold.range] && !folds.open(at: [6]))
    // The changes of one edit, one by one: every line indented.
    let moved = EditorFolds([fold]).applying([2, 6, 10, 14].map { (NSRange(location: $0, length: 0), "    ") }, lines: LineStartIndex("a\nb {\n  c\n  d\n}\ne\n"))
    #expect(moved.all == [EditorFold(start: 9, end: 25)])
}

private func opened(_ folds: EditorFolds, _ offsets: [Int]) -> EditorFolds { var folds = folds; folds.open(at: offsets); return folds }
@Test func whatIsHiddenIsTheOutermost() {
    let folds = EditorFolds([EditorFold(start: 20, end: 30), EditorFold(start: 5, end: 15), EditorFold(start: 7, end: 9), EditorFold(start: 5, end: 8), EditorFold(start: 3, end: 3)])
    #expect(folds.hidden == [NSRange(location: 5, length: 10), NSRange(location: 20, length: 10)] && folds.all.count == 3)
    #expect([5, 6, 15, 16, 20, 30, 31].map { folds.hiding($0)?.location } == [nil, 5, 5, nil, nil, 20, nil])
    #expect(folds.hidden(in: NSRange(location: 0, length: 5)).isEmpty && folds.hidden(in: NSRange(location: 14, length: 7)).count == 2)
    #expect(opened(folds, [8]).all == [EditorFold(start: 20, end: 30)] && opened(folds, [12]).all.count == 2 && opened(folds, [5, 40]) == folds)
    // One that starts on another's last line, or crosses its end, hides one part with it.
    for start in [15, 12] {
        let folds = EditorFolds([EditorFold(start: 5, end: 15), EditorFold(start: start, end: 30)])
        #expect(folds.hidden == [NSRange(location: 5, length: 25)] && opened(folds, [30]).hidden == [NSRange(location: 5, length: 10)] && opened(folds, [10]).hidden == [NSRange(location: start, length: 30 - start)])
    }
    var touching = EditorFolds([EditorFold(start: 5, end: 15), EditorFold(start: 15, end: 30)])
    touching.edited(NSRange(location: 20, length: 0), length: 1, breaks: false, joined: false)
    #expect(touching.takeStale() == [NSRange(location: 5, length: 27)])
    // Any number of them, in any order.
    var random = SystemRandomNumberGenerator()
    for _ in 0..<200 {
        let text = text((0..<40).map { _ in String(repeating: " ", count: Int.random(in: 0...5, using: &random)) + "x" }.joined(separator: "\n"))
        let folds = EditorFolds(text.foldRegions().shuffled(using: &random).prefix(8).map(text.fold))
        for offset in 0...text.length {
            #expect((folds.hiding(offset) != nil) == folds.all.contains { $0.hides(offset) })
            #expect(opened(folds, [offset]).hiding(offset) == nil)
        }
    }
}

@Test func foldsComeBackInATextReadAgain() {
    func again(_ old: String, _ folded: [Int], _ new: String) -> String {
        let before = text(old), regions = before.foldRegions()
        let folds = EditorFolds(regions.filter { folded.contains($0.lowerBound + 1) }.map(before.fold)), after = text(new)
        return shown(new, after.folds(at: before.places(of: folds), regions: after.foldRegions()))
    }
    let two = "a {\n  x\n}\nb {\n  y\n}\na {\n  z\n}\n"
    #expect(again(two, [1, 7], two) == "a {⋯\n}\nb {\n  y\n}\na {⋯\n}\n")
    // The second "a {" is still the second; what changed inside stays hidden.
    #expect(again(two, [7], "new\n" + two.replacingOccurrences(of: "z", with: "z\n  w")) == "new\na {\n  x\n}\nb {\n  y\n}\na {⋯\n}\n")
    // Gone, or nothing under it.
    #expect(again(two, [4], "a {\n  x\n}\n") == "a {\n  x\n}\n" && again(two, [4], "b {\n}\n") == "b {\n}\n")
}

@Test func rowsAreTheLinesThatAreShown() {
    var random = SystemRandomNumberGenerator()
    for _ in 0..<300 {
        let count = Int.random(in: 1...30, using: &random)
        let string = (1...count).map { String(repeating: "x", count: $0 == count ? 1 : $0 % 3) }.joined(separator: "\n"), text = text(string)
        // Some inside others, some next to each other.
        let folds = EditorFolds((0..<Int.random(in: 0...6, using: &random)).compactMap { _ in
            let first = Int.random(in: 0..<count, using: &random), last = Int.random(in: 0..<count, using: &random)
            return first < last ? text.fold(first...last) : nil
        })
        let starts = LineStartIndex(string).starts, lines = LineStartIndex(string), rows = EditorRows(folds, lines: lines)
        let shown = (1...count).filter { folds.hiding(starts[$0 - 1]) == nil }
        #expect(rows.count == shown.count)
        for line in 1...count { #expect(shown[rows.row(ofLine: line) - 1] == shown.last { $0 <= line } && rows.shown(line) == shown.last { $0 <= line }) }
        #expect((1...shown.count).map(rows.line(atRow:)) == shown)
        let from = Int.random(in: 1...count, using: &random), to = Int.random(in: from...count, using: &random)
        #expect(rows.shown(in: from...to).flatMap(Array.init) == shown.filter { (from...to).contains($0) })
    }
}
