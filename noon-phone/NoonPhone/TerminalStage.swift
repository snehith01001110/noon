import NoonPhoneKit
import SwiftTerm
import UIKit

/// Holds the emulator. It fills the screen at this phone's size; another device's grid
/// (PH15) is laid out at its own size and scaled down whole, never cut off. While a task
/// opens, a cover keeps the last picture over it (PH26), so its history doesn't scroll past.
final class TerminalStage: UIView {
    let terminal: TerminalView
    /// Scaled in its place: SwiftTerm draws from its own frame, which a transform would change.
    private let scaler = UIView()
    private let cover = TerminalCover()
    var foreign: TerminalCells? { didSet { setNeedsLayout() } }
    /// Laid out, whether or not that changed the grid.
    var onLayout: () -> Void = {}
    /// It has a size from the screen, not the one it was made with.
    private(set) var isLaidOut = false
    /// The terminal was seen: there's a picture to keep.
    private var wasShown = false

    init(terminal: TerminalView, background: UIColor) {
        self.terminal = terminal
        super.init(frame: .zero)
        clipsToBounds = true
        // Small text from a larger drawing: averaged, not sampled.
        terminal.layer.minificationFilter = .trilinear
        scaler.addSubview(terminal)
        addSubview(scaler)
        cover.backgroundColor = background
        cover.isHidden = true
        addSubview(cover)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        cover.frame = bounds
        layOutTerminal()
        // Now, not after this pass: its grid is asked for next.
        terminal.layoutIfNeeded()
        isLaidOut = true
        onLayout()
    }

    private func layOutTerminal() {
        scaler.transform = .identity
        guard let foreign else {
            scaler.frame = bounds
            terminal.frame = scaler.bounds
            return
        }
        let emulator = terminal.getTerminal(), optimal = terminal.getOptimalFrameSize()
        guard emulator.cols > 0, emulator.rows > 0,
              let fit = TerminalFit(foreign, cellWidth: optimal.width / CGFloat(emulator.cols),
                                    cellHeight: optimal.height / CGFloat(emulator.rows), into: bounds.width, by: bounds.height)
        else { return }
        scaler.bounds = CGRect(x: 0, y: 0, width: fit.width, height: fit.height)
        scaler.center = CGPoint(x: bounds.midX, y: fit.height * fit.scale / 2)
        terminal.frame = scaler.bounds
        scaler.transform = CGAffineTransform(scaleX: fit.scale, y: fit.scale)
    }

    func hold(_ held: Bool) {
        if held {
            cover.show(wasShown ? snapshotView(afterScreenUpdates: false) : nil)
        } else {
            cover.hide()
            wasShown = true
        }
    }
    var isHeld: Bool { !cover.isHidden }
}

/// What stands over a terminal that isn't ready: its last picture, or nothing and, when that
/// takes a moment, a spinner. It takes the touches: a tap would reach an agent's screen
/// nobody sees.
private final class TerminalCover: UIView {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var picture: UIView?
    private var slow: Task<Void, Never>?

    func show(_ picture: UIView?) {
        clear()
        isHidden = false
        if let picture {
            self.picture = picture
            addSubview(picture)
            return
        }
        slow = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.spin() }
        }
    }

    func hide() {
        clear()
        isHidden = true
    }

    private func spin() {
        addSubview(spinner)
        spinner.startAnimating()
        setNeedsLayout()
    }

    private func clear() {
        slow?.cancel(); slow = nil
        picture?.removeFromSuperview(); picture = nil
        spinner.stopAnimating()
        spinner.removeFromSuperview()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}
