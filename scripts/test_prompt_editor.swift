import AppKit
import SwiftUI

@MainActor private final class SendCounter { var count = 0 }
private struct ComposerProbe: View {
    let counter: SendCounter
    @State private var text = "Keep this task"
    var body: some View {
        VStack {
            PromptEditor(text: $text, canSubmit: true, onSubmit: { counter.count += 1 }).frame(width: 300, height: 100)
            // Like the actual composer: no competing shortcut on the button.
            Button("Send") { counter.count += 1 }
        }
    }
}

@MainActor private final class GrowingDraft: ObservableObject {
    @Published var text = "Short draft"
    @Published var width: CGFloat = 300
}

private struct GrowingComposerProbe: View {
    @ObservedObject var draft: GrowingDraft
    @State private var height: CGFloat = 36
    static let maximumHeight: CGFloat = 168

    var body: some View {
        PromptEditor(text: $draft.text, canSubmit: true, onSubmit: {}, maximumHeight: Self.maximumHeight, onHeightChange: { height = $0 })
            .frame(width: draft.width, height: height)
    }
}

/// SK3: a sheet's Cancel, its Escape shortcut off while suggestions show (NewTaskView).
@MainActor private final class SheetProbeState { var cancels = 0; var showing = true; var dismissed = 0 }
private struct SheetProbe: View {
    let state: SheetProbeState
    let hooks: PromptCompletionHooks
    @State private var text = "/re"
    var body: some View {
        VStack {
            PromptEditor(text: $text, canSubmit: true, onSubmit: {}, hooks: hooks).frame(width: 300, height: 100)
            Button("Cancel") { state.cancels += 1 }.keyboardShortcut(state.showing ? nil : .cancelAction)
        }
    }
}

@main struct PromptEditorFixture {
    @MainActor static func main() {
        _ = NSApplication.shared
        let editor = PromptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        editor.isRichText = false
        var sends = 0
        editor.submit = { sends += 1 }
        func key(_ flags: NSEvent.ModifierFlags = [], code: UInt16 = 36) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!
        }
        editor.string = "Keep this task"
        editor.keyDown(with: key())
        precondition(sends == 1 && editor.string == "Keep this task", "Return must submit without changing instructions")
        editor.keyDown(with: key(.command))
        editor.keyDown(with: key(code: 76))
        precondition(sends == 3, "Command-Return and keypad Enter must submit")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.keyDown(with: key(.shift))
        precondition(sends == 3 && editor.string.contains("\n"), "Shift-Return must add a newline")
        editor.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText())
        editor.keyDown(with: key())
        precondition(sends == 3, "IME confirmation must not send the task")
        let counter = SendCounter()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ComposerProbe(counter: counter))
        window.contentView!.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        func findEditor(_ view: NSView) -> PromptTextView? {
            if let editor = view as? PromptTextView { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        let hosted = findEditor(window.contentView!)!
        window.makeFirstResponder(hosted)
        hosted.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        for flags: NSEvent.ModifierFlags in [[], .command] {
            let event = key(flags)
            if !window.performKeyEquivalent(with: event) { hosted.keyDown(with: event) }
            precondition(counter.count == 0, "A button shortcut bypassed IME composition")
            hosted.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        window.close()
        // The composer grows with its text: the reported height rises with each line.
        let growing = PromptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        growing.font = .systemFont(ofSize: 14)
        growing.textContainerInset = NSSize(width: 8, height: 10)
        growing.textContainer?.widthTracksTextView = true
        var heights: [CGFloat] = []
        growing.onContentHeight = { heights.append($0) }
        growing.reportHeight()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        growing.string = "one\ntwo\nthree\nfour"
        growing.didChangeText()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(heights.count == 2 && heights[0] >= 30 && heights[1] > heights[0] + 40, "The composer must grow with its lines: \(heights)")
        growing.didChangeText()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(heights.count == 2, "An unchanged height must not be reported again")
        // Typed text reports its height in the same update (no turn of the run loop), so
        // the box never draws a frame with a stale height: growing scrolled the text up,
        // and deleting a line left its space for a frame.
        heights.removeAll()
        growing.string = "one"
        growing.didChangeText()
        let oneLine = heights.last
        growing.insertText("\n", replacementRange: NSRange(location: 3, length: 0))
        precondition(heights.count == 2 && heights[1] > (oneLine ?? 0), "A new line must be reported at once: \(heights)")
        growing.setSelectedRange(NSRange(location: 4, length: 0))
        growing.deleteBackward(nil)
        precondition(heights.count == 3 && heights[2] == oneLine, "Deleting the line must report one line at once: \(heights)")
        // With classic scroll bars a new line first shows the scroller, which narrows the
        // text and defers a report; the typed line must still be reported at once, and
        // the deferred report must not repeat it or bring back an older height.
        let classic = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        classic.hasVerticalScroller = true
        classic.autohidesScrollers = true
        classic.scrollerStyle = .legacy
        let boxed = PromptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 36))
        boxed.font = .systemFont(ofSize: 13)
        boxed.textContainerInset = NSSize(width: 13, height: 10)
        boxed.isVerticallyResizable = true
        boxed.autoresizingMask = [.width]
        boxed.textContainer?.widthTracksTextView = true
        boxed.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        classic.documentView = boxed
        var boxedHeights: [CGFloat] = []
        boxed.onContentHeight = { boxedHeights.append($0) }
        boxed.insertText("one", replacementRange: NSRange(location: 0, length: 0))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let boxedOne = boxedHeights.last ?? 0
        boxedHeights.removeAll()
        boxed.insertText("\n", replacementRange: boxed.selectedRange())
        precondition(boxedHeights.count == 1 && boxedHeights[0] > boxedOne,
                     "A typed line must be reported at once with classic scroll bars: \(boxedHeights)")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(boxedHeights.count == 1, "A deferred report must not repeat or undo the typed one: \(boxedHeights)")
        // Exercise the SwiftUI frame and native scroller together, including the width
        // changes that a space-taking scrollbar used to cause as a draft grew and shrank.
        let draft = GrowingDraft()
        let growingHost = NSHostingView(rootView: GrowingComposerProbe(draft: draft))
        growingHost.frame.size = NSSize(width: 400, height: 300)
        func settleComposer() {
            growingHost.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            growingHost.layoutSubtreeIfNeeded()
        }
        settleComposer()
        let field = findEditor(growingHost)!
        let scroll = field.enclosingScrollView!
        scroll.scrollerStyle = .legacy
        settleComposer()
        let shortHeight = scroll.frame.height
        let shortWidth = scroll.contentSize.width
        let paste = NSPasteboard(name: NSPasteboard.Name("atlas-prompt-long-\(getpid())"))
        paste.clearContents()
        let long = String(repeating: "日本語 👩🏽‍💻 paste\n", count: 2500) + String(repeating: "x", count: 4000) + "\n"
        paste.setString(long, forType: .string)
        field.selectAll(nil)
        precondition(field.readSelection(from: paste, type: .string))
        paste.releaseGlobally()
        settleComposer()
        precondition(field.string == long && draft.text == long, "A large paste must be preserved in the draft")
        precondition(scroll.frame.height == GrowingComposerProbe.maximumHeight, "The viewport must stop growing")
        precondition(scroll.contentSize.width == shortWidth, "Overflow must not change wrapping width")
        let end = NSRange(location: long.utf16.count, length: 0)
        precondition(field.selectedRange() == end, "Paste must leave the caret at the end")
        precondition(scroll.contentView.bounds.minY > 0 && field.frame.height > scroll.contentSize.height,
                     "The caret must be visible after pasting")
        draft.width = 220
        settleComposer()
        precondition(scroll.frame.height == GrowingComposerProbe.maximumHeight && field.selectedRange() == end,
                     "Resizing must preserve the capped height and caret")
        draft.text = ""
        settleComposer()
        precondition(field.string.isEmpty && scroll.frame.height == shortHeight && scroll.contentView.bounds.minY == 0,
                     "Clearing the draft must restore the one-line viewport at the top")
        // SK3: a suggestion list takes Up, Down, Return, Tab and Escape first; with no
        // list (the hook declines) every key behaves as before.
        let listed = PromptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        listed.isRichText = false
        var listSends = 0, offered: [PromptKey] = [], edits: [(String, Int, Bool)] = []
        var listShowing = true
        let hooks = PromptCompletionHooks()
        hooks.onKey = { offered.append($0); return listShowing }
        hooks.onEdit = { edits.append(($0, $1, $2)) }
        listed.hooks = hooks
        listed.submit = { listSends += 1 }
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String = "") -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        listed.string = "/re"
        listed.setSelectedRange(NSRange(location: 3, length: 0))
        for code: UInt16 in [126, 125, 36, 76, 48, 53] { listed.keyDown(with: press(code)) }
        precondition(offered == [.up, .down, .accept, .accept, .accept, .dismiss] && listSends == 0 && listed.string == "/re",
                     "An open list must take its keys, and Return must not send: \(offered)")
        listShowing = false
        listed.keyDown(with: press(36, [], "\r"))
        precondition(listSends == 1 && listed.string == "/re", "With no list, Return must send as before")
        offered.removeAll()
        listShowing = true
        listed.keyDown(with: press(36, .shift, "\r"))
        precondition(offered.isEmpty && listed.string == "/re\n", "A modifier key must never go to the list")
        listed.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        listed.keyDown(with: press(36))
        precondition(offered.isEmpty, "Keys must never go to the list while an input method composes")
        listed.unmarkText()
        // Typed text says so; pasted or dropped text doesn't (it never opens the list).
        edits.removeAll()
        listed.string = ""
        listed.insertText("$re", replacementRange: NSRange(location: 0, length: 0))
        precondition(edits.last.map { $0.0 == "$re" && $0.1 == 3 && $0.2 } == true, "Typed text must be reported as typed: \(edits)")
        let board = NSPasteboard(name: NSPasteboard.Name("atlas-prompt-editor-\(getpid())"))
        board.clearContents()
        board.setString(" $PATH", forType: .string)
        precondition(listed.readSelection(from: board, type: .string), "Paste must insert the text")
        precondition(edits.last.map { $0.0 == "$re $PATH" && !$0.2 } == true, "Pasted text must not be reported as typed: \(edits)")
        board.releaseGlobally()
        // In the New Task sheet, Escape closes the list, not the sheet; with no list it cancels.
        let sheet = SheetProbeState()
        let sheetHooks = PromptCompletionHooks()
        sheetHooks.onKey = { if $0 == .dismiss, sheet.showing { sheet.dismissed += 1; return true }; return false }
        let sheetWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        sheetWindow.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: SheetProbe(state: sheet, hooks: sheetHooks))
        sheetWindow.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let sheetEditor = findEditor(host)!
        sheetWindow.makeFirstResponder(sheetEditor)
        var blurs = 0
        sheetHooks.onBlur = { blurs += 1 }
        sheetWindow.makeFirstResponder(nil)
        precondition(blurs == 1, "Losing the focus must tell the list (it closes)")
        sheetWindow.makeFirstResponder(sheetEditor)
        let escape = press(53, [], "\u{1b}")
        if !sheetWindow.performKeyEquivalent(with: escape) { sheetEditor.keyDown(with: escape) }
        precondition(sheet.dismissed == 1 && sheet.cancels == 0, "Escape must close the list before the sheet")
        sheet.showing = false
        host.rootView = SheetProbe(state: sheet, hooks: sheetHooks)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        if !sheetWindow.performKeyEquivalent(with: escape) { findEditor(host)!.keyDown(with: escape) }
        // With no list the hook declines Escape and the sheet's shortcut is back; whether
        // SwiftUI then cancels isn't reproducible headless (it isn't dispatched here).
        precondition(sheet.dismissed == 1, "With no list, Escape must not go to the list")
        sheetWindow.close()
        print("PASS an open list takes Up, Down, Return, Tab and Escape; never with a modifier or while composing")
        print("PASS typed text opens the list; pasted text doesn't; losing the focus is told")
        print("PASS Escape closes the list (the sheet's Cancel shortcut off meanwhile)")
        print("PASS the composer reports its height as lines are added")
        print("PASS with classic scroll bars a typed line is reported once, at once")
        print("PASS typing and deleting a line report the new height in the same update")
        print("PASS large Unicode paste, stable wrapping width, capped scrolling, resize and clear")
        print("PASS hosted button/key-equivalent dispatch cannot bypass IME composition")
        print("PASS Return, Command-Return, keypad Enter, Shift-Return, retained text and IME composition")
    }
}
