import AppKit
import AtlasCore
import SwiftTerm

@MainActor
protocol TerminalTransport: AnyObject {
    /// How long a poll may wait at the runtime for output (`output_wait_v1`); nil when
    /// the runtime can't, and the loop sleeps between polls instead.
    func outputWait() async -> Duration?
    /// A page of output after `after`, its chunks already decoded off the main actor.
    func output(sessionID: String, after: Int64, wait: Duration?) async throws -> TerminalOutputPage
    func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll?
    func newestOutput(sessionID: String) async throws -> TerminalOutputPage?
    func earlierOutput(sessionID: String, after: Int64, before: Int64) async throws -> TerminalOutputPage?
    /// Sends one input chunk off the main actor and returns once it is on its way:
    /// chunks sent one after another reach the runtime in that order. Await the receipt
    /// for the runtime's answer.
    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt
    func resize(sessionID: String, columns: Int, rows: Int) async throws
}

extension TerminalTransport {
    func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll? { nil }
    func newestOutput(sessionID: String) async throws -> TerminalOutputPage? { nil }
    func earlierOutput(sessionID: String, after: Int64, before: Int64) async throws -> TerminalOutputPage? { nil }
}

struct TerminalOutputPoll: Sendable {
    let value: @Sendable () async throws -> TerminalOutputPage
}

/// An input chunk handed to the transport; `sent` says whether it is on its way (false:
/// refused before sending, and `reply` throws why); `reply` waits for the runtime's answer.
struct TerminalInputReceipt: Sendable {
    let sent: @Sendable () async -> Bool
    let reply: @Sendable () async throws -> Void
    init(sent: @escaping @Sendable () async -> Bool = { true }, reply: @escaping @Sendable () async throws -> Void) {
        self.sent = sent; self.reply = reply
    }
}

/// A page of terminal output with each chunk's base64 decoded (SP1: off the main actor).
struct TerminalOutputPage: Sendable {
    struct Chunk: Sendable { let seq: Int64; let bytes: Data }
    let chunks: [Chunk]; let firstAvailable: Int64?; let truncated: Bool; let hasMore: Bool
    init(_ page: OutputPage) throws {
        chunks = try page.chunks.map {
            guard let bytes = Data(base64Encoded: $0.data) else { throw RuntimeFailure("Invalid terminal output encoding") }
            return Chunk(seq: $0.seq, bytes: bytes)
        }
        firstAvailable = page.firstAvailable; truncated = page.truncated; hasMore = page.hasMore
    }
}

/// Encodes and sends a terminal's input off the main actor, one chunk at a time, so
/// chunks are submitted to the client in the order they were handed over (SP1).
actor TerminalTransportActor {
    let client: RuntimeClient
    let instance: Int64?
    init(_ client: RuntimeClient, instance: Int64?) { self.client = client; self.instance = instance }
    func submit(_ method: String, sessionID: String, bytes: Data) -> RuntimeReply {
        client.submit(method, params: client.terminalControlParams(["id": .string(sessionID), "data": .string(bytes.base64EncodedString())], instance: instance))
    }
}

/// An authoritative runtime snapshot, never an inference from a failed write.
private struct TerminalControlEnded: Error {
    let state: SessionState
}

@MainActor
final class RuntimeTerminalTransport: TerminalTransport {
    /// Whose terminal: a task's (`session.*`) or one of the user's own (`terminal.*`, T1),
    /// which take the same requests and answer the same pages.
    enum Kind: String, Sendable { case session, terminal }
    let client: RuntimeClient
    let kind: Kind
    let instance: Int64?
    private let sender: TerminalTransportActor
    private var waits: Bool?
    init(_ client: RuntimeClient, kind: Kind = .session, instance: Int64? = nil) {
        self.client = client; self.kind = kind; self.instance = instance
        sender = TerminalTransportActor(client, instance: instance)
    }
    /// The runtime holds a waited poll up to 5 s; 2 s keeps a hidden terminal's idle polls rare.
    static let outputWait: Duration = .seconds(2)
    func outputWait() async -> Duration? {
        // A runtime with terminals always holds their polls.
        if kind == .terminal { return Self.outputWait }
        if waits == nil { waits = await client.supportsOutputWait() }
        return waits == true ? Self.outputWait : nil
    }
    /// TP5: off the main actor from request to decoded chunks, so a page reaches the
    /// output loop with one hop to the main actor, not two.
    nonisolated func output(sessionID: String, after: Int64, wait: Duration?) async throws -> TerminalOutputPage {
        var params: [String: JSONValue] = ["id": .string(sessionID), "after": .number(Double(after))]
        if let wait { params["wait_ms"] = .number(Double(wait.components.seconds * 1000)) }
        // A held reply is never late: the client's timeout runs from the request, past the wait.
        // SP2: the page is decoded straight into its type on the client's decoding queue.
        let page: OutputPage
        do {
            page = try await client.request("\(kind.rawValue).output", params: .object(params), timeout: 15 + Double(wait?.components.seconds ?? 0),
                                            as: OutputPage.self)
        } catch where kind == .terminal && Self.gone(error) { throw TerminalControlEnded(state: .exited) }
        // The chunks' base64 too: a full page of busy output is about 1 ms per read.
        return try TerminalOutputPage(page)
    }
    nonisolated func newestOutput(sessionID: String) async throws -> TerminalOutputPage? {
        guard kind == .session, client.supportsOutputTail else { return nil }
        return try await sessionOutput(["id": .string(sessionID), "tail_bytes": .number(65_536)])
    }
    nonisolated func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll? {
        guard kind == .session, let reply = client.submitOutputPoll(sessionID: sessionID, stream: stream, after: after, wait: wait) else { return nil }
        return TerminalOutputPoll(value: { try await TerminalOutputPage(reply.value()) })
    }
    nonisolated func earlierOutput(sessionID: String, after: Int64, before: Int64) async throws -> TerminalOutputPage? {
        guard kind == .session, client.supportsOutputTail else { return nil }
        return try await sessionOutput(["id": .string(sessionID), "after": .number(Double(after)), "before": .number(Double(before))])
    }
    private nonisolated func sessionOutput(_ fields: [String: JSONValue]) async throws -> TerminalOutputPage {
        let page = try await client.request("session.output", params: .object(fields), as: OutputPage.self)
        return try TerminalOutputPage(page)
    }
    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt {
        let reply = await sender.submit("\(kind.rawValue).input", sessionID: sessionID, bytes: bytes)
        let (client, kind) = (client, kind)
        return TerminalInputReceipt(sent: { await reply.sent() }) {
            try await Self.control(client, kind: kind, sessionID: sessionID) { try await reply.value() }
        }
    }
    func resize(sessionID: String, columns: Int, rows: Int) async throws {
        let params = client.terminalControlParams(["id": .string(sessionID), "cols": .number(Double(columns)), "rows": .number(Double(rows))], instance: instance)
        try await Self.control(client, kind: kind, sessionID: sessionID) { [client, kind] in
            try await client.request("\(kind.rawValue).resize", params: params)
        }
    }
    private nonisolated static func control(_ client: RuntimeClient, kind: Kind, sessionID: String,
                                            _ request: @Sendable () async throws -> JSONValue) async throws {
        do { _ = try await request() }
        catch {
            // A user's terminal says itself that it ended (`terminal.list`); one the
            // runtime no longer has (closed, its service restarted) has ended.
            guard kind == .session else { throw gone(error) ? TerminalControlEnded(state: .exited) : error }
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
    /// T1: the runtime's answer for a user's terminal it no longer has.
    private nonisolated static func gone(_ error: any Error) -> Bool {
        (error as? RuntimeFailure)?.message.hasPrefix("No such terminal") == true
    }
}

/// One emulator, output cursor, input queue and resize coordinator per visited session.
@MainActor
public final class TerminalPresentation: NSObject, @preconcurrency TerminalViewDelegate {
    public private(set) var terminalView: TerminalView
    public let sessionID: String
    public private(set) var outputCursor: Int64 = 0
    public private(set) var state: SessionState
    private let transport: any TerminalTransport
    private let attachedOnly: Bool
    /// A reattached terminal replays retained output without replying to its
    /// old queries. The first immediate page caught up to the live cursor ends replay.
    private var catchingUp = false
    private var detachGeneration: UInt64 = 0
    /// At most one held poll per presentation, including a retired poll.
    private var waitGeneration: UInt64?
    private static let scrollbackRows = 5_000
    private struct HistoryBytes {
        let bytes: Data
        let replyGeneration: UInt64?
    }
    private struct EarlierHistory {
        let before: Int64
        var recent: [HistoryBytes] = []
        var bytes = 0
        var lostPrefix = false
    }
    private var checkedTail = false
    private var earlierHistory: EarlierHistory?
    private var historyTask: Task<Void, Never>?
    private var replayingHistory = false
    private var modeContextPending = false
    private let onError: @MainActor (String) -> Void
    private let onIdle: @MainActor () -> Void
    private weak var host: TerminalHostView?
    /// TL3: a clicked link that isn't a web address.
    var onOpenLink: @MainActor (TerminalLink) -> Void = { _ in }
    var openWebAddress: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    private(set) var outputTask: Task<Void, Never>?
    /// SP1: a chunk being handed to the transport, and chunks awaiting their answer.
    private var submittingInput = false
    private var inputReplies = 0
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
    /// SP1: `submitted` once a chunk holding it is on its way.
    private var keystroke: (start: ContinuousClock.Instant, submitted: Bool, sent: ContinuousClock.Instant?)?
    private var sentSize: Size?
    /// `session.input` requests on their way at once (SP1). TP5: eight, not two, so a
    /// fast typist's third key over a slow link leaves at once instead of a round trip
    /// later; order is kept by submitting one chunk at a time (below), and the runtime's
    /// control queue for a task holds 32.
    static let inputsInFlight = 8
    /// SP2: how long input pauses after a chunk was refused before sending.
    static let inputRetryDelay: Duration = .milliseconds(100)
    private struct Size: Equatable { let columns: Int; let rows: Int }

    /// The emulator's background, also behind it in its host. PL18: the pane's own
    /// background (one colour for terminal and pane).
    static var backgroundColor: NSColor { ThemePalette.color(ThemePalette.current.background) }
    /// The caret, and the letter under a block caret.
    static var caretColor: NSColor { ThemePalette.color(ThemePalette.current.caret) }
    static var caretTextColor: NSColor { backgroundColor }
    /// Selected text. SwiftTerm draws it in one colour, black by default.
    static var selectionBackground: NSColor { ThemePalette.color(ThemePalette.current.terminalSelection) }
    static var selectionForeground: NSColor { ThemePalette.color(ThemePalette.current.text) }
    /// The small views over a terminal: their text, quieter text and fill.
    static func textColor(alpha: CGFloat = 1) -> NSColor { ThemePalette.color(ThemePalette.current.text, alpha: alpha) }
    static var mutedColor: NSColor { ThemePalette.color(ThemePalette.current.muted) }
    static func raisedColor(alpha: CGFloat) -> NSColor { ThemePalette.color(ThemePalette.current.raised, alpha: alpha) }

    /// Draws the emulator in the theme's colours: as it is made, and when the user picks
    /// another theme. Its text, size and process are left alone.
    func applyTheme() {
        guard !disposed else { return }
        terminalView.nativeBackgroundColor = Self.backgroundColor
        terminalView.nativeForegroundColor = ThemePalette.color(ThemePalette.current.terminalText)
        terminalView.caretColor = Self.caretColor
        terminalView.caretTextColor = Self.caretTextColor
        terminalView.selectedTextBackgroundColor = Self.selectionBackground
        terminalView.selectedTextForegroundColor = Self.selectionForeground
        // Last: it drops every colour the view has kept, and draws again. True-color
        // provider output stays provider-owned.
        terminalView.installColors(ThemePalette.current.ansi.map {
            SwiftTerm.Color(red8: UInt16($0 >> 16 & 255), green8: UInt16($0 >> 8 & 255), blue8: UInt16($0 & 255))
        })
    }

    /// What a host that is about to be replaced (`expectNewHost`) knew: the last request for
    /// the keyboard it answered.
    struct HostMemory { let consumedFocus: UInt64? }
    private var hostMemory: HostMemory?
    /// The view this terminal is in is made again without the user opening the task: the
    /// next host must neither take the keyboard nor the size from a phone for it.
    /// (Asked twice before that host comes, the first answer stands.)
    func expectNewHost() {
        if let host { hostMemory = HostMemory(consumedFocus: host.consumedFocus) }
    }
    func takeHostMemory() -> HostMemory? { defer { hostMemory = nil }; return hostMemory }

    var isAttached: Bool { host != nil }
    private var readsOutput: Bool { !attachedOnly || isAttached }
    private var acceptsNewInput: Bool { readsOutput && !catchingUp && !replayingHistory && !modeContextPending }
    private static let catchingUpMessage = "Wait for the terminal to catch up, then try again."
    var canEvict: Bool { !state.isActive && host == nil && !submittingInput && inputReplies == 0 && outputTask == nil }
    /// Whether a PTY size is still waiting to be sent.
    var isResizing: Bool { resizeTask != nil }

    init(sessionID: String, state: SessionState, transport: any TerminalTransport, attachedOnly: Bool = false,
         onError: @escaping @MainActor (String) -> Void, onIdle: @escaping @MainActor () -> Void) {
        self.sessionID = sessionID; self.state = state; self.transport = transport
        self.attachedOnly = attachedOnly
        self.onError = onError; self.onIdle = onIdle
        terminalView = AccessibleTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400), font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        super.init()
        applyTheme()
        // About 20 MiB per wide terminal, kept for every running task (10,000 lines was ~41 MiB).
        configureTerminalView()
        startOutputIfNeeded()
    }

    private func configureTerminalView() {
        terminalView.changeScrollback(Self.scrollbackRows)
        terminalView.terminalDelegate = self
        (terminalView as? AccessibleTerminalView)?.performanceSessionID = sessionID
        (terminalView as? AccessibleTerminalView)?.onLookBack = { [weak self] in self?.loadEarlierHistory() }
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
        startOutputIfNeeded()
        if modeContextPending { loadEarlierHistory() }
    }

    /// `idle: false`: the caller says `noteIdle` itself, later.
    func detach(from oldHost: TerminalHostView, idle: Bool = true) {
        guard host === oldHost else { return }
        pendingSize = nil
        oldHost.remove(self)
        host = nil
        if attachedOnly {
            detachGeneration &+= 1
            catchingUp = true
            outputTask?.cancel()
            outputTask = nil
            historyTask?.cancel()
        }
        // Its next view is on the way: hidden only if none comes, or a phone watching would
        // get the size and lose it again, two resizes for the agent.
        if hostMemory != nil {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.hostMemory != nil, self.host == nil, !self.disposed else { return }
                self.hostMemory = nil; self.onSize(.hidden)
            }
        } else { onSize(.hidden) }
        if idle { onIdle() }
    }

    func noteIdle() { onIdle() }

    private func startOutputIfNeeded() {
        // A process can emit a query before the app receives its Running snapshot.
        // Keep those bytes unread until replies can be delivered, or replay them
        // without replies if preparation ends in failure.
        guard !disposed, readsOutput, state != .preparing, !finishedOutput, !outputFailed, outputTask == nil else { return }
        let generation = detachGeneration
        outputTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == detachGeneration { outputTask = nil; onIdle() } }
            do {
                // SP1: with `output_wait_v1` the runtime holds each poll until output comes
                // (or the wait passes), so the echo arrives one round trip after the key.
                let wait = await transport.outputWait()
                var stream = UUID().uuidString
                var nextPoll: TerminalOutputPoll?
                var pipelineEnabled = true
                while !Task.isCancelled, readsOutput {
                    let requestedAfterEnd = !state.isActive
                    let asked = ContinuousClock.now
                    let waited = requestedAfterEnd || catchingUp || waitGeneration != nil ? nil : wait
                    let page: TerminalOutputPage
                    let fromTail: Bool
                    var pipelined = false
                    do {
                        if !checkedTail, let tail = try await transport.newestOutput(sessionID: sessionID) {
                            page = tail; fromTail = true
                        } else {
                            if waited != nil { waitGeneration = generation }
                            defer { if waitGeneration == generation { waitGeneration = nil } }
                            if pipelineEnabled, checkedTail, let waited,
                               let poll = nextPoll ?? transport.outputPoll(sessionID: sessionID, stream: stream, after: outputCursor, wait: waited) {
                                pipelined = true
                                nextPoll = transport.outputPoll(sessionID: sessionID, stream: stream, after: nil, wait: waited)
                                page = try await poll.value()
                                if nextPoll == nil { stream = UUID().uuidString }
                            } else {
                                if nextPoll != nil { stream = UUID().uuidString }
                                nextPoll = nil
                                page = try await transport.output(sessionID: sessionID, after: outputCursor, wait: waited)
                            }
                            fromTail = false
                        }
                    }
                    catch where RuntimeClient.isTerminalLaneLost(error) {
                        nextPoll = nil; stream = UUID().uuidString
                        continue
                    }
                    catch let failure as RuntimeFailure where pipelined && failure.code == "busy" {
                        nextPoll = nil; pipelineEnabled = false
                        continue
                    }
                    catch where RuntimeClient.isAwaitingReply(error) {
                        // A busy runtime answers late; keep this terminal and poll again.
                        nextPoll = nil; stream = UUID().uuidString
                        try await Task.sleep(for: .seconds(1)); continue
                    }
                    guard !Task.isCancelled, !disposed, readsOutput else { return }
                    // A canceled read may still return a page from before detach.
                    guard generation == detachGeneration else { return }
                    checkedTail = true
                    if fromTail, let first = page.chunks.first?.seq, let earliest = page.firstAvailable, earliest < first {
                        earlierHistory = EarlierHistory(before: first)
                        modeContextPending = state.isActive
                    }
                    if page.truncated {
                        if !fromTail {
                            if modeContextPending, let first = page.chunks.first?.seq {
                                historyTask?.cancel()
                                earlierHistory = EarlierHistory(before: first, lostPrefix: true)
                            } else if !modeContextPending { earlierHistory = nil }
                        }
                        let dropped = page.firstAvailable.map { $0 - 1 } ?? outputCursor
                        if dropped > gapReportedThrough {
                            // A lost reset can't leave an old bracketed-paste
                            // mode as evidence that the agent accepts marked text.
                            if catchingUp { feed([Data("\u{1b}[?2004l".utf8)]) }
                            feed([Data("\r\n[Earlier terminal output was trimmed from the retained history.]\r\n".utf8)])
                            gapReportedThrough = dropped
                        }
                        outputCursor = max(outputCursor, dropped)
                    }
                    let fresh = page.chunks.filter { $0.seq > outputCursor }
                    if let last = fresh.last {
                        let bytes = fresh.map(\.bytes)
                        noteRecentHistory(bytes)
                        feed(bytes)
                        outputCursor = last.seq
                        noteEcho(asked: asked, waited: waited != nil && !fromTail)
                    }
                    if modeContextPending { loadEarlierHistory() }
                    // An in-flight page can predate the exit snapshot. Only a
                    // request issued after observing the end can finish draining.
                    if requestedAfterEnd && !state.isActive && !page.hasMore { finishedOutput = true; return }
                    if catchingUp, !page.hasMore {
                        catchingUp = false
                        continue
                    }
                    if page.hasMore { await Task.yield() }
                    // Without waits, or a waited poll answered empty at once (the runtime's
                    // waiters are full, or the task ended before its snapshot came): poll later.
                    else if waited.map({ fresh.isEmpty && asked.duration(to: .now) < $0 / 2 }) ?? true {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
            } catch is CancellationError { }
            catch let ended as TerminalControlEnded {
                if !Task.isCancelled && !disposed { finishedOutput = true; update(state: ended.state) }
            }
            catch { if !Task.isCancelled && !disposed { outputFailed = true; onError(error.localizedDescription) } }
        }
    }

    private func noteRecentHistory(_ bytes: [Data]) {
        guard var earlier = earlierHistory else { return }
        earlier.bytes += bytes.reduce(0) { $0 + $1.count }
        // Once this presentation has received the whole retained window since
        // opening, the helper no longer has anything older to fetch.
        let replyGeneration = catchingUp ? nil : detachGeneration
        earlier.recent.append(contentsOf: bytes.map { HistoryBytes(bytes: $0, replyGeneration: replyGeneration) })
        if earlier.bytes >= 1_048_576 {
            guard modeContextPending else { earlierHistory = nil; return }
            var drop = 0
            while earlier.bytes > 1_048_576, drop < earlier.recent.count - 1 {
                earlier.bytes -= earlier.recent[drop].bytes.count
                drop += 1
            }
            earlier.recent.removeFirst(drop)
            earlier.lostPrefix = true
        }
        earlierHistory = earlier
    }

    func loadEarlierHistory() {
        guard let before = earlierHistory?.before, historyTask == nil, isAttached, !disposed else { return }
        historyTask = Task { [weak self] in
            guard let self else { return }
            defer { historyTask = nil }
            var earlier: [Data] = []
            var cursor: Int64 = 0
            do {
                while !Task.isCancelled {
                    guard let page = try await transport.earlierOutput(sessionID: sessionID, after: cursor, before: before) else { return }
                    if page.truncated {
                        earlier.append(Data("\r\n[Earlier terminal output was trimmed from the retained history.]\r\n".utf8))
                    }
                    earlier.append(contentsOf: page.chunks.map(\.bytes))
                    guard page.hasMore, let last = page.chunks.last, last.seq > cursor else { break }
                    cursor = last.seq
                }
                while submittingInput || inputReplies > 0 || !queuedInput.isEmpty || keystroke.map({ $0.start.duration(to: .now) < .milliseconds(200) }) == true {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard !Task.isCancelled, !disposed, isAttached, modeContextPending || !terminalView.getTerminal().isCurrentBufferAlternate,
                      let history = earlierHistory, history.before == before else { return }
                earlierHistory = nil
                if history.lostPrefix { earlier = [Data("\r\n[Earlier terminal output was trimmed from the retained history.]\r\n".utf8)] }
                if !earlier.isEmpty || modeContextPending { rebuildHistory(earlier: earlier, suffix: history.recent) }
            } catch is CancellationError { }
            catch { if !Task.isCancelled { host?.say("Couldn’t load earlier terminal output. Scroll up to try again.") } }
        }
    }

    private func scrollbackRows(_ terminal: Terminal) -> Int {
        let start = terminal.buffer.totalLinesTrimmed + terminal.rows
        var low = 0, high = Self.scrollbackRows
        while low < high {
            let row = (low + high + 1) / 2
            if terminal.getScrollInvariantLine(row: start + row - 1) == nil { high = row - 1 }
            else { low = row }
        }
        return low
    }

    private func rebuildHistory(earlier: [Data], suffix: [HistoryBytes]) {
        let previous = terminalView
        let terminal = previous.getTerminal()
        let oldRows = scrollbackRows(terminal)
        let top = terminal.getTopVisibleRow()
        let selection = previous.selection!
        let start = selection.start, end = selection.end
        let selectedText = selection.active ? selection.getSelectedText() : nil
        let topAnchor = line(at: top, in: terminal)
        let startAnchor = line(at: start.row, in: terminal)
        let endAnchor = line(at: end.row, in: terminal)
        replayingHistory = true
        defer { replayingHistory = false }
        let rebuilt = AccessibleTerminalView(frame: previous.frame, font: previous.font)
        rebuilt.lineSpacing = previous.lineSpacing
        rebuilt.showsContent = hasContent
        terminalView = rebuilt
        configureTerminalView()
        applyTheme()
        feed(earlier)
        let activate = modeContextPending
        modeContextPending = false
        var group: [Data] = []
        for part in suffix {
            let suppress = !activate || part.replyGeneration != detachGeneration
            if suppress != replayingHistory {
                if !group.isEmpty { feed(group); group.removeAll(keepingCapacity: true) }
                replayingHistory = suppress
            }
            group.append(part.bytes)
        }
        if !group.isEmpty { feed(group) }
        replayingHistory = true
        let current = rebuilt.getTerminal()
        let newRows = scrollbackRows(current)
        let shift = newRows - oldRows
        let anchor = findLine(topAnchor, near: top + shift, in: current)
            ?? findLine(topAnchor.map { String($0.prefix(12)) }, near: top + shift, in: current, matchPrefix: true)
        rebuilt.scrollTo(row: anchor?.row ?? top + shift)
        if selectedText != nil,
           let first = findLine(startAnchor, near: start.row + shift, in: current),
           let last = findLine(endAnchor, near: end.row + shift, in: current) {
            rebuilt.selection.setSelection(start: Position(col: start.col + first.col, row: first.row),
                                           end: Position(col: end.col + last.col, row: last.row))
        }
        if let selectedText, rebuilt.selection.getSelectedText() != selectedText || !rebuilt.selection.active {
            rebuilt.selection.selectNone()
            if let range = findSelection(selectedText, start: start, end: end, shift: shift, from: terminal, in: current) {
                rebuilt.selection.setSelection(start: range.start, end: range.end)
            }
        }
        previous.terminalDelegate = nil
        host?.replaceTerminalView(previous, with: rebuilt)
        host?.updateLatestButton()
    }

    private func line(at row: Int, in terminal: Terminal) -> String? {
        terminal.getScrollInvariantLine(row: terminal.buffer.totalLinesTrimmed + row)?.translateToString(trimRight: true)
    }

    private func nearbyRows(_ expected: Int) -> [Int] {
        [expected] + (1...16).flatMap { [expected - $0, expected + $0] }
    }

    private func findLine(_ anchor: String?, near expected: Int, in terminal: Terminal, matchPrefix: Bool = false) -> Position? {
        guard let anchor, !anchor.isEmpty else { return nil }
        for row in nearbyRows(expected) {
            guard let line = terminal.getScrollInvariantLine(row: terminal.buffer.totalLinesTrimmed + row),
                  line.translateToString(trimRight: true).contains(anchor) else { continue }
            for column in 0..<terminal.cols {
                let text = line.translateToString(trimRight: true, startCol: column)
                if matchPrefix ? text.hasPrefix(anchor) : text == anchor { return Position(col: column, row: row) }
            }
        }
        return nil
    }

    /// The earlier chunk can move the end of an old line to a second row.
    /// Match the selected cells locally even when the full row no longer fits.
    private func findSelection(_ text: String, start: Position, end: Position, shift: Int,
                               from previous: Terminal, in terminal: Terminal) -> (start: Position, end: Position)? {
        guard !text.isEmpty else { return nil }
        let reversed = Position.compare(start, end) == .after
        let (first, last) = reversed ? (end, start) : (start, end)
        let width = (last.row - first.row) * previous.cols + last.col - first.col
        guard width > 0 else { return nil }
        let head = min(8, width, previous.cols - first.col)
        let foot = min(8, width, max(1, last.col))
        guard let afterHead = moved(first, by: head, columns: previous.cols),
              let beforeFoot = moved(last, by: -foot, columns: previous.cols) else { return nil }
        let starting = matchingPositions(previous.getText(start: first, end: afterHead), before: 0, after: head,
                                         near: Position(col: first.col, row: first.row + shift), in: terminal)
        let ending = matchingPositions(previous.getText(start: beforeFoot, end: last), before: foot, after: 0,
                                       near: Position(col: last.col, row: last.row + shift), in: terminal)
        for a in starting {
            for b in ending where Position.compare(a, b) == .before {
                if terminal.getText(start: a, end: b) == text { return reversed ? (b, a) : (a, b) }
            }
        }
        return nil
    }

    private func matchingPositions(_ text: String, before: Int, after: Int, near expected: Position, in terminal: Terminal) -> [Position] {
        var found: [Position] = []
        let trimmed = terminal.buffer.totalLinesTrimmed
        let columns = (0..<terminal.cols).sorted { abs($0 - expected.col) < abs($1 - expected.col) }
        for row in nearbyRows(expected.row) where terminal.getScrollInvariantLine(row: trimmed + row) != nil {
            for col in columns {
                let position = Position(col: col, row: row)
                guard let first = moved(position, by: -before, columns: terminal.cols),
                      let last = moved(position, by: after, columns: terminal.cols),
                      terminal.getText(start: first, end: last) == text else { continue }
                found.append(position)
                if found.count == 20 { return found }
            }
        }
        return found
    }

    private func moved(_ point: Position, by cells: Int, columns: Int) -> Position? {
        let offset = point.row * columns + point.col + cells
        guard offset >= 0 else { return nil }
        return Position(col: offset % columns, row: offset / columns)
    }

    /// A page's chunks, already decoded: the main actor only parses them (SP1), then
    /// updates the scroller, the accessibility text, the Latest button and the starting
    /// notice once per page rather than once per chunk or line.
    private func feed(_ chunks: [Data]) {
        MainThreadActivity.run("terminal output") { feedNow(chunks) }
    }
    private func feedNow(_ chunks: [Data]) {
        feedingOutput = true
        let mouseReporting = terminalView.allowMouseReporting
        let accessible = terminalView as? AccessibleTerminalView
        // SwiftTerm clears selection at feed/linefeed when this view option is
        // enabled. Disable it only during synchronous parsing so its selection
        // service can move or invalidate anchors as buffer rows move. Mouse input
        // outside this call keeps the original reporting policy.
        terminalView.allowMouseReporting = false
        accessible?.holdsScrollUpdates = true
        defer { terminalView.allowMouseReporting = mouseReporting; feedingOutput = false }
        for bytes in chunks {
            let alternate = terminalView.getTerminal().isCurrentBufferAlternate
            terminalView.feed(byteArray: Array(bytes)[...])
            if alternate != terminalView.getTerminal().isCurrentBufferAlternate {
                terminalView.selection.selectNone()
            }
            PerformanceLog.shared.feed(bytes: bytes.count)
        }
        accessible?.releaseScrollUpdates()
        accessible?.contentChanged()
        host?.updateLatestButton()
        noteContent()
    }

    /// SP0: output asked for after a keystroke's input was answered is its echo. SP1: a
    /// waited poll is asked before the key and held, so its first output received after
    /// the key's input was on its way is the echo.
    private func noteEcho(asked: ContinuousClock.Instant, waited: Bool) {
        guard let keystroke else { return }
        if waited { guard keystroke.submitted else { return } }
        else { guard let sent = keystroke.sent, sent <= asked else { return } }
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
        // A local emulator can reply while detached. A remote replay never sends queries' replies.
        guard feedingOutput || host?.isVisibleHost == true else { return }
        guard acceptsNewInput else {
            if !feedingOutput && !TerminalInput.isReport(data) { onError(Self.catchingUpMessage) }
            return
        }
        // PH15: typing here makes this Mac the device in use.
        if !feedingOutput, phoneSize != nil, !TerminalInput.isReport(data) { useThisMac() }
        guard queuedInput.count + data.count <= 65_536 else { onError("Terminal input queue is full. Paste a smaller amount."); return }
        if !feedingOutput {
            PerformanceLog.shared.note(.typing)
            // A burst whose echo never came (input without echo) is forgotten after 2 s.
            let now = ContinuousClock.now
            if keystroke.map({ $0.start.duration(to: now) > .seconds(2) }) ?? true { keystroke = (now, false, nil) }
        }
        queuedInput.append(contentsOf: data)
        pumpInput()
    }

    /// PL11: puts prepared text into the agent's input as a paste, for the user to read
    /// and send: never a line ending at its end, so nothing is submitted for them. Inside
    /// bracketed-paste marks when the agent's terminal asked for them (lines stay lines);
    /// without them a line break would submit, so lines are joined with spaces. Control
    /// characters (an escape that would end the paste early among them) are dropped.
    /// Through the input queue, 4 KiB a request. Nil when queued, else why not.
    public func paste(_ text: String, requireMarks: Bool = false) -> String? {
        guard !disposed, state == .running else { return "The agent isn't running." }
        guard acceptsNewInput else { return Self.catchingUpMessage }
        let bracketed = terminalView.getTerminal().bracketedPasteMode
        // Without the marks the text would arrive as keystrokes, and a menu or a
        // prompt could take a letter or a digit as an answer.
        if requireMarks && !bracketed { return "The agent's input isn't taking pastes yet; try again in a moment." }
        var body = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r": continue
            case "\n": body.unicodeScalars.append(bracketed ? "\n" : " ")
            case "\t": body.unicodeScalars.append(scalar)
            default:
                if scalar.properties.generalCategory == .control { continue }
                body.unicodeScalars.append(scalar)
            }
        }
        while body.last == "\n" || body.last == " " { body.removeLast() }
        guard !body.isEmpty else { return "There is nothing to paste." }
        if phoneSize != nil { useThisMac() }
        var bytes: [UInt8] = bracketed ? Array("\u{1b}[200~".utf8) : []
        bytes += Array(body.utf8)
        if bracketed { bytes += Array("\u{1b}[201~".utf8) }
        guard queuedInput.count + bytes.count <= 65_536 else { return "The message is too long to paste (64 KiB at most)." }
        queuedInput.append(contentsOf: bytes)
        pumpInput()
        return nil
    }

    /// SP1: sends queued input, at most 4 KiB a request and up to `inputsInFlight`
    /// requests awaiting their answer. One chunk is submitted at a time, each after the
    /// previous is on its way (the transport encodes off the main actor and the client
    /// writes requests in submission order), so keys never reorder.
    private func pumpInput() {
        guard !disposed, !submittingInput, inputReplies < Self.inputsInFlight, !queuedInput.isEmpty else { return }
        guard state == .running else { queuedInput.removeAll(); return }
        let bytes = Data(queuedInput.prefix(4096)); queuedInput.removeFirst(bytes.count)
        submittingInput = true
        Task { [weak self] in
            guard let self else { return }
            let receipt = await transport.input(sessionID: sessionID, bytes: bytes)
            // SP2: the next chunk goes only once this one is on its way. One refused before
            // sending goes back in front, and input pauses before trying again: never N+1 without N.
            guard await receipt.sent() else {
                do { try await receipt.reply() }
                catch let failure as RuntimeFailure where failure.code == "not_sent" || failure.code == "pending" || RuntimeClient.isTerminalLaneLost(failure) {
                    queuedInput.insert(contentsOf: bytes, at: queuedInput.startIndex)
                    try? await Task.sleep(for: Self.inputRetryDelay)
                    submittingInput = false; pumpInput(); return
                } catch { if !disposed { onError(error.localizedDescription) } }
                queuedInput.removeAll(); submittingInput = false
                if inputReplies == 0 { onIdle() }
                return
            }
            submittingInput = false; inputReplies += 1
            if keystroke?.submitted == false { keystroke?.submitted = true }
            pumpInput()
            do {
                // A busy runtime still applies a late chunk, in order: never resend it.
                do { try await receipt.reply() }
                catch where RuntimeClient.isAwaitingReply(error) {}
                if let keystroke, keystroke.sent == nil {
                    self.keystroke?.sent = .now
                    PerformanceLog.shared.record(.keystrokeSent, since: keystroke.start)
                }
            } catch let ended as TerminalControlEnded {
                queuedInput.removeAll(); pendingSize = nil
                update(state: ended.state)
            } catch where RuntimeClient.isTerminalLaneLost(error) {
                if !disposed { onError(error.localizedDescription) }
            } catch { queuedInput.removeAll(); if !disposed { onError(error.localizedDescription) } }
            inputReplies -= 1
            pumpInput()
            if !submittingInput && inputReplies == 0 { onIdle() }
        }
    }

    /// A text size waiting to be applied. A hidden running terminal applies it when
    /// shown, so its grid and its PTY change size together (SwiftTerm's font change
    /// resizes the grid at once, and a hidden host never resizes the PTY).
    private var requestedFont: CodeFont?
    private var appliedFont = CodeFont()
    func setFontSize(_ size: CGFloat) {
        var font = requestedFont ?? appliedFont
        font.size = size
        setFont(font)
    }
    /// PL21: the user's font; the grid's cells are worked out again for it.
    func setFont(_ font: CodeFont) {
        guard !disposed else { return }
        requestedFont = font
        if host?.isVisibleHost == true || !state.isActive { applyRequestedFont() }
    }
    func applyRequestedFont() {
        guard !disposed, let font = requestedFont else { return }
        requestedFont = nil
        guard font != appliedFont else { return }
        appliedFont = font
        terminalView.lineSpacing = font.lineHeight
        terminalView.font = font.font()
        // SwiftTerm sizes the grid for the new font without its scroller; size the
        // frame again so the grid fits the visible width.
        terminalView.setFrameSize(terminalView.frame.size)
        takePhoneGrid()
    }

    /// Forgets a PTY size not yet sent (its host is resizing again).
    func cancelPendingResize() { pendingSize = nil }

    // MARK: Sharing the size with a phone (PH15)

    /// A paired phone's size, which this task's PTY has while that phone is the device in
    /// use, and the phone's name.
    struct PhoneSize: Equatable { let grid: TerminalGrid; let name: String }
    /// What the registry hears: this Mac's user used the terminal, its view went away, or
    /// it sent the PTY its own size.
    enum SizeEvent { case used, hidden, sent }
    var onSize: @MainActor (SizeEvent) -> Void = { _ in }
    /// Set while a phone's size rules: this view sends none, and its emulator takes the
    /// phone's grid, as the agent draws for it; the host says so in its place. Cleared, the
    /// host sizes the emulator and the PTY again.
    var phoneSize: PhoneSize? {
        didSet {
            guard phoneSize != oldValue, !disposed else { return }
            if phoneSize != nil {
                pendingSize = nil
                takePhoneGrid()
            } else {
                sentSize = nil
            }
            host?.sharedSizeChanged()
        }
    }
    /// The size this view last sent the PTY.
    var sentGrid: TerminalGrid? { sentSize.map { TerminalGrid(columns: $0.columns, rows: $0.rows) } }
    var isShown: Bool { !disposed && state == .running && host?.isVisibleHost == true }

    /// The user typed here, opened the task here, or asked for this Mac's size.
    func useThisMac() { if phoneSize != nil { onSize(.used) } }

    /// Sizes the emulator to the phone's grid at the user's font: a frame of exactly that
    /// many cells, so its rows and columns are the ones the agent draws for.
    func takePhoneGrid() {
        guard let grid = phoneSize?.grid else { return }
        let terminal = terminalView.getTerminal()
        guard terminal.cols > 0, terminal.rows > 0 else { return }
        let optimal = terminalView.getOptimalFrameSize()
        let font = terminalView.font
        // SwiftTerm's cell: a "W", rounded to the display's pixels.
        let pixels = terminalView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let advance = font.advancement(forGlyph: font.glyph(withName: "W")).width
        let cell = NSSize(width: max(1, (advance * pixels).rounded() / pixels), height: optimal.height / CGFloat(terminal.rows))
        guard cell.width > 0, cell.height > 0 else { return }
        let scroller = max(0, optimal.width - cell.width * CGFloat(terminal.cols))
        // Half a point over: a width of exactly n cells could round down to n − 1.
        var size = NSSize(width: cell.width * CGFloat(grid.columns) + scroller + 0.5, height: cell.height * CGFloat(grid.rows) + 0.5)
        // A font set on a display with other pixels rounds differently: put that right.
        for _ in 0..<4 {
            terminalView.setFrameSize(size)
            let missing = grid.columns - terminal.cols
            if missing == 0 { break }
            size.width += CGFloat(missing) * cell.width
        }
    }

    func requestVisibleResize() {
        let size = terminalView.getTerminal()
        sizeChanged(source: terminalView, newCols: size.cols, newRows: size.rows)
    }

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        // Reflow can change the text at the same top row and size (A → B → A).
        (terminalView as? AccessibleTerminalView)?.contentChanged()
        guard !disposed, phoneSize == nil, state == .running, host?.isVisibleHost == true, newCols > 0, newRows > 0 else { return }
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
                    guard !disposed, phoneSize == nil, state == .running, host?.isVisibleHost == true, let size = pendingSize else { pendingSize = nil; return }
                    pendingSize = nil
                    if size != sentSize {
                        // Before the agent redraws for it, so a phone watching draws that grid.
                        sentSize = size
                        onSize(.sent)
                        do { try await transport.resize(sessionID: sessionID, columns: size.columns, rows: size.rows) }
                        catch where RuntimeClient.isTerminalLaneLost(error) {
                            sentSize = nil
                            if pendingSize == nil { pendingSize = size }
                        }
                        catch where RuntimeClient.isAwaitingReply(error) {}
                        catch { sentSize = nil; throw error }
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
        historyTask?.cancel(); earlierHistory = nil
        resizeTask?.cancel(); resizeTask = nil
        queuedInput.removeAll()
        terminalView.terminalDelegate = nil
    }

    public func setTerminalTitle(source: TerminalView, title: String) { }
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) { }
    public func scrolled(source: TerminalView, position: Double) {
        guard !feedingOutput, !replayingHistory else { return }
        host?.updateLatestButton()
        if position <= 0, source.canScroll, host?.isVisibleHost == true, !source.getTerminal().isCurrentBufferAlternate {
            loadEarlierHistory()
        }
    }
    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) { }
    public func clipboardCopy(source: TerminalView, content: Data) {
        // Preserve the existing policy for terminal-initiated clipboard access.
    }
    public func clipboardRead(source: TerminalView) -> Data? { nil }
    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard host?.isVisibleHost == true else { return }
        if let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            openWebAddress(url)
        } else {
            onOpenLink(TerminalLink(text: link, clicked: params[TerminalView.linkOffsetKey].flatMap(Int.init), terminalID: sessionID, say: { [weak self] in self?.host?.say($0) }))
        }
    }
}
