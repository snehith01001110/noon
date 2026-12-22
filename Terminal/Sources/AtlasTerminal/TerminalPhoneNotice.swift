import AppKit

/// PH15: in the terminal's place while a paired phone has its size: which phone, and a
/// button that brings the terminal back to this Mac. A click anywhere or a key does too.
/// That key isn't sent: the agent's screen can't be seen, and it could answer a question.
@MainActor
final class TerminalPhoneNotice: NSView {
    var onUseThisMac: () -> Void = {}
    var phone = "" {
        didSet {
            guard phone != oldValue else { return }
            title.stringValue = "Open on \(phone)"
            title.toolTip = title.stringValue
            setAccessibilityLabel(title.stringValue)
        }
    }
    private let title = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let icon = NSImageView()
    private var cardWidth: NSLayoutConstraint?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.backgroundColor = TerminalPresentation.backgroundColor.cgColor
        icon.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 34, weight: .light))
        icon.contentTintColor = TerminalPresentation.caretColor
        icon.setAccessibilityElement(false)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = TerminalPresentation.noonlight(0xebdbb2)
        title.maximumNumberOfLines = 2
        let detail = NSTextField(wrappingLabelWithString: "The agent keeps working.\nClick or press any key to continue here.")
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = TerminalPresentation.noonlight(0xa89984)
        for label in [title, detail] {
            label.alignment = .center
            label.isSelectable = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.layer?.backgroundColor = TerminalPresentation.caretColor.cgColor
        button.attributedTitle = NSAttributedString(string: "Use on This Mac", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: TerminalPresentation.caretTextColor])
        button.target = self
        button.action = #selector(useThisMac)

        let card = NSStackView(views: [icon, title, detail, button])
        card.orientation = .vertical
        card.alignment = .centerX
        card.spacing = 8
        card.setCustomSpacing(12, after: icon)
        card.setCustomSpacing(18, after: detail)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        let width = card.widthAnchor.constraint(equalToConstant: 300)
        cardWidth = width
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor), card.centerYAnchor.constraint(equalTo: centerYAnchor),
            width,
            button.widthAnchor.constraint(equalToConstant: button.fittingSize.width + 32), button.heightAnchor.constraint(equalToConstant: 30)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        cardWidth?.constant = max(0, min(300, size.width - 32))
        // In a short pane the words and the button matter more.
        icon.isHidden = size.height < 200
    }

    @objc private func useThisMac() { onUseThisMac() }

    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { useThisMac() }
    /// Once the key is up again: held down, it would repeat into the terminal.
    private var pressed = false
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { super.keyDown(with: event) } else { pressed = true }
    }
    override func keyUp(with event: NSEvent) {
        if pressed { pressed = false; useThisMac() }
    }
    override func resignFirstResponder() -> Bool { pressed = false; return super.resignFirstResponder() }
    /// The words are part of the notice, not something to click by themselves.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit.isDescendant(of: button) ? hit : self
    }
}
