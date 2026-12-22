import Foundation

// PH2: one phone connection's side on the Mac. It lists the tasks the Agents list
// shows, relays the terminal the phone opens (`session.output` pages out,
// `session.input` and `session.resize` in), and sets that terminal's PTY to the phone's
// size while the phone is the device in use (PH15, `TerminalSizeBook`).

/// A page of a task's output, decoded.
public struct PhoneOutputPage: Sendable {
    public struct Chunk: Sendable { public let seq: Int64; public let bytes: Data
        public init(seq: Int64, bytes: Data) { self.seq = seq; self.bytes = bytes } }
    public let chunks: [Chunk]; public let firstAvailable: Int64?; public let truncated: Bool; public let more: Bool
    public init(chunks: [Chunk], firstAvailable: Int64?, truncated: Bool, more: Bool) {
        self.chunks = chunks; self.firstAvailable = firstAvailable; self.truncated = truncated; self.more = more
    }
    public init(_ page: OutputPage) throws {
        chunks = try page.chunks.map {
            guard let bytes = Data(base64Encoded: $0.data) else { throw RuntimeFailure("Invalid terminal output encoding") }
            return Chunk(seq: $0.seq, bytes: bytes)
        }
        firstAvailable = page.firstAvailable; truncated = page.truncated; more = page.hasMore
    }
}

/// One task's terminal, as the phone uses it.
public protocol PhoneTerminalLink: Sendable {
    /// `wait`: hold the request until output comes (at most a few seconds).
    func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage
    func input(_ bytes: Data) async throws
    func resize(columns: Int, rows: Int) async throws
}

/// What the relay asks of the app.
@MainActor public protocol PhoneRelayHost: AnyObject {
    var phoneMacName: String { get }
    func phoneTasks() -> [PhoneTask]
    func phoneLink(for sessionID: String) -> (any PhoneTerminalLink)?
    /// Whether the task can still print (preparing, running or stopping).
    func phoneTaskIsActive(_ sessionID: String) -> Bool
    func phoneIsPaired(_ phoneID: String) -> Bool
    /// A phone said hello on `connectionID`; older connections of the same phone are stale.
    func phoneDidConnect(phoneID: String, device: String, connectionID: Int)
    /// The phone confirmed it took the Mac's new relay.
    func phoneHeardRelay(phoneID: String, url: String)
    /// PN1: the notifications the phone wants from now on.
    func phoneWantsPush(phoneID: String, _ registration: PhonePushRegistration)
    /// PH15: the phone on `connection` opened the task or uses it, at its own size
    /// (`TerminalSizeBook.phoneUses`). The app then calls `sizeChanged` on every relay.
    func phoneUsesSize(_ sessionID: String, connection: Int, grid: TerminalGrid, take: Bool)
    func phoneLeavesSize(_ sessionID: String, connection: Int)
    /// Whose size the task's terminal has, and that size; nil when no phone has it open,
    /// or while the Mac's own size isn't known yet.
    func phoneSize(_ sessionID: String) -> (grid: TerminalGrid, connection: Int?)?
}

@MainActor public final class PhoneRelay {
    public let connectionID: Int
    /// The phone whose socket this connection came in on.
    public let phoneID: String
    private weak var host: (any PhoneRelayHost)?
    private let send: @Sendable (Data) -> Void
    private let close: @Sendable () -> Void
    private var greeted = false
    /// What the phone's app can do beyond version 2 (PH16).
    private var features: Set<PhoneFeature> = []
    private var lastTasks: [PhoneTask]?
    private var terminals: [String: Task<Void, Never>] = [:]
    /// What the phone typed, sent on in order, one request at a time. Scrolling that
    /// waits goes as one request, so a flick on a far host doesn't hold up the next key;
    /// typing never does (an agent takes text and Return arriving together for a paste).
    /// `n`: the phone's number for the last of it, told back once it's sent (PH18).
    private var waitingInput: [(id: String, link: any PhoneTerminalLink, bytes: Data, n: Int?)] = []
    private var inputTask: Task<Void, Never>?
    /// PH15: this phone's own size for each open, running task; the size it was last told
    /// the terminal has; and its last PTY resize (they go in order).
    private var grids: [String: TerminalGrid] = [:]
    /// What the phone asked for, for every open terminal: applied once it can be.
    private var wanted: [String: (grid: TerminalGrid, take: Bool)] = [:]
    private var toldSizes: [String: (grid: TerminalGrid, yours: Bool)] = [:]
    private var resizes: [String: Task<Void, Never>] = [:]
    private var stopped = false
    /// When the phone last sent anything (it pings every 10 s).
    public private(set) var lastHeard = ContinuousClock.now
    /// A waited poll answered sooner than this with nothing new is followed by a pause.
    static let emptyPollPause: Duration = .milliseconds(100)

    public init(connectionID: Int, phoneID: String, host: any PhoneRelayHost, send: @escaping @Sendable (Data) -> Void,
                close: @escaping @Sendable () -> Void) {
        self.connectionID = connectionID; self.phoneID = phoneID; self.host = host; self.send = send; self.close = close
    }

    public var openTerminals: [String] { terminals.keys.sorted() }

    public func receive(_ line: Data) {
        guard !stopped, let host else { return }
        lastHeard = .now
        guard let message = PhoneMessage.decode(line) else { return }
        if !greeted {
            guard case let .hello(version, device, features) = message else { return }
            guard host.phoneIsPaired(phoneID) else {
                refuse("This phone isn't paired with Noon on this Mac. Pair it again in Noon’s Settings.", .notPaired)
                return
            }
            guard version == PhoneProtocol.version else {
                if version > PhoneProtocol.version { refuse("Update Noon on this Mac to use this phone app.", .updateMac) }
                else { refuse("Update Noon on your iPhone to use it with this Mac.", .updatePhone) }
                return
            }
            greeted = true
            self.features = features
            host.phoneDidConnect(phoneID: phoneID, device: String(device.prefix(64)), connectionID: connectionID)
            send(PhoneMessage.welcome(version: PhoneProtocol.version, mac: host.phoneMacName).encoded())
            refreshTasks()
            return
        }
        switch message {
        case let .open(id, cols, rows, take): open(id, grid: TerminalGrid(columns: cols, rows: rows), take: take)
        case let .input(id, data, n): input(id, data, n)
        case let .resize(id, cols, rows):
            // The phone's screen changed size, or its user asked for the terminal's size.
            guard terminals[id] != nil else { return }
            wanted[id] = (TerminalGrid(columns: cols, rows: rows), true)
            if grids[id] != nil { use(id, grid: TerminalGrid(columns: cols, rows: rows)) }
        case let .close(id): closeTerminal(id)
        case let .relayHeard(url):
            host.phoneHeardRelay(phoneID: phoneID, url: url)
        case let .push(registration):
            host.phoneWantsPush(phoneID: phoneID, registration)
            send(PhoneMessage.pushHeard.encoded())
        default: break
        }
    }

    /// Sends the task list when it changed; the bridge calls it on every tick.
    public func refreshTasks() {
        guard greeted, !stopped, let host else { return }
        let tasks = host.phoneTasks()
        guard tasks != lastTasks else { return }
        lastTasks = tasks
        send(PhoneMessage.tasks(tasks).encoded())
    }

    public func ping() { if greeted && !stopped { send(PhoneMessage.ping.encoded()) } }

    /// PH8: the Mac's relay changed; the phone dials this one from now on.
    public func tellRelay(_ url: String) { if greeted && !stopped { send(PhoneMessage.relay(url: url).encoded()) } }

    /// PH12: the Mac is going away. `.quit` then ends the connection (the gateway still
    /// delivers these last words); `.sleep` leaves it to drop when the Mac sleeps.
    public func bye(_ reason: PhoneByeReason) {
        guard greeted, !stopped else { return }
        send(PhoneMessage.bye(reason: reason).encoded())
        if reason == .quit { stop(); close() }
    }

    /// The Mac woke and this connection survived it: the `bye(.sleep)` before is void.
    public func back() { if greeted && !stopped { send(PhoneMessage.back.encoded()) } }

    /// The connection closed: stop relaying and give back every held size.
    public func stop() {
        guard !stopped else { return }
        stopped = true
        for id in terminals.keys { closeTerminal(id) }
        inputTask?.cancel()
        waitingInput = []
    }

    /// PH13: a phone that went away without closing (a network change, the app
    /// suspended) still holds its terminal's size. Past `limit` without a byte from it
    /// (it pings every 10 s), it's let go. Returns whether it was.
    @discardableResult
    public func letGoIfQuiet(after limit: Duration, now: ContinuousClock.Instant = .now) -> Bool {
        guard !stopped, lastHeard.duration(to: now) > limit else { return false }
        refuse("Noon didn’t hear from this phone.")
        return true
    }

    /// Ends this connection with a message the phone shows; `why` tells the phone's app
    /// whether trying again can help.
    public func refuse(_ message: String, _ why: PhoneRefusal? = nil) {
        // Refused once is enough: the connection may take up to 2 s to close.
        guard !stopped else { return }
        send(PhoneMessage.error(message: message, code: why?.rawValue).encoded())
        stop()
        close()
    }

    // MARK: The terminal's size (PH15)

    private func use(_ id: String, grid: TerminalGrid, take: Bool = true) {
        grids[id] = grid
        host?.phoneUsesSize(id, connection: connectionID, grid: grid, take: take)
        sizeChanged(id)
    }

    /// Whose size the task has may have changed: tells the phone, and sets the PTY's size
    /// when it's this phone's. The app calls it on every relay after a change.
    public func sizeChanged(_ id: String) {
        guard !stopped, grids[id] != nil, let size = host?.phoneSize(id) else { return }
        let yours = size.connection == connectionID
        if let told = toldSizes[id], told.grid == size.grid, told.yours == yours { return }
        toldSizes[id] = (size.grid, yours)
        send(PhoneMessage.size(id: id, cols: size.grid.columns, rows: size.grid.rows, yours: yours).encoded())
        guard yours, let link = host?.phoneLink(for: id) else { return }
        let previous = resizes[id]
        resizes[id] = Task { [weak self] in
            await previous?.value
            // Another device may have taken the size meanwhile.
            guard let self, !self.stopped, let told = self.toldSizes[id], told.yours, told.grid == size.grid else { return }
            try? await link.resize(columns: size.grid.columns, rows: size.grid.rows)
        }
    }

    /// The terminal is read again after it couldn't be, or its task runs now: a size set
    /// meanwhile reached nothing.
    private func applySize(_ id: String) {
        guard let wanted = wanted[id] else { return }
        if grids[id] == nil { use(id, grid: wanted.grid, take: wanted.take) }
        else { toldSizes[id] = nil; sizeChanged(id) }
    }

    private func leaveSize(_ id: String) {
        toldSizes[id] = nil; resizes[id] = nil; wanted[id] = nil
        if grids.removeValue(forKey: id) != nil { host?.phoneLeavesSize(id, connection: connectionID) }
    }

    static let computerAway = "Noon can’t reach this task’s computer right now."
    static let taskGone = "This task isn’t in Noon on the Mac any more."
    /// How long the terminal is left alone after each failed look in a row (shorter in tests).
    static var readAgain: [Duration] = [.seconds(1), .seconds(1), .seconds(2), .seconds(5)]
    /// Failed looks in a row (about 10 s) after which a phone that doesn't know
    /// `interrupted` is told the terminal ended, as Noon 0.6.0 told it at once: its screen
    /// would look live.
    static let failuresForOlderPhones = 5

    /// A failure in words for the phone.
    static func words(_ error: any Error) -> String {
        RuntimeClient.isAwaitingReply(error) ? "This task’s computer is slow to answer." : error.localizedDescription
    }

    /// Relays the terminal until the phone closes it or the task ends. PH18: a look that
    /// fails while the task runs (its computer reconnecting, the runtime restarting) is
    /// told as `interrupted` and tried again; only a task that isn't running, or is gone
    /// from Noon, ends.
    private func open(_ id: String, grid: TerminalGrid, take: Bool) {
        guard let host else { return }
        closeTerminal(id)
        if !features.contains(.interrupted), host.phoneLink(for: id) == nil {
            send(PhoneMessage.ended(id: id, message: Self.computerAway).encoded())
            return
        }
        // A stopped task that runs again was resumed on the Mac, which is the device in use.
        let stopped = host.phoneTasks().first { $0.id == id }?.running == false
        wanted[id] = (grid, take && !stopped)
        if host.phoneTaskIsActive(id) { use(id, grid: grid, take: take) }
        let resize = resizes[id]
        terminals[id] = Task { [weak self, send] in
            // The size first, so the agent's redraw for it follows the history.
            await resize?.value
            var after: Int64 = 0
            // `refused`: the ones that weren't only slow.
            var failures = 0, refused = 0, toldInterrupted = false
            while !Task.isCancelled {
                let active = self?.host?.phoneTaskIsActive(id) ?? false
                let asked = ContinuousClock.now
                // Asked for each time: a computer that came back has a new one.
                let link = self?.host?.phoneLink(for: id)
                let page: PhoneOutputPage
                do {
                    guard let link else { throw RuntimeFailure(Self.computerAway) }
                    page = try await link.output(after: after, wait: active)
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError), let host = self?.host else { return }
                    failures += 1
                    if !RuntimeClient.isAwaitingReply(error) { refused += 1 }
                    // One late answer says nothing yet.
                    if refused > 0 || failures > 1 {
                        let listed = host.phoneTasks().contains { $0.id == id }
                        let understands = self?.features.contains(.interrupted) == true
                        if failures > 2 && !listed || refused > 2 && !active && link != nil
                            || !understands && refused >= Self.failuresForOlderPhones {
                            send(PhoneMessage.ended(id: id, message: listed ? Self.words(error) : Self.taskGone).encoded())
                            self?.terminalFinished(id)
                            return
                        }
                        if !toldInterrupted, understands {
                            toldInterrupted = true
                            send(PhoneMessage.interrupted(id: id, message: Self.words(error)).encoded())
                        }
                    }
                    try? await Task.sleep(for: Self.readAgain[min(failures, Self.readAgain.count) - 1])
                    continue
                }
                guard !Task.isCancelled, let self else { return }
                if active, failures > 0 || self.grids[id] == nil { self.applySize(id) }
                failures = 0; refused = 0
                if toldInterrupted {
                    toldInterrupted = false
                    send(PhoneMessage.interrupted(id: id, message: nil).encoded())
                }
                if page.truncated { after = max(after, (page.firstAvailable ?? after + 1) - 1) }
                var bytes = Data()
                for chunk in page.chunks where chunk.seq > after {
                    bytes.append(chunk.bytes); after = chunk.seq
                    if bytes.count >= PhoneProtocol.maxOutputBytes {
                        send(PhoneMessage.output(id: id, data: bytes).encoded()); bytes = Data()
                    }
                }
                if !bytes.isEmpty { send(PhoneMessage.output(id: id, data: bytes).encoded()) }
                // Asked again: it may have been resumed during the look.
                if !active && !page.more && self.host?.phoneTaskIsActive(id) != true {
                    send(PhoneMessage.ended(id: id, message: nil).encoded())
                    self.terminalFinished(id)
                    return
                }
                if !page.more && page.chunks.isEmpty && asked.duration(to: .now) < .seconds(1) {
                    try? await Task.sleep(for: Self.emptyPollPause)
                }
            }
        }
    }

    private func terminalFinished(_ id: String) {
        guard terminals.removeValue(forKey: id) != nil else { return }
        leaveSize(id)
    }

    private func closeTerminal(_ id: String) {
        guard let task = terminals.removeValue(forKey: id) else { return }
        task.cancel()
        leaveSize(id)
    }

    private func input(_ id: String, _ data: Data, _ n: Int?) {
        guard !data.isEmpty else { return }
        guard terminals[id] != nil, let link = host?.phoneLink(for: id) else {
            if n != nil { typed(id, n, terminals[id] == nil ? "The task isn’t running." : Self.computerAway) }
            return
        }
        // Typing on this phone makes it the device in use.
        if let grid = grids[id], host?.phoneSize(id)?.connection != connectionID, !TerminalInput.isReport(data) { use(id, grid: grid) }
        if let last = waitingInput.last, last.id == id, TerminalInput.isScrolling(data), TerminalInput.isScrolling(last.bytes),
           last.bytes.count + data.count <= PhoneProtocol.maxInputBytes {
            waitingInput[waitingInput.count - 1].bytes.append(data)
            waitingInput[waitingInput.count - 1].n = n
        } else {
            waitingInput.append((id, link, data, n))
        }
        if inputTask == nil { inputTask = Task { [weak self] in await self?.sendWaitingInput() } }
    }

    /// PH18: tells the phone its typing reached the agent, or why not. A phone that sent
    /// no number hears only of a failure, in the words it knows.
    private func typed(_ id: String, _ n: Int?, _ problem: String? = nil, unsure: Bool = false) {
        guard !stopped else { return }
        if let n { send(PhoneMessage.typed(id: id, n: n, problem: problem, unsure: unsure).encoded()) }
        else if let problem { send(PhoneMessage.error(message: "\(PhoneProtocol.typingFailed): \(problem)").encoded()) }
    }

    private func sendWaitingInput() async {
        while !stopped, !waitingInput.isEmpty {
            let next = waitingInput.removeFirst()
            var offset = 0, problem: String?, unsure = false
            while offset < next.bytes.count {
                let end = min(next.bytes.count, offset + PhoneProtocol.maxInputBytes)
                do { try await next.link.input(next.bytes.subdata(in: offset..<end)) }
                catch is CancellationError { inputTask = nil; return }
                // A busy runtime answers late, and applies it in order.
                catch where RuntimeClient.isAwaitingReply(error) {}
                catch {
                    problem = error.localizedDescription
                    // The runtime's own refusal has a code. Without one, or `replaced` by
                    // another Noon, the connection ended with the bytes on their way.
                    let code = (error as? RuntimeFailure)?.code
                    unsure = code == nil || code == "replaced"
                    break
                }
                offset = end
            }
            typed(next.id, next.n, problem, unsure: unsure)
        }
        inputTask = nil
    }
}
