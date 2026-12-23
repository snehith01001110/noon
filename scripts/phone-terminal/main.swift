import SwiftTerm
import UIKit

// scripts/test_phone_terminal.sh: the iPhone app's PhoneTerminalView and
// TerminalStage, fed what agents print, in a simulator process with no app, window or picture.

@MainActor final class Sent: NSObject, @preconcurrency TerminalViewDelegate {
    var bytes = ""
    func take() -> String { defer { bytes = "" }; return bytes }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { bytes += String(decoding: data, as: UTF8.self) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

@MainActor func check(_ what: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
    print(passed ? "ok   \(what)" : "FAIL \(what) \(detail().debugDescription)")
    if !passed { failures += 1 }
}
@MainActor var failures = 0

@MainActor func run() {
    let sent = Sent()
    func terminal() -> (view: PhoneTerminalView, row: CGFloat) {
        let view = PhoneTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        view.terminalDelegate = sent
        view.changeScrollback(5_000)
        view.layoutIfNeeded()
        _ = sent.take()
        return (view, view.getOptimalFrameSize().height / CGFloat(view.getTerminal().rows))
    }

    // Claude Code's full-screen mode: the alternate screen, SGR mouse reports.
    var (view, row) = terminal()
    view.feed(text: "\u{1b}[?1049h\u{1b}[?1000h\u{1b}[?1002h\u{1b}[?1006h")
    check("a full-screen agent scrolls itself", view.agentScrolls)
    view.scrollAgent(by: row * 2.5)
    var bytes = sent.take()
    check("a drag down is two wheel-ups", bytes == String(repeating: "\u{1b}[<64;1;1M", count: 2), bytes)
    view.scrollAgent(by: -row * 1.5)
    bytes = sent.take()
    check("a drag up is a wheel-down", bytes == "\u{1b}[<65;1;1M", bytes)
    let pans = (view.gestureRecognizers ?? []).filter { $0 is UIPanGestureRecognizer }
    check("no drag is sent as the mouse", pans.count == 2, "\(pans)")

    // Trimmed history can leave only the mouse mode, on the ordinary screen.
    (view, row) = terminal()
    view.feed(text: "\u{1b}[?1003h\u{1b}[?1006h")
    view.scrollAgent(by: row)
    bytes = sent.take()
    check("mouse reports alone are enough", bytes == "\u{1b}[<64;1;1M", bytes)

    // less, vim: the alternate screen without the mouse.
    (view, row) = terminal()
    view.feed(text: "\u{1b}[?1049h")
    view.scrollAgent(by: row * 2)
    bytes = sent.take()
    check("without mouse reports it's arrow keys", bytes == "\u{1b}[A\u{1b}[A", bytes)
    view.feed(text: "\u{1b}[?1h")
    view.scrollAgent(by: -row)
    bytes = sent.take()
    check("in the application's own form", bytes == "\u{1b}OB", bytes)

    // An ordinary terminal: nothing is sent, and a flick's place is kept.
    (view, row) = terminal()
    view.feed(text: (0..<300).map { "line \($0)\r\n" }.joined())
    check("an ordinary terminal scrolls here", !view.agentScrolls)
    view.scrollAgent(by: row * 3)
    bytes = sent.take()
    check("and is sent nothing", bytes.isEmpty, bytes)
    view.contentOffset = CGPoint(x: 0, y: row * 40.25)
    view.scrollViewDidEndDecelerating(view)
    view.feed(text: "more\r\nand more\r\n")
    check("output after a flick leaves the screen where it stopped",
          abs(view.contentOffset.y - row * 40) < 1, "\(view.contentOffset.y / row) rows")
    let bottom = { view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom }
    view.scrollTo(row: .max)
    view.scrollViewDidEndDecelerating(view)
    view.feed(text: String(repeating: "newest\r\n", count: 20))
    check("at the bottom it follows new output", abs(view.contentOffset.y - bottom()) < row, "\(view.contentOffset.y) of \(bottom())")

    // The key bar.
    let bar = view.inputAccessoryView as? TerminalAccessory
    check("the bar's key is the phone's", bar?.onKeyboardKey != nil)
    var pressed = 0
    bar?.onKeyboardKey = { pressed += 1 }
    bar?.frame = CGRect(x: 0, y: 0, width: 390, height: 36)
    bar?.setupUI()
    let key = bar?.subviews.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Hide Keyboard" }
    check("it says Hide Keyboard", key != nil)
    if let bar, let action = key?.actions(forTarget: bar, forControlEvent: .touchDown)?.first {
        bar.perform(NSSelectorFromString(action), with: key)
    }
    check("pressing it hides the keyboard, no function keys", pressed == 1 && view.inputView == nil)

    // PH26: the stage a task opens in. The size it was made with is nobody's.
    (view, row) = terminal()
    let stage = TerminalStage(terminal: view, background: .black)
    var grids: [Int] = []
    stage.onLayout = { grids.append(view.getTerminal().rows) }
    stage.hold(true)
    stage.layoutIfNeeded()
    check("it has no size before the screen gives one", !stage.isLaidOut && grids.isEmpty)
    stage.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    stage.layoutIfNeeded()
    let rows = Int(700 / row)
    check("laid out, the terminal has its grid already", stage.isLaidOut && grids.last == rows, "\(grids), \(rows)")
    let middle = CGPoint(x: 195, y: 350)
    let covered = stage.hitTest(middle, with: nil)
    check("the cover is over it and takes a touch", stage.isHeld && covered.map { !$0.isDescendant(of: view) } == true)
    view.feed(text: (0..<300).map { "line \($0)\r\n" }.joined())
    stage.hold(false)
    let shown = stage.hitTest(middle, with: nil)
    check("shown, a touch reaches the terminal", !stage.isHeld && shown?.isDescendant(of: view) == true)
    check("at its end", abs(view.contentOffset.y - bottom()) < row, "\(view.contentOffset.y) of \(bottom())")
}

MainActor.assumeIsolated {
    run()
    exit(failures == 0 ? 0 : 1)
}
