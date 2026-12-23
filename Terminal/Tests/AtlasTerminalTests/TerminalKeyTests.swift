import AppKit
import Testing
@testable import SwiftTerm

/// What the keys send, at a plain shell, at one that asked for application keys
/// (oh-my-zsh does while you type) and to a full-screen program.
@Suite(.serialized)
@MainActor
struct TerminalKeyTests {
    private final class Sent: NSObject, TerminalViewDelegate {
        var bytes: [UInt8] = []
        func send(source: TerminalView, data: ArraySlice<UInt8>) { bytes += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
    }

    private enum Key {
        case arrow(Int, UInt16), function(Int, UInt16), pad(String, UInt16), text(String, UInt16)
        static let left = arrow(NSLeftArrowFunctionKey, 123), right = arrow(NSRightArrowFunctionKey, 124)
        static let up = arrow(NSUpArrowFunctionKey, 126), pageUp = function(NSPageUpFunctionKey, 116)
        static let home = function(NSHomeFunctionKey, 115), delete = function(NSDeleteFunctionKey, 117)
        static let f1 = function(NSF1FunctionKey, 122), enter = text("\r", 36), tab = text("\t", 48)
        static let backspace = text("\u{7f}", 51), four = pad("4", 86), padEnter = pad("\u{3}", 76)
    }

    /// What `keys` send to a terminal whose program printed `setup`.
    private func sent(_ key: Key, _ flags: NSEvent.ModifierFlags = [], after setup: String = "") throws -> String {
        let view = offscreenTerminal(), sent = Sent()
        view.terminalDelegate = sent
        view.feed(text: setup)
        let (characters, code, own): (String, UInt16, NSEvent.ModifierFlags) = switch key {
        case .arrow(let value, let code): (String(UnicodeScalar(UInt16(value))!), code, [.function, .numericPad])
        case .function(let value, let code): (String(UnicodeScalar(UInt16(value))!), code, [.function])
        case .pad(let text, let code): (text, code, [.numericPad])
        case .text(let text, let code): (flags.contains(.shift) && text == "\t" ? "\u{19}" : text, code, [])
        }
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union(own),
            timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code))
        sent.bytes = []
        view.keyDown(with: event)
        return String(decoding: sent.bytes, as: UTF8.self)
    }

    private nonisolated static let applicationKeys = "\u{1b}[?1h\u{1b}="

    @Test(arguments: ["", applicationKeys]) func optionArrowsMoveByAWord(_ setup: String) throws {
        #expect(try sent(.left, .option, after: setup) == "\u{1b}b")
        #expect(try sent(.right, .option, after: setup) == "\u{1b}f")
        #expect(try sent(.left, [.option, .capsLock], after: setup) == "\u{1b}b")
        // A program that asked for the Kitty keyboard gets the key itself.
        #expect(try sent(.left, .option, after: setup + "\u{1b}[>1u") == "\u{1b}[1;3D")
    }

    @Test(arguments: ["", applicationKeys]) func theNumberPadTypesNumbers(_ setup: String) throws {
        #expect(try sent(.four, after: setup) == "4")
        #expect(try sent(.padEnter, after: setup) == "\r")
    }

    @Test func pageUpScrollsAtAShellAndReachesAFullScreenProgram() throws {
        #expect(try sent(.pageUp) == "")
        #expect(try sent(.pageUp, after: Self.applicationKeys) == "")
        #expect(try sent(.pageUp, after: "\u{1b}[?1049h") == "\u{1b}[5~")
        #expect(try sent(.pageUp, after: "\u{1b}[?1049h" + Self.applicationKeys) == "\u{1b}[5~")
    }

    @Test func plainAndModifiedKeysSendWhatXtermSends() throws {
        #expect(try sent(.up) == "\u{1b}[A")
        #expect(try sent(.up, after: Self.applicationKeys) == "\u{1b}OA")
        #expect(try sent(.up, .shift) == "\u{1b}[1;2A")
        #expect(try sent(.left, .control) == "\u{1b}[1;5D")
        #expect(try sent(.home) == "\u{1b}[H")
        #expect(try sent(.home, after: Self.applicationKeys) == "\u{1b}OH")
        #expect(try sent(.delete, after: Self.applicationKeys) == "\u{1b}[3~")
        #expect(try sent(.f1) == "\u{1b}OP")
        #expect(try sent(.enter) == "\r")
        #expect(try sent(.enter, .option) == "\u{1b}\r")
        #expect(try sent(.tab, .shift) == "\u{1b}[Z")
        #expect(try sent(.backspace) == "\u{7f}")
        #expect(try sent(.backspace, .option) == "\u{1b}\u{7f}")
    }
}
