import AppKit
import AtlasCore
import SwiftUI

// KB0: the key router with real key events, off screen (no window is shown).

struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}

/// A key as a US keyboard sends it.
struct Key {
    let code: UInt16
    let plain: String
    let shifted: String
    static let codes: [Character: (UInt16, String)] = [
        "a": (0, "A"), "s": (1, "S"), "f": (3, "F"), "g": (5, "G"), "z": (6, "Z"), "x": (7, "X"), "c": (8, "C"), "b": (11, "B"),
        "q": (12, "Q"), "w": (13, "W"), "t": (17, "T"), "1": (18, "!"), "2": (19, "@"), "3": (20, "#"), "0": (29, ")"), "=": (24, "+"), "-": (27, "_"), "]": (30, "}"),
        "[": (33, "{"), "p": (35, "P"), "l": (37, "L"), "k": (40, "K"), "\\": (42, "|"), "/": (44, "?"), "n": (45, "N"), "`": (50, "~"),
        "d": (2, "D"), "u": (32, "U"), "i": (34, "I"), "o": (31, "O"), "m": (46, "M"), "r": (15, "R"), "h": (4, "H"), "e": (14, "E"),
        "j": (38, "J"), "v": (9, "V"), "y": (16, "Y"), ",": (43, "<"), ".": (47, ">"),
    ]
    static let named: [KeyStroke.Key: (UInt16, Int)] = [
        .up: (126, NSUpArrowFunctionKey), .down: (125, NSDownArrowFunctionKey), .left: (123, NSLeftArrowFunctionKey),
        .right: (124, NSRightArrowFunctionKey), .home: (115, NSHomeFunctionKey), .end: (119, NSEndFunctionKey),
        .pageUp: (116, NSPageUpFunctionKey), .pageDown: (121, NSPageDownFunctionKey), .enter: (36, 13), .tab: (48, 9), .escape: (53, 27),
        .space: (49, 32), .delete: (51, 127), .function(2): (120, NSF1FunctionKey + 1), .function(1): (122, NSF1FunctionKey), .function(12): (111, NSF1FunctionKey + 11),
        .function(3): (99, NSF1FunctionKey + 2),
    ]
}
/// The event of "⇧⌘K" in a window.
@MainActor func keyEvent(_ text: String, in window: NSWindow?, isRepeat: Bool = false) -> NSEvent {
    let stroke = KeyStroke(text)!
    var flags: NSEvent.ModifierFlags = []
    if stroke.modifiers.contains(.control) { flags.insert(.control) }
    if stroke.modifiers.contains(.option) { flags.insert(.option) }
    if stroke.modifiers.contains(.shift) { flags.insert(.shift) }
    if stroke.modifiers.contains(.command) { flags.insert(.command) }
    let code: UInt16, characters: String
    if case .character(let character) = stroke.key {
        let key = Key.codes[character]!
        code = key.0
        characters = flags.contains(.shift) ? key.1 : String(character)
    } else {
        let key = Key.named[stroke.key]!
        code = key.0
        characters = String(Character(Unicode.Scalar(key.1)!))
        if key.1 > 0xF000 { flags.insert(.function) }
    }
    return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code)!
}

@MainActor final class TerminalStandIn: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor final class Bench {
    let window: NSWindow
    let scroll = FileTextScrollView()
    let field = NSTextField(string: "")
    let terminal = TerminalStandIn(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    let router = KeyRouter()
    var ran: [KeyCommand] = []
    /// Commands the window refuses now.
    var refused: Set<KeyCommand> = []

    init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scroll.frame = NSRect(x: 0, y: 40, width: 600, height: 360)
        // Scroll bars that take no room, whatever this Mac has: with a mouse a fresh view wraps
        // for a bar it hasn't shown yet (test_file_viewer_editor.swift tries those that do).
        scroll.scrollerStyle = .overlay
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        for view in [scroll, field, terminal] { content.addSubview(view) }
        window.contentView = content
        scroll.configure(text: "alpha\nbeta\n", fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
        content.layoutSubtreeIfNeeded()
        router.window = window
        router.isTerminal = { $0 is TerminalStandIn }
        router.perform = { [unowned self] command in
            guard !refused.contains(command) else { return false }
            ran.append(command)
            return true
        }
    }
    func press(_ text: String, isRepeat: Bool = false) -> Bool { router.handle(keyEvent(text, in: window, isRepeat: isRepeat)) }
    /// What a press ran, emptied.
    func runs(_ text: String) -> [KeyCommand] { ran = []; _ = press(text); return ran }
}

@MainActor private func focusDecides() throws {
    let bench = Bench()
    defer { bench.window.close() }
    try check(bench.window.makeFirstResponder(bench.scroll.textView), "the text refused focus")
    try check(bench.router.focus(of: bench.window.firstResponder) == .file, "a file's text isn't a file")
    try check(bench.press("⌘F") && bench.scroll.isFindBarVisible, "⌘F in a file didn't open its find bar")
    // The find bar's field belongs to the file, not to other text fields.
    if let bar = bench.scroll.findBarView, let responder = bench.window.firstResponder as? NSView, responder.isDescendant(of: bar) {
        try check(bench.router.focus(of: responder) == .find, "the find bar isn't the file's")
        try check(bench.press("⌘F") && bench.ran.isEmpty, "⌘F in the find bar left the file")
    } else { throw FixtureFailure(message: "the find bar didn't take the keyboard") }
    try check(bench.window.makeFirstResponder(bench.field), "the field refused focus")
    try check(bench.router.focus(of: bench.window.firstResponder) == .text, "a text field isn't text")
    // The menu's own key is left to the menu; a command's second key is the router's.
    try check(!bench.press("⌘F") && bench.ran.isEmpty, "⌘F outside a file didn't go to the menu")
    try check(!bench.press("⌘S") && !bench.press("⌘B") && bench.ran.isEmpty, "a menu key was taken")
    try check(bench.runs("⌘0") == [.toggleSidebar], "⌘0 didn't toggle the sidebar")
    try check(bench.runs("⌃Tab") == [.nextTab] && bench.runs("⌃⇧Tab") == [.previousTab], "⌃Tab")
    try check(bench.runs("⇧⌘=") == [.biggerText], "⌘+ as ⇧⌘=")
    // Shifted signs, which a menu item can miss, are the router's.
    try check(bench.runs("⇧⌘]") == [.nextTab] && bench.runs("⇧⌘[") == [.previousTab] && bench.runs("⌃⇧`") == [.newTerminal], "a shifted sign")
    bench.refused = [.nextTab]
    try check(!bench.press("⌃Tab"), "a command that can't run took its key")
    try check(!bench.press("⌘Q") && !bench.press("a"), "an unbound key was taken")

    // A terminal keeps its keys.
    bench.refused = []
    try check(bench.window.makeFirstResponder(bench.terminal), "the terminal refused focus")
    try check(bench.router.focus(of: bench.window.firstResponder) == .terminal, "a terminal isn't one")
    for text in ["⌃C", "⌃G", "⌃-", "⌥Z", "F1", "F12", "⌃K", "Home", "PageUp", "⌥↑"] {
        bench.ran = []
        try check(!bench.press(text) && bench.ran.isEmpty, "\(text) was taken from a terminal")
    }
    try check(bench.runs("⌃Tab") == [.nextTab], "⌃Tab in a terminal")
    print("PASS a key means what the focus says; the menus and terminals keep theirs")
}

@MainActor private func otherWindows() throws {
    let bench = Bench()
    defer { bench.window.close() }
    let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    defer { other.close() }
    try check(!bench.router.handle(keyEvent("⌃Tab", in: other)) && bench.ran.isEmpty, "another window's ⌃Tab switched tabs")
    try check(bench.router.handle(keyEvent("⇧⌘=", in: other)) && bench.ran == [.biggerText], "⌘+ in Settings")
    bench.ran = []
    try check(!bench.router.handle(keyEvent("⌘0", in: nil)) && bench.ran.isEmpty, "a key with no window ran")
    // An input method composing keeps every key.
    try check(bench.window.makeFirstResponder(bench.field), "the field refused focus")
    let editor = bench.window.firstResponder as! NSTextView
    editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(editor.hasMarkedText() && !bench.press("⌃Tab") && bench.ran.isEmpty, "a key was taken from an input method")
    editor.unmarkText()
    try check(bench.press("⌃Tab"), "⌃Tab after composing")
    print("PASS other windows and input methods keep their keys")
}

/// A document in the bench's editor, as its tab has it.
@MainActor final class Editing {
    let bench = Bench()
    let buffer = TextBuffer()
    var view: FileTextView { bench.scroll.textView }

    init(_ text: String, language: FileLanguage = .swift, editable: Bool = true) throws {
        buffer.load(text)
        buffer.language = language
        buffer.lineEnding = TextFileFormat.detect(text).lineEnding.rawValue
        bench.scroll.attach(document: buffer, editable: editable, fontSize: 12, wraps: false, place: ScrollPlace(),
                            selection: NSRange(location: 0, length: 0), onPlace: { _ in }, onSelection: { _, _ in })
        bench.window.contentView?.layoutSubtreeIfNeeded()
        try check(bench.window.makeFirstResponder(view), "the text refused focus")
        // One undo step per key, as each event is on its own in the app.
        buffer.undoManager.groupsByEvent = false
    }
    /// Presses a key at a place and says what the text and selection became.
    func press(_ key: String, at location: Int, length: Int = 0) -> String {
        view.setSelectedRange(NSRange(location: location, length: length))
        return press(key)
    }
    func press(_ keys: String) -> String {
        for key in keys.split(separator: " ") { _ = bench.press(String(key)) }
        return shown
    }
    /// The text with "|" for the cursor and "‹…›" for a selection.
    var shown: String {
        let text = NSMutableString(string: buffer.string), range = view.selectedRange()
        if range.length == 0 { text.insert("|", at: range.location) } else {
            text.insert("›", at: NSMaxRange(range)); text.insert("‹", at: range.location)
        }
        return text as String
    }
}

@MainActor private func editing() throws {
    // Each shortcut on "one / two / three" with the cursor in "two".
    let text = "one\n    two\nthree\n"
    for (key, expected) in [
        ("⌥↓", "one\nthree\n    t|wo\n"), ("⌥↑", "    t|wo\none\nthree\n"),
        ("⌥⇧↓", "one\n    two\n    t|wo\nthree\n"), ("⌥⇧↑", "one\n    t|wo\n    two\nthree\n"),
        ("⇧⌘K", "one\nthree|\n"), ("⌘Return", "one\n    two\n    |\nthree\n"), ("⇧⌘Return", "one\n    |\n    two\nthree\n"),
        ("⌘]", "one\n        t|wo\nthree\n"), ("⌘[", "one\nt|wo\nthree\n"), ("⌘/", "one\n    // t|wo\nthree\n"),
        ("⌘K ⌘C", "one\n    // t|wo\nthree\n"), ("⌥⇧A", "one\n    t/* | */wo\nthree\n"), ("⌘L", "one\n‹    two\n›three\n"),
        ("Home", "one\n    |two\nthree\n"), ("Home Home", "one\n|    two\nthree\n"), ("End", "one\n    two|\nthree\n"),
        ("⇧End", "one\n    t‹wo›\nthree\n"), ("⌃⇧⌘→", "one\n    ‹two›\nthree\n"), ("⌃⇧⌘→ ⌃⇧⌘→ ⌃⇧⌘←", "one\n    ‹two›\nthree\n"),
        ("⌃⇧⌘→ ⌃⇧⌘←", "one\n    t|wo\nthree\n"),
    ] {
        let editing = try Editing(text)
        defer { editing.bench.window.close() }
        let after = editing.press(key, at: 9)
        try check(after == expected, "\(key) made \(after.debugDescription), not \(expected.debugDescription)")
        try check(editing.bench.ran.isEmpty, "\(key) also ran \(editing.bench.ran)")
        try check(editing.buffer.lines == LineStartIndex(editing.buffer.string), "\(key) left the line index behind")
        guard editing.buffer.string != text else { continue }
        // One undo step, and the cursor back where it was.
        try check(editing.buffer.changeCount > 0, "\(key) didn't mark the document changed")
        editing.buffer.undoManager.undo()
        try check(editing.shown == "one\n    t|wo\nthree\n", "undoing \(key) made \(editing.shown.debugDescription)")
        try check(!editing.buffer.undoManager.canUndo, "\(key) was more than one undo step")
        editing.buffer.undoManager.redo()
        // And again both ways, the cursor each time where it was.
        try check(editing.shown == expected, "redoing \(key) made \(editing.shown.debugDescription)")
        editing.buffer.undoManager.undo()
        try check(editing.shown == "one\n    t|wo\nthree\n", "undoing \(key) again made \(editing.shown.debugDescription)")
        editing.buffer.undoManager.redo()
        try check(editing.shown == expected, "redoing \(key) again made \(editing.shown.debugDescription)")
    }
    let crlf = try Editing("a\r\nb  \r\n")
    defer { crlf.bench.window.close() }
    try check(crlf.press("⌘Return", at: 0) == "a\r\n|\r\nb  \r\n", "a new line in a CRLF file")
    try check(crlf.press("⌘K ⌘X") == "a\r\n|\r\nb\r\n", "trimming a CRLF file")
    try check(crlf.press("⌥↓", at: 0) == "\r\n|a\r\nb\r\n", "moving a line of a CRLF file")

    // Tab over several lines, brackets, HTML's comments.
    let lines = try Editing("f {\n  a\n  b\n}\n")
    defer { lines.bench.window.close() }
    lines.view.setSelectedRange(NSRange(location: 4, length: 7))
    lines.view.insertTab(nil)
    try check(lines.shown == "f {\n‹    a\n    b›\n}\n", "Tab over lines made \(lines.shown.debugDescription)")
    lines.view.insertBacktab(nil)
    try check(lines.shown == "f {\n‹  a\n  b›\n}\n", "⇧Tab over lines made \(lines.shown.debugDescription)")
    try check(lines.press("⇧⌘\\", at: 2) == "f {\n  a\n  b\n|}\n", "the matching bracket")
    let html = try Editing("<p>\n", language: .html)
    defer { html.bench.window.close() }
    try check(html.press("⌘/", at: 3) == "<!-- <p>| -->\n", "an HTML comment")

    // A file that can't be edited keeps its text, and the window gets its key back.
    let read = try Editing(text, editable: false)
    defer { read.bench.window.close() }
    for key in ["⌥↓", "⇧⌘K", "⌘]", "⌘/", "⌥⇧A", "⌘K ⌘C"] { _ = read.press(key, at: 9) }
    try check(read.buffer.string == text, "a read-only file was edited")
    try check(!read.bench.press("⌘["), "⌘[ in a read-only file didn't go on to the menu")
    try check(read.press("⌘L", at: 9) == "one\n‹    two\n›three\n", "selecting a line of a read-only file")
    print("PASS each editing key does what VS Code's does, as one undo step that brings the cursor back; CRLF and read-only files keep theirs")
}

@MainActor private func wholeLinesOnThePasteboard() throws {
    let editing = try Editing("one\n  two\nthree")
    defer { editing.bench.window.close() }
    // A pasteboard of the test's own: the user's isn't touched.
    let board = NSPasteboard(name: NSPasteboard.Name("dev.thenoonlight.atlas.test-\(getpid())"))
    defer { board.releaseGlobally() }
    let view = editing.view
    view.editingPasteboard = board
    view.setSelectedRange(NSRange(location: 7, length: 0))
    try check(view.copiesItself, "copying with nothing selected is off")
    view.copy(nil)
    try check(board.string(forType: .string) == "  two\n", "copied \(board.string(forType: .string) ?? "nothing")")
    view.setSelectedRange(NSRange(location: 1, length: 0))
    let lines = view.wholeLines(on: board)
    try check(lines == "  two\n", "the lines weren't recognised")
    view.paste(nil)
    try check(editing.shown == "  two\no|ne\n  two\nthree", "pasted \(editing.shown.debugDescription)")
    view.setSelectedRange(NSRange(location: 0, length: 3))
    try check(view.wholeLines(on: board) == nil && !view.copiesItself, "a selection is replaced, not kept")
    view.copy(nil)
    try check(board.string(forType: .string) == "  t", "a single selection uses the supplied pasteboard")
    view.cut(nil)
    try check(view.string.hasPrefix("wo\n"), "the single selection was cut")
    // AppKit normally opens this group on the next event.
    editing.buffer.undoManager.beginUndoGrouping()
    view.paste(nil)
    editing.buffer.undoManager.endUndoGrouping()
    try check(view.string.hasPrefix("  two\n"), "the single selection was pasted")
    let item = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    view.setSelectedRange(NSRange(location: 0, length: 0))
    try check(view.validateUserInterfaceItem(item), "Copy is off with nothing selected")
    print("PASS Copy and Cut take the whole line with nothing selected, and Paste puts it above")
}

@MainActor private func sequences() throws {
    let editing = try Editing("a\n")
    let bench = editing.bench
    defer { bench.window.close() }
    try check(bench.press("⌘K") && bench.router.note == "⌘K pressed. Waiting for the next key…", "⌘K's note is \(bench.router.note ?? "missing")")
    try check(bench.press("⌘K", isRepeat: true) && bench.router.prefix != nil, "⌘K held down ended its own sequence")
    try check(bench.press("⌘Q") && bench.router.note == "⌘K ⌘Q isn’t a shortcut.", "an unknown second key said \(bench.router.note ?? "nothing")")
    try check(bench.router.prefix == nil && !bench.press("⌘Q"), "the key after an unknown sequence was taken")
    try check(bench.press("⌘K") && bench.press("Esc") && bench.router.note == nil && bench.router.prefix == nil, "Esc didn't end a sequence")
    // A click, another window or a terminal ends it too.
    _ = bench.press("⌘K")
    let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: bench.window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    try check(!bench.router.handle(click) && bench.router.prefix == nil, "a click didn't end a sequence")
    _ = bench.press("⌘K")
    try check(bench.window.makeFirstResponder(bench.terminal), "the terminal refused focus")
    try check(!bench.press("⌃C") && !bench.press("a") && bench.router.prefix == nil, "a terminal lost the key after ⌘K")
    try check(!bench.press("⌘K") && bench.router.prefix == nil, "⌘K in a terminal began a sequence")

    // ⌃⇧M: Tab moves on.
    try check(bench.window.makeFirstResponder(editing.view), "the text refused focus")
    try check(!bench.press("Tab"), "Tab was taken from the text")
    try check(bench.press("⌃⇧M") && bench.router.tabMovesFocus && bench.press("Tab") && editing.buffer.string == "a\n", "Tab didn't move on")
    try check(bench.window.makeFirstResponder(editing.view) && bench.press("⌃⇧M") && !bench.press("Tab"), "⌃⇧M again didn't give Tab back")
    print("PASS ⌘K waits for its next key and says so; Esc, a click and a terminal end it; ⌃⇧M switches what Tab does")
}

/// KB2: the find bar through its keys and its field.
@MainActor private func finding() throws {
    FindBarModel.reset()
    let text = "let one = 1\nlet two = One + one\n// one\n"
    let editing = try Editing(text)
    let bench = editing.bench, find = editing.view.find
    defer { bench.window.close(); FindBarModel.reset() }
    func settle() { RunLoop.current.run(until: Date().addingTimeInterval(FindBarModel.pause + 0.35)) }
    /// Types into the field as the keyboard would.
    func type(_ string: String) throws {
        guard let editor = find.queryField?.currentEditor() as? NSTextView else { throw FixtureFailure(message: "the find field has no keyboard") }
        editor.selectAll(nil); editor.insertText(string, replacementRange: editor.selectedRange())
    }

    // ⌘F opens with the word at the cursor, and the text doesn't move.
    try check(editing.press("⌘F", at: 5) == "let o|ne = 1\nlet two = One + one\n// one\n", "⌘F moved the cursor")
    try check(find.isVisible && bench.scroll.isFindBarVisible && find.search.query == "one" && find.result.matches.count == 4, "⌘F found \(find.result.matches)")
    try check(bench.scroll.findBarView.map { $0.frame.height == 36 && $0.frame.width >= 590 } == true, "the bar is \(bench.scroll.findBarView?.frame ?? .zero)")
    try check(find.focused == .query, "the field isn't marked as in use")
    try check(FindText.status(find) == "4 matches", FindText.status(find))
    // Next and previous, around the ends, from the field and from the text.
    for (key, status) in [("⌘G", "2 of 4"), ("⌘G", "3 of 4"), ("⌘G", "4 of 4"), ("⌘G", "1 of 4"), ("⇧⌘G", "4 of 4"), ("F3", "1 of 4"), ("⇧F3", "4 of 4")] {
        _ = editing.press(key)
        try check(FindText.status(find) == status, "\(key) went to \(FindText.status(find)), not \(status)")
    }
    // The switches.
    _ = editing.press("⌥⌘C")
    try check(find.search.options.caseSensitive && find.result.matches.count == 3, "⌥⌘C")
    _ = editing.press("⌥⌘C ⌥⌘W ⌥⌘R")
    try check(find.search.options == TextFindOptions(wholeWord: true, regex: true), "⌥⌘W and ⌥⌘R")
    try type("^let (")
    try check(FindText.status(find) == "Not a regular expression" && FindText.isFailure(find), FindText.status(find))
    try type(#"^let (\w+)"#)
    try check(find.result.matches.count == 2, "a regular expression found \(find.result.matches)")
    // Typing goes to the match from where the cursor was.
    _ = editing.press("⌥⌘W ⌥⌘R")
    try type("two")
    try check(editing.shown == "let one = 1\nlet ‹two› = One + one\n// one\n", "typing went to \(editing.shown.debugDescription)")
    try type("nothing")
    try check(FindText.status(find) == "No results" && FindText.isFailure(find), FindText.status(find))

    // Replacing: one, then all, each one undo step.
    try type("one")
    editing.view.setSelectedRange(NSRange(location: 0, length: 0))
    _ = editing.press("⌥⌘F")
    try check(find.replaces && bench.scroll.findBarView?.frame.height == 66 && find.replacementField != nil, "⌥⌘F didn't show the second row")
    try check(find.focused == .replacement, "⌥⌘F with a search typed doesn't go to the replacement")
    find.setReplacement("x$1")
    _ = editing.press("⇧⌘1")
    try check(editing.buffer.string == text && editing.shown.hasPrefix("let ‹one›"), "⇧⌘1 without a match selected replaced something")
    _ = editing.press("⇧⌘1")
    try check(editing.shown == "let x$1 = 1\nlet two = ‹One› + one\n// one\n", "⇧⌘1 made \(editing.shown.debugDescription)")
    _ = editing.press("⌘Return")
    try check(editing.buffer.string == "let x$1 = 1\nlet two = x$1 + x$1\n// x$1\n" && FindText.status(find) == "Replaced 3", "⌘Return made \(editing.shown.debugDescription)")
    editing.buffer.undoManager.undo()
    try check(editing.buffer.string == "let x$1 = 1\nlet two = One + one\n// one\n", "undoing Replace All was more than one step")
    editing.buffer.undoManager.undo()
    try check(editing.buffer.string == text, "undoing Replace")
    settle()
    try check(find.result.matches.count == 4, "the search didn't follow undo: \(find.result.matches)")

    // Typing in the text: matches move at once, and are searched again after a pause.
    editing.view.setSelectedRange(NSRange(location: 0, length: 0))
    editing.buffer.undoManager.beginUndoGrouping()
    editing.view.insertText("one ", replacementRange: NSRange(location: 0, length: 0))
    editing.buffer.undoManager.endUndoGrouping()
    try check(find.result.matches.first == NSRange(location: 8, length: 3), "matches didn't move with the text")
    settle()
    try check(find.result.matches.count == 5, "the text wasn't searched again")
    // ⌥Return selects them all, in the text.
    try check(bench.press("⌥Return") && bench.window.firstResponder === editing.view && editing.view.selections.count == 5, "⌥Return selected \(editing.view.selections)")
    // Esc closes from the text, and ⌘G still goes on; ⌘E takes the word at the cursor.
    editing.view.cancelOperation(nil)
    // Again with no bar to close: nothing happens (NSTextView has no such method).
    editing.view.cancelOperation(nil)
    try check(!FindBarModel.isOpen && !find.isVisible && !bench.scroll.isFindBarVisible && find.result.matches.isEmpty, "Esc didn't close the bar")
    try check(!bench.press("⌥⌘C") && !bench.press("⌥Return"), "the closed bar's keys were taken")
    try check(editing.press("⌘E", at: 21) != "" && FindBarModel.last.query == "two", "⌘E took \(FindBarModel.last.query)")
    try check(editing.press("⌘G", at: 0).contains("let ‹two›") && !find.isVisible, "⌘G with the bar closed")

    // Another tab: the open bar searches its text. A read-only one can't replace.
    _ = editing.press("⌘F")
    let other = TextBuffer()
    other.load("two two")
    bench.scroll.attach(document: other, editable: false, fontSize: 12, wraps: false, place: ScrollPlace(),
                        selection: NSRange(location: 0, length: 0), onPlace: { _ in }, onSelection: { _, _ in })
    settle()
    try check(find.isVisible && find.result.matches.count == 2 && !find.isEditable && !find.replaces, "the bar didn't follow the tab: \(find.result)")
    find.replaceAll()
    try check(other.string == "two two", "a read-only file was replaced in")
    print("PASS the find bar finds as you type, goes round, switches, replaces in one undo step, follows edits and tabs, and its keys work from the text too")
}

/// What the review of KB2 found, each as it was reproduced.
@MainActor private func findingWithCare() throws {
    func open(_ text: String, _ query: String, regex: Bool = false, replacing: Bool = false) throws -> Editing {
        FindBarModel.reset()
        let editing = try Editing(text)
        editing.view.setSelectedRange(NSRange(location: 0, length: 0))
        _ = editing.press(replacing ? "⌥⌘F" : "⌘F")
        if regex { editing.view.find.toggleRegex() }
        editing.view.find.setQuery(query)
        return editing
    }
    defer { FindBarModel.reset() }
    // Nothing is replaced with what can't be seen: the second row opens first.
    for key in ["⌘Return", "⇧⌘1"] {
        let editing = try open("one one\n", "one"); defer { editing.bench.window.close() }
        let find = editing.view.find
        _ = editing.press("⌘G"); _ = editing.press(key)
        try check(editing.buffer.string == "one one\n" && find.replaces && find.focused == .replacement, "\(key) without its row replaced: \(editing.shown)")
        find.setReplacement("1"); _ = editing.press(key)
        try check(editing.buffer.string == (key == "⌘Return" ? "1 1\n" : "one 1\n"), "\(key) then made \(editing.shown)")
    }
    // ⌘Z in the bar undoes the replacement, not the field's typing; typed in, it is the field's again.
    do {
        let editing = try open("one one\n", "one", replacing: true); defer { editing.bench.window.close() }
        editing.view.find.setReplacement("two")
        _ = editing.press("⌘Return")
        try check(editing.bench.press("⌘Z") && editing.buffer.string == "one one\n", "⌘Z in the bar left \(editing.shown)")
        try check(editing.bench.press("⇧⌘Z") && editing.buffer.string == "two two\n", "⇧⌘Z in the bar left \(editing.shown)")
        try check(editing.bench.press("⌘Z"), "⌘Z again")
        editing.view.find.setQuery("on")
        try check(!editing.bench.press("⌘Z") && editing.buffer.string == "one one\n", "⌘Z after typing isn't the field's")
    }
    // The field's own undo is read back: what is searched for is what it shows.
    do {
        let editing = try open("one two\n", "one"); defer { editing.bench.window.close() }
        let find = editing.view.find
        guard let field = find.queryField, let editor = field.currentEditor() as? NSTextView else { throw FixtureFailure(message: "no field") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        editor.allowsUndo = true
        editor.selectAll(nil); editor.insertText("two", replacementRange: editor.selectedRange())
        try check(find.search.query == "two", "typing: \(find.search.query)")
        editor.undoManager?.undo()
        try check(find.search.query == field.stringValue, "the field shows \(field.stringValue), \(find.search.query) is searched for")
    }
    // The selection is searched for as it is, also as an expression.
    do {
        let editing = try open("call(a.b)\ncallaxb\n", "x", regex: true); defer { editing.bench.window.close() }
        editing.view.find.close()
        editing.view.setSelectedRange(NSRange(location: 0, length: 9))
        _ = editing.press("⌘E"); _ = editing.press("⌘G")
        try check(editing.view.selectedRange() == NSRange(location: 0, length: 9), "⌘E with .* on went to \(editing.shown)")
    }
    // Replacing empty matches goes on to the next one; the last word's end too.
    do {
        let editing = try open("a\nb\nc", "$", regex: true, replacing: true); defer { editing.bench.window.close() }
        editing.view.find.setReplacement(";")
        editing.view.setSelectedRange(NSRange(location: 1, length: 0))
        for _ in 0..<3 { _ = editing.press("⇧⌘1") }
        try check(editing.buffer.string == "a;\nb;\nc;", "three times ⇧⌘1 on line ends: \(editing.shown)")
    }
    print("PASS replacing only in sight, undone from the bar, on past empty matches; ⌘E as it is written; Esc with nothing to close")
}

/// The bar lies over the text's top, and hides none of what was there.
@MainActor private func barOverTheText() throws {
    for wraps in [false, true] {
        FindBarModel.reset()
        defer { FindBarModel.reset() }
        let editing = try Editing((1...400).map { "line \($0)" }.joined(separator: "\n")), scroll = editing.bench.scroll, view = editing.view
        defer { editing.bench.window.close() }
        if wraps {
            scroll.attach(document: editing.buffer, editable: true, fontSize: 13, wraps: true, place: ScrollPlace(),
                          selection: NSRange(location: 0, length: 0), onPlace: { _ in }, onSelection: { _, _ in })
        }
        editing.bench.window.contentView?.layoutSubtreeIfNeeded()
        // All of it laid out: far lines' places are estimates before.
        view.layoutManager?.ensureLayout(for: view.textContainer!); view.sizeToFit()
        /// How far a line's top is under the bar's bottom.
        func room(_ line: Int) -> CGFloat {
            let top = scroll.convert(view.highlightRect(line: line)!, from: view).minY
            return top - (scroll.isFindBarVisible ? scroll.convert(scroll.findBarView!.bounds, from: scroll.findBarView!).maxY : 0)
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        for (step, rows) in [("⌘F", CGFloat(36)), ("⌥⌘F", 66)] {
            _ = editing.press(step)
            try check(scroll.findBarView?.frame.height == rows && room(1) >= 0, "\(step) at the top hides line 1 by \(-room(1)) (wraps: \(wraps))")
        }
        view.find.close()
        try check(scroll.contentView.bounds.minY == 0, "closing left the text at \(scroll.contentView.bounds.minY)")
        // In the middle: the text stays, unless the cursor's line would be covered.
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "line 205").location, length: 0))
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: view.highlightRect(line: 200)!.minY)); scroll.reflectScrolledClipView(scroll.contentView)
        let place = scroll.contentView.bounds.minY
        _ = editing.bench.press("⌘F")
        try check(scroll.contentView.bounds.minY == place && room(205) >= 0, "⌘F moved the text for nothing: \(place) to \(scroll.contentView.bounds.minY), line 205 \(room(205)) below the bar, line 200 \(room(200)) (wraps: \(wraps))")
        view.find.close()
        try check(scroll.contentView.bounds.minY == place, "closing moved the text")
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "line 200").location, length: 0))
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: place)); scroll.reflectScrolledClipView(scroll.contentView)
        _ = editing.bench.press("⌘F")
        try check(room(200) >= 0, "⌘F covers the cursor's line by \(-room(200))")
    }
    print("PASS the bar covers neither a file's first lines nor the cursor's, and closing it moves nothing")
}

/// A 2 MiB file: how long a search, a keystroke with the bar open and drawing take.
@MainActor private func findingInALargeFile() throws {
    FindBarModel.reset()
    let line = "    let value = compute(value, other: 12) // the value\n"
    let editing = try Editing(String(repeating: line, count: 2 * 1024 * 1024 / line.utf8.count))
    let find = editing.view.find
    defer { editing.bench.window.close(); FindBarModel.reset() }
    let clock = ContinuousClock()
    let open = clock.measure { _ = editing.press("⌘F", at: 9) }
    try check(find.result.matches.count == TextFindPattern.limit && FindText.status(find) == "20,000+ matches", FindText.status(find))
    let keys = 30
    editing.buffer.undoManager.beginUndoGrouping()
    let typing = clock.measure { for _ in 0..<keys { editing.view.insertText("x", replacementRange: NSRange(location: 0, length: 0)) } } / keys
    editing.buffer.undoManager.endUndoGrouping()
    let rare = clock.measure { find.setQuery("nowhere") }
    let image = editing.bench.scroll.bitmapImageRepForCachingDisplay(in: editing.bench.scroll.bounds)!
    let drawing = clock.measure { editing.bench.scroll.cacheDisplay(in: editing.bench.scroll.bounds, to: image) }
    try check(open < .milliseconds(900) && rare < .milliseconds(900) && typing < .milliseconds(60), "opening \(open), a search of it all \(rare), a key \(typing)")
    print("PASS 2 MiB: opening the bar \(open), searching all of it \(rare), a key with 20,000 matches \(typing), drawing \(drawing)")
}

/// The bar as it looks, for a person: written only where asked (KEY_BINDINGS_PICTURE).
@MainActor private func picture() throws {
    guard let path = ProcessInfo.processInfo.environment["KEY_BINDINGS_PICTURE"] else { return }
    let editing = try Editing("import Foundation\n\nstruct Greeter {\n    let name: String\n    func greet(name: String) -> String {\n        // The name is shown as typed.\n        \"Hello, \\(name)\"\n    }\n}\n")
    defer { editing.bench.window.close(); FindBarModel.reset() }
    editing.bench.window.appearance = NSAppearance(named: .darkAqua)
    _ = editing.press("⌘F", at: 45)
    editing.view.find.setReplacement("title")
    _ = editing.press("⌥⌘F ⌘G ⌥⌘W")
    let scroll = editing.bench.scroll
    editing.bench.window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    let image = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds)!
    scroll.cacheDisplay(in: scroll.bounds, to: image)
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

/// A key at the same place on another keyboard: the router reads what it types first.
@MainActor private func layouts() throws {
    let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    func strokes(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) -> [KeyStroke] {
        KeyRouter.strokes(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    // Key 50 types "\\" on a Czech keyboard, "<" on a German one, "]" on a Russian one:
    // with ⌃ that is the shell's, never ⌃`.
    for (typed, flags) in [("\\", NSEvent.ModifierFlags.control), ("<", .control), (">", [.control, .shift]), ("]", .control)] {
        // By a code no layout here gives a backtick, then by the real one with its place added.
        let read = strokes(50, typed, flags)
        try check(!KeyRouter.places(for: 50, base: Character(typed), flags: flags).contains { $0.key == .character("`") },
                  "⌃\(typed) was read as ⌃` (\(read))")
    }
    try check(KeyRouter.places(for: 30, base: "]", flags: [.command, .shift]) == [KeyStroke("⇧⌘]")!], "⇧⌘] by place")
    try check(KeyRouter.places(for: 30, base: "+", flags: [.command, .shift]) == [KeyStroke("⇧⌘]")!], "⇧⌘] on a German keyboard")
    try check(KeyRouter.places(for: 27, base: "ß", flags: .command).isEmpty && KeyRouter.places(for: 33, base: "ü", flags: .command).isEmpty,
              "an accented Latin letter is its own")
    try check(KeyRouter.places(for: 29, base: "à", flags: .command) == [KeyStroke("⌘0")!], "⌘0 on a French keyboard")
    try check(KeyRouter.places(for: 29, base: "à", flags: .control).isEmpty && KeyRouter.places(for: 27, base: "ß", flags: .command).isEmpty, "⌃à, ⌘ß")
    try check(KeyRouter.signWithOption("[", [.command, .option]) == KeyStroke("⌘["), "⌥⌘5 on a German keyboard")
    try check(KeyRouter.signWithOption("-", [.command, .option]) == nil && KeyRouter.signWithOption("“", [.command, .option]) == nil, "⌥'s other signs")
    try check(KeyRouter.typesLetter("ż", base: "z", .option) && KeyRouter.typesLetter("ą", base: "a", [.option, .shift]), "a Polish letter was a shortcut")
    try check(!KeyRouter.typesLetter("ω", base: "z", .option) && !KeyRouter.typesLetter("å", base: "a", [.option, .shift])
              && !KeyRouter.typesLetter("ˆ", base: "i", [.option, .shift]) && !KeyRouter.typesLetter("ż", base: "z", [.option, .command]) && !KeyRouter.typesLetter("÷", base: "/", .option), "⌥Z on a US keyboard")
    try check(KeyRouter.places(for: 1, base: "ы", flags: .command) == [KeyStroke("⌘S")!], "⌘S on a Russian keyboard")
    try check(KeyRouter.places(for: 44, base: "z", flags: .command).isEmpty, "a moved Latin key")
    // ⇧⌘] by its place, whatever the shifted bracket types here.
    try check(strokes(30, "}", [.command, .shift]).contains(KeyStroke("⇧⌘]")!), "⇧⌘] by place")
    try check(strokes(24, "+", [.command, .shift]).contains(KeyStroke("⌘+")!), "the shifted character itself")
    try check(strokes(69, "+", [.command, .numericPad]).contains(KeyStroke("⌘+")!), "the keypad's +")
    try check(strokes(126, "\u{F700}", [.command, .function, .numericPad]) == [KeyStroke("⌘↑")!], "an arrow")
    try check(strokes(76, "\u{3}", []) == [KeyStroke("Return")!], "the keypad's Enter")
    print("PASS a key is read by what it types, then by its place")
}

@main
@MainActor struct Fixture {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        do {
            try focusDecides()
            try otherWindows()
            try layouts()
            try sequences()
            try editing()
            try wholeLinesOnThePasteboard()
            try finding()
            try findingWithCare()
            try barOverTheText()
            try findingInALargeFile()
            try picture()
            try severalCursors()
            try folding()
            try twoViews()
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
