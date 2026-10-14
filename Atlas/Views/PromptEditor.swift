import AppKit
import SwiftUI

/// Native multiline editing with chat semantics, including IME composition.
struct PromptEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder = "Describe a task…"
    var canSubmit: Bool
    var focusOnAppear = false
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = PromptTextView(frame: .zero)
        editor.focusesWhenAttached = focusOnAppear
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 14)
        editor.textColor = NSColor(AtlasTheme.text)
        editor.insertionPointColor = NSColor(AtlasTheme.accent)
        editor.textContainerInset = NSSize(width: 8, height: 10)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel("Task instructions")
        editor.setAccessibilityHelp("Return sends. Shift-Return inserts a new line.")
        scroll.documentView = editor
        updateNSView(scroll, context: context)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? PromptTextView else { return }
        if editor.string != text && !editor.hasMarkedText() { editor.string = text }
        editor.placeholder = placeholder
        editor.submit = { if context.coordinator.parent.canSubmit { context.coordinator.parent.onSubmit() } }
        editor.needsDisplay = true
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptEditor
        init(_ parent: PromptEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
            editor.needsDisplay = true
        }
    }
}

final class PromptTextView: NSTextView {
    var placeholder = ""
    var focusesWhenAttached = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if focusesWhenAttached, let window {
            focusesWhenAttached = false
            window.makeFirstResponder(self)
        }
    }
    var submit: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText(), !modifiers.contains(.control) {
            if modifiers.intersection([.shift, .option]).isEmpty { submit?() }
            else { insertText("\n", replacementRange: selectedRange()) }
            return
        }
        super.keyDown(with: event)
    }
    // Tab and Shift-Tab move between controls, as in a field; Option-Tab still types a tab.
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height),
                withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor(AtlasTheme.muted)])
        }
    }
}
