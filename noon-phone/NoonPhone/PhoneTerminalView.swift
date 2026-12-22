import NoonPhoneKit
import SwiftTerm
import UIKit

/// SwiftTerm's terminal, with what a phone needs of it. A finger scrolls an agent that
/// draws the whole screen (Claude Code's full-screen mode, less, vim): it keeps its own
/// history, so the drag goes to it as the Mac sends a trackpad's, wheel reports or arrow
/// keys. Anything else scrolls here. The bar's keyboard key hides the keyboard.
final class PhoneTerminalView: TerminalView {
    private let wheelPan = UIPanGestureRecognizer()
    private var wheel = WheelScroll()
    private var flick: Flick?
    private var flickFrames: CADisplayLink?
    /// The touch now down stopped a flick: it isn't also a tap.
    private var touchStoppedFlick = false
    /// Where the finger is or was lifted, from the screen's top left.
    private var finger = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        wheelPan.maximumNumberOfTouches = 1
        wheelPan.addTarget(self, action: #selector(wheelPanned))
        addGestureRecognizer(wheelPan)
        panGestureRecognizer.require(toFail: wheelPan)
        delegate = self
        (inputAccessoryView as? TerminalAccessory)?.onKeyboardKey = { [weak self] in _ = self?.resignFirstResponder() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Scrolling what the agent draws

    private var reportsMouse: Bool { allowMouseReporting && getTerminal().mouseMode != .off }
    /// The agent scrolls its own screen; there is nothing here to scroll.
    var agentScrolls: Bool { reportsMouse || getTerminal().isCurrentBufferAlternate }

    /// SwiftTerm would send a drag as the mouse dragging, which selects text in the agent.
    override func mouseModeChanged(source: Terminal) {}

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if gesture === wheelPan {
            let speed = wheelPan.velocity(in: self)
            return agentScrolls && !hasActiveSelection && abs(speed.y) > abs(speed.x)
        }
        if touchStoppedFlick, gesture is UITapGestureRecognizer { return false }
        return super.gestureRecognizerShouldBegin(gesture)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchStoppedFlick = flick != nil
        stopFlick()
        super.touchesBegan(touches, with: event)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopFlick() }
    }

    @objc private func wheelPanned() {
        let point = wheelPan.location(in: self)
        finger = CGPoint(x: point.x - contentOffset.x, y: point.y - contentOffset.y)
        switch wheelPan.state {
        case .began:
            stopFlick()
            wheel = WheelScroll()
            fallthrough
        case .changed:
            scrollAgent(by: wheelPan.translation(in: self).y)
            wheelPan.setTranslation(.zero, in: self)
        case .ended:
            startFlick(speed: wheelPan.velocity(in: self).y)
        default: break
        }
    }

    /// Sends the agent `points` of scrolling; positive goes back in its history.
    func scrollAgent(by points: CGFloat) {
        let terminal = getTerminal(), grid = getOptimalFrameSize()
        guard agentScrolls, terminal.cols > 0, terminal.rows > 0, grid.width > 0, grid.height > 0 else { return }
        let cell = CGSize(width: grid.width / CGFloat(terminal.cols), height: grid.height / CGFloat(terminal.rows))
        let lines = wheel.lines(moved: points, rowHeight: cell.height, limit: terminal.rows)
        guard lines != 0 else { return }
        if reportsMouse {
            let x = min(max(0, finger.x), grid.width - 1), y = min(max(0, finger.y), grid.height - 1)
            let button = terminal.encodeButton(button: lines > 0 ? 4 : 5, release: false, shift: false, meta: false, control: false)
            for _ in 0..<abs(lines) {
                terminal.sendEvent(buttonFlags: button, x: min(terminal.cols - 1, Int(x / cell.width)),
                                   y: min(terminal.rows - 1, Int(y / cell.height)), pixelX: Int(x), pixelY: Int(y))
            }
        } else {
            let arrow = (terminal.applicationCursor ? "\u{1b}O" : "\u{1b}[") + (lines > 0 ? "A" : "B")
            send(txt: String(repeating: arrow, count: abs(lines)))
        }
    }

    private func startFlick(speed: CGFloat) {
        flick = Flick(speed: speed)
        guard flick != nil else { return }
        let frames = CADisplayLink(target: self, selector: #selector(flickFrame))
        frames.add(to: .main, forMode: .common)
        flickFrames = frames
    }

    /// Ends with the screen it was meant for: an agent that quits gets no more of it.
    @objc private func flickFrame(_ frames: CADisplayLink) {
        guard agentScrolls, let points = flick?.move(seconds: frames.targetTimestamp - frames.timestamp) else { return stopFlick() }
        scrollAgent(by: points)
    }

    private func stopFlick() {
        flickFrames?.invalidate()
        flickFrames = nil
        flick = nil
    }

    // MARK: Scrolling the history here

    /// SwiftTerm follows the finger but not the flick after it, so the next output would
    /// put the screen back where the finger was lifted.
    @objc func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { keepPlace() }
    @objc func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
        if !willDecelerate { keepPlace() }
    }

    private func keepPlace() {
        let terminal = getTerminal()
        guard !terminal.isCurrentBufferAlternate, terminal.rows > 0 else { return }
        let row = getOptimalFrameSize().height / CGFloat(terminal.rows)
        // At the bottom it follows new output, which SwiftTerm has seen to.
        let bottom = contentSize.height - bounds.height + adjustedContentInset.bottom
        guard row > 0, contentOffset.y < bottom - row / 2 else { return }
        scrollTo(row: Int(max(0, contentOffset.y) / row))
    }
}
