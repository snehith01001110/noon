import AppKit
import AtlasCore
import SwiftUI

// KB0: the key router with real key events, off screen (no window is shown).

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}

/// A key as a US keyboard sends it.
private struct Key {
    let code: UInt16
    let plain: String
    let shifted: String
    static let codes: [Character: (UInt16, String)] = [
        "a": (0, "A"), "s": (1, "S"), "f": (3, "F"), "g": (5, "G"), "z": (6, "Z"), "x": (7, "X"), "c": (8, "C"), "b": (11, "B"),
        "q": (12, "Q"), "w": (13, "W"), "t": (17, "T"), "1": (18, "!"), "0": (29, ")"), "=": (24, "+"), "-": (27, "_"), "]": (30, "}"),
        "[": (33, "{"), "p": (35, "P"), "l": (37, "L"), "k": (40, "K"), "\\": (42, "|"), "/": (44, "?"), "n": (45, "N"), "`": (50, "~"),
        "d": (2, "D"), "u": (32, "U"), "i": (34, "I"), "o": (31, "O"), "m": (46, "M"), "r": (15, "R"), "h": (4, "H"), "e": (14, "E"),
        "j": (38, "J"), "v": (9, "V"), "y": (16, "Y"), ",": (43, "<"), ".": (47, ">"),
    ]
    static let named: [KeyStroke.Key: (UInt16, Int)] = [
        .up: (126, NSUpArrowFunctionKey), .down: (125, NSDownArrowFunctionKey), .left: (123, NSLeftArrowFunctionKey),
        .right: (124, NSRightArrowFunctionKey), .home: (115, NSHomeFunctionKey), .end: (119, NSEndFunctionKey),
        .pageUp: (116, NSPageUpFunctionKey), .pageDown: (121, NSPageDownFunctionKey), .enter: (36, 13), .tab: (48, 9), .escape: (53, 27),
        .space: (49, 32), .delete: (51, 127), .function(1): (122, NSF1FunctionKey), .function(12): (111, NSF1FunctionKey + 11),
        .function(2): (120, NSF1FunctionKey + 1),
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

@MainActor private final class TerminalStandIn: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor private final class Bench {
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
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
