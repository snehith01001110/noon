import AppKit

/// PH15: the strip over a terminal that has a paired phone's size: whose it is, and a
/// button that gives the terminal this Mac's size again (typing does too).
@MainActor
final class TerminalPhoneNotice: NSView {
    static let height: CGFloat = 32
    var onUseThisMac: () -> Void = {}
    var phone = "" {
        didSet {
            guard phone != oldValue else { return }
            label.stringValue = "Sized for \(phone)"
            label.toolTip = "\(phone) has this task open. Type here, or use this Mac’s size, to fit it to this window again."
            needsLayout = true
        }
    }
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = TerminalPresentation.noonlight(0x211d18).cgColor
        label.font = .systemFont(ofSize: 12)
        label.textColor = TerminalPresentation.noonlight(0xa89984)
        label.lineBreakMode = .byTruncatingTail
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: "Use This Mac’s Size", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: TerminalPresentation.caretColor])
        button.target = self
        button.action = #selector(useThisMac)
        addSubview(label); addSubview(button)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func useThisMac() { onUseThisMac() }

    override func layout() {
        super.layout()
        let title = button.fittingSize, text = label.fittingSize
        button.frame = NSRect(x: max(0, bounds.width - title.width - 12), y: (bounds.height - title.height) / 2,
                              width: title.width, height: title.height).integral
        label.frame = NSRect(x: 12, y: (bounds.height - text.height) / 2, width: max(0, button.frame.minX - 24), height: text.height).integral
    }
}
