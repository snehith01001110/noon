import AppKit
import AtlasCore

// KB7: a file in two parts of the split editor, off screen: two views of one text. "¦" is a
// cursor and "‹…›" a selection. Part of scripts/test_key_bindings.sh.

@MainActor private final class Pair {
    let model = DocumentModel(key: FilesKey(root: .project("p"), id: "file"))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    let router = KeyRouter()
    let files = FilesModel()
    private(set) var scrolls: [Int: FileTextScrollView] = [:]
    /// The groups whose text the keyboard came to.
    var focused: [Int] = []
    var buffer: TextBuffer { model.buffer! }

    init(_ text: String, groups: [Int] = [0, 1]) {
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        router.window = window
        read(text)
        buffer.undoManager.groupsByEvent = false
        for group in groups { open(group) }
    }
    private var time: Int64 = 0
    func read(_ text: String) {
        time += 1
        let bytes = Data(text.utf8)
        model.receive(try! JSONDecoder().decode(FileContent.self, from: JSONSerialization.data(withJSONObject: [
            "id": "file", "path": "file.swift", "kind": "text", "content": text, "size": bytes.count, "digest": "\(text.hashValue)", "observed_at": time])))
    }
    func open(_ group: Int) {
        let scroll = FileTextScrollView()
        scroll.frame = NSRect(x: group * 400, y: 0, width: 400, height: 300)
        window.contentView!.addSubview(scroll)
        scrolls[group] = scroll
        update(group, inFront: scrolls.count == 1)
    }
    /// What SwiftUI does when something about the tab changed.
    func update(_ group: Int, inFront: Bool) {
        let scroll = scrolls[group]!, key = model.key
        scroll.group = group; scroll.onFocus = { [unowned self] in focused.append(group) }
        scroll.attach(document: buffer, editable: true, inFront: inFront, fontSize: 12, wraps: false, place: files.scrollPlace(for: key, in: group),
                      selection: model.selection(in: group), onPlace: { [files] in files.setScrollPlace($0, for: key, in: group) },
                      onSelection: { [unowned self] in model.select($0, in: group, isFront: $1) })
        window.contentView!.layoutSubtreeIfNeeded()
    }
    func close(_ group: Int) {
        let scroll = scrolls.removeValue(forKey: group)!
        scroll.savePosition(); scroll.detach(); scroll.removeFromSuperview()
    }
    func view(_ group: Int) -> FileTextView { scrolls[group]!.textView }
    func use(_ group: Int) { window.makeFirstResponder(view(group)) }
    func step(_ group: Int, _ edit: (FileTextView) -> Void) {
        use(group); edit(view(group))
    }
    func type(_ group: Int, _ text: String, at place: String? = nil) {
        step(group) { view in
            if let place { view.setSelectedRange(self.at(place)) }
            self.buffer.undoManager.beginUndoGrouping(); view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)); self.buffer.undoManager.endUndoGrouping()
        }
    }
    func press(_ group: Int, _ keys: String) {
        use(group)
        for key in keys.split(separator: " ") { _ = router.handle(keyEvent(String(key), in: window)) }
    }
    func at(_ place: String) -> NSRange { NSRange(location: (buffer.string as NSString).range(of: place).location, length: 0) }
    func shown(_ group: Int) -> String {
        let text = NSMutableString(string: buffer.string)
        for range in view(group).selections.sorted(by: { $0.location > $1.location }) {
            if range.length == 0 { text.insert("¦", at: range.location) } else { text.insert("›", at: NSMaxRange(range)); text.insert("‹", at: range.location) }
        }
        return text as String
    }
    /// The line at the top and how far into it the view begins.
    func top(_ group: Int) -> String {
        let view = view(group), y = scrolls[group]!.contentView.bounds.minY
        let glyph = view.layoutManager!.glyphIndex(for: NSPoint(x: 0, y: y - view.textContainerOrigin.y), in: view.textContainer!)
        let line = view.lineNumber(atCharacter: view.layoutManager!.characterIndexForGlyph(at: glyph))
        return "line \(line) + \(Int(y - view.highlightRect(line: line)!.minY))"
    }
    func scroll(_ group: Int, to y: CGFloat) {
        let scroll = scrolls[group]!
        scroll.layOut(throughLine: buffer.lines.lineCount)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y)); scroll.reflectScrolledClipView(scroll.contentView)
    }
    /// How the text is laid out in a view, for comparing with another's.
    func rows(_ group: Int) -> [String] {
        let manager = view(group).layoutManager!
        manager.ensureLayout(for: view(group).textContainer!)
        var rows: [String] = [], glyph = 0
        while glyph < manager.numberOfGlyphs {
            var range = NSRange()
            let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range), used = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            rows.append("\(manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)) at \(Int(rect.minY)), \(Int(used.width)) wide")
            glyph = NSMaxRange(range)
        }
        return rows
    }
}

private func numbered(_ count: Int) -> String { (1...count).map { "line \($0)" }.joined(separator: "\n") + "\n" }

@MainActor private func edits() throws {
    let pair = Pair("one\ntwo\nthree\nfour\n"); defer { pair.window.close() }
    try check(pair.buffer.views.count == 2 && pair.buffer.view === pair.scrolls[0], "\(pair.buffer.views.count) views")
    pair.view(1).setSelectedRange(NSRange(location: 8, length: 5)) // "three"
    pair.type(0, "X", at: "two")
    try check(pair.shown(0) == "one\nX¦two\nthree\nfour\n" && pair.shown(1) == "one\nXtwo\n‹three›\nfour\n", "typed in the left one: \(pair.shown(0)), \(pair.shown(1))")
    pair.type(1, "3")
    try check(pair.shown(0) == "one\nX¦two\n3\nfour\n" && pair.shown(1) == "one\nXtwo\n3¦\nfour\n", "typed in the right one: \(pair.shown(0)), \(pair.shown(1))")
    // Each has its own selection, and the model has the one in use.
    try check(pair.focused == [0, 1] && pair.model.selection(in: 0) == NSRange(location: 5, length: 0) && pair.model.selection(in: 1) == NSRange(location: 10, length: 0)
              && pair.model.selection == NSRange(location: 10, length: 0), "\(pair.focused): the document has \(pair.model.selection), \(pair.model.selection(in: 0)), \(pair.model.selection(in: 1))")

    // ⌘Z shows what it brings back where the keyboard is; the other stays.
    pair.view(0).setSelectedRange(NSRange(location: 0, length: 3))
    pair.buffer.undoManager.undo()
    try check(pair.shown(0) == "‹one›\nXtwo\nthree\nfour\n" && pair.shown(1) == "one\nXtwo\n‹three›\nfour\n", "⌘Z on the right: \(pair.shown(0)), \(pair.shown(1))")
    pair.buffer.undoManager.undo()
    try check(pair.shown(0) == "‹one›\ntwo\nthree\nfour\n" && pair.shown(1) == "one\n¦two\nthree\nfour\n", "⌘Z of what was typed on the left: \(pair.shown(0)), \(pair.shown(1))")
    pair.buffer.undoManager.redo()
    try check(pair.shown(0) == "‹one›\nXtwo\nthree\nfour\n" && pair.shown(1) == "one\nX¦two\nthree\nfour\n", "⇧⌘Z on the right: \(pair.shown(0)), \(pair.shown(1))")
    pair.use(0); pair.view(1).setSelectedRange(NSRange(location: 14, length: 0))
    pair.buffer.undoManager.undo()
    try check(pair.shown(0) == "one\n¦two\nthree\nfour\n" && pair.shown(1) == "one\ntwo\nthree¦\nfour\n", "⌘Z on the left: \(pair.shown(0)), \(pair.shown(1))")

    // A command, and several cursors.
    pair.press(1, "⌥↓")
    try check(pair.shown(1) == "one\ntwo\nfour\nthree¦\n", "⌥↓ on the right: \(pair.shown(1))")
    pair.use(0)
    let left = pair.shown(0)
    pair.buffer.undoManager.undo()
    try check(pair.shown(0) == "one\ntwo\nthree¦\nfour\n" && left == "one\n¦two\nfour\nthree\n", "⌘Z on the left of ⌥↓ on the right: \(left), then \(pair.shown(0))")
    pair.view(0).setSelectedRange(NSRange(location: 0, length: 0)); pair.press(0, "⌥⌘↓ ⌥⌘↓")
    pair.type(0, "-")
    try check(pair.shown(0) == "-¦one\n-¦two\n-¦three\nfour\n", "three cursors on the left: \(pair.shown(0))")
    pair.type(1, "!", at: "four")
    try check(pair.shown(0).filter { $0 == "¦" }.count == 1 && pair.buffer.string == "-one\n-two\n-three\n!four\n", "typed on the right: \(pair.shown(0))")
    pair.buffer.undoManager.undo(); pair.buffer.undoManager.undo()
    try check(pair.shown(1) == "¦one\n¦two\n¦three\nfour\n" && pair.view(0).selections.count == 1, "⌘Z on the right of three cursors’ typing: \(pair.shown(1)), \(pair.shown(0))")

    // What is composed on one side is typed when the keyboard goes to the other.
    pair.use(0); pair.view(0).setSelectedRange(NSRange(location: 0, length: 0))
    pair.buffer.undoManager.beginUndoGrouping()
    pair.view(0).setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    pair.use(1)
    pair.buffer.undoManager.endUndoGrouping()
    try check(!pair.buffer.hasMarkedText && pair.buffer.string == "´one\ntwo\nthree\nfour\n", "half typed: \(pair.buffer.hasMarkedText), \(pair.buffer.string.debugDescription)")
    print("PASS two views of one file: each its own cursors; ⌘Z shows what it brings back where the keyboard is")
}

@MainActor private func places() throws {
    let pair = Pair(numbered(400), groups: [0]); defer { pair.window.close() }
    pair.scroll(0, to: 3_000)
    pair.view(0).setSelectedRange(pair.at("line 190\n"))
    let place = pair.top(0)
    pair.open(1)
    try check(pair.top(1) == place && pair.view(1).selectedRange() == pair.at("line 190\n"), "the new one shows \(pair.top(1)), the first \(place)")
    // It goes elsewhere; an edit above, or ⌘Z of one, moves neither.
    pair.scroll(1, to: 500)
    let second = pair.top(1)
    pair.type(1, "typed ", at: "line 30\n")
    try check(pair.top(0) == place, "typing on the right moved the left from \(place) to \(pair.top(0))")
    pair.use(0); let caret = pair.view(0).selectedRange()
    pair.use(1); pair.scroll(1, to: 5_000)
    pair.buffer.undoManager.undo()
    try check(pair.top(0) == place && pair.view(0).selectedRange() == NSRange(location: caret.location - 6, length: 0), "⌘Z on the right moved the left to \(pair.top(0)), \(pair.view(0).selectedRange())")
    let shown = pair.view(1).lines(in: pair.view(1).visibleRect)!
    try check(shown.contains(30), "⌘Z on the right shows lines \(shown)")
    pair.scroll(1, to: 500)

    // A tab left on one side: the other's place isn't its.
    pair.close(1); pair.scroll(0, to: 1_000)
    let first = pair.top(0)
    pair.open(1)
    try check(pair.top(1) == second && pair.top(0) == first, "back on the right at \(pair.top(1)), left at \(second)")
    pair.type(0, "a", at: "line 60\n"); pair.close(0)
    pair.use(1); pair.buffer.undoManager.undo()
    try check(pair.buffer.string == numbered(400) && pair.view(1).selectedRange() == pair.at("line 60\n"), "⌘Z once the other is closed: \(pair.view(1).selectedRange())")
    pair.open(0)
    try check(pair.top(0) == first, "back on the left at \(pair.top(0)), left at \(first)")

    // The file changed on disk: both show it, where they were.
    pair.view(0).setSelectedRange(pair.at("line 70\n")); pair.view(1).setSelectedRange(pair.at("line 40\n")); pair.scroll(1, to: 500)
    let tops = [pair.top(0), pair.top(1)], carets = [pair.view(0).selectedRange(), pair.view(1).selectedRange()]
    pair.read(numbered(390)); pair.update(0, inFront: false); pair.update(1, inFront: true)
    try check(pair.buffer.lines.lineCount >= 390 && [pair.top(0), pair.top(1)] == tops && [pair.view(0).selectedRange(), pair.view(1).selectedRange()] == carets,
              "read again: \(pair.top(0)), \(pair.top(1)) after \(tops); \(pair.view(0).selectedRange()), \(pair.view(1).selectedRange()) after \(carets)")
    print("PASS each view of a file keeps its own place, through edits, ⌘Z and reads; a new one starts where the other is")
}

@MainActor private func foldsAndFinding() throws {
    let blocks = (1...60).map { "func f\($0)() {\n    one\n    two\n}\n" }.joined()
    let pair = Pair(blocks); defer { pair.window.close() }
    pair.scroll(1, to: 1_500)
    pair.view(1).setSelectedRange(pair.at("func f30")); pair.scroll(1, to: 1_500)
    let place = pair.top(1), line = pair.view(1).lineNumber(atCharacter: pair.at("func f30").location)
    pair.view(1).setSelectedRange(NSRange(location: pair.view(1).lineStarts[line] + 5, length: 0)); pair.scroll(1, to: 1_500)
    // Fold All on the left: the same lines on the right, whose cursor and place stay in sight.
    pair.press(0, "⌘K ⌘0")
    try check(pair.rows(0) == pair.rows(1) && pair.rows(1).count == 120, "\(pair.rows(0).count) and \(pair.rows(1).count) rows after ⌘K ⌘0")
    try check(pair.view(1).selectedRange().location == NSMaxRange(pair.view(1).characterRange(ofLine: line)!) - 1, "the cursor in a fold went to \(pair.view(1).selectedRange())")
    pair.press(0, "⌘K ⌘J")
    try check(pair.rows(0) == pair.rows(1) && pair.rows(1).count == 240 && pair.top(1).hasPrefix(place.components(separatedBy: " +")[0]), "after ⌘K ⌘J: \(pair.rows(1).count) rows, at \(pair.top(1)), before \(place)")
    // Each its own find bar, which follows the other's edits.
    pair.press(1, "⌘F"); pair.view(1).find.setQuery("two")
    pair.type(0, "two two ", at: "    one")
    for _ in 0..<20 where pair.view(1).find.result.matches.count != 62 { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    try check(pair.view(1).find.result.matches.count == 62 && !pair.scrolls[0]!.isFindBarVisible, "\(pair.view(1).find.result.matches.count) found after an edit on the other side")
    pair.view(1).find.close()
    print("PASS lines fold in both views; each finds for itself")
}

/// Keys at random in one and the other: laid out alike, and undone and redone to the letter.
@MainActor private func turns() throws {
    var random = Seeded(state: 60_270)
    let text = "struct A {\n    func one() {\n        if x {\n            y()\n        }\n    }\n    let b = 1 // é 🧭\n}\nlet c = 2\n"
    let keys = ["⌥↓", "⌥⇧↑", "⌘]", "⌘[", "⌘/", "⇧⌘K", "⌘D", "⌥⌘↓", "⌥⌘[", "⌥⌘]", "⌘K ⌘0", "⌘K ⌘J", "⌘Return", "⌘L", "Home", "End"]
    var steps = 0
    for round in 0..<60 {
        let pair = Pair(text); defer { pair.window.close() }
        let undo = pair.buffer.undoManager
        var done: [String] = []
        for _ in 0..<14 {
            let group = Int.random(in: 0...1, using: &random)
            pair.use(group)
            let view = pair.view(group), before = pair.buffer.string
            undo.beginUndoGrouping()
            switch Int.random(in: 0...6, using: &random) {
            case 0, 1:
                let typed = ["a", "\n", "{", "é", "🧭"].randomElement(using: &random)!
                view.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0)); done.append("\(group) \(typed.debugDescription)")
            case 2: view.doCommand(by: #selector(NSResponder.deleteBackward(_:))); done.append("\(group) ⌫")
            case 3:
                let at = (before as NSString).length == 0 ? 0 : (before as NSString).rangeOfComposedCharacterSequence(at: Int.random(in: 0..<(before as NSString).length, using: &random)).location
                view.setSelectedRange(NSRange(location: at, length: 0)); done.append("\(group) at \(at)")
            default:
                let key = keys.randomElement(using: &random)!
                pair.press(group, key); done.append("\(group) \(key)")
            }
            undo.endUndoGrouping()
            if Int.random(in: 0...4, using: &random) == 0, undo.canUndo {
                undo.undo(); done.append("\(group) ⌘Z")
                if Bool.random(using: &random), undo.canRedo { undo.redo(); done.append("\(group) ⇧⌘Z") }
            }
            steps += 1
            let length = pair.buffer.length
            for side in [0, 1] {
                try check(pair.view(side).selections.allSatisfy { NSMaxRange($0) <= length }, "round \(round), \(done): \(pair.view(side).selections) in \(length)")
                try check(pair.view(side).selections.allSatisfy { pair.buffer.folds.hiding($0.location) == nil }, "round \(round), \(done): a cursor inside a fold on side \(side)")
            }
            try check(pair.rows(0) == pair.rows(1), "round \(round), \(done): laid out differently")
        }
        while undo.canRedo { undo.redo() }
        let end = pair.buffer.string
        while undo.canUndo { undo.undo(); pair.use(Int.random(in: 0...1, using: &random)) }
        try check(pair.buffer.string == text, "round \(round), \(done): all undone it is \(pair.buffer.string.debugDescription)")
        while undo.canRedo { undo.redo(); pair.use(Int.random(in: 0...1, using: &random)) }
        try check(pair.buffer.string == end, "round \(round), \(done): all redone it is \(pair.buffer.string.debugDescription), not \(end.debugDescription)")
        let fresh = Pair(end); defer { fresh.window.close() }
        if pair.buffer.folds.isEmpty { try check(fresh.rows(0) == pair.rows(1), "round \(round), \(done): not laid out as a fresh view") }
    }
    print("PASS \(steps) keys in one view and the other: laid out alike, undone and redone to the letter")
}

@MainActor func twoViews() throws {
    FindBarModel.reset(); defer { FindBarModel.reset() }
    try edits()
    try places()
    try foldsAndFinding()
    try turns()
    try colours()
}

/// Each view colours what it shows from the text's one set of spans, a later one too.
@MainActor private func colours() throws {
    let text = (1...60).map { "let line\($0) = 1\n" }.joined(), pair = Pair(text); defer { pair.window.close() }
    var start = 0
    pair.buffer.setSpans(text.split(separator: "\n").map { line in
        defer { start += line.utf8.count + 1 }
        return HighlightSpan(start: start, end: start + 3, kind: .keyword)
    })
    /// The lines whose first three characters alone are coloured, once drawn.
    func coloured(_ group: Int) -> [Int] {
        let view = pair.view(group), manager = view.layoutManager!
        view.applyColours(in: view.colourRect.isEmpty ? view.bounds : view.colourRect)
        return (1...5).filter { line in
            var run = NSRange()
            let first = pair.buffer.lines.starts[line - 1], within = NSRange(location: 0, length: pair.buffer.length)
            return manager.temporaryAttribute(.foregroundColor, atCharacterIndex: first, longestEffectiveRange: &run, in: within) != nil && run == NSRange(location: first, length: 3)
        }
    }
    try check(coloured(0) == [1, 2, 3, 4, 5] && coloured(1) == [1, 2, 3, 4, 5], "coloured are \(coloured(0)) and \(coloured(1))")
    pair.type(0, "more ", at: " = 1\nlet line3")
    try check(coloured(0) == [1, 2, 3, 4, 5] && coloured(1) == [1, 2, 3, 4, 5], "after typing in the left one, coloured are \(coloured(0)) and \(coloured(1))")
    pair.close(1); pair.open(1)
    try check(coloured(0) == [1, 2, 3, 4, 5] && coloured(1) == [1, 2, 3, 4, 5], "in one opened later, coloured are \(coloured(0)) and \(coloured(1))")
    print("PASS two views of a text are both coloured, also one opened later")
}
