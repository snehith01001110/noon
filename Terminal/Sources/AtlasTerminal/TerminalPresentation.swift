import AppKit
import AtlasCore
import SwiftTerm

@MainActor
protocol TerminalTransport: AnyObject {
    func output(sessionID: String, after: Int64) async throws -> OutputPage
    func input(sessionID: String, bytes: Data) async throws
    func resize(sessionID: String, columns: Int, rows: Int) async throws
}

/// An authoritative runtime snapshot, never an inference from a failed write.
private struct TerminalControlEnded: Error {
    let state: SessionState
}

@MainActor
final class RuntimeTerminalTransport: TerminalTransport {
    let client: RuntimeClient
    init(_ client: RuntimeClient) { self.client = client }
    func output(sessionID: String, after: Int64) async throws -> OutputPage {
        let reply = try await client.request("session.output", params: .object(["id": .string(sessionID), "after": .number(Double(after))]))
        // Decoded off the main actor: a full page of busy output is about 1 ms per read.
        return try await Task.detached(priority: .userInitiated) { try reply.decode(OutputPage.self) }.value
    }
    func input(sessionID: String, bytes: Data) async throws {
        try await control("session.input", sessionID: sessionID, params: .object(["id": .string(sessionID), "data": .string(bytes.base64EncodedString())]))
    }
    func resize(sessionID: String, columns: Int, rows: Int) async throws {
        try await control("session.resize", sessionID: sessionID, params: .object(["id": .string(sessionID), "cols": .number(Double(columns)), "rows": .number(Double(rows))]))
    }
    private func control(_ method: String, sessionID: String, params: JSONValue) async throws {
        do { _ = try await client.request(method, params: params) }
        catch {
            // A single read after a rejected control closes the exit/poll race.
            // Do not retry input or hide transport failures, unknown sessions,
            // or errors while the authoritative process is still active.
            if !Task.isCancelled, let failure = error as? RuntimeFailure, failure.code == "operation_failed",
               let snapshot = try? await client.snapshot(),
               let session = snapshot.sessions.first(where: { $0.id == sessionID }), !session.state.isActive {
                throw TerminalControlEnded(state: session.state)
            }
            throw error
        }
    }
}

/// One emulator, output cursor, input queue and resize coordinator per visited session.
@MainActor
public final class TerminalPresentation: NSObject, @preconcurrency TerminalViewDelegate {
    public let terminalView: TerminalView
    public let sessionID: String
    public private(set) var outputCursor: Int64 = 0
    public private(set) var state: SessionState
    private let transport: any TerminalTransport
    private let onError: @MainActor (String) -> Void
    private let onIdle: @MainActor () -> Void
    private weak var host: TerminalHostView?
    private var outputTask: Task<Void, Never>?
    private var inputTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var queuedInput = Data()
    private var feedingOutput = false
    private var finishedOutput = false
    private var outputFailed = false
    private var disposed = false
    private var gapReportedThrough: Int64 = -1
    /// Whether the emulator has ever shown text. Latched, so the host's "starting" notice
    /// shows only while a new agent has printed nothing yet, never over a cleared screen.
    private(set) var hasContent = false
    private var pendingSize: Size?
    /// SP0: the first key of a burst, and when its input was answered.
    private var keystroke: (start: ContinuousClock.Instant, sent: ContinuousClock.Instant?)?
    private var sentSize: Size?
    private struct Size: Equatable { let columns: Int; let rows: Int }

    /// A colour of the noonlight theme (docs/BRAND.md).
    static func noonlight(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    /// The emulator's background, also behind it in its host: the theme's terminal.background.
    static let backgroundColor = noonlight(0x0c0a09)
    /// The caret, and the letter under a block caret.
    static let caretColor = noonlight(0xd8a657)
    static let caretTextColor = backgroundColor
    /// Selected text. SwiftTerm draws it in one colour, black by default.
    static let selectionBackground = noonlight(0x3a2b16)
    static let selectionForeground = noonlight(0xebdbb2)
    /// The theme's terminal.ansi colours, 0–15. Bright black is the theme's dim foreground,
    /// as its own (#665c54) is too faint for the grey text agents print.
    static let ansiColors: [UInt32] = [
        0x1d2021, 0xea6962, 0xa9b665, 0xd8a657, 0x7daea3, 0xd3869b, 0x89b482, 0xd4be98,
        0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xfbf1c7,
    ]

    var isAttached: Bool { host != nil }
    var canEvict: Bool { !state.isActive && host == nil && inputTask == nil && outputTask == nil }
    /// Whether a PTY size is still waiting to be sent.
    var isResizing: Bool { resizeTask != nil }

    init(sessionID: String, state: SessionState, transport: any TerminalTransport,
         onError: @escaping @MainActor (String) -> Void, onIdle: @escaping @MainActor () -> Void) {
        self.sessionID = sessionID; self.state = state; self.transport = transport
        self.onError = onError; self.onIdle = onIdle
        terminalView = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400), font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        super.init()
        terminalView.nativeBackgroundColor = Self.backgroundColor
        terminalView.nativeForegroundColor = Self.noonlight(0xd4be98)
        terminalView.caretColor = Self.caretColor
        terminalView.caretTextColor = Self.caretTextColor
        terminalView.selectedTextBackgroundColor = Self.selectionBackground
        terminalView.selectedTextForegroundColor = Self.selectionForeground
        // True-color provider output stays provider-owned.
        terminalView.installColors(Self.ansiColors.map {
            SwiftTerm.Color(red8: UInt16($0 >> 16 & 255), green8: UInt16($0 >> 8 & 255), blue8: UInt16($0 & 255))
        })
        // About 20 MiB per wide terminal, kept for every running task (10,000 lines was ~41 MiB).
        terminalView.changeScrollback(5_000)
        terminalView.terminalDelegate = self
        (terminalView as? AccessibleTerminalView)?.performanceSessionID = sessionID
        startOutputIfNeeded()
    }

    func update(state: SessionState) {
        guard !disposed else { return }
        // View updates can carry an older snapshot than the registry already saw.
        // Polling may skip forward over states, but must never rewind a retained
        // presentation or enable input again after the runtime ended the session.
        switch self.state {
        case .preparing: break
        case .running: guard state != .preparing else { return }
        case .stopping: guard state != .preparing && state != .running else { return }
        case .stopped, .exited, .failed, .interrupted: guard state == self.state else { return }
        }
        let wasRunning = self.state == .running
        self.state = state
        if state.isActive { finishedOutput = false }
        host?.updateStartingNotice()
        startOutputIfNeeded()
        if !wasRunning && state == .running { requestVisibleResize() }
    }

    func attach(to newHost: TerminalHostView) {
        guard !disposed else { return }
        if host === newHost { return }
        // Transfer ownership before installation; an old host cannot detach the new one.
        if let previous = host { pendingSize = nil; previous.remove(self) }
        host = newHost
        newHost.install(self)
    }

    func detach(from oldHost: TerminalHostView) {
        guard host === oldHost else { return }
        pendingSize = nil
        oldHost.remove(self)
        host = nil
        onIdle()
    }

    private func startOutputIfNeeded() {
        // A process can emit a query before the app receives its Running snapshot.
        // Keep those bytes unread until replies can be delivered, or replay them
        // without replies if preparation ends in failure.
        guard !disposed, state != .preparing, !finishedOutput, !outputFailed, outputTask == nil else { return }
        outputTask = Task { [weak self] in
            guard let self else { return }
            defer { outputTask = nil; onIdle() }
            do {
                while !Task.isCancelled {
                    let requestedAfterEnd = !state.isActive
                    let asked = ContinuousClock.now
                    let page: OutputPage
                    do { page = try await transport.output(sessionID: sessionID, after: outputCursor) }
                    catch where RuntimeClient.isAwaitingReply(error) {
                        // A busy runtime answers late; keep this terminal and poll again.
                        try await Task.sleep(for: .seconds(1)); continue
                    }
                    guard !Task.isCancelled, !disposed else { return }
                    if page.truncated {
                        let dropped = page.firstAvailable.map { $0 - 1 } ?? outputCursor
                        if dropped > gapReportedThrough {
                            feed(Data("\r\n[Earlier terminal output was trimmed from the retained history.]\r\n".utf8))
                            gapReportedThrough = dropped
                        }
                        outputCursor = max(outputCursor, dropped)
                    }
                    var fed = false
                    for chunk in page.chunks where chunk.seq > outputCursor {
                        guard let bytes = Data(base64Encoded: chunk.data) else { throw RuntimeFailure("Invalid terminal output encoding") }
                        feed(bytes)
                        outputCursor = chunk.seq
                        fed = true
                    }
                    if fed { noteEcho(asked: asked) }
                    // An in-flight page can predate the exit snapshot. Only a
                    // request issued after observing the end can finish draining.
                    if requestedAfterEnd && !state.isActive && !page.hasMore { finishedOutput = true; return }
                    if !page.hasMore { try await Task.sleep(for: .milliseconds(100)) }
                    else { await Task.yield() }
                }
            } catch is CancellationError { }
            catch { if !Task.isCancelled && !disposed { outputFailed = true; onError(error.localizedDescription) } }
        }
    }

    private func feed(_ bytes: Data) {
        MainThreadActivity.run("terminal output") { feedNow(bytes) }
    }
    private func feedNow(_ bytes: Data) {
        feedingOutput = true
        let mouseReporting = terminalView.allowMouseReporting
        // SwiftTerm clears selection at feed/linefeed when this view option is
        // enabled. Disable it only during synchronous parsing so its selection
        // service can move or invalidate anchors as buffer rows move. Mouse input
        // outside this call keeps the original reporting policy.
        terminalView.allowMouseReporting = false
        defer { terminalView.allowMouseReporting = mouseReporting; feedingOutput = false }
        let alternate = terminalView.getTerminal().isCurrentBufferAlternate
        terminalView.feed(byteArray: Array(bytes)[...])
        (terminalView as? AccessibleTerminalView)?.contentChanged()
        if alternate != terminalView.getTerminal().isCurrentBufferAlternate {
            terminalView.selection.selectNone()
        }
        host?.updateLatestButton()
        noteContent()
        PerformanceLog.shared.feed(bytes: bytes.count)
    }

    /// SP0: output asked for after a keystroke's input was answered is its echo.
    private func noteEcho(asked: ContinuousClock.Instant) {
        guard let keystroke, let sent = keystroke.sent, sent <= asked else { return }
        self.keystroke = nil
        guard keystroke.start.duration(to: .now) <= .seconds(2) else { return }
        PerformanceLog.shared.record(.keystrokeOutput, since: keystroke.start)
        (terminalView as? AccessibleTerminalView)?.echoFedSince = keystroke.start
    }

    /// Latches `hasContent` once any visible row holds text. Checked only until it is set,
    /// so a busy terminal pays nothing.
    func noteContent() {
        guard !hasContent else { return }
        let terminal = terminalView.getTerminal()
        for row in 0..<terminal.rows {
            guard let line = terminal.getLine(row: row) else { continue }
            if line.translateToString(trimRight: true).contains(where: { !$0.isWhitespace && $0 != "\u{0}" }) {
                hasContent = true
                (terminalView as? AccessibleTerminalView)?.showsContent = true
                host?.updateStartingNotice()
                return
            }
        }
    }

    /// The grid this terminal would have in a host of the given size (for the size shown
    /// while resizing), from its cell size and scroller, as SwiftTerm computes it.
    func grid(fitting size: CGSize) -> (columns: Int, rows: Int)? {
        let terminal = terminalView.getTerminal()
        guard terminal.cols > 0, terminal.rows > 0 else { return nil }
        let optimal = terminalView.getOptimalFrameSize()
        let font = terminalView.font
        let cellWidth = font.advancement(forGlyph: font.glyph(withName: "W")).width
        let cellHeight = optimal.height / CGFloat(terminal.rows)
        guard cellWidth > 0, cellHeight > 0 else { return nil }
        let scroller = max(0, optimal.width - cellWidth * CGFloat(terminal.cols))
        return (max(1, Int((size.width - scroller) / cellWidth)), max(1, Int(size.height / cellHeight)))
    }

    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !disposed, state == .running else { return }
        // Emulator replies follow output while detached. Keyboard/paste requires a host.
        guard feedingOutput || host?.isVisibleHost == true else { return }
        guard queuedInput.count + data.count <= 65_536 else { onError("Terminal input queue is full. Paste a smaller amount."); return }
        if !feedingOutput {
            PerformanceLog.shared.note(.typing)
            // A burst whose echo never came (input without echo) is forgotten after 2 s.
            let now = ContinuousClock.now
            if keystroke.map({ $0.start.duration(to: now) > .seconds(2) }) ?? true { keystroke = (now, nil) }
        }
        queuedInput.append(contentsOf: data)
        guard inputTask == nil else { return }
        inputTask = Task { [weak self] in
            guard let self else { return }
            defer { inputTask = nil; onIdle() }
            do {
                while !queuedInput.isEmpty && !Task.isCancelled && state == .running {
                    let bytes = Data(queuedInput.prefix(4096)); queuedInput.removeFirst(bytes.count)
                    // A busy runtime still applies a late chunk, in order: never resend it.
                    do { try await transport.input(sessionID: sessionID, bytes: bytes) }
                    catch where RuntimeClient.isAwaitingReply(error) {}
                    if let keystroke, keystroke.sent == nil {
                        self.keystroke?.sent = .now
                        PerformanceLog.shared.record(.keystrokeSent, since: keystroke.start)
                    }
                }
                if state != .running { queuedInput.removeAll() }
            } catch let ended as TerminalControlEnded {
                queuedInput.removeAll(); pendingSize = nil
                update(state: ended.state)
            } catch { queuedInput.removeAll(); if !disposed { onError(error.localizedDescription) } }
        }
    }

    /// A text size waiting to be applied. A hidden running terminal applies it when
    /// shown, so its grid and its PTY change size together (SwiftTerm's font change
    /// resizes the grid at once, and a hidden host never resizes the PTY).
    private var requestedFontSize: CGFloat?
    func setFontSize(_ size: CGFloat) {
        guard !disposed else { return }
        requestedFontSize = size
        if host?.isVisibleHost == true || !state.isActive { applyRequestedFont() }
    }
    func applyRequestedFont() {
        guard !disposed, let size = requestedFontSize else { return }
        requestedFontSize = nil
        guard terminalView.font.pointSize != size else { return }
        terminalView.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        // SwiftTerm sizes the grid for the new font without its scroller; size the
        // frame again so the grid fits the visible width.
        terminalView.setFrameSize(terminalView.frame.size)
    }

    /// Forgets a PTY size not yet sent (its host is resizing again).
    func cancelPendingResize() { pendingSize = nil }

    func requestVisibleResize() {
        let size = terminalView.getTerminal()
        sizeChanged(source: terminalView, newCols: size.cols, newRows: size.rows)
    }

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        // Reflow can change the text at the same top row and size (A → B → A).
        (terminalView as? AccessibleTerminalView)?.contentChanged()
        guard !disposed, state == .running, host?.isVisibleHost == true, newCols > 0, newRows > 0 else { return }
        pendingSize = Size(columns: min(500, newCols), rows: min(500, newRows))
        guard resizeTask == nil else { return }
        resizeTask = Task { [weak self] in
            guard let self else { return }
            defer { resizeTask = nil }
            do {
                while pendingSize != nil && !Task.isCancelled {
                    // Coalesces sizes from a view transition; a resize itself settles in
                    // the host first (`TerminalHostView.settleDelay`).
                    try await Task.sleep(for: .milliseconds(50))
                    guard !disposed, state == .running, host?.isVisibleHost == true, let size = pendingSize else { pendingSize = nil; return }
                    pendingSize = nil
                    if size != sentSize {
                        do { try await transport.resize(sessionID: sessionID, columns: size.columns, rows: size.rows) }
                        catch where RuntimeClient.isAwaitingReply(error) {}
                        sentSize = size
                    }
                }
            } catch is CancellationError { }
            catch let ended as TerminalControlEnded {
                pendingSize = nil; queuedInput.removeAll()
                update(state: ended.state)
            }
            catch { if !disposed { onError(error.localizedDescription) } }
        }
    }

    /// Called only for ended-history eviction or after the app's runtime shutdown.
    func dispose() {
        guard !disposed else { return }
        disposed = true
        if let host { detach(from: host) }
        outputTask?.cancel(); outputTask = nil
        inputTask?.cancel(); inputTask = nil
        resizeTask?.cancel(); resizeTask = nil
        queuedInput.removeAll()
        terminalView.terminalDelegate = nil
    }

    public func setTerminalTitle(source: TerminalView, title: String) { }
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) { }
    public func scrolled(source: TerminalView, position: Double) { host?.updateLatestButton() }
    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) { }
    public func clipboardCopy(source: TerminalView, content: Data) {
        // Preserve the existing policy for terminal-initiated clipboard access.
    }
    public func clipboardRead(source: TerminalView) -> Data? { nil }
    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard host?.isVisibleHost == true, let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }
}
