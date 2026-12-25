import AppKit
import SwiftUI
import AtlasCore
import SwiftTerm

/// Hosts a retained emulator. The runtime remains the process owner.
///
/// SP5: one host for every task. The view isn't rebuilt per task (no `.id(sessionID)`):
/// a new selection reaches `updateNSView`, which installs that task's retained
/// presentation and removes the previous one in the same pass (`TerminalHostView.bind`).
public struct ManagedTerminal: NSViewRepresentable {
    public let sessionID: String
    public let focusRequest: UInt64?
    /// Shown over the terminal while its agent has printed nothing yet ("Starting Claude
    /// Code…"), so a new task doesn't look hung. Nil shows no notice.
    public let startingText: String?
    /// UI6: the columns the terminal took at its settled size, so the host can say when
    /// it is narrower than the agents' 80.
    public let onColumns: ((Int) -> Void)?
    /// The session's presentation: the registry's, made on the task's first visit.
    let resolve: @MainActor () -> TerminalPresentation

    /// `generation` is the session's resume count (see `TerminalRegistry`).
    public init(registry: TerminalRegistry, client: RuntimeClient, sessionID: String, state: SessionState, focusRequest: UInt64? = nil,
                startingText: String? = nil, generation: Int = 0, onColumns: ((Int) -> Void)? = nil) {
        self.init(sessionID: sessionID, focusRequest: focusRequest, startingText: startingText, onColumns: onColumns) {
            registry.presentation(client: client, sessionID: sessionID, state: state, generation: generation)
        }
    }

    /// T1: one of the user's own terminals (the window's bottom panel).
    public init(registry: TerminalRegistry, client: RuntimeClient, terminalID: String, state: SessionState, createdAt: Int64 = 0, focusRequest: UInt64? = nil) {
        self.init(sessionID: terminalID, focusRequest: focusRequest) {
            registry.terminalPresentation(client: client, terminalID: terminalID, state: state, createdAt: createdAt)
        }
    }

    /// Harnesses resolve presentations made with a stand-in transport.
    init(sessionID: String, focusRequest: UInt64? = nil, startingText: String? = nil, onColumns: ((Int) -> Void)? = nil,
         resolve: @escaping @MainActor () -> TerminalPresentation) {
        self.sessionID = sessionID; self.focusRequest = focusRequest
        self.startingText = startingText; self.onColumns = onColumns; self.resolve = resolve
    }

    public func makeNSView(context: Context) -> TerminalHostView {
        let host = TerminalHostView(frame: .zero)
        updateNSView(host, context: context)
        return host
    }

    public func updateNSView(_ host: TerminalHostView, context: Context) {
        host.startingText = startingText; host.onColumns = onColumns
        host.bind(resolve())
        host.requestFocus(focusRequest)
    }

    public static func dismantleNSView(_ host: TerminalHostView, coordinator: ()) { host.detach() }
}

@MainActor
public final class TerminalHostView: NSView {
    private(set) var presentation: TerminalPresentation?
    private(set) var catchUpPreview: TerminalView?
    private var pendingFocus: UInt64?
    private(set) var consumedFocus: UInt64?
    /// PH15: the terminal was just put on screen here, by the user choosing its task; a
    /// phone's size gives way at the next layout.
    private var openedHere = false
    private var windowShown: NSKeyValueObservation?

    /// While the host is resized continuously (a divider drag, a live window resize), the
    /// emulator keeps its grid, pinned to the bottom left and clipped, and the PTY keeps
    /// its size. Both change once, together, when the size has held this long. Each step
    /// would otherwise reflow up to 5,000 lines of scrollback and make the agent redraw
    /// its screen for a size it keeps for a few milliseconds.
    static let settleDelay: TimeInterval = 0.12
    /// When the host's size last changed (system uptime); 0 when the next change applies
    /// at once (a single change, such as showing a pane, is not deferred).
    private var lastSizeChange: TimeInterval = 0
    private var settleTask: Task<Void, Never>?
    /// The size held back while resizing, if any.
    private(set) var isHoldingSize = false
    private let sizeBadge = TerminalSizeBadge()
    private var badgeHide: Task<Void, Never>?
    private var badgeGeneration = 0
    private let latestButton = NSButton()
    private let phoneNotice = TerminalPhoneNotice()
    private let startingNotice = TerminalStartingNotice()
    let note = TerminalNote()
    var onColumns: ((Int) -> Void)?
    private var reportedColumns: Int?

    /// The text of the "starting" notice (see `ManagedTerminal.startingText`).
    var startingText: String? {
        didSet { if startingText != oldValue { updateStartingNotice() } }
    }
    /// TL3: why a clicked link opened nothing, for a few seconds.
    func say(_ text: String) { note.show(text) }
    var showsStartingNotice: Bool { !startingNotice.isHidden }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        startingNotice.isHidden = true
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = TerminalPresentation.backgroundColor.cgColor
        sizeBadge.isHidden = true
        phoneNotice.isHidden = true
        phoneNotice.onUseThisMac = { [weak self] in
            guard let self, let presentation else { return }
            presentation.useThisMac()
            window?.makeFirstResponder(presentation.terminalView)
        }
        latestButton.isBordered = false
        latestButton.wantsLayer = true
        latestButton.layer?.cornerRadius = 11
        latestButton.layer?.backgroundColor = TerminalPresentation.raisedColor(alpha: 0.96).cgColor
        latestButton.layer?.borderColor = TerminalPresentation.textColor(alpha: 0.14).cgColor
        latestButton.layer?.borderWidth = 1
        latestButton.image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        latestButton.imagePosition = .imageLeading
        latestButton.contentTintColor = TerminalPresentation.textColor()
        latestButton.attributedTitle = NSAttributedString(string: " Latest", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: TerminalPresentation.textColor()])
        latestButton.target = self
        latestButton.action = #selector(scrollToLatest)
        latestButton.toolTip = "Scroll to the latest output"
        latestButton.setAccessibilityLabel("Scroll to the latest output")
        latestButton.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func requestFocus(_ request: UInt64?) {
        guard let request else { pendingFocus = nil; return }
        guard request != consumedFocus else { return }
        pendingFocus = request; needsLayout = true
    }

    /// Shows `value` here. On a switch (SP5) the previous presentation's view leaves and
    /// the new one's arrives in this one call, so no pass shows neither; typing goes on
    /// in the new terminal when the old one had the keyboard.
    func bind(_ value: TerminalPresentation) {
        if presentation === value { return }
        // The old one, or the notice in its place.
        let hadKeyboard = presentation.map { window?.firstResponder === $0.terminalView || window?.firstResponder === phoneNotice } ?? false
        // The old one is said to be idle only once the new one is on screen: being idle
        // trims ended terminals, and one not on screen yet could be among them.
        let previous = presentation
        previous?.detach(from: self, idle: false)
        value.attach(to: self)
        previous?.noteIdle()
        if hadKeyboard, presentation === value { window?.makeFirstResponder(value.terminalView) }
    }

    func detach() { presentation?.detach(from: self) }

    func replaceTerminalView(_ previous: TerminalView, with view: TerminalView) {
        clearCatchUpPreview()
        let hadKeyboard = window?.firstResponder === previous
        (previous as? AccessibleTerminalView)?.onFocusChange = nil
        previous.removeFromSuperview()
        addSubview(view, positioned: .below, relativeTo: startingNotice)
        (view as? AccessibleTerminalView)?.onFocusChange = { [weak self] focused in self?.showFocus(focused) }
        if hadKeyboard { window?.makeFirstResponder(view) }
        showFocus(view.hasFocus)
    }

    func install(_ value: TerminalPresentation) {
        presentation = value
        addSubview(value.terminalView)
        // Above the emulator.
        addSubview(startingNotice)
        addSubview(latestButton)
        addSubview(note)
        addSubview(sizeBadge)
        // Over all of it.
        addSubview(phoneNotice)
        (value.terminalView as? AccessibleTerminalView)?.onFocusChange = { [weak self] focused in self?.showFocus(focused) }
        showFocus(value.terminalView.hasFocus)
        // A terminal shown here takes this host's size at once (no hold, also mid-resize),
        // and reports its columns even when they equal the previous terminal's.
        lastSizeChange = 0
        reportedColumns = nil
        openedHere = true
        if let before = value.takeHostMemory() { consumedFocus = before.consumedFocus; openedHere = false }
        needsLayout = true
        updateLatestButton()
        updatePhoneNotice()
        value.noteContent()
        updateStartingNotice()
        // Assistive apps read the new terminal, not a cached element of the old one.
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    func remove(_ value: TerminalPresentation) {
        guard presentation === value else { return }
        clearCatchUpPreview()
        settleTask?.cancel(); settleTask = nil; isHoldingSize = false
        // A size badge from the old terminal's resize says nothing about the next one.
        badgeHide?.cancel(); badgeHide = nil; badgeGeneration += 1; sizeBadge.isHidden = true
        (value.terminalView as? AccessibleTerminalView)?.onFocusChange = nil
        value.terminalView.removeFromSuperview()
        value.terminalView.isHidden = false
        phoneNotice.removeFromSuperview()
        note.hide(); note.removeFromSuperview()
        latestButton.removeFromSuperview(); sizeBadge.removeFromSuperview(); startingNotice.removeFromSuperview()
        presentation = nil
        showFocus(false)
        updateStartingNotice()
    }

    func showCatchUpPreview(_ chunks: [TerminalOutputPage.Chunk], matching view: TerminalView) {
        let preview = CatchUpTerminalView(frame: view.frame, font: view.font)
        preview.lineSpacing = view.lineSpacing
        preview.setFrameSize(view.frame.size)
        preview.changeScrollback(0)
        TerminalPresentation.applyTheme(to: preview)
        for chunk in chunks { preview.feed(byteArray: Array(chunk.bytes)[...]) }
        guard TerminalPresentation.hasVisibleText(preview) else { return }
        clearCatchUpPreview()
        catchUpPreview = preview
        addSubview(preview, positioned: .below, relativeTo: startingNotice)
    }

    func clearCatchUpPreview() {
        catchUpPreview?.removeFromSuperview()
        catchUpPreview = nil
    }

    /// Shows the notice only for a live task whose agent hasn't printed anything yet.
    func updateStartingNotice() {
        let show = startingText != nil && presentation.map { $0.state.isActive && $0.state != .stopping && !$0.hasContent } == true
        if show, let text = startingText { startingNotice.text = text }
        guard startingNotice.isHidden == show else { return }
        startingNotice.isHidden = !show
        startingNotice.setAnimating(show)
        needsLayout = true
    }

    /// Nothing is laid out while the window isn't on screen (`isVisibleHost`); a phone may
    /// have taken or left the size meanwhile, so it is once the window is back.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        windowShown = window?.observe(\.isVisible) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        needsLayout = true
    }

    var isVisibleHost: Bool { window?.isVisible == true && !isHiddenOrHasHiddenAncestor && bounds.width > 0 && bounds.height > 0 }

    public override func layout() {
        super.layout()
        layoutAccessories()
        guard isVisibleHost, let presentation else { return }
        presentation.applyRequestedFont()
        // The user opened the task here: this Mac is the device in use. Before the size is
        // chosen: AppKit drops a `needsLayout` set during layout (PH15's review).
        if openedHere || pendingFocus != nil { presentation.useThisMac() }
        openedHere = false
        // Under the notice the emulator keeps the phone's grid.
        if presentation.phoneSize != nil { return }
        let view = presentation.terminalView
        // Zero-size intermediate hosts never resize the retained emulator or PTY.
        if view.frame.size != bounds.size {
            let now = ProcessInfo.processInfo.systemUptime
            let continuous = lastSizeChange > 0 && now - lastSizeChange < Self.settleDelay
            lastSizeChange = now
            if continuous { hold(view) } else { apply(presentation) }
        } else {
            if view.frame.origin != .zero { view.setFrameOrigin(.zero) }
            if isHoldingSize { isHoldingSize = false; hideSizeBadgeSoon() }
        }
        if !isHoldingSize { presentation.requestVisibleResize(); reportColumns(presentation) }
        focusIfAsked(presentation)
    }

    private func focusIfAsked(_ presentation: TerminalPresentation) {
        if let request = pendingFocus, window?.makeFirstResponder(presentation.terminalView) == true {
            consumedFocus = request; pendingFocus = nil
        }
    }

    // MARK: A phone's size (PH15)

    /// The phone took the terminal's size, changed it or gave it back. While it has it, the
    /// agent draws for a narrow screen, so a notice stands here in the terminal's place.
    func sharedSizeChanged() {
        clearCatchUpPreview()
        settleTask?.cancel(); settleTask = nil; isHoldingSize = false
        badgeHide?.cancel(); badgeHide = nil; badgeGeneration += 1; sizeBadge.isHidden = true
        // What follows is one change, not a drag's step.
        lastSizeChange = 0
        updatePhoneNotice()
        needsLayout = true
    }

    private func updatePhoneNotice() {
        let phone = presentation?.phoneSize
        if let phone { phoneNotice.phone = phone.name }
        guard let terminal = presentation?.terminalView else { phoneNotice.isHidden = true; return }
        // The keyboard goes with what's shown. Asked first: hiding a view takes it away.
        let had = window?.firstResponder
        phoneNotice.isHidden = phone == nil
        terminal.isHidden = phone != nil
        if phone != nil, had === terminal { window?.makeFirstResponder(phoneNotice) }
        if phone == nil, had === phoneNotice { window?.makeFirstResponder(terminal) }
    }

    var showsPhoneNotice: Bool { !phoneNotice.isHidden }

    /// Keeps the grid while the size changes; settles once it holds still.
    private func hold(_ view: NSView) {
        isHoldingSize = true
        // A size sent for the first step of a drag would be stale by now.
        presentation?.cancelPendingResize()
        // Bottom left (this view isn't flipped): the latest lines and the agent's prompt
        // stay in view; the right and top are clipped or show the background.
        if view.frame.origin != .zero { view.setFrameOrigin(.zero) }
        showSizeBadge(for: bounds.size)
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.settleDelay))
            guard let self, !Task.isCancelled else { return }
            self.settleTask = nil
            self.lastSizeChange = 0
            self.needsLayout = true
        }
    }

    /// UI6: the settled columns, once per change and on every visible layout (a retained
    /// emulator shown again at its old size never reaches `apply`; UI6 review), after the pass.
    private func reportColumns(_ presentation: TerminalPresentation) {
        let settled = presentation.terminalView.getTerminal().cols
        guard settled != reportedColumns, let onColumns else { return }
        reportedColumns = settled
        DispatchQueue.main.async { onColumns(settled) }
    }

    /// Sizes the emulator to this host: one reflow, then one PTY resize.
    private func apply(_ presentation: TerminalPresentation) {
        settleTask?.cancel(); settleTask = nil
        let view = presentation.terminalView
        let selection = view.selection!
        let active = selection.active; let start = selection.start; let end = selection.end
        let columns = view.getTerminal().cols
        let selectedText = active ? selection.getSelectedText() : nil
        view.frame = bounds
        // Reflow changes buffer coordinates. Keep SwiftTerm's invalidation
        // in that case instead of selecting different text at old positions.
        if active && view.getTerminal().cols == columns {
            selection.setSelection(start: start, end: end)
            if selection.getSelectedText() != selectedText { selection.selectNone() }
        }
        if isHoldingSize {
            isHoldingSize = false
            showSizeBadge(for: bounds.size)
            hideSizeBadgeSoon()
        }
        updateLatestButton()
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        // The window stopped resizing: settle now rather than after the delay.
        lastSizeChange = 0
        needsLayout = true
    }

    // MARK: Accessories

    private func layoutAccessories() {
        phoneNotice.frame = bounds
        note.place(in: bounds)
        let notice = startingNotice.fittingSize
        let noticeWidth = min(notice.width, max(0, bounds.width - 32))
        startingNotice.frame = NSRect(x: (bounds.width - noticeWidth) / 2, y: (bounds.height - notice.height) / 2,
                                      width: noticeWidth, height: notice.height).integral
        let badge = sizeBadge.fittingSize
        sizeBadge.frame = NSRect(x: (bounds.width - badge.width) / 2, y: (bounds.height - badge.height) / 2,
                                 width: badge.width, height: badge.height).integral
        let width = latestButton.fittingSize.width + 18
        latestButton.frame = NSRect(x: bounds.width - width - 24, y: 12, width: width, height: 22).integral
    }

    /// "120 × 36": the grid the terminal takes at this size, while resizing.
    private func showSizeBadge(for size: CGSize) {
        guard let presentation, let grid = presentation.grid(fitting: size) else { return }
        badgeHide?.cancel(); badgeHide = nil
        badgeGeneration += 1
        sizeBadge.text = "\(grid.columns) × \(grid.rows)"
        sizeBadge.alphaValue = 1
        sizeBadge.isHidden = false
        layoutAccessories()
    }

    private func hideSizeBadgeSoon() {
        badgeHide?.cancel()
        let generation = badgeGeneration
        badgeHide = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled, generation == self.badgeGeneration else { return }
            self.badgeHide = nil
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                self.sizeBadge.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                // Not if it was shown again meanwhile.
                MainActor.assumeIsolated { if let self, generation == self.badgeGeneration { self.sizeBadge.isHidden = true } }
            })
        }
    }

    /// The terminal shows no outline when it has focus; the cursor and the selected tab say so.
    private func showFocus(_ focused: Bool) {
        layer?.borderWidth = 0
    }

    var showsLatestButton: Bool { !latestButton.isHidden }

    /// Shown while earlier output is on screen and later output exists below it.
    func updateLatestButton() {
        guard let view = presentation?.terminalView else { latestButton.isHidden = true; return }
        let hidden = !view.canScroll || view.scrollPosition >= 0.999
        if latestButton.isHidden != hidden { latestButton.isHidden = hidden }
    }

    @objc private func scrollToLatest() {
        presentation?.terminalView.scroll(toPosition: 1)
        updateLatestButton()
    }
}

/// A visual-only view. The retained terminal keeps focus, selection and accessibility.
@MainActor
private final class CatchUpTerminalView: TerminalView {
    override var canBecomeKeyView: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// "Starting Claude Code…" with a spinner, centered over a terminal that is still empty.
/// Clicks pass through to the terminal, so typing and focus work as before.
@MainActor
final class TerminalStartingNotice: NSView {
    private let spinner = NSProgressIndicator()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "Its terminal appears here as soon as it starts.")
    var text: String {
        get { title.stringValue }
        set { title.stringValue = newValue; setAccessibilityLabel(newValue); invalidateIntrinsicContentSize() }
    }

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.textColor = TerminalPresentation.textColor()
        title.alignment = .center
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = TerminalPresentation.mutedColor
        detail.alignment = .center
        detail.maximumNumberOfLines = 2
        for view in [spinner, title, detail] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setAnimating(_ on: Bool) { if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static let textWidth: CGFloat = 240
    override var fittingSize: NSSize {
        NSSize(width: Self.textWidth, height: 32 + 12 + title.fittingSize.height + 4 + detailHeight)
    }
    private var detailHeight: CGFloat {
        detail.preferredMaxLayoutWidth = max(40, min(Self.textWidth, bounds.width > 0 ? bounds.width : Self.textWidth))
        return detail.sizeThatFits(NSSize(width: detail.preferredMaxLayoutWidth, height: .greatestFiniteMagnitude)).height
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        spinner.frame = NSRect(x: (width - 32) / 2, y: bounds.height - 32, width: 32, height: 32)
        let titleHeight = title.fittingSize.height
        title.frame = NSRect(x: 0, y: spinner.frame.minY - 12 - titleHeight, width: width, height: titleHeight)
        let height = detailHeight
        detail.frame = NSRect(x: 0, y: title.frame.minY - 4 - height, width: width, height: height)
    }
}

/// The grid size shown in the middle of a terminal while it is resized.
@MainActor
final class TerminalSizeBadge: NSView {
    private let label = NSTextField(labelWithString: "")
    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue; invalidateIntrinsicContentSize() }
    }
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = TerminalPresentation.raisedColor(alpha: 0.92).cgColor
        layer?.borderColor = TerminalPresentation.textColor(alpha: 0.12).cgColor
        layer?.borderWidth = 1
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.textColor = TerminalPresentation.textColor()
        addSubview(label)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var fittingSize: NSSize {
        let size = label.fittingSize
        return NSSize(width: size.width + 20, height: size.height + 10)
    }
    override func layout() {
        super.layout()
        let size = label.fittingSize
        label.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
}
