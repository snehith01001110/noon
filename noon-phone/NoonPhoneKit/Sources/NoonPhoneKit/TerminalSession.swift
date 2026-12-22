import Foundation

// PH22: what the Terminal screen does between the emulator and the Mac, apart from
// UIKit so that tests reach it: when it opens, whose size it shows, what is sent.

public struct TerminalCells: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public init(columns: Int, rows: Int) { self.columns = columns; self.rows = rows }
}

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
}

@MainActor public final class TerminalSession {
    private let taskID: String
    private let channel: any TerminalChannel
    private unowned let display: any TerminalDisplay
    private var opened = false
    /// Bytes from the Mac are being fed: the emulator's own answers to them (cursor
    /// reports and the like) are the Mac's terminal's to give, so they aren't sent back.
    private var feeding = false
    /// The terminal has another device's size.
    public private(set) var isForeign = false { didSet { if isForeign != oldValue { onForeign(isForeign) } } }
    public var onForeign: (Bool) -> Void = { _ in }

    public init(taskID: String, channel: any TerminalChannel, display: any TerminalDisplay) {
        self.taskID = taskID; self.channel = channel; self.display = display
    }

    /// Opens the task's terminal once the view has a size.
    public func openIfReady() {
        guard !opened, let cells = display.cells else { return }
        opened = true
        channel.openTerminal(taskID, columns: cells.columns, rows: cells.rows) { [weak self] in self?.handle($0) }
    }

    public func close() { if opened { channel.closeTerminal(taskID) } }

    /// The view's grid changed. Another device's isn't this phone's size.
    public func sizeChanged() {
        guard !isForeign else { return }
        guard opened else { return openIfReady() }
        if let cells = display.cells { channel.resizeTerminal(taskID, columns: cells.columns, rows: cells.rows, asked: false) }
    }

    /// The user asked for this phone's size: fill the screen again and tell the Mac.
    public func useThisSize() {
        display.show(foreign: nil)
        isForeign = false
        if let cells = display.cells { channel.resizeTerminal(taskID, columns: cells.columns, rows: cells.rows, asked: true) }
    }

    /// What the keyboard, or a finger's scrolling, sends. False when typing goes nowhere
    /// because the terminal isn't live: nothing is typed ahead.
    public func send(_ bytes: Data) -> Bool {
        guard !feeding else { return true }
        return channel.sendInput(taskID, bytes) || TerminalInput.isScrolling(bytes)
    }

    private func handle(_ event: NoonClient.TerminalEvent) {
        switch event {
        case .reset: display.reset()
        case let .output(bytes):
            feeding = true
            display.feed(bytes)
            feeding = false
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
    }
}

/// Where another device's grid goes on this screen (PH15): at its own size, scaled down
/// whole, never cut off nor enlarged, at the top.
public struct TerminalFit: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var scale: Double

    public init?(_ cells: TerminalCells, cellWidth: Double, cellHeight: Double, into width: Double, by height: Double) {
        guard cells.columns > 0, cells.rows > 0, cellWidth > 0, cellHeight > 0, width > 0, height > 0 else { return nil }
        // Half a point over: a width of exactly n cells could round down to n − 1.
        self.width = cellWidth * Double(cells.columns) + 0.5
        self.height = cellHeight * Double(cells.rows) + 0.5
        scale = min(1, width / self.width, height / self.height)
    }
}
