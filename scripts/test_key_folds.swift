import AppKit
import AtlasCore
import SwiftUI

// KB6: folding lines in a file's text, off screen. "⋯" stands for what is hidden, "¦" is a
// cursor and "‹…›" a selection. Part of scripts/test_key_bindings.sh.

private let nowhere = NSRange(location: NSNotFound, length: 0)
private let code = "struct A {\n    func one() {\n        if x {\n            y()\n        }\n        z()\n    }\n    let b = 1\n}\nlet c = 2\n"

@MainActor extension Editing {
    /// What is in sight, with the cursors.
    var seen: String {
        let text = NSMutableString(string: buffer.string)
        var marks: [(at: Int, order: Int, text: String, length: Int)] = buffer.folds.hidden.map { ($0.location, 2, "⋯", $0.length) }
        for range in view.selections { marks += range.length == 0 ? [(range.location, 1, "¦", 0)] : [(range.location, 1, "‹", 0), (NSMaxRange(range), 0, "›", 0)] }
        for mark in marks.sorted(by: { ($0.at, $0.order) > ($1.at, $1.order) }) { text.replaceCharacters(in: NSRange(location: mark.at, length: mark.length), with: mark.text) }
        return text as String
    }
    /// Folds what is under these lines, from 1, and puts a cursor in.
    func fold(_ lines: [Int], cursor: Int = 0) {
        view.setSelectedRange(NSRange(location: 0, length: 0))
        for line in lines { view.folds.toggle(line: line) }
        view.setSelectedRange(NSRange(location: cursor, length: 0))
    }
    /// Each row: where it begins, how high it is and how far down.
    var rows: [String] {
        let manager = view.layoutManager!, container = view.textContainer!
        manager.ensureLayout(for: container)
        var rows: [String] = [], glyph = 0
        while glyph < manager.numberOfGlyphs {
            var range = NSRange()
            let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range), used = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            rows.append("\(manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)) at \(Int(rect.minY)) \(Int(rect.height)) high, \(Int(used.width)) wide")
            glyph = NSMaxRange(range)
        }
        return rows + (manager.extraLineFragmentTextContainer == nil ? [] : ["then \(Int(manager.extraLineFragmentRect.minY))"])
    }
    var numbers: [Int] { bench.scroll.ruler.labels(in: bench.scroll.ruler.bounds).map(\.number) }
    func place(_ text: String, after: Bool = false) -> Int { let range = (buffer.string as NSString).range(of: text); return after ? NSMaxRange(range) : range.location }
    /// A plain click, as the window sends it: the text view follows the mouse until it is up.
    func plainClick(_ point: NSPoint, count: Int = 1) {
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: bench.window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        view.mouseDown(with: event(.leftMouseDown))
    }
}

@MainActor private func keys() throws {
    let one = "struct A {\n    func one() {⋯\n    }\n    let b = 1\n}\nlet c = 2\n", all = "struct A {⋯\n}\nlet c = 2\n"
    let inner = code.replacingOccurrences(of: "\n            y()", with: "⋯")
    for (at, keys, expected) in [
        ("y()", "⌥⌘[", inner.replacingOccurrences(of: "if x {", with: "if x {¦")), ("z()", "⌥⌘[", one.replacingOccurrences(of: "one() {", with: "one() {¦")),
        ("y()", "⌥⌘[ ⌥⌘[ ⌥⌘[", all.replacingOccurrences(of: "A {", with: "A {¦")), ("y()", "⌥⌘[ ⌥⌘]", code.replacingOccurrences(of: "if x {", with: "if x {¦")),
        ("func", "⌘K ⌘[ ⌥⌘]", inner.replacingOccurrences(of: "func", with: "¦func")), ("func", "⌘K ⌘[ ⌘K ⌘]", code.replacingOccurrences(of: "func", with: "¦func")),
        ("c =", "⌘K ⌘0", all.replacingOccurrences(of: "c =", with: "¦c =")), ("c =", "⌘K ⌘0 ⌘K ⌘J", code.replacingOccurrences(of: "c =", with: "¦c =")),
        ("func", "⌘K ⌘L", one.replacingOccurrences(of: "func", with: "¦func")), ("func", "⌘K ⌘L ⌘K ⌘L", code.replacingOccurrences(of: "func", with: "¦func")),
        ("c =", "⌘K ⌘2", one.replacingOccurrences(of: "c =", with: "¦c =")), ("c =", "⌘K ⌘3", inner.replacingOccurrences(of: "c =", with: "¦c =")),
    ] {
        let editing = try Editing(code)
        defer { editing.close() }
        editing.view.setSelectedRange(NSRange(location: editing.place(at), length: 0))
        for key in keys.split(separator: " ") { try check(editing.bench.press(String(key)), "\(key) wasn't taken") }
        try check(editing.seen == expected, "\(keys) at \(at) made \(editing.seen.debugDescription), not \(expected.debugDescription)")
        try check(!editing.buffer.undoManager.canUndo && editing.buffer.string == code, "folding is an edit")
    }
    // The rows and the numbers beside them; the folded lines take no room.
    let editing = try Editing(code)
    defer { editing.close() }
    let height = editing.view.highlightRect(line: 1)!.height
    editing.fold([2])
    // 11 is the empty line after the last break.
    try check(editing.numbers == [1, 2, 7, 8, 9, 10, 11] && editing.rows.count == 7, "the gutter shows \(editing.numbers), the rows are \(editing.rows)")
    try check(editing.view.highlightRect(line: 7)!.minY == editing.view.highlightRect(line: 2)!.maxY && editing.view.highlightRect(line: 2)!.height == height, "line 7 isn't under line 2")
    try check((3...6).allSatisfy { editing.view.highlightRect(line: $0) == nil }, "a hidden line has a place")
    // In a file that can't be edited too.
    let fixed = try Editing(code, editable: false)
    defer { fixed.close() }
    _ = fixed.press("⌘K ⌘0"); try check(fixed.buffer.folds.hidden.count == 1, "a read-only file doesn't fold")
    print("PASS ⌥⌘[ ⌥⌘], ⌘K ⌘[ ⌘], ⌘K ⌘0 ⌘J, ⌘K ⌘L and levels; the gutter's numbers")
}

@MainActor private func stepping() throws {
    let editing = try Editing(code)
    defer { editing.close() }
    editing.fold([2])
    let head = editing.place("one() {", after: true), after = editing.place("    }\n    let")
    func go(_ from: Int, _ name: String, _ expected: Int, length: Int = 0) throws {
        editing.view.setSelectedRange(NSRange(location: from, length: 0))
        editing.view.doCommand(by: NSSelectorFromString(name))
        try check(editing.view.selectedRange() == NSRange(location: length == 0 ? expected : min(from, expected), length: length), "\(name) from \(from) went to \(editing.view.selectedRange()), not \(expected)")
        try check(editing.buffer.folds.hidden.count == 1, "\(name) opened the fold")
    }
    for (from, name, expected) in [
        (head, "moveRight:", after), (after, "moveLeft:", head), (head, "moveWordRight:", after), (after, "moveWordLeft:", head), (head - 3, "moveToEndOfLine:", head),
        (head - 3, "moveToRightEndOfLine:", head), (head - 3, "moveToEndOfParagraph:", head), (after + 3, "moveUp:", editing.place("func") - 1), (editing.place("struct") + 4, "moveDown:", editing.place("func")),
        (after, "moveUp:", editing.place("    func")), (editing.place("func"), "moveDown:", after + 4), (after, "moveToBeginningOfDocument:", 0), (0, "moveToEndOfDocument:", editing.buffer.length),
    ] { try go(from, name, expected) }
    try go(head, "moveRightAndModifySelection:", after, length: after - head)
    try go(after, "moveLeftAndModifySelection:", head, length: after - head)
    // Out and back again, one step each way; a column kept over the folded line.
    editing.view.setSelectedRange(NSRange(location: head - 1, length: 0))
    for name in ["Right", "Right", "Right", "Left", "Left"] { editing.view.doCommand(by: NSSelectorFromString("move\(name)AndModifySelection:")) }
    try check(editing.view.selectedRange() == NSRange(location: head - 1, length: 1), "⇧→ and ⇧← ended at \(editing.view.selectedRange())")
    let column = try Editing("aaaaaaaaaaaaaaaaaaaa\nb {\n  c\n}aaaaaaaaaaaaaaaaaaa\n")
    defer { column.close() }
    column.fold([2], cursor: 15)
    column.view.doCommand(by: #selector(NSResponder.moveDown(_:))); try check(column.seen.contains("b {¦⋯"), "↓ to a folded line: \(column.seen.debugDescription)")
    column.view.doCommand(by: #selector(NSResponder.moveDown(_:))); try check(column.view.selectedRange().location == column.place("}") + 15, "↓ past it: \(column.seen.debugDescription)")
    column.view.doCommand(by: #selector(NSResponder.moveUp(_:))); column.view.doCommand(by: #selector(NSResponder.moveUp(_:))); try check(column.view.selectedRange().location == 15, "↑ again: \(column.seen.debugDescription)")
    // Folded to the text's end, with no line after it.
    let last = try Editing("a\nb {\n  c")
    defer { last.close() }
    last.fold([2])
    last.view.doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:))); last.view.doCommand(by: #selector(NSResponder.moveRight(_:)))
    try check(last.seen == "a\nb {¦⋯", "the end is \(last.seen.debugDescription)")
    last.view.selectAll(nil); try check(last.seen == "‹a\nb {⋯›" || last.seen == "‹a\nb {›⋯", "⌘A opened it: \(last.seen.debugDescription)")
    try check(last.view.selectedRange().length == last.buffer.length, "⌘A selected \(last.view.selectedRange())")
    last.view.setSelectedRange(NSRange(location: 2, length: 0)); last.view.doCommand(by: #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)))
    try check(last.view.selectedRange() == NSRange(location: 2, length: 7) && last.buffer.folds.hidden.count == 1, "⇧⌘↓ selected \(last.view.selectedRange())")
    print("PASS keys step over folded lines")
    try asEachAlone(folded: true)
}

@MainActor private func editing() throws {
    func after(_ text: String, folded: [Int], _ body: (Editing) throws -> Void) throws -> String {
        FindBarModel.reset()
        let editing = try Editing(text)
        defer { editing.close() }
        editing.fold(folded)
        try body(editing)
        try check(!editing.buffer.folds.isStale, "what opened wasn't laid out again")
        try check(editing.rows == fresh(editing).rows, "the rows aren't a fresh view's: \(editing.rows), \(try fresh(editing).rows)")
        return editing.seen
    }
    let block = "a\nb {\n  c\n  d\n}\ne\n", head = 5, next = 14
    func put(_ at: Int, _ body: @escaping (Editing) -> Void) -> (Editing) throws -> Void { { $0.view.setSelectedRange(NSRange(location: at, length: 0)); body($0) } }
    for (what, expected, body) in [
        ("typing at its end", "a\nb {xy¦⋯\n}\ne\n", put(head) { $0.type("xy") }),
        ("typing above", "ax¦\nb {⋯\n}\ne\n", put(1) { $0.type("x") }),
        ("Return above", "a\n¦\nb {⋯\n}\ne\n", put(1) { $0.run("insertNewline:") }),
        ("Return at its end", "a\nb {\n¦\n  c\n  d\n}\ne\n", put(head) { $0.run("insertNewline:") }),
        ("Forward Delete at its end", "a\nb {¦  c\n  d\n}\ne\n", put(head) { $0.run("deleteForward:") }),
        ("Delete after it", "a\nb {\n  c\n  d¦}\ne\n", put(next) { $0.run("deleteBackward:") }),
        ("⌥Delete after it", "a\nb {\n  c\n  d¦}\ne\n", put(next) { $0.run("deleteWordBackward:") }),
        ("⌘Forward Delete on it", "a\nb¦⋯\n}\ne\n", put(3) { $0.run("deleteToEndOfLine:") }),
        ("⌘Forward Delete at its end", "a\nb {¦  c\n  d\n}\ne\n", put(head) { $0.run("deleteToEndOfLine:") }),
        ("⌃K on it", "a\nb¦⋯\n}\ne\n", put(3) { $0.run("deleteToEndOfParagraph:") }),
        ("⌥Forward Delete at its end", "a\nb {¦  c\n  d\n}\ne\n", put(head) { $0.run("deleteWordForward:") }),
        ("⌘Delete on it", "a\n¦⋯\n}\ne\n", put(head) { $0.run("deleteToBeginningOfLine:") }),
        ("Delete twice, undone", "a\nb {¦⋯\n}\ne\n", put(head) { for _ in 0..<2 { $0.view.doCommand(by: #selector(NSResponder.deleteBackward(_:))) }; $0.buffer.undoManager.undo() }),
        ("⇧⌘K on it", "a\n¦  c\n  d\n}\ne\n", put(2) { _ = $0.press("⇧⌘K") }),
        ("⌘Return on it", "a\nb {\n¦\n  c\n  d\n}\ne\n", put(2) { _ = $0.press("⌘Return") }),
        ("⌘/ on it", "a\n// ¦b {⋯\n}\ne\n", put(2) { _ = $0.press("⌘/") }),
        ("⌥↓ from above it", "b {\na¦\n  c\n  d\n}\ne\n", put(1) { _ = $0.press("⌥↓") }),
        ("⌘L", "a\n‹b {⋯\n›}\ne\n", put(3) { _ = $0.press("⌘L") }),
    ] as [(String, String, (Editing) throws -> Void)] {
        let made = try after(block, folded: [2], body)
        try check(made == expected, "\(what) made \(made.debugDescription), not \(expected.debugDescription)")
    }
    // ⌃Y brings back what ⌃K deleted, beside a fold, on it, and at several cursors.
    let kill = "deleteToEndOfParagraph:"
    for (what, expected, body) in [
        ("⌃K, ⌃Y in another line", "a\nb {⋯\n}\nee¦\n", { $0.view.setSelectedRange(NSRange(location: 16, length: 0)); $0.run(kill); $0.run("yank:"); $0.run("yank:") }),
        ("⌃K twice, ⌃Y", "a\nb {⋯\n}\ne\ne\n¦", { $0.view.setSelectedRange(NSRange(location: 16, length: 0)); $0.run(kill); $0.run(kill); $0.run("yank:"); $0.run("yank:") }),
        ("⌃K on it, ⌃Y above", "a {¦\nb⋯\n}\ne\n", { $0.view.setSelectedRange(NSRange(location: 3, length: 0)); $0.run(kill); $0.view.setSelectedRange(NSRange(location: 1, length: 0)); $0.run("yank:") }),
        ("⌘Delete after it, ⌃Y", "a\nb {⋯\n}¦\ne\n", { $0.view.setSelectedRange(NSRange(location: 15, length: 0)); $0.run("deleteToBeginningOfLine:"); $0.run("yank:") }),
    ] as [(String, String, (Editing) throws -> Void)] {
        let made = try after(block, folded: [2], body)
        try check(made == expected, "\(what) made \(made.debugDescription), not \(expected.debugDescription)")
    }
    let both = try after("one 1\ntwo 2\n", folded: []) {
        $0.view.setSelectedRange(NSRange(location: 3, length: 0)); _ = $0.press("⌥⌘↓"); $0.run(kill)
        $0.run("cancelOperation:"); $0.view.setSelectedRange(NSRange(location: 0, length: 0)); $0.run("yank:")
    }
    try check(both == " 1\n 2¦one\ntwo\n", "⌃K at two cursors, ⌃Y made \(both.debugDescription)")
    // The same edits in a file with Windows line ends, which stay whole.
    let windows = block.replacingOccurrences(of: "\n", with: "\r\n"), end = 6, past = 18
    for (what, expected, body) in [
        ("→", "a\nb {⋯\n¦}\ne\n", put(end) { $0.run("moveRight:") }), ("→ →", "a\nb {⋯\n}¦\ne\n", put(end) { $0.run("moveRight:"); $0.run("moveRight:") }),
        ("→ ←", "a\nb {¦⋯\n}\ne\n", put(end) { $0.run("moveRight:"); $0.run("moveLeft:") }), ("→ T", "a\nb {⋯\nT¦}\ne\n", put(end) { $0.run("moveRight:"); $0.type("T") }),
        ("→ Return", "a\nb {⋯\n\n¦}\ne\n", put(end) { $0.run("moveRight:"); $0.run("insertNewline:") }),
        ("⌘L", "a\n‹b {⋯\n›}\ne\n", put(end) { _ = $0.press("⌘L") }), ("⌘L, Delete", "a\n¦}\ne\n", put(end) { _ = $0.press("⌘L"); $0.run("deleteBackward:") }),
        ("Forward Delete at its end", "a\nb {¦  c\n  d\n}\ne\n", put(end) { $0.run("deleteForward:") }), ("⌥Forward Delete at its end", "a\nb {¦  c\n  d\n}\ne\n", put(end) { $0.run("deleteWordForward:") }),
        ("⌘Forward Delete at its end", "a\nb {¦  c\n  d\n}\ne\n", put(end) { $0.run("deleteToEndOfLine:") }), ("Delete after it", "a\nb {\n  c\n  d¦}\ne\n", put(past) { $0.run("deleteBackward:") }),
        ("Forward Delete at two", "a¦b {¦  c\n  d\n}\ne\n", put(end) { $0.view.select([NSRange(location: 1, length: 0), NSRange(location: end, length: 0)]); $0.run("deleteForward:") }),
    ] as [(String, String, (Editing) throws -> Void)] {
        var string = ""
        let made = try after(windows, folded: [2]) { try body($0); string = $0.buffer.string }
        try check(made.replacingOccurrences(of: "\r\n", with: "\n") == expected && !string.replacingOccurrences(of: "\r\n", with: "").contains { $0.isNewline }, "with Windows line ends \(what) made \(made.debugDescription), not \(expected.debugDescription)")
    }
    // ⌥Delete goes to a word that can be lines away: never to one that is hidden.
    for (text, line, at, name, expected) in [
        ("func a() {\n    one()\n    two()\n}\nlet x", 1, "let", "deleteWordBackward:", "func a() {\n    one()\n    two()¦let x"),
        ("func a():\n    one()\n\nlet x", 1, "let", "deleteWordBackward:", "func a():\n    one()\n¦let x"),
        ("f()\n{\n    int a\n}\n", 2, "\n{", "deleteWordForward:", "f()¦\n    int a\n}\n"),
    ] {
        let editing = try Editing(text)
        defer { editing.close() }
        editing.fold([line], cursor: editing.place(at))
        editing.run(name)
        try check(editing.seen == expected, "\(name) near a fold made \(editing.seen.debugDescription), not \(expected.debugDescription)")
        editing.buffer.undoManager.undo(); try check(editing.buffer.string == text, "\(name) undone: \(editing.buffer.string.debugDescription)")
    }
    // What covers the lines whole changes them and leaves them folded; undone too.
    func whole(_ editing: Editing) { editing.view.setSelectedRange(NSRange(location: 2, length: next)) }
    for (keys, expected) in [("⌘]", "a\n  ‹b {⋯\n  }\n›e\n"), ("⌥↓", "a\ne\n‹b {⋯\n}\n›"), ("⌥↑", "‹b {⋯\n}\n›a\ne\n"), ("⌘/", "a\n// ‹b {⋯\n// }\n›e\n")] {
        var kept = "", string = ""
        let made = try after(block, folded: [2]) { whole($0); _ = $0.press(keys); kept = $0.seen; string = $0.buffer.string; $0.buffer.undoManager.undo() }
        try check(kept.replacingOccurrences(of: "‹", with: "").replacingOccurrences(of: "›", with: "") == expected.replacingOccurrences(of: "‹", with: "").replacingOccurrences(of: "›", with: ""), "\(keys) over it made \(kept.debugDescription)")
        try check(string != block && made.contains("b {"), "\(keys) undone: \(made.debugDescription)")
    }
    let gone = try after(block, folded: [2]) { whole($0); $0.run("deleteBackward:"); $0.buffer.undoManager.undo(); try check($0.buffer.string == block, "undoing left \($0.buffer.string.debugDescription)"); whole($0); $0.run("deleteBackward:") }
    try check(gone == "a\n¦e\n", "deleting all of it left \(gone.debugDescription)")
    // Several cursors: each at a folded line's end.
    let two = "b {\n  c\n}\nb {\n  c\n}\n"
    let typed = try after(two, folded: [1, 4]) { $0.view.select([NSRange(location: 3, length: 0), NSRange(location: 13, length: 0)]); $0.type("x") }
    try check(typed == "b {x¦⋯\n}\nb {x¦⋯\n}\n", "typing at both made \(typed.debugDescription)")
    let joined = try after(two, folded: [1, 4]) { $0.view.select([NSRange(location: 3, length: 0), NSRange(location: 13, length: 0)]); $0.run("deleteForward:") }
    try check(joined == "b {¦  c\n}\nb {¦  c\n}\n", "Forward Delete at both made \(joined.debugDescription)")
    // Find, ⌘D and Replace All.
    let found = try after(block, folded: [2]) { _ = $0.press("⌘F"); $0.view.find.setQuery("d"); $0.view.window?.makeFirstResponder($0.view); _ = $0.press("⌘G") }
    try check(found == "a\nb {\n  c\n  ‹d›\n}\ne\n", "⌘G in a fold: \(found.debugDescription)")
    let next1 = try after("c\nb {\n  c\n}\n", folded: [2]) { _ = $0.press("⌘D ⌘D") }
    try check(next1 == "‹c›\nb {\n  ‹c›\n}\n", "⌘D into a fold: \(next1.debugDescription)")
    let replaced = try after("c\nb {\n  c\n}\n", folded: [2]) { _ = $0.press("⌥⌘F"); $0.view.find.setQuery("c"); $0.view.find.setReplacement("long"); $0.view.find.replaceAll() }
    try check(replaced.contains("long") && replaced.contains("b {⋯\n}"), "Replace All opened it: \(replaced.debugDescription)")
    print("PASS edits keep folds, or open what they cross; Find and ⌘D open what they select")
}

/// The same text and folds in a view of its own.
@MainActor private func fresh(_ editing: Editing) throws -> Editing {
    let other = try Editing(editing.buffer.string)
    if editing.bench.scroll.wraps { other.wrap() }
    other.buffer.folds = EditorFolds(editing.buffer.folds.all)
    let manager = other.view.layoutManager!, whole = NSRange(location: 0, length: other.buffer.length)
    manager.invalidateGlyphs(forCharacterRange: whole, changeInLength: 0, actualCharacterRange: nil)
    manager.invalidateLayout(forCharacterRange: whole, actualCharacterRange: nil)
    other.bench.window.orderOut(nil)
    return other
}
@MainActor extension Editing {
    func wrap() {
        bench.window.setContentSize(NSSize(width: 300, height: 400)); bench.scroll.frame.size.width = 300
        bench.scroll.attach(document: buffer, editable: true, fontSize: 12, wraps: true, place: ScrollPlace(), selection: view.selectedRange(), onPlace: { _ in }, onSelection: { _, _ in })
        bench.window.contentView?.layoutSubtreeIfNeeded()
    }
}

/// Any edits and folds, one after another: laid out as a fresh view would.
/// The same numbers again for the same seed.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// `KEY_FOLDS_SEED` repeats a run that failed.
@MainActor private func asAFreshView() throws {
    let seed = ProcessInfo.processInfo.environment["KEY_FOLDS_SEED"].flatMap(UInt64.init) ?? UInt64.random(in: 0..<1_000_000)
    var random = Seeded(state: seed), checked = 0
    for wraps in [false, true] {
        for ending in ["\n", "\r\n"] {
            let lines = (0..<30).map { _ in String(repeating: "  ", count: Int.random(in: 0...3, using: &random)) + ["x", "word word", "é 👩‍👩‍👧 {", "a long line of words that wraps when the window is narrow enough"].randomElement(using: &random)! }
            let editing = try Editing(lines.joined(separator: ending))
            defer { editing.close() }
            if wraps { editing.wrap() }
            for _ in 0..<60 {
                let length = editing.buffer.length, at = Int.random(in: 0...length, using: &random), what: String
                // Where macOS puts a cursor: not in a letter, nor between "\r" and "\n".
                func whole(_ offset: Int) -> Int {
                    let text = editing.buffer.string as NSString
                    guard offset < length else { return length }
                    let start = text.rangeOfComposedCharacterSequence(at: offset).location
                    return start > 0 && text.character(at: start) == 10 && text.character(at: start - 1) == 13 ? start - 1 : start
                }
                switch Int.random(in: 0...9, using: &random) {
                case 0...3:
                    editing.view.setSelectedRange(NSRange(location: whole(at), length: 0))
                    let command: FoldCommand = [.fold, .toggle, .unfold, .foldAll, .foldWithin, .level(2)].randomElement(using: &random)!
                    editing.view.folds.perform(command); what = "\(command)"
                case 4: editing.type("ab"); what = "typing"
                case 5: editing.run(["deleteBackward:", "deleteForward:", "insertNewline:", "deleteWordForward:"].randomElement(using: &random)!); what = "a key"
                case 6:
                    let start = whole(at), end = whole(min(length, start + Int.random(in: 0...40, using: &random)))
                    editing.view.setSelectedRange(NSRange(location: start, length: max(0, end - start)))
                    what = ["⌘]", "⌥↓", "⌥↑", "⇧⌘K", "⌘/"].randomElement(using: &random)!
                    _ = editing.press(what)
                case 7: if editing.buffer.undoManager.canUndo { editing.buffer.undoManager.undo() }; what = "undo"
                case 8:
                    editing.view.select([NSRange(location: whole(at), length: 0), NSRange(location: whole(at / 2), length: 0)])
                    editing.type("y"); if Bool.random(using: &random) { editing.run("deleteForward:") }; what = "several cursors"
                default: _ = editing.numbers; what = "drawing"
                }
                let other = try fresh(editing)
                defer { other.close() }
                try check(!editing.buffer.folds.isStale && editing.rows == other.rows, "seed \(seed), edit \(checked), after \(what), wrapped \(wraps): \(editing.seen.debugDescription)\n\(editing.rows)\nfresh \(other.rows)")
                try check(editing.view.selections.allSatisfy { editing.buffer.folds.hiding($0.location) == nil }, "seed \(seed), after \(what) a cursor is in a fold: \(editing.view.selections), \(editing.buffer.folds.hidden)")
                let text = editing.buffer.string as NSString
                for range in editing.buffer.folds.hidden {
                    try check([10, 13].contains(text.character(at: range.location)) && (NSMaxRange(range) == text.length || [10, 13].contains(text.character(at: NSMaxRange(range)))), "seed \(seed), after \(what) a fold isn't whole lines: \(range) in \(text)")
                }
                checked += 1
            }
        }
    }
    print("PASS \(checked) random edits and folds: laid out as in a fresh view")
}

@MainActor private func mouse() throws {
    let editing = try Editing(code)
    defer { editing.close() }
    editing.fold([2])
    // Right of a folded line is its end: for ⌥-click and what is dropped there too.
    let right = editing.view.highlightRect(line: 2)!, there = editing.view.characterIndexForInsertion(at: NSPoint(x: right.maxX - 20, y: right.midY))
    try check(there == editing.place("one() {", after: true), "right of it is \(there)")
    // Folded by the mouse while something is composed at two cursors: that is typed first.
    let composing = try Editing("a\nb\n" + code)
    defer { composing.close() }
    composing.view.select([NSRange(location: 0, length: 0), NSRange(location: 2, length: 0)])
    composing.view.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: nowhere)
    composing.view.folds.toggle(line: 4)
    try check(composing.seen == "にほん¦a\nにほん¦b\n" + code.replacingOccurrences(of: "\n        if x {\n            y()\n        }\n        z()", with: "⋯"), "folding while composing: \(composing.seen.debugDescription)")
    let view = editing.view, hidden = editing.buffer.folds.hidden[0], ruler = editing.bench.scroll.ruler
    guard let mark = view.folds.mark(of: hidden), let row = view.highlightRect(line: 2) else { throw FixtureFailure(message: "no mark") }
    try check(row.contains(NSPoint(x: 10, y: mark.midY)) && mark.minX > view.caretRect(at: hidden.location)!.minX, "the mark is at \(mark), the row at \(row)")
    // Its dots show on a selection too.
    view.setSelectedRange(NSRange(location: 0, length: editing.buffer.length))
    let picture = view.bitmapImageRepForCachingDisplay(in: mark)!; view.cacheDisplay(in: mark, to: picture)
    func colour(_ part: CGFloat) -> NSColor? { picture.colorAt(x: Int(CGFloat(picture.pixelsWide) * part), y: picture.pixelsHigh / 2) }
    try check(colour(0.5) != nil && colour(0.5) != colour(0.38), "a selection hides the mark")
    editing.plainClick(NSPoint(x: mark.maxX + 80, y: row.midY))
    try check(view.selectedRange() == NSRange(location: hidden.location, length: 0) && !editing.buffer.folds.isEmpty, "a click beside it: \(editing.seen.debugDescription)")
    editing.plainClick(NSPoint(x: 60, y: row.midY), count: 3)
    try check(editing.seen.contains("‹    func one() {⋯\n›"), "a third click: \(editing.seen.debugDescription)")
    editing.plainClick(NSPoint(x: mark.midX, y: mark.midY))
    try check(editing.buffer.folds.isEmpty, "a click on the mark left it folded")
    // The gutter's arrow: on lines that fold, and only there.
    func click(line: Int, x: CGFloat) {
        let rect = ruler.labels(in: ruler.bounds).first { $0.number == line }!.rect
        ruler.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: ruler.convert(NSPoint(x: x, y: rect.midY), to: nil), modifierFlags: [], timestamp: 0,
                                                 windowNumber: editing.bench.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }
    let arrow = ruler.ruleThickness - 8
    click(line: 3, x: arrow); try check(editing.numbers == [1, 2, 3, 5, 6, 7, 8, 9, 10, 11], "the arrow of line 3 left \(editing.numbers)")
    click(line: 3, x: arrow); click(line: 6, x: arrow); click(line: 1, x: 4); try check(editing.buffer.folds.isEmpty, "the arrows left \(editing.buffer.folds.all)")
    print("PASS the arrows, \u{201C}⋯\u{201D} and clicks beside it")
}

@MainActor private func staying() throws {
    // Another tab and back, and the file read again.
    let editing = try Editing(code), other = TextBuffer()
    defer { editing.close() }
    func show(_ buffer: TextBuffer, _ selection: NSRange = NSRange(location: 0, length: 0)) {
        editing.bench.scroll.attach(document: buffer, editable: true, fontSize: 12, wraps: false, place: ScrollPlace(), selection: selection, onPlace: { _ in }, onSelection: { _, _ in })
        editing.bench.window.contentView?.layoutSubtreeIfNeeded()
    }
    other.load("x {\n  y\n}\n")
    editing.fold([2])
    let rows = editing.rows
    show(other); try check(editing.rows.count == 4, "the other tab's rows are \(editing.rows)")
    show(editing.buffer); try check(editing.rows == rows && editing.numbers == [1, 2, 7, 8, 9, 10, 11], "the tab came back with \(editing.numbers)")
    editing.view.setSelectedRange(NSRange(location: editing.place("let c"), length: 0))
    editing.buffer.load("import B\n" + code.replacingOccurrences(of: "z()", with: "z()\n        w()")); show(editing.buffer)
    try check(editing.seen.replacingOccurrences(of: "¦", with: "").contains("one() {⋯\n    }") && !editing.seen.contains("w()"), "read again: \(editing.seen.debugDescription)")
    try check(editing.rows == fresh(editing).rows, "read again, the rows are \(editing.rows)")
    // A search result or a definition opens what it is in.
    editing.bench.scroll.reveal(NSRange(location: editing.place("y()"), length: 3))
    try check(editing.buffer.folds.isEmpty && editing.seen.contains("‹y()›"), "a revealed place: \(editing.seen.debugDescription)")

    // Folding above keeps the line at the top there.
    let long = try Editing(String(repeating: "func a() {\n    b()\n    c()\n}\n", count: 400))
    defer { long.close() }
    let scroll = long.bench.scroll, bar = scroll.contentView.contentInsets.top // the find bar, when it is open
    func top() -> (line: Int, offset: CGFloat) {
        let y = scroll.contentView.bounds.minY + bar + 1, line = long.view.lines(in: NSRect(x: 0, y: y, width: 1, height: 1))!.lowerBound
        return (line, (long.view.highlightRect(line: line)!.minY - y).rounded())
    }
    long.view.layoutManager!.ensureLayout(for: long.view.textContainer!); long.view.sizeToFit()
    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: long.view.highlightRect(line: 801)!.minY + 3 - bar)); scroll.reflectScrolledClipView(scroll.contentView)
    long.view.setSelectedRange(NSRange(location: long.view.lineStarts[804], length: 0))
    // macOS lays out the rest, below what is in sight, when it has time.
    func height() -> CGFloat { long.view.layoutManager!.ensureLayout(for: long.view.textContainer!); long.view.sizeToFit(); return long.view.frame.height }
    let before = top(), tall = height()
    _ = long.press("⌘K ⌘0")
    try check(top() == before && before.line == 801, "Fold All moved line \(before) to \(top())")
    try check(abs(height() - tall / 2) < 40 && top() == before, "the text is \(height()) high, was \(tall)")
    _ = long.press("⌘K ⌘J")
    try check(top() == before && abs(height() - tall) < 2 && top() == before, "Unfold All moved line \(before) to \(top()); \(height()) high")
    print("PASS folds stay with the text; the line at the top stays there")
}

@MainActor private func coloursAndSpeed() throws {
    let block = "func greet(name: String) {\n    let value = compute(first, second) // what it is for\n    return value\n}\n", count = 12_500
    let editing = try Editing(String(repeating: block, count: count))
    defer { editing.close() }
    let view = editing.view, manager = view.layoutManager!
    let spans = (0..<count).flatMap { [HighlightSpan(start: $0 * block.utf8.count, end: $0 * block.utf8.count + 4, kind: .keyword), HighlightSpan(start: $0 * block.utf8.count + 31, end: $0 * block.utf8.count + 34, kind: .keyword)] }
    editing.buffer.setSpans(spans)
    func draw() { view.needsDisplay = true; editing.bench.scroll.ruler.needsDisplay = true; editing.bench.window.contentView?.layoutSubtreeIfNeeded(); let picture = view.bitmapImageRepForCachingDisplay(in: view.visibleRect)!; view.cacheDisplay(in: view.visibleRect, to: picture) }
    func coloured(_ offset: Int) -> Bool { manager.temporaryAttribute(.foregroundColor, atCharacterIndex: offset, effectiveRange: nil) != nil }
    draw()
    try check(coloured(0) && coloured(31), "the text has no colours")
    func time(_ body: () -> Void) -> Double { let start = ContinuousClock.now; body(); let time = ContinuousClock.now - start; return Double(time.components.seconds) * 1000 + Double(time.components.attoseconds) / 1e15 }
    var times: [String] = []
    func measure(_ name: String, limit: Double, _ body: () -> Void) throws { let took = time(body); times.append(String(format: "%@ %.0f ms", name, took)); try check(took < limit, "\(name) took \(took) ms") }
    try measure("Fold All", limit: 3_000) { _ = editing.press("⌘K ⌘0"); draw() }
    try check(coloured(0) && !coloured(31) && editing.numbers.prefix(4) == [1, 4, 5, 8], "folded: \(editing.numbers.prefix(4))")
    try measure("a key", limit: 400) { editing.type("x"); draw() }
    try measure("the next", limit: 200) { editing.type("x"); draw() }
    try measure("Unfold All", limit: 3_000) { _ = editing.press("⌘K ⌘J"); draw() }
    try check(coloured(2) && coloured(33), "what opened has no colours")
    // One fold over all the lines: a row of a million hidden characters.
    let whole = try Editing("a {\n" + String(repeating: "    let value = compute(first)\n", count: 30_000) + "}\n")
    defer { whole.close() }
    try measure("folding 30,000 lines", limit: 3_000) { _ = whole.press("⌥⌘["); whole.view.displayIfNeeded() }
    try measure("a key beside them", limit: 1_000) { whole.view.setSelectedRange(NSRange(location: 3, length: 0)); whole.type("x"); whole.view.displayIfNeeded() }
    try measure("opening them", limit: 3_000) { _ = whole.press("⌥⌘]"); whole.view.displayIfNeeded() }
    print("     " + times.joined(separator: ", "))
    print("PASS colours follow, and 50,000 lines fold in time")
}

/// ED4 beside KB6: the minimap, the guides and the pinned lines are those of the text without
/// what is folded away, and so are the places a click in the minimap goes to.
@MainActor private func extras() throws {
    @MainActor final class Shown {
        let editor = CodeEditorView(), buffer = TextBuffer(), window: NSWindow
        var view: FileTextView { editor.scroll.textView }
        init(_ text: String, legacy: Bool = false, wraps: Bool = false) {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            if legacy { editor.scroll.scrollerStyle = .legacy; editor.scroll.autohidesScrollers = true }
            buffer.load(text); window.contentView = editor
            editor.show(minimap: true, sticky: true)
            editor.scroll.attach(document: buffer, editable: true, fontSize: 12, wraps: wraps, place: ScrollPlace(), selection: nowhere, onPlace: { _ in }, onSelection: { _, _ in })
            rest()
        }
        func rest() { for _ in 0..<3 { editor.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.06)) } }
        func close() { editor.scroll.detach(); window.close() }
        func picture(_ shown: NSView) -> Data {
            let rep = shown.bitmapImageRepForCachingDisplay(in: shown.visibleRect)!
            shown.cacheDisplay(in: shown.visibleRect, to: rep)
            return rep.tiffRepresentation!
        }
        /// What is on screen, as rows.
        var rows: ClosedRange<Int> {
            let lines = view.lines(in: view.visibleRect)!, rows = view.folds.rows
            return rows.row(ofLine: lines.lowerBound)...rows.row(ofLine: lines.upperBound)
        }
        var pinned: [Int] { editor.sticky.isHidden ? [] : editor.sticky.lines.map(view.folds.rows.row(ofLine:)) }
    }
    let block = (1...300).map { "class C\($0) {\n    func f() {\n        if x {\n            one()\n\n            two()\n        }\n    }\n    let b = 1\n}\n" }.joined()
    let folded = Shown(block), lines = folded.buffer.lines.starts.count
    defer { folded.close() }
    // Every third class whole, and what is in every fifth function.
    let regions = (0..<300).filter { $0 % 3 == 0 }.map { $0 * 10 + 1 } + (0..<300).filter { $0 % 5 == 1 }.map { $0 * 10 + 2 }
    for line in regions.sorted(by: >) { folded.view.folds.toggle(line: line) }
    folded.rest()
    let text = NSMutableString(string: block)
    for hidden in folded.buffer.folds.hidden.reversed() { text.deleteCharacters(in: hidden) }
    let plain = Shown(text as String)
    defer { plain.close() }
    try check(plain.buffer.lines.starts.count == folded.view.folds.rows.count && plain.buffer.lines.starts.count < lines - 500, "\(folded.view.folds.rows.count) rows, \(plain.buffer.lines.starts.count) lines")
    for (index, y) in [nil, 100, 300, 480, 200 as CGFloat?].enumerated() {
        for one in [folded, plain] {
            if let y { one.editor.minimap.press(at: y); if index == 3 { one.editor.minimap.drag(to: 2_000) }; one.editor.minimap.mouseUp(with: NSEvent()) }
            one.rest()
            _ = one.picture(one.view)
        }
        try check(folded.rows == plain.rows, "after \(index) places in the minimap, rows \(folded.rows) show, not \(plain.rows)")
        try check(folded.pinned == plain.pinned, "pinned at \(folded.rows): \(folded.pinned), not \(plain.pinned)")
        try check(folded.view.decorations.guidesDrawn == plain.view.decorations.guidesDrawn && folded.view.decorations.guidesDrawn > 0, "\(folded.view.decorations.guidesDrawn) guides, not \(plain.view.decorations.guidesDrawn)")
        try check(folded.picture(folded.editor.minimap) == plain.picture(plain.editor.minimap), "the minimap at \(folded.rows) shows other lines")
    }
    try check(!folded.pinned.isEmpty, "nothing is pinned at \(folded.rows)")
    // A page further, by the lines in sight.
    CodeEditorView.scroll(folded.editor.scroll, toLine: 1, under: 0); CodeEditorView.scroll(plain.editor.scroll, toLine: 1, under: 0)
    for page in 1...4 {
        for one in [folded, plain] { one.view.scrollPageDown(nil); one.rest() }
        try check(folded.rows == plain.rows && folded.rows.lowerBound > 10 * page, "page \(page) shows rows \(folded.rows), not \(plain.rows)")
    }
    // A pinned line that is folded away itself goes to the one that stays.
    CodeEditorView.scroll(folded.editor.scroll, toLine: 5, under: 0); folded.rest()
    try check(folded.view.folds.rows.row(ofLine: folded.view.lines(in: folded.view.visibleRect)!.lowerBound) == 1, "a hidden line shows \(folded.rows)")
    // Beside a scroller that takes room, folding comes to rest.
    for wraps in [true, false] {
        let shown = Shown((1...40).map { "f\($0) {\n    " + String(repeating: "word ", count: $0 * 2) + "\n}\n" }.joined(), legacy: true, wraps: wraps)
        defer { shown.close() }
        for line in [1, 4, 7, 10, 40, 1, 4, 61, 91, 94, 97, 100, 103, 106, 109, 112, 115, 118] {
            shown.view.folds.toggle(line: line); shown.rest()
            let before = shown.editor.placed
            shown.rest()
            try check(shown.editor.placed - before <= 2, "folding line \(line): placed \(shown.editor.placed - before) times at rest")
        }
    }
    print("PASS the minimap, the guides, the pinned lines and pages are those of the lines in sight")
}

@MainActor func folding() throws {
    try keys()
    try stepping()
    try editing()
    try asAFreshView()
    try mouse()
    try staying()
    try extras()
    try coloursAndSpeed()
}
