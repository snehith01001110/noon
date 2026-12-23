import AppKit
import AtlasCore
import SwiftUI

// KB0: the window's key router. The app delegate's key monitor hands it every key press
// before the menus and the focused view see it; it finds what the press means where the
// keyboard is (`KeyBindings.match`) and runs it, or leaves the event alone. The first
// key of a menu item goes to the menu, which shows and enables it.

@MainActor
final class KeyRouter: ObservableObject {
    /// Shown in the status bar: a sequence's first key waits for the next, or what was
    /// pressed isn't a shortcut.
    @Published private(set) var note: String?
    /// Noon's main window (`KeyWindowAnchor`): Help, Settings and sheets have their own keys.
    weak var window: NSWindow?
    /// Runs a window command; false when it can't now.
    var perform: @MainActor (KeyCommand) -> Bool = { _ in false }
    /// Whether a view is a terminal's (the app knows the class).
    var isTerminal: @MainActor (NSResponder) -> Bool = { _ in false }
    /// Whether the sidebar's Search tab has the keyboard.
    var searchHasFocus: @MainActor () -> Bool = { false }
    /// Zen Mode is on (KB3).
    var inZenMode: @MainActor () -> Bool = { false }
    private var lastEscape: TimeInterval?
    /// Two presses this close are "twice".
    static let twice: TimeInterval = 0.6

    /// ⌃⇧M: in a file, Tab goes to the next control instead of typing one.
    @Published private(set) var tabMovesFocus = false

    /// How long a sequence waits for its next key, and how long a note stays.
    static let patience: TimeInterval = 5
    private(set) var prefix: KeyStroke?
    private var expiry: DispatchWorkItem?

    /// Handles a key press: true when it was taken. A click ends a sequence.
    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { cancel(); return false }
        let presses = Self.strokes(event)
        guard let window = event.window, window === self.window, window.attachedSheet == nil else {
            cancel()
            return textSize(presses)
        }
        // An input method is composing: every key is its own.
        if (window.firstResponder as? any NSTextInputClient)?.hasMarkedText() == true { return false }
        let responder = window.firstResponder
        let focus = focus(of: responder)
        // The keyboard went to a terminal meanwhile: the key is the shell's.
        if prefix != nil, focus == .terminal { cancel() }
        if let prefix {
            // The first key held down repeats.
            if event.isARepeat, presses.contains(prefix) { return true }
            cancel()
            if case .command(let binding, _) = KeyBindings.match(presses, after: prefix, focus: focus) {
                if !run(binding, focus, responder) { NSSound.beep() }
            } else if let press = presses.first, press.key != .escape {
                show(KeyText.unknown(prefix, press))
            }
            return true
        }
        if tabMovesFocus, focus == .file, let press = presses.first, press.key == .tab, press.modifiers.isSubset(of: .shift) {
            if press.modifiers.isEmpty { window.selectNextKeyView(nil) } else { window.selectPreviousKeyView(nil) }
            return true
        }
        if focus != .terminal, let press = presses.first, press == KeyStroke(.escape), !event.isARepeat, leavesZen(at: event.timestamp) { return true }
        switch KeyBindings.match(presses, focus: focus) {
        case .none:
            return false
        case .prefix(let press):
            prefix = press
            show(KeyText.waiting(press))
            return true
        case .command(let binding, let chord):
            // The menu's own key as this keyboard types it: the menu runs it.
            if binding.menuTakesKey, chord == binding.shown, chord.presses.first == presses.first { return false }
            return run(binding, focus, responder)
        }
    }

    func toggleTabFocus() { tabMovesFocus.toggle() }
    private func run(_ binding: KeyBinding, _ focus: KeyFocus, _ responder: NSResponder?) -> Bool {
        if binding.command == .toggleTabFocus { toggleTabFocus(); return true }
        if KeyBindings.lookups.contains(binding.command) { return perform(binding.command) }
        let own = switch focus {
        case .file: binding.contexts.contains(.file)
        case .find: binding.contexts.contains(.find)
        case .terminal: binding.contexts.contains(.terminal)
        default: false
        }
        return own ? Self.target(of: responder)?.perform(binding.command) ?? false : perform(binding.command)
    }

    /// Esc twice ends Zen Mode (KB3); the first is the text's or its find bar's.
    private func leavesZen(at time: TimeInterval) -> Bool {
        guard inZenMode() else { return false }
        defer { lastEscape = time }
        guard let lastEscape, time - lastEscape < Self.twice else { return false }
        return perform(.zenMode)
    }

    /// Bigger Text's other keys work in every window (Settings shows the size).
    private func textSize(_ presses: [KeyStroke]) -> Bool {
        guard case .command(let binding, let chord) = KeyBindings.match(presses, focus: .other), binding.command == .biggerText,
              chord != binding.shown else { return false }
        return perform(.biggerText)
    }

    // MARK: Sequences

    /// Forgets a sequence's first key and its note.
    func cancel() {
        prefix = nil
        expiry?.cancel(); expiry = nil
        if note != nil { note = nil }
    }
    /// A sentence in the status bar for a moment: why a shortcut did nothing.
    func say(_ text: String) { prefix = nil; show(text) }
    /// Takes it back, unless another is there by now.
    func unsay(_ text: String) { if note == text { cancel() } }
    private func show(_ text: String) {
        note = text
        expiry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.cancel() }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience, execute: work)
    }

    // MARK: Where the keyboard is

    func focus(of responder: NSResponder?) -> KeyFocus {
        guard let responder else { return .other }
        if isTerminal(responder) { return .terminal }
        if responder is any KeyCommandTarget { return .file }
        if Self.target(of: responder) != nil { return .find }
        if searchHasFocus() { return .search }
        return responder is NSText ? .text : .other
    }
    /// The file's text the keyboard is in (or whose find bar it is in), or the terminal.
    static func target(of responder: NSResponder?) -> (any KeyCommandTarget)? {
        if let target = responder as? any KeyCommandTarget { return target }
        var view = (responder as? NSView)?.superview
        while let current = view {
            if let scroll = current as? NSScrollView, let target = scroll.documentView as? any KeyCommandTarget { return target }
            view = current.superview
        }
        return nil
    }

    // MARK: Reading a key press

    /// The ways to read a key press, the most exact first: the character this keyboard
    /// types without modifiers (with ⌘, the one the keyboard gives ⌘), then the shifted
    /// character itself ("+" for ⇧=). With ⌘ also the character ⌥ types (a German
    /// keyboard's "[" is ⌥5, so ⌥⌘5 is ⌘[) and the key at the same place on a US
    /// keyboard: for letters that aren't Latin, digits that need ⇧, and ⇧⌘[ and ⇧⌘]. Never without ⌘:
    /// a terminal has a use for each of those as it is typed.
    static func strokes(_ event: NSEvent) -> [KeyStroke] {
        let flags = event.modifierFlags, modifiers = Self.modifiers(flags)
        if let named = namedKeys[event.keyCode] { return [KeyStroke(named, modifiers)] }

        func printable(_ text: String?) -> Character? {
            guard let character = text?.lowercased().first, let scalar = character.unicodeScalars.first,
                  scalar.value > 0x20, scalar.value != 0x7F, !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
            return character
        }
        var found: [KeyStroke] = []
        func add(_ character: Character?, _ modifiers: KeyStroke.Modifiers) {
            guard let character else { return }
            let press = KeyStroke(.character(character), modifiers)
            if !found.contains(press) { found.append(press) }
        }
        if modifiers.contains(.command), let character = printable(event.characters(byApplyingModifiers: .command)), character.isASCII {
            add(character, modifiers)
        }
        let base = printable(event.characters(byApplyingModifiers: []))
        if typesLetter(printable(event.characters), base: base, modifiers) { return [] }
        add(base, modifiers)
        let typed = printable(event.charactersIgnoringModifiers)
        if modifiers.contains(.shift) {
            if let typed, typed != base, !typed.isLetter { add(typed, modifiers.subtracting(.shift)) }
        } else { add(typed, modifiers) }
        if modifiers.isSuperset(of: [.command, .option]) {
            let shift: NSEvent.ModifierFlags = modifiers.contains(.shift) ? .shift : []
            if let press = signWithOption(printable(event.characters(byApplyingModifiers: shift.union(.option))), modifiers), !found.contains(press) {
                found.append(press)
            }
        }
        for press in places(for: event.keyCode, base: base, flags: flags) where !found.contains(press) { found.append(press) }
        return found
    }

    /// The key at the same place on a US keyboard, where that is what is meant.
    static func places(for code: UInt16, base: Character?, flags: NSEvent.ModifierFlags) -> [KeyStroke] {
        let modifiers = modifiers(flags)
        guard modifiers.contains(.command), let place = places[code] else { return [] }
        let bracket = (place == "[" || place == "]") && modifiers == [.command, .shift]
        // A French keyboard's digits need ⇧: ⌘ with the key that types "à" is ⌘0.
        let digit = place.isNumber && modifiers == .command && base.map { !$0.isASCII && !$0.isNumber } == true
        return bracket || digit || base.map(isForeign) == true ? [KeyStroke(.character(place), modifiers)] : []
    }
    /// ⌥ with this key types a letter of the keyboard's own language (a Polish keyboard's
    /// ⌥Z is "ż"): that is text, not a shortcut. A US keyboard's Ω and Å are nobody's.
    static func typesLetter(_ typed: Character?, base: Character?, _ modifiers: KeyStroke.Modifiers) -> Bool {
        guard modifiers.contains(.option), modifiers.isDisjoint(with: [.command, .control]), let typed, typed.isLetter else { return false }
        // ⌥⇧I there is "ˆ", an accent on its own, which counts as a letter too.
        return typed != base && !"ωå".contains(typed) && typed.unicodeScalars.first?.properties.generalCategory != .modifierLetter
    }
    /// A sign this keyboard types only with ⌥, in a shortcut that has no ⌥: a German
    /// keyboard's ⌥⌘5 is ⌘[. Only the brackets and the backslash, which shortcuts use.
    static func signWithOption(_ typed: Character?, _ modifiers: KeyStroke.Modifiers) -> KeyStroke? {
        guard let typed, "[]\\".contains(typed) else { return nil }
        return KeyStroke(.character(typed), modifiers.subtracting([.option, .shift]))
    }
    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> KeyStroke.Modifiers {
        var modifiers: KeyStroke.Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }
    /// A letter of another script (Greek, Cyrillic, Hebrew…), not an accented Latin one.
    private static func isForeign(_ character: Character) -> Bool {
        guard character.isLetter, let value = character.unicodeScalars.first?.value else { return false }
        return value >= 0x370 && !(0x1E00...0x1EFF).contains(value)
    }

    private static let namedKeys: [UInt16: KeyStroke.Key] = [
        126: .up, 125: .down, 123: .left, 124: .right, 36: .enter, 76: .enter, 48: .tab, 53: .escape, 49: .space,
        115: .home, 119: .end, 116: .pageUp, 121: .pageDown, 51: .delete, 117: .forwardDelete,
        122: .function(1), 120: .function(2), 99: .function(3), 118: .function(4), 96: .function(5), 97: .function(6),
        98: .function(7), 100: .function(8), 101: .function(9), 109: .function(10), 103: .function(11), 111: .function(12),
        105: .function(13), 107: .function(14), 113: .function(15), 106: .function(16), 64: .function(17), 79: .function(18),
        80: .function(19), 90: .function(20),
    ]
    /// A US keyboard's keys by place.
    private static let places: [UInt16: Character] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
        16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "n", 46: "m", 47: ".", 50: "`",
    ]
}

/// What the status bar says about a sequence.
enum KeyText {
    static func waiting(_ prefix: KeyStroke) -> String { "\(prefix) pressed. Waiting for the next key…" }
    static let tabMovesFocus = "Tab moves focus (\(KeyBindings.keys(.toggleTabFocus)) to type tabs)"
    static func unknown(_ prefix: KeyStroke, _ press: KeyStroke) -> String { "\(prefix) \(press) isn’t a shortcut." }
}

/// The note in the status bar. Only it observes the router.
struct KeySequenceNote: View {
    @ObservedObject var router: KeyRouter
    var body: some View {
        if let note = router.note ?? (router.tabMovesFocus ? KeyText.tabMovesFocus : nil) {
            Text(note).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
        }
    }
}

/// Tells the router which window is Noon's own. Draws nothing.
struct KeyWindowAnchor: NSViewRepresentable {
    let router: KeyRouter
    func makeNSView(context: Context) -> AnchorView { let view = AnchorView(); view.router = router; return view }
    func updateNSView(_ view: AnchorView, context: Context) { view.router = router }

    final class AnchorView: NSView {
        weak var router: KeyRouter?
        override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { router?.window = window }
        }
    }
}

extension View {
    /// A command's shown key, from the one table; none for one only the router runs.
    func keyboardShortcut(_ command: KeyCommand) -> some View {
        let binding = KeyBindings.binding(command)
        return keyboardShortcut(binding.inMenu ? binding.shown.flatMap(KeyboardShortcut.init) : nil)
    }
}
extension KeyboardShortcut {
    /// A menu holds one key press, not a sequence.
    init?(_ chord: KeyChord) {
        guard !chord.isSequence, let press = chord.presses.first else { return nil }
        let key: KeyEquivalent
        switch press.key {
        case .character(let character): key = KeyEquivalent(character)
        case .up: key = .upArrow
        case .down: key = .downArrow
        case .left: key = .leftArrow
        case .right: key = .rightArrow
        case .enter: key = .return
        case .tab: key = .tab
        case .escape: key = .escape
        case .space: key = .space
        case .home: key = .home
        case .end: key = .end
        case .pageUp: key = .pageUp
        case .pageDown: key = .pageDown
        case .delete: key = .delete
        case .forwardDelete: key = .deleteForward
        case .function(let number):
            guard let scalar = Unicode.Scalar(NSF1FunctionKey + number - 1) else { return nil }
            key = KeyEquivalent(Character(scalar))
        }
        var modifiers: EventModifiers = []
        if press.modifiers.contains(.control) { modifiers.insert(.control) }
        if press.modifiers.contains(.option) { modifiers.insert(.option) }
        if press.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if press.modifiers.contains(.command) { modifiers.insert(.command) }
        self.init(key, modifiers: modifiers)
    }
}
