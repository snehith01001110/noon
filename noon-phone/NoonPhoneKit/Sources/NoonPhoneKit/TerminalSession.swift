import Foundation

// PH22: what the Terminal screen does between the emulator and the Mac, apart from
// UIKit so that tests reach it: when it opens, whose size it shows, when it's
// shown, what is sent.

/// What the screen asks of the Mac (`NoonClient`).
@MainActor public protocol TerminalChannel: AnyObject {
    func openTerminal(_ id: String, columns: Int, rows: Int, sink: @escaping (NoonClient.TerminalEvent) -> Void)
    func resizeTerminal(_ id: String, columns: Int, rows: Int, asked: Bool)
    func closeTerminal(_ id: String)
    @discardableResult func sendInput(_ id: String, _ bytes: Data) -> Bool
}
extension NoonClient: TerminalChannel {}

/// The emulator on screen (SwiftTerm's view, in its stage).
@MainActor public protocol TerminalDisplay: AnyObject {
    /// The grid that fits the screen now, or another device's while one is shown; nil
    /// before the view has a size.
    var cells: TerminalCells? { get }
    /// Back to an empty screen with no modes set.
    func reset()
    func feed(_ bytes: Data)
    /// Another device's grid, drawn whole; nil fills the screen again. Laid out on return.
    func show(foreign: TerminalCells?)
    /// PH26: true keeps what's shown now (nothing, at first) while the terminal is fed out
    /// of sight; false shows it as it is by then.
    func hold(_ held: Bool)
}

/// PH26: how long the screen waits, so that a task opens in one step: a size told twice has
/// the agent draw everything twice, and its history would scroll past.
public struct TerminalTiming: Sendable {
    /// The grid holds still this long before the terminal is opened with it, or told of it.
    public var open: Duration = .milliseconds(100)
    public var resize: Duration = .milliseconds(150)
    /// Caught up, the screen is shown once nothing came for `quiet`, as the agent draws again
    /// for this phone's size; after `busy` however much still comes.
    public var quiet: Duration = .milliseconds(300)
    public var busy: Duration = .milliseconds(1_200)
    /// The screen is kept back no longer than this after the terminal was asked for, with
    /// nothing printed (its computer away, the link gone again), nor after the first output,
    /// on a slow network.
    public var most: Duration = .seconds(5)
    public init() {}
}

@MainActor public final class TerminalSession {
    private let taskID: String
    private let channel: any TerminalChannel
    private unowned let display: any TerminalDisplay
    private let timing: TerminalTiming
    private var opened = false
    /// The grid that is to be told once it holds still, and whether the user asked for it.
    private var settling: (cells: TerminalCells, asked: Bool, task: Task<Void, Never>)?
    /// PH26: the display keeps the last picture, until `most`; caught up, until `busy`, or
    /// once it's quiet.
    private var held = false
    private var printed = false
    private var caughtUp = false
    private var mostWait: Task<Void, Never>?
    private var busyWait: Task<Void, Never>?
    private var quietWait: Task<Void, Never>?
    /// Bytes from the Mac are being fed: the emulator's own answers to them (cursor
    /// reports and the like) are the Mac's terminal's to give, so they aren't sent back.
    private var feeding = false
    /// The terminal has another device's size.
    public private(set) var isForeign = false { didSet { if isForeign != oldValue { onForeign(isForeign) } } }
    public var onForeign: (Bool) -> Void = { _ in }

    public init(taskID: String, channel: any TerminalChannel, display: any TerminalDisplay, timing: TerminalTiming = .init()) {
        self.taskID = taskID; self.channel = channel; self.display = display; self.timing = timing
        hold()
    }

    public func close() {
        settling?.task.cancel(); settling = nil
        stopWaiting()
        if opened { channel.closeTerminal(taskID) }
    }

    // MARK: The size

    /// The view was laid out, or its grid changed: opens the task's terminal, or tells its
    /// new size, once that holds still. Another device's grid isn't this phone's size.
    public func sizeChanged() { if !isForeign { settle(asked: false) } }

    /// The user asked for this phone's size: fill the screen again and tell the Mac, once
    /// the bar with the button is gone too.
    public func useThisSize() {
        display.show(foreign: nil)
        isForeign = false
        settle(asked: true)
    }

    private func settle(asked: Bool) {
        guard let cells = display.cells else { return }
        let asked = asked || settling?.asked == true
        // Laid out again as it was: it holds still.
        if let settling, settling.cells == cells, settling.asked == asked { return }
        settling?.task.cancel()
        settling = (cells, asked, wait(opened ? timing.resize : timing.open) { $0.settled() })
    }

    private func settled() {
        guard let (cells, asked, _) = settling else { return }
        settling = nil
        // Another device took the size meanwhile.
        guard !isForeign else { return }
        if opened { return channel.resizeTerminal(taskID, columns: cells.columns, rows: cells.rows, asked: asked) }
        opened = true
        channel.openTerminal(taskID, columns: cells.columns, rows: cells.rows) { [weak self] in self?.handle($0) }
        waitAtMost()
    }

    private func wait(_ time: Duration, then act: @escaping @MainActor (TerminalSession) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled, let self { act(self) }
        }
    }

    // MARK: What's shown (PH26)

    private func hold() {
        stopWaiting()
        caughtUp = false; printed = false
        if !held { held = true; display.hold(true) }
    }

    private func waitAtMost() {
        guard held else { return }
        mostWait?.cancel()
        mostWait = wait(timing.most) { $0.show() }
    }

    private func show() {
        stopWaiting()
        if held { held = false; display.hold(false) }
    }

    private func stopWaiting() {
        for wait in [mostWait, busyWait, quietWait] { wait?.cancel() }
        mostWait = nil; busyWait = nil; quietWait = nil
    }

    /// Something came from the Mac. Its size alone says nothing of when the output comes.
    private func heard(output: Bool) {
        guard held else { return }
        if output, !printed { printed = true; waitAtMost() }
        guard caughtUp else { return }
        if busyWait == nil { busyWait = wait(timing.busy) { $0.show() } }
        quietWait?.cancel()
        quietWait = wait(timing.quiet) { $0.show() }
    }

    /// What the keyboard, or a finger's scrolling, sends. False when typing goes nowhere
    /// because the terminal isn't live: nothing is typed ahead.
    public func send(_ bytes: Data) -> Bool {
        guard !feeding else { return true }
        let sent = channel.sendInput(taskID, bytes)
        // What it does must show; arrow keys too, which move an agent's choice.
        if sent, !TerminalInput.isReport(bytes) { show() }
        return sent || TerminalInput.isScrolling(bytes)
    }

    private func handle(_ event: NoonClient.TerminalEvent) {
        switch event {
        case .opening:
            hold()
            return waitAtMost()
        case .caughtUp: caughtUp = true
        case .reset: display.reset()
        case let .output(bytes):
            feeding = true
            display.feed(bytes)
            feeding = false
            return heard(output: true)
        case let .size(columns, rows, yours):
            // Before the output drawn for it. Set first: the layout reports a grid that
            // isn't this phone's.
            if !yours { isForeign = true }
            display.show(foreign: yours ? nil : TerminalCells(columns: columns, rows: rows))
            if yours, isForeign {
                isForeign = false
                // This screen may have turned meanwhile.
                sizeChanged()
            }
        }
        heard(output: false)
    }
}
