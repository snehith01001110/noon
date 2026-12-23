import AppKit

/// TL3: a link clicked in a terminal that isn't a web address, for the app to open.
@MainActor
public struct TerminalLink {
    /// The link as printed, or its target when the program gave one.
    public let text: String
    /// The character of `text` clicked, for a printed one: it can run over several words.
    public let clicked: Int?
    /// The task's session, or the user's own terminal.
    public let terminalID: String
    /// Says over that terminal why nothing opened.
    public let say: (String) -> Void
}

/// A sentence at the foot of a terminal for a few seconds ("No file at …"). Clicks pass
/// through to the terminal.
@MainActor
final class TerminalNote: NSView {
    static var shownFor: Duration = .seconds(5)
    private let label = NSTextField(labelWithString: "")
    private var hiding: Task<Void, Never>?
    var text: String { label.stringValue }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = TerminalPresentation.noonlight(0x211d18, alpha: 0.96).cgColor
        layer?.borderColor = TerminalPresentation.noonlight(0xebdbb2, alpha: 0.14).cgColor
        layer?.borderWidth = 1
        label.font = .systemFont(ofSize: 12)
        label.textColor = TerminalPresentation.noonlight(0xebdbb2)
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String) {
        label.stringValue = text
        isHidden = false
        superview?.needsLayout = true
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: Self.shownFor)
            if !Task.isCancelled { self?.hide() }
        }
    }
    func hide() { hiding?.cancel(); hiding = nil; isHidden = true }

    /// At the bottom left of `bounds`, clear of the Latest button on the right.
    func place(in bounds: NSRect) {
        let size = label.fittingSize
        let width = min(size.width + 20, max(0, bounds.width - 140))
        frame = NSRect(x: 12, y: 12, width: width, height: size.height + 10).integral
        label.frame = NSRect(x: 10, y: 5, width: max(0, width - 20), height: size.height)
    }
}
