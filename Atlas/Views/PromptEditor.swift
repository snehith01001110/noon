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
    /// The viewport stops growing at this height. AppKit still scrolls the full draft.
    var maximumHeight: CGFloat = 168
    /// The viewport's height in points, insets included, for an editor that grows.
    var onHeightChange: ((CGFloat) -> Void)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil
    /// Space around the text; the composer lines its text up with the chips beneath.
    var inset = NSSize(width: 8, height: 10)
    /// SK3: lets a suggestion list see what is typed and take its keys first.
    var hooks: PromptCompletionHooks? = nil
    /// AT3: takes pasted and dropped files and pictures; nil leaves only text.
    var attaching: PromptAttaching? = nil
    /// False while the text is being sent with its files.
    var editable = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        // Reserve a stable gutter for legacy scrollbars. If the gutter comes and
        // goes with overflow, it changes wrapping while SwiftUI is resizing us.
        scroll.autohidesScrollers = false
        let editor = PromptTextView(frame: .zero)
        editor.focusesWhenAttached = focusOnAppear
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: AtlasTheme.TextSize.body)
        editor.textColor = NSColor(AtlasTheme.text)
        editor.insertionPointColor = NSColor(AtlasTheme.accent)
        editor.selectedTextAttributes = [.backgroundColor: NSColor(AtlasTheme.accent).withAlphaComponent(0.2)]
        editor.textContainerInset = inset
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.delegate = context.coordinator
        editor.hooks = hooks
        hooks?.textView = editor
        editor.setAccessibilityLabel("Task instructions")
        editor.setAccessibilityHelp("Return sends. Shift-Return inserts a new line.")
        editor.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocusChange?($0) }
        context.coordinator.focusRequest = focusRequest
        scroll.documentView = editor
        updateNSView(scroll, context: context)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? PromptTextView else { return }
        let sizingChanged = (editor.onContentHeight == nil && onHeightChange != nil) || editor.maximumReportedHeight != maximumHeight
        editor.maximumReportedHeight = maximumHeight
        editor.onContentHeight = onHeightChange
        if editor.string != text && !editor.hasMarkedText() {
            editor.string = text
            editor.reportHeight()
        } else if sizingChanged {
            editor.reportHeight()
        }
        editor.placeholder = placeholder
        editor.attaching = attaching
        if editor.isEditable != editable { editor.isEditable = editable; editor.updateDragTypeRegistration() }
        if editor.hooks !== hooks { editor.hooks = hooks; hooks?.textView = editor }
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
        /// SK3: the caret moved (a click, an arrow): an open list follows it or closes.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? PromptTextView, !editor.hasMarkedText() else { return }
            editor.hooks?.onEdit?(editor.string, editor.selectedRange().location, false)
        }
    }
}

final class PromptTextView: NSTextView {
    var placeholder = ""
    var focusesWhenAttached = false
    var onContentHeight: ((CGFloat) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var maximumReportedHeight: CGFloat = 168
    private var deliveredHeight: CGFloat = -1
    private var heightReportPending = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // AppKit registers nothing without a window.
        if window != nil, attaching != nil { updateDragTypeRegistration() }
        if focusesWhenAttached, let window {
            focusesWhenAttached = false
            window.makeFirstResponder(self)
        }
        reportHeight()
    }
    var submit: (() -> Void)?
    /// SK3: a suggestion list's hooks (none: every key behaves as before).
    weak var hooks: PromptCompletionHooks?
    /// AT3: what takes files and pictures; its first arrival registers their drags.
    var attaching: PromptAttaching? { didSet { if (oldValue == nil) != (attaching == nil) { updateDragTypeRegistration() } } }
    /// Text arriving by paste or drop: it never opens the list.
    private var pasting = false
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // An open list takes Up, Down, Return, Tab and Escape first: never while an
        // input method composes, nor with a modifier down.
        if let hooks, !hasMarkedText(), modifiers.intersection([.command, .control, .option, .shift]).isEmpty,
           let key = PromptKey(keyCode: event.keyCode), hooks.onKey?(key) == true { return }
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
        guard string.isEmpty, !placeholder.isEmpty else { return }
        // Where the first character goes, on one line ending in "…" (it ran past the box).
        let padding = textContainer?.lineFragmentPadding ?? 5
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let rect = NSRect(x: textContainerInset.width + padding, y: textContainerInset.height,
                          width: max(bounds.width - (textContainerInset.width + padding) * 2, 0),
                          height: layoutManager?.defaultLineHeight(for: font ?? .systemFont(ofSize: AtlasTheme.TextSize.body)) ?? 17)
        (placeholder as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [
            .font: font ?? NSFont.systemFont(ofSize: AtlasTheme.TextSize.body), .foregroundColor: NSColor(AtlasTheme.muted), .paragraphStyle: style])
    }

    // MARK: Files and pictures

    private func attaches(_ pasteboard: NSPasteboard) -> Bool { isEditable && attaching?.accepts(pasteboard) == true }
    override func paste(_ sender: Any?) {
        if attaches(.general), attaching?.take(.general) == true { return }
        super.paste(sender)
    }
    // Paste is on for a picture too, which a plain text view would say it can't take.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), attaches(.general) { return true }
        return super.validateUserInterfaceItem(item)
    }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        let own = super.acceptableDragTypes
        guard isEditable, let attaching else { return own }
        return own + attaching.types.filter { !own.contains($0) }
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard attaches(sender.draggingPasteboard) else { return super.draggingEntered(sender) }
        attaching?.over(true)
        return .copy
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attaches(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        attaching?.over(false)
        super.draggingExited(sender)
    }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attaches(sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attaching?.over(false)
        if attaches(sender.draggingPasteboard), attaching?.take(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }

    // MARK: Growing with the text

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        pasting = true
        defer { pasting = false }
        guard super.readSelection(from: pboard, type: type) else { return false }
        scrollRangeToVisible(selectedRange())
        return true
    }
    override func didChangeText() {
        super.didChangeText()
        if !hasMarkedText() { hooks?.onEdit?(string, selectedRange().location, !pasting) }
        // Typed text: report now, so the box takes its new height in the same update as
        // the text. Reported a turn later, a new line first scrolled the text up and a
        // deleted one left its empty line for a frame, and the sidebar jumped.
        reportHeight(now: true)
    }
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        // Rewrapping at a new width changes the height.
        if widthChanged { reportHeight() }
    }
    /// Report typing immediately. Coalesce width and binding updates until after the
    /// current SwiftUI layout, then measure using the latest text and width.
    func reportHeight(now: Bool = false) {
        guard onContentHeight != nil else { return }
        if now {
            deliverHeight()
        } else if !heightReportPending {
            heightReportPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.heightReportPending = false
                self.deliverHeight()
            }
        }
    }
    private func deliverHeight() {
        guard let report = onContentHeight, let layoutManager, let textContainer, textContainer.size.width > 0 else { return }
        let verticalInsets = textContainerInset.height * 2
        let lineHeight = layoutManager.defaultLineHeight(for: font ?? .systemFont(ofSize: AtlasTheme.TextSize.body))
        let measuringRect = NSRect(x: 0, y: 0, width: textContainer.size.width,
                                   height: max(lineHeight, maximumReportedHeight - verticalInsets))
        layoutManager.ensureLayout(forBoundingRect: measuringRect, in: textContainer)
        let usedHeight = layoutManager.usedRect(for: textContainer).maxY
        // A final newline puts the insertion point in an empty fragment.
        let trailingHeight = layoutManager.extraLineFragmentTextContainer === textContainer ? layoutManager.extraLineFragmentRect.maxY : 0
        let height = min(maximumReportedHeight, ceil(max(usedHeight, trailingHeight, lineHeight) + verticalInsets))
        guard height != deliveredHeight else { return }
        deliveredHeight = height
        report(height)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false); hooks?.onBlur?() }
        return accepted
    }
}

/// AT3: what the editor does with files and pictures: which drags it takes, whether a
/// pasteboard holds any, taking them, and whether a drag is over it.
@MainActor struct PromptAttaching {
    let types: [NSPasteboard.PasteboardType]
    let accepts: (NSPasteboard) -> Bool
    let take: (NSPasteboard) -> Bool
    let over: (Bool) -> Void
}

/// SK3: the keys a suggestion list can take from the editor.
enum PromptKey: Equatable {
    case up, down, accept, dismiss
    init?(keyCode: UInt16) {
        switch keyCode {
        case 126: self = .up
        case 125: self = .down
        case 36, 76, 48: self = .accept   // Return, keypad Enter, Tab
        case 53: self = .dismiss          // Escape
        default: return nil
        }
    }
}

/// SK3: how a suggestion list follows the editor. `onEdit` gets the text, the caret
/// (UTF-16) and whether it was typed (not pasted or dropped, and not a caret move);
/// `onKey` returns true when it used the key; `onBlur` says the focus left.
@MainActor final class PromptCompletionHooks {
    var onEdit: ((String, Int, Bool) -> Void)?
    var onKey: ((PromptKey) -> Bool)?
    /// The editor lost the keyboard focus.
    var onBlur: (() -> Void)?
    weak var textView: PromptTextView?
    init() {}
}
