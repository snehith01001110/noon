import AppKit
import SwiftUI

/// Native multiline editing with chat semantics, including IME composition.
struct PromptEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder = "Describe a task…"
    var canSubmit: Bool
    var focusOnAppear = false
    /// Changing it puts the keyboard focus in the editor.
    var focusRequest = 0
    var onSubmit: () -> Void
    /// The text's height in points, insets included, for an editor that grows with it.
    var onHeightChange: ((CGFloat) -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil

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
        editor.selectedTextAttributes = [.backgroundColor: NSColor(AtlasTheme.accent).withAlphaComponent(0.2)]
        editor.textContainerInset = NSSize(width: 8, height: 10)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel("Task instructions")
        editor.setAccessibilityHelp("Return sends. Shift-Return inserts a new line.")
        editor.onContentHeight = { [weak coordinator = context.coordinator] in coordinator?.parent.onHeightChange?($0) }
        editor.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocusChange?($0) }
        context.coordinator.focusRequest = focusRequest
        scroll.documentView = editor
        updateNSView(scroll, context: context)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? PromptTextView else { return }
        if editor.string != text && !editor.hasMarkedText() {
            editor.string = text
            // Set from outside (a suggestion, or cleared after sending): measure again.
            editor.reportHeight()
        }
        editor.placeholder = placeholder
        editor.submit = { if context.coordinator.parent.canSubmit { context.coordinator.parent.onSubmit() } }
        editor.needsDisplay = true
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak editor] in
                guard let editor else { return }
                editor.window?.makeFirstResponder(editor)
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
        }
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptEditor
        var focusRequest = 0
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
    var onContentHeight: ((CGFloat) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    private var reportedHeight: CGFloat = -1
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if focusesWhenAttached, let window {
            focusesWhenAttached = false
            window.makeFirstResponder(self)
        }
        reportHeight()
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

    // MARK: Growing with the text

    override func didChangeText() {
        super.didChangeText()
        reportHeight()
    }
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        // Rewrapping at a new width changes the height.
        if widthChanged { reportHeight() }
    }
    /// Reports the laid-out text's height (at least one line), after the current update.
    func reportHeight() {
        guard onContentHeight != nil, let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let lineHeight = layoutManager.defaultLineHeight(for: font ?? .systemFont(ofSize: 14))
        let height = ceil(max(layoutManager.usedRect(for: textContainer).height, lineHeight) + textContainerInset.height * 2)
        guard height != reportedHeight else { return }
        reportedHeight = height
        let report = onContentHeight
        DispatchQueue.main.async { report?(height) }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }
}
