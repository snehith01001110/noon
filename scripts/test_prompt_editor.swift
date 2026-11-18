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
        print("PASS the composer reports its height as lines are added")
        print("PASS with classic scroll bars a typed line is reported once, at once")
        print("PASS typing and deleting a line report the new height in the same update")
        print("PASS hosted button/key-equivalent dispatch cannot bypass IME composition")
        print("PASS Return, Command-Return, keypad Enter, Shift-Return, retained text and IME composition")
    }
}
