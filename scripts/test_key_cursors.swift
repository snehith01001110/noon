import AppKit
import AtlasCore
import SwiftUI

// KB5: several cursors in a file's text, off screen. "¦" is a cursor and "‹…›" a
// selection. Part of scripts/test_key_bindings.sh.

private let nowhere = NSRange(location: NSNotFound, length: 0)

@MainActor extension Editing {
    /// Opens marked text with its cursors in place, the first of them the main one.
    static func marked(_ text: String, language: FileLanguage = .swift, editable: Bool = true) throws -> Editing {
        var plain = "", ranges: [NSRange] = [], open = 0
        for character in text {
            switch character {
            case "¦": ranges.append(NSRange(location: plain.utf16.count, length: 0))
            case "‹": open = plain.utf16.count
            case "›": ranges.append(NSRange(location: open, length: plain.utf16.count - open))
            default: plain.append(character)
            }
        }
        let editing = try Editing(plain, language: language, editable: editable)
        editing.view.select(ranges)
        return editing
    }
    var marks: String {
        let text = NSMutableString(string: buffer.string)
        for range in view.selections.reversed() {
            if range.length == 0 { text.insert("¦", at: range.location) } else { text.insert("›", at: NSMaxRange(range)); text.insert("‹", at: range.location) }
        }
        return text as String
    }
    /// The text view's own edits register their undo in a group, which an event has.
    func type(_ text: String) {
        func type() { for character in text { view.insertText(String(character), replacementRange: nowhere) } }
        if view.cursors.several == nil { step(type) } else { type() }
    }
    func run(_ name: String) {
        if view.cursors.several == nil { step { view.doCommand(by: NSSelectorFromString(name)) } } else { view.doCommand(by: NSSelectorFromString(name)) }
    }
    func step(_ body: () -> Void) { buffer.undoManager.beginUndoGrouping(); body(); buffer.undoManager.endUndoGrouping() }
    /// One cursor, at the start of a wrapped row rather than at the end of the one before.
    func place(_ cursor: EditorCursor) { view.setSelectedRanges([NSValue(range: cursor.range)], affinity: .downstream, stillSelecting: false) }
    func close() { bench.window.close() }
    func click(_ offset: Int, _ flags: NSEvent.ModifierFlags, count: Int = 1, to end: Int? = nil) throws {
        func event(_ type: NSEvent.EventType, _ offset: Int) throws -> NSEvent {
            guard let rect = view.caretRect(at: offset) else { throw FixtureFailure(message: "offset \(offset) has no place") }
            return NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: flags, timestamp: 0,
                                      windowNumber: bench.window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        view.mouseDown(with: try event(.leftMouseDown, offset))
        if let end { view.mouseDragged(with: try event(.leftMouseDragged, end)) }
        view.mouseUp(with: try event(.leftMouseUp, end ?? offset))
    }
}

@MainActor private func typing() throws {
    let editing = try Editing.marked("one ¦two\nth¦ree\n‹four› five\n")
    defer { editing.close() }
    let undo = editing.buffer.undoManager, start = editing.marks
    editing.type("ab")
    try check(editing.marks == "one ab¦two\nthab¦ree\nab¦ five\n", "typing made \(editing.marks.debugDescription)")
    try check(editing.buffer.lines == LineStartIndex(editing.buffer.string), "typing left the line index behind")
    editing.run("deleteBackward:"); editing.run("deleteBackward:"); editing.run("deleteBackward:")
    try check(editing.marks == "one¦two\nt¦ree¦ five\n", "deleting made \(editing.marks.debugDescription)")
    editing.run("insertNewline:")
    try check(editing.marks == "one\n¦two\nt\n¦ree\n¦ five\n", "Return made \(editing.marks.debugDescription)")
    // Back in three steps: Return, the deletions (two: one began where another joined), the typing.
    var steps: [String] = []
    while undo.canUndo { undo.undo(); steps.append(editing.marks) }
    try check(steps.last == start && steps.count <= 4 && steps.first == "one¦two\nt¦ree¦ five\n" && steps[steps.count - 2] == "one ab¦two\nthab¦ree\nab¦ five\n", "undone: \(steps)")
    while undo.canRedo { undo.redo() }
    try check(editing.marks == "one\n¦two\nt\n¦ree\n¦ five\n", "redone: \(editing.marks.debugDescription)")
    while undo.canUndo { undo.undo() }
    try check(editing.marks == start, "undone again: \(editing.marks.debugDescription)")

    // With the text view's own undo steps between.
    editing.view.setSelectedRange(NSRange(location: 0, length: 0))
    editing.step { editing.type("0") }
    editing.view.breakUndoCoalescing()
    editing.view.select([NSRange(location: 1, length: 0), NSRange(location: 5, length: 0)])
    editing.type("x")
    editing.view.setSelectedRange(NSRange(location: 0, length: 0))
    editing.step { editing.type("9") }
    try check(editing.buffer.string == "90xone xtwo\nthree\nfour five\n", "mixed typing made \(editing.buffer.string.debugDescription)")
    undo.undo(); undo.undo()
    try check(editing.marks == "0¦one ¦two\nthree\nfour five\n", "undone twice: \(editing.marks.debugDescription)")
    undo.undo()
    try check(editing.buffer.string == "one two\nthree\nfour five\n" && !undo.canUndo, "undone three times: \(editing.buffer.string.debugDescription)")
    undo.redo(); undo.redo(); undo.redo()
    try check(editing.buffer.string == "90xone xtwo\nthree\nfour five\n", "redone: \(editing.buffer.string.debugDescription)")

    // A CRLF file gets its own breaks; Tab types one, or indents lines.
    let windows = try Editing.marked("a¦\r\nb¦\r\n")
    defer { windows.close() }
    windows.run("insertNewline:"); windows.run("insertTab:")
    try check(windows.marks == "a\r\n\t¦\r\nb\r\n\t¦\r\n", "CRLF: \(windows.marks.debugDescription)")
    let lines = try Editing.marked("‹a\nb›\n¦c\n")
    defer { lines.close() }
    lines.run("insertTab:")
    try check(lines.buffer.string == "    a\n    b\n    c\n" && lines.view.selections.count == 2, "Tab on lines: \(lines.marks.debugDescription)")
    // Where nothing can be typed, they move and copy.
    let fixed = try Editing.marked("a¦b\nc¦d\n", editable: false)
    defer { fixed.close() }
    fixed.type("x"); fixed.run("deleteBackward:"); fixed.run("moveRight:")
    try check(fixed.marks == "ab¦\ncd¦\n", "a read-only file: \(fixed.marks.debugDescription)")
    print("PASS typing, deleting and Return at every cursor; a run of keys is one undo step")
}

/// Every cursor does what it would alone in the text view, wrapped or not.
@MainActor func asEachAlone(folded: Bool = false) throws {
    var random = SystemRandomNumberGenerator()
    let text = "func greet(name: String) -> Int {\n\tlet who = \"é 👩‍👩‍👧 \" + name  \n\n    return who.count * 2 // a long line that wraps in a narrow window, with words\n}\n// 漢字 the end"
    let length = (text as NSString).length
    func character(at offset: Int) -> Int { offset < length ? (text as NSString).rangeOfComposedCharacterSequence(at: offset).location : offset }
    let moves = ["moveLeft:", "moveRight:", "moveWordLeft:", "moveWordRight:", "moveToBeginningOfLine:", "moveToEndOfLine:", "moveToBeginningOfParagraph:",
                 "moveToEndOfParagraph:", "moveUp:", "moveDown:", "moveToEndOfDocument:"]
    let deletions = ["deleteBackward:", "deleteForward:", "deleteWordBackward:", "deleteWordForward:", "deleteToBeginningOfLine:", "deleteToEndOfParagraph:"]
    var compared = 0
    for wraps in [false, true] {
        let several = try Editing(text), alone = try Editing(text)
        defer { several.close(); alone.close() }
        for editing in [several, alone] {
            if wraps { editing.bench.window.setContentSize(NSSize(width: 300, height: 400)); editing.bench.scroll.frame.size.width = 300 }
            editing.bench.scroll.attach(document: editing.buffer, editable: true, fontSize: 12, wraps: wraps, place: ScrollPlace(), selection: NSRange(location: 0, length: 0),
                                        onPlace: { _ in }, onSelection: { _, _ in })
            editing.bench.window.contentView?.layoutSubtreeIfNeeded()
            if folded { editing.view.folds.perform(.foldAll) }
        }
        func whole(_ offset: Int) -> Int { let place = character(at: offset); return several.buffer.folds.hiding(place)?.location ?? place }
        for _ in 0..<800 {
            let places = (0..<Int.random(in: 2...5, using: &random)).map { _ in EditorCursor(at: whole(Int.random(in: 0...length, using: &random))) }
            let cursors = EditorCursors(places)
            guard cursors.isSeveral else { continue }
            let extending = Bool.random(using: &random), presses = (0..<Int.random(in: 1...4, using: &random)).map { _ in moves.randomElement(using: &random)! }
            // ↑ and ↓ again and again keep their column.
            let keys = Bool.random(using: &random) ? presses : Array(repeating: ["moveUp:", "moveDown:"].randomElement(using: &random)!, count: 4)
            several.view.cursors.show(cursors)
            for key in keys { several.view.doCommand(by: NSSelectorFromString(extending ? key.replacingOccurrences(of: ":", with: "AndModifySelection:") : key)) }
            var each: [EditorCursor] = []
            // macOS's own ↑ and ↓ go a row too far now and then in wrapped text; asked again they don't.
            for _ in 0..<3 where EditorCursors(each).ranges != several.view.selections {
                each = cursors.all.map { cursor in
                    alone.place(cursor)
                    for key in keys { alone.view.doCommand(by: NSSelectorFromString(key)) }
                    let head = alone.view.selectedRange().location
                    return EditorCursor(anchor: extending ? cursor.anchor : head, head: head)
                }
            }
            // Those that met on the way are one from there on.
            if several.view.cursors.current.all.count < cursors.all.count { continue }
            try check(several.view.selections == EditorCursors(each).ranges, "\(keys)\(extending ? " with ⇧" : ""), wrapped \(wraps), from \(cursors.ranges): \(several.view.selections), alone \(EditorCursors(each).ranges)")
            compared += 1
        }
        // Deleting across a fold's edge opens it: test_key_folds has that.
        for deletion in folded ? [] : deletions {
            for _ in 0..<12 {
                let cursors = EditorCursors([EditorCursor(at: whole(Int.random(in: 0...33, using: &random))), EditorCursor(at: whole(Int.random(in: 70...130, using: &random))),
                                             EditorCursor(at: length - 3)])
                several.view.cursors.show(cursors)
                several.run(deletion)
                for cursor in cursors.sorted.reversed() { alone.place(cursor); alone.run(deletion) }
                try check(several.buffer.string == alone.buffer.string, "\(deletion) at \(cursors.ranges), wrapped \(wraps): \(several.buffer.string.debugDescription), alone \(alone.buffer.string.debugDescription)")
                while several.buffer.undoManager.canUndo { several.buffer.undoManager.undo() }
                try check(several.buffer.string == text && several.view.selections == cursors.ranges, "undoing \(deletion): \(several.marks.debugDescription)")
                while alone.buffer.undoManager.canUndo { alone.buffer.undoManager.undo() }
                compared += 1
            }
        }
    }
    try check(compared > (folded ? 150 : 350), "only \(compared) cases stayed apart")
    // On an empty last line, where macOS forgets it, the column is kept too.
    let last = try Editing.marked("ab\nab¦c\nabcde¦\n")
    defer { last.close() }
    last.run("moveDown:"); try check(last.marks == "ab\nabc\nab¦cde\n¦", "↓ to the end: \(last.marks.debugDescription)")
    last.run("moveUp:"); try check(last.marks == "ab\nab¦c\nabcde¦\n", "↑ from the end: \(last.marks.debugDescription)")
    print("PASS \(compared) moves and deletions: each cursor as it would alone, wrapped or not\(folded ? ", past folded lines" : "")")
}

/// From KB5's review: what is composed is outside the undo history, and only at one cursor.
@MainActor private func composing() throws {
    func mark(_ editing: Editing, _ text: String, over range: NSRange = nowhere) {
        editing.view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: range)
    }
    /// The text view's own typing: one step to undo.
    func correct(_ editing: Editing) {
        let undo = editing.buffer.undoManager
        undo.beginUndoGrouping(); defer { undo.endUndoGrouping() }
        editing.view.insertText("Alpha", replacementRange: NSRange(location: 0, length: 5))
    }
    for (start, what, expected, body) in [
        // Something else than a key, while "´" shows.
        ("abc¦ def¦ ghi", "undo", "abc¦ def¦ ghi", { $0.type("Q"); mark($0, "´"); $0.buffer.undoManager.undo() }),
        ("abc¦ def¦ ghi", "undo twice", "ab¦ de¦ ghi", { $0.run("deleteBackward:"); $0.type("Q"); mark($0, "´"); $0.buffer.undoManager.undo(); $0.type("R"); $0.buffer.undoManager.undo() }),
        ("aaa¦ bbb¦", "redo", "aaaQ¦ bbbQ¦", { $0.type("Q"); $0.buffer.undoManager.undo(); mark($0, "´"); $0.buffer.undoManager.redo() }),
        ("aaa¦ bbb¦", "paste", "aaa´PP¦ bbb´PP¦", { mark($0, "´"); $0.view.cursors.paste("PP") }),
        ("aaa¦ bbb¦", "⌘/", "// aaa´¦ bbb´¦", { mark($0, "´"); _ = $0.view.perform(.toggleLineComment) }),
        ("abc¦ def¦ ghi", "a click elsewhere", "abcQ´ defQ´ g¦hi", { editing in
            editing.type("Q"); mark(editing, "´")
            let rect = editing.view.caretRect(at: editing.place("g", after: true))!
            editing.plainClick(NSPoint(x: rect.midX + 7, y: rect.midY))
        }),
        ("abc¦ def¦ ghi", "a selection from elsewhere", "abc´ def´ ‹ghi›", { mark($0, "´"); $0.view.setSelectedRange(NSRange(location: 9, length: 3)) }),
        // Cursors that what is composed reaches are still there after it.
        ("¦\n¦\n¦\n", "⌥E e", "é¦\né¦\né¦\n", { mark($0, "´"); $0.view.insertText("é", replacementRange: nowhere) }),
        ("f(a¦)¦ x¦", "⌥E e side by side", "f(aé¦)é¦ xé¦", { mark($0, "´"); $0.view.insertText("é", replacementRange: nowhere) }),
        ("ab¦\nab¦\nab¦", "signs that get fewer", "ab日本¦\nab日本¦\nab日本¦", { mark($0, "に"); mark($0, "にほ"); mark($0, "にほん"); mark($0, "日本"); $0.view.insertText("日本", replacementRange: nowhere) }),
        // An accent chosen for the letter that is there, first shown and then taken.
        ("abc¦ abc¦", "a held key", "abcè¦ abcè¦", { $0.type("e"); mark($0, "è", over: NSRange(location: 3, length: 1)); $0.view.insertText("è", replacementRange: nowhere) }),
        ("abc¦ abc¦", "a held key, gone through", "abcé¦ abcé¦", { $0.type("e"); mark($0, "è", over: NSRange(location: 3, length: 1)); mark($0, "é", over: NSRange(location: 3, length: 1)); $0.view.insertText("é", replacementRange: NSRange(location: 3, length: 1)) }),
        ("abc¦def abc¦def", "typing over what is composed", "abcé¦def abcé¦def", { mark($0, "´"); $0.view.insertText("é", replacementRange: NSRange(location: 3, length: 1)) }),
        // A word corrected somewhere else is one word.
        ("alpha beta¦\nalpha beta¦", "a correction", "Alpha beta¦\nalpha beta¦", { correct($0) }),
        ("alpha beta¦\nalpha beta¦", "a correction while composing", "Alpha beta¦\nalpha beta¦", { mark($0, "´"); correct($0) }),
        // Selections that touch are one cursor once they are typed over.
        ("x‹foo›‹foo› y", "over selections that touch", "xé¦ y", { editing in editing.step { mark(editing, "´"); editing.view.insertText("é", replacementRange: nowhere) } }),
    ] as [(String, String, String, (Editing) -> Void)] {
        let editing = try Editing.marked(start)
        defer { editing.close() }
        let undo = editing.buffer.undoManager, string = editing.buffer.string
        body(editing)
        try check(editing.marks == expected && !editing.view.hasMarkedText() && !editing.view.cursors.isComposing, "\(what) in \(start.debugDescription) made \(editing.marks.debugDescription), not \(expected.debugDescription)")
        let made = editing.buffer.string
        while undo.canUndo { undo.undo() }
        try check(editing.buffer.string == string, "\(what), all undone: \(editing.buffer.string.debugDescription)")
        while undo.canRedo { undo.redo() }
        if !what.hasPrefix("undo") { try check(editing.buffer.string == made, "\(what), all redone: \(editing.buffer.string.debugDescription)") }
    }
    // ⌫ takes what it would alone: in some scripts the last mark, not the letter.
    for letter in ["กำ", "ที่", "कि", "שָּׁ", "e\u{301}", "👩‍👩‍👧", "한", "🇫🇷", "1️⃣", "é"] {
        let several = try Editing(letter + " " + letter), alone = try Editing(letter)
        defer { several.close(); alone.close() }
        let length = (letter as NSString).length
        several.view.select([NSRange(location: length, length: 0), NSRange(location: 2 * length + 1, length: 0)])
        alone.view.setSelectedRange(NSRange(location: length, length: 0))
        several.run("deleteBackward:"); alone.step { alone.view.deleteBackward(nil) }
        try check(several.buffer.string == alone.buffer.string + " " + alone.buffer.string, "⌫ after \(letter) left \(several.buffer.string.debugDescription), alone \(alone.buffer.string.debugDescription)")
    }
    // ↓ with every cursor in one long line.
    let long = String(repeating: "{\"key\": 12345}, ", count: 6_000), lines = try Editing(long + "\n" + long)
    defer { lines.close() }
    lines.view.select((0..<1_000).map { NSRange(location: $0 * 96, length: 0) })
    let clock = ContinuousClock(), took = clock.measure { lines.run("moveDown:") }
    try check(lines.view.selections.count == 1_000 && lines.view.selections[7].location == long.utf16.count + 1 + 7 * 96, "↓ in a long line went to \(lines.view.selections[7])")
    try check(took < .seconds(2), "↓ at 1,000 cursors in one line took \(took)")
}

@MainActor private func inputMethods() throws {
    // ⌥E, then e: "´" shows at the main cursor, "é" comes to each.
    let editing = try Editing.marked("caf¦ resum¦ ‹x›")
    defer { editing.close() }
    let view = editing.view, undo = editing.buffer.undoManager, start = editing.marks
    view.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
    try check(view.hasMarkedText() && editing.marks == "caf´¦ resum¦ ¦", "composing: \(editing.marks.debugDescription)")
    view.insertText("é", replacementRange: nowhere)
    try check(!view.hasMarkedText() && editing.marks == "café¦ resumé¦ é¦", "composed: \(editing.marks.debugDescription)")
    while undo.canUndo { undo.undo() }
    try check(editing.marks == start, "undone: \(editing.marks.debugDescription)")
    while undo.canRedo { undo.redo() }
    try check(editing.buffer.string == "café resumé é", "redone: \(editing.buffer.string.debugDescription)")
    // Several signs, longer and shorter, then left as they are.
    view.select([NSRange(location: 0, length: 0), NSRange(location: 5, length: 0)])
    for text in ["に", "にほ", "日本", "日"] { view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: nowhere) }
    try check(editing.marks == "日¦café ¦resumé é", "composing longer: \(editing.marks.debugDescription)")
    view.unmarkText()
    try check(editing.marks == "日¦café 日¦resumé é", "kept: \(editing.marks.debugDescription)")
    undo.undo()
    try check(editing.marks == "¦café ¦resumé é", "kept and undone: \(editing.marks.debugDescription)")
    // Given up: nothing is left of it.
    view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
    view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: nowhere)
    try check(!view.hasMarkedText() && editing.marks == "¦café ¦resumé é", "given up: \(editing.marks.debugDescription)")
    editing.type("-")
    try check(editing.marks == "-¦café -¦resumé é", "typing after it: \(editing.marks.debugDescription)")
    // Holding a key: its accent replaces the letter, at each.
    editing.type("e")
    view.insertText("è", replacementRange: NSRange(location: view.selectedRange().location - 1, length: 1))
    try check(editing.marks == "-è¦café -è¦resumé é", "an accent chosen: \(editing.marks.debugDescription)")
    try composing()
    print("PASS dead keys, input methods and held keys type at every cursor")
}

@MainActor private func pasteboard() throws {
    let board = NSPasteboard.general, kept = board.pasteboardItems?.compactMap { item -> [(NSPasteboard.PasteboardType, Data)]? in
        item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
    } ?? []
    defer {
        board.clearContents()
        board.writeObjects(kept.map { parts in let item = NSPasteboardItem(); for (type, data) in parts { item.setData(data, forType: type) }; return item })
    }
    func put(_ text: String) { board.clearContents(); board.setString(text, forType: .string) }
    let editing = try Editing.marked("‹one› two ‹three›\n")
    defer { editing.close() }
    editing.view.copy(nil)
    try check(board.string(forType: .string) == "one\nthree", "copied \(String(describing: board.string(forType: .string)))")
    editing.view.cut(nil)
    try check(editing.marks == "¦ two ¦\n", "cut: \(editing.marks.debugDescription)")
    editing.view.paste(nil)
    try check(editing.marks == "one¦ two three¦\n", "a line each: \(editing.marks.debugDescription)")
    put("x\ny\nz"); editing.view.paste(nil)
    try check(editing.buffer.string == "onex\ny\nz two threex\ny\nz\n", "all of it at each: \(editing.buffer.string.debugDescription)")
    editing.buffer.undoManager.undo(); editing.buffer.undoManager.undo(); editing.buffer.undoManager.undo()
    try check(editing.marks == "‹one› two ‹three›\n", "undone: \(editing.marks.debugDescription)")
    // Whole lines, copied with nothing selected, go above each cursor's line.
    editing.view.select([NSRange(location: 1, length: 0)]); editing.view.copy(nil)
    let two = try Editing.marked("a¦\nb¦\n")
    defer { two.close() }
    two.view.paste(nil)
    try check(two.marks == "one two three\na¦\none two three\nb¦\n", "whole lines: \(two.marks.debugDescription)")
    print("PASS copying, cutting and pasting with several cursors")
}

@MainActor private func shortcuts() throws {
    func after(_ text: String, _ keys: String) throws -> String {
        FindBarModel.reset()
        let editing = try Editing.marked(text)
        defer { editing.close() }
        for key in keys.split(separator: " ") { try check(editing.bench.press(String(key)), "\(key) wasn't taken") }
        return editing.marks
    }
    for (text, keys, expected) in [
        ("one\nt¦wo\nthree\n", "⌥⌘↓", "one\nt¦wo\nt¦hree\n"), ("one\nt¦wo\nthree\n", "⌥⌘↑ ⌥⌘↓", "o¦ne\nt¦wo\nt¦hree\n"),
        // Past a short line the column comes back.
        ("abcd¦\na\nabcdef\n", "⌥⌘↓ ⌥⌘↓", "abcd¦\na¦\nabcd¦ef\n"), ("‹ab›c\nabc\n", "⌥⌘↓", "‹ab›c\n‹ab›c\n"),
        ("fo¦o bar foo food Foo", "⌘D", "‹foo› bar foo food Foo"), ("fo¦o bar foo food Foo", "⌘D ⌘D ⌘D", "‹foo› bar ‹foo› food Foo"),
        ("‹fo›o bar foo Foo", "⌘D ⌘D", "‹fo›o bar ‹fo›o ‹Fo›o"), ("‹foo› bar foo foo", "⌘K ⌘D", "foo bar ‹foo› foo"),
        ("foo fo¦o foo", "⇧⌘L", "‹foo› ‹foo› ‹foo›"), ("foo fo¦o foo", "⌘F2", "‹foo› ‹foo› ‹foo›"),
        ("‹foo› bar foo", "⌘D ⌘U", "‹foo› bar foo"), ("foo ¦bar foo", "⌘D ⌘D ⌘U", "foo ¦bar foo"),
        ("‹one\ntwo\nth›ree\n", "⌥⇧I", "one¦\ntwo¦\nth¦ree\n"),
        ("a¦bcd\nabcd\nab\n", "⌥⇧⌘↓ ⌥⇧⌘→ ⌥⇧⌘→", "a‹bc›d\na‹bc›d\nab\n"), ("abcd\nab¦cd\n", "⌥⇧⌘← ⌥⇧⌘↑", "a‹b›cd\na‹b›cd\n"), ("ab\na¦b\nab", "⌥⇧⌘PageDown", "ab\na¦b\na¦b"),
        // The lines' own keys at each.
        ("on¦e\ntwo\nth¦ree\n", "⌘/", "// on¦e\ntwo\n// th¦ree\n"), ("on¦e\ntwo\nth¦ree\n", "⇧⌘K", "tw¦o\n¦"), ("a¦\nb¦\nc\n", "⌥↓", "c\na¦\nb¦\n"),
        ("  a¦b\n  a¦b\n", "Home", "  ¦ab\n  ¦ab\n"), ("  a¦b\n  a¦b\n", "Home Home", "¦  ab\n¦  ab\n"), ("a¦b\na¦b\n", "⇧End", "a‹b›\na‹b›\n"),
        ("f(a¦) + g(b¦)", "⌃⇧⌘→ ⌃⇧⌘→", "f‹(a)› + g‹(b)›"), ("f(a¦) + g(b¦)", "⌃⇧⌘→ ⌃⇧⌘→ ⌃⇧⌘←", "f(‹a›) + g(‹b›)"), ("¦(a) ¦(b)", "⇧⌘\\", "(a¦) (b¦)"),
    ] {
        let made = try after(text, keys)
        try check(made == expected, "\(keys) on \(text.debugDescription) made \(made.debugDescription), not \(expected.debugDescription)")
    }
    // The main one is the first made: it is what the rest of the app knows of, and Esc leaves it.
    let editing = try Editing.marked("one two one two one")
    defer { editing.close() }
    editing.view.select([NSRange(location: 9, length: 0)])
    _ = editing.press("⌘D ⌘D ⌘D")
    try check(editing.view.selections.count == 3 && editing.view.selectedRange() == NSRange(location: 8, length: 3), "the main one is \(editing.view.selectedRange())")
    editing.type("x"); _ = editing.press("⌘]")
    try check(editing.view.selectedRange().location == 4 + 7, "after an edit the main one is at \(editing.view.selectedRange())")
    editing.run("cancelOperation:")
    try check(editing.marks == "    x two x¦ two x", "Esc left \(editing.marks.debugDescription)")
    // ⌘U knows single cursors too, and nothing of a text that changed since.
    editing.view.setSelectedRange(NSRange(location: 0, length: 0)); editing.view.setSelectedRange(NSRange(location: 3, length: 2))
    _ = editing.press("⌘U"); try check(editing.view.selectedRange() == NSRange(location: 0, length: 0), "⌘U went to \(editing.view.selectedRange())")
    editing.type("z"); _ = editing.press("⌘U")
    try check(editing.view.selectedRange() == NSRange(location: 1, length: 0), "⌘U after typing went to \(editing.view.selectedRange())")

    // From the find bar: its search, and the keyboard goes to the text.
    FindBarModel.reset()
    let finding = try Editing.marked("¦a.c abc a.c abc")
    defer { finding.close() }
    _ = finding.bench.press("⌘F"); finding.view.find.setQuery("a.c"); finding.view.find.toggleRegex()
    try check(finding.bench.press("⌘D") && finding.bench.window.firstResponder === finding.view && finding.marks == "‹a.c› ‹abc› a.c abc", "⌘D in the bar: \(finding.marks.debugDescription)")
    _ = finding.press("⇧⌘L"); finding.type("-")
    try check(finding.marks == "-¦ -¦ -¦ -¦", "⇧⌘L after it: \(finding.marks.debugDescription)")
    finding.buffer.undoManager.undo(); finding.bench.window.makeFirstResponder(finding.view.find.queryField)
    try check(finding.bench.press("⌥Return") && finding.view.cursors.current.all.count == 4, "⌥Return: \(finding.marks.debugDescription)")
    finding.view.find.close()
    print("PASS ⌥⌘↑ ⌥⌘↓, ⌘D, ⌘K ⌘D, ⇧⌘L, ⌘F2, ⌘U, ⌥⇧I, boxes, the lines’ keys and Esc")
}

@MainActor private func mouseAndDrawing() throws {
    let editing = try Editing.marked("¦abcdef\nabcdef\nab\nabcdef\n")
    defer { editing.close() }
    try editing.click(9, .option); try editing.click(19, .option)
    try check(editing.marks == "¦abcdef\nab¦cdef\nab\nab¦cdef\n", "⌥-clicks: \(editing.marks.debugDescription)")
    try editing.click(9, .option)
    try check(editing.marks == "¦abcdef\nabcdef\nab\nab¦cdef\n", "⌥-click on a cursor: \(editing.marks.debugDescription)")
    try editing.click(8, .option, to: 10)
    try check(editing.marks == "¦abcdef\na‹bc›def\nab\nab¦cdef\n", "⌥-drag: \(editing.marks.debugDescription)")
    _ = editing.press("⌘U")
    try check(editing.marks == "¦abcdef\nabcdef\nab\nab¦cdef\n", "⌘U after a drag: \(editing.marks.debugDescription)")
    try editing.click(19, .option, count: 2)
    try check(editing.view.selections.last == NSRange(location: 17, length: 6), "⌥-double-click: \(editing.marks.debugDescription)")
    editing.view.setSelectedRange(NSRange(location: 1, length: 0))
    try editing.click(19, [.option, .shift])
    try check(editing.marks == "a‹b›cdef\na‹b›cdef\na‹b›\na‹b›cdef\n", "⌥⇧-click: \(editing.marks.debugDescription)")
    try editing.click(19, [.option, .shift], to: 10)
    try check(editing.marks == "a‹bc›def\na‹bc›def\nab\nabcdef\n", "⌥⇧-drag: \(editing.marks.debugDescription)")
    // A click of any other kind, Find or an edit from elsewhere: one cursor.
    editing.view.setSelectedRange(NSRange(location: 2, length: 0))
    try check(editing.view.cursors.several == nil && editing.marks == "ab¦cdef\nabcdef\nab\nabcdef\n", "a click: \(editing.marks.debugDescription)")
    editing.view.select([NSRange(location: 0, length: 0), NSRange(location: 25, length: 0)])
    editing.buffer.storage.replaceCharacters(in: NSRange(location: 0, length: 20), with: "")
    try check(editing.view.cursors.several == nil, "an edit from elsewhere left \(editing.view.selections)")
    editing.view.select([NSRange(location: 0, length: 0), NSRange(location: 4, length: 0)])
    editing.buffer.load("x")
    try check(editing.view.cursors.several == nil && editing.view.selections.allSatisfy { NSMaxRange($0) <= 1 }, "a reload left \(editing.view.selections)")

    // Drawn: a mark at each of the others, their selections as the main one's, and only those in sight.
    let drawn = try Editing.marked("¦one\n‹two›\nthree¦\n" + String(repeating: "line\n", count: 200) + "¦")
    defer { drawn.close() }
    let marks = drawn.view.cursors.marks(in: drawn.view.visibleRect)
    try check(marks.count == 1 && marks[0] == drawn.view.caretRect(at: 13), "the marks are at \(marks)")
    let view = drawn.view, picture = view.bitmapImageRepForCachingDisplay(in: view.visibleRect)!
    view.cacheDisplay(in: view.visibleRect, to: picture)
    func colour(_ offset: Int) -> NSColor? {
        let rect = view.caretRect(at: offset)!, scale = CGFloat(picture.pixelsWide) / view.visibleRect.width
        return picture.colorAt(x: Int((rect.maxX + 0.5 - view.visibleRect.minX) * scale), y: Int((rect.minY + 1.5 - view.visibleRect.minY) * scale))
    }
    try check(colour(5) != colour(10) && colour(5) != nil, "the second cursor's selection isn't drawn")
    print("PASS ⌥-click, ⌥-drag, ⌥⇧-drag, and what is drawn")
}

@MainActor private func speed() throws {
    let line = "    let value = compute(first, second) // what it is for\n"
    func median(_ count: Int) throws -> (typing: Double, moving: Double) {
        let editing = try Editing(String(repeating: line, count: 5_000))
        defer { editing.close() }
        editing.buffer.setSpans((0..<5_000).map { HighlightSpan(start: $0 * line.utf8.count + 4, end: $0 * line.utf8.count + 7, kind: .keyword) })
        editing.view.select((0..<count).map { NSRange(location: $0 * line.utf16.count + 7, length: 0) })
        func time(_ body: () -> Void) -> Double {
            var times: [Double] = []
            for _ in 0..<9 { let start = ContinuousClock.now; body(); editing.view.displayIfNeeded(); times.append(Double((ContinuousClock.now - start).components.attoseconds) / 1e15) }
            return times.sorted()[4]
        }
        let typing = time { editing.type("x") }
        // Typed one by one, the colours between the cursors stay.
        if count <= TextCursors.apart { try check(editing.buffer.spans.count(overlapping: 0, editing.buffer.utf8Length, limit: .max) { _ in true } >= 5_000 - count, "typing took the colours between \(count) cursors") }
        return (typing, time { editing.view.doCommand(by: #selector(NSResponder.moveRight(_:))) })
    }
    let one = try median(1), hundred = try median(100), thousand = try median(1_000)
    print(String(format: "     a key at 1, 100 and 1,000 cursors in 5,000 lines: %.1f, %.1f and %.1f ms; → %.1f, %.1f and %.1f ms", one.typing, hundred.typing, thousand.typing, one.moving, hundred.moving, thousand.moving))
    // Unoptimised here, and on a busy Mac; optimised a key at 100 took 6 ms (December 23).
    try check(hundred.typing < 200 && hundred.moving < 80, "100 cursors are slow")
    print("PASS typing with 100 cursors")
}

@MainActor func severalCursors() throws {
    try typing()
    try asEachAlone()
    try inputMethods()
    try pasteboard()
    try shortcuts()
    try mouseAndDrawing()
    try speed()
}
