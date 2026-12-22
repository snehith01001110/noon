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
    /// The Mac's relays, when this phone dials others (PH23); and those it says it has now.
    func phoneRelaysToTell(phoneID: String) -> PhoneRelays?
    func phoneHeardRelays(phoneID: String, _ relays: PhoneRelays)
    /// PN1: the notifications the phone wants from now on.
    func phoneWantsPush(phoneID: String, _ registration: PhonePushRegistration)
    /// PH15: the phone on `connection` opened the task or uses it, at its own size
    /// (`TerminalSizeBook.phoneUses`). The app then calls `sizeChanged` on every relay.
    func phoneUsesSize(_ sessionID: String, phoneID: String, connection: Int, grid: TerminalGrid, take: Bool)
    /// The phone left the task. `lost`: its link dropped, so it's likely back in moments
    /// (`PhoneRelay.sizeKept`): giving the size back meanwhile would have the agent redraw
    /// everything twice (PH19).
    func phoneLeavesSize(_ sessionID: String, connection: Int, lost: Bool)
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
    /// PH19: returns once the connection has little left to write.
    private let drained: @Sendable () async -> Void
    /// Output on its way to a phone that confirms it (`flow`), and who waits for room.
    private var window = PhoneOutputWindow()
    private var roomWaiters: [CheckedContinuation<Void, Never>] = []
    /// Since when a terminal has printed more than was sent; how far behind it may be until
    /// when, because something was typed; when the agent was last asked to redraw.
    private var behindSince: [String: ContinuousClock.Instant] = [:]
    private var hurried: [String: (until: ContinuousClock.Instant, limit: Duration)] = [:]
    /// PH19: a terminal whose agent is to draw its screen again after output was skipped.
    private struct Redraw {
        /// Since when it's needed; nil while it isn't.
        var needed: ContinuousClock.Instant?
        var last: ContinuousClock.Instant?
        /// The last one was asked while the phone kept up, so what it falls behind with
        /// next may well be the agent's answer; and some of that was skipped.
        var answering = false, cut = false
        /// How many answers in a row were cut.
        var cuts = 0
        /// The phone's screen may be wrong until the agent draws again.
        var isOwed: Bool { needed != nil || cut }
    }
    private var redraws: [String: Redraw] = [:]
    /// When each terminal last had more than the phone took at once.
    private var strained: [String: ContinuousClock.Instant] = [:]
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

    /// How long a phone whose link dropped keeps its terminal's size.
    public static let sizeKept: Duration = .seconds(30)
    /// Behind this long, the phone is taken to the newest output. Sooner once something is
    /// typed, whose echo belongs to now: after `typedBehind`, so one long answer to a key
    /// comes whole; at once where the output is known to outrun the phone (it was over
    /// `outruns` behind at a key, lately).
    static var farBehind: Duration = .seconds(20)  // shorter in tests
    static let typedBehind: Duration = .seconds(3)
    static let outruns: Duration = .seconds(1)
    static let atOnce: Duration = .milliseconds(250)
    static var redrawAgain: Duration = .seconds(30)  // shorter in tests
    /// The agent is asked once the phone has kept up for `calm` (a spinner is no strain),
    /// or after `redrawWait` of more than it takes.
    static let calm: Duration = .seconds(1)
    static let redrawWait: Duration = .seconds(3)
    /// An agent has begun its answer to a redraw by then.
    static var answered: Duration = .seconds(3)  // shorter in tests
    /// So many answers cut in a row: the agent prints more than the phone takes each time.
    static let mostCuts = 3
    /// The longest a catch-up reads on.
    static var catchUpFor: Duration = .seconds(1)  // shorter in tests

    public init(connectionID: Int, phoneID: String, host: any PhoneRelayHost, send: @escaping @Sendable (Data) -> Void,
                close: @escaping @Sendable () -> Void, drained: @escaping @Sendable () async -> Void = {}) {
        self.connectionID = connectionID; self.phoneID = phoneID; self.host = host; self.send = send; self.close = close
        self.drained = drained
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
            if let relays = host.phoneRelaysToTell(phoneID: phoneID) { tellRelays(relays) }
            refreshTasks()
            return
        }
        switch message {
        case let .open(id, cols, rows, take, after):
            open(id, grid: TerminalGrid(columns: cols, rows: rows), take: take, after: features.contains(.flow) ? after : nil)
        case let .got(n):
            window.got(n)
            if window.hasRoom { wakeRoomWaiters() }
        case let .input(id, data, n): input(id, data, n)
        case let .resize(id, cols, rows):
            // The phone's screen changed size, or its user asked for the terminal's size.
            guard terminals[id] != nil else { return }
            wanted[id] = (TerminalGrid(columns: cols, rows: rows), true)
            if grids[id] != nil { use(id, grid: TerminalGrid(columns: cols, rows: rows)) }
        case let .close(id): closeTerminal(id)
        case .ping: ping()
        case let .relayHeard(relays):
            host.phoneHeardRelays(phoneID: phoneID, relays)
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

    /// PH8, PH23: the Mac's relays, which the phone dials from now on.
    public func tellRelays(_ relays: PhoneRelays) { if greeted && !stopped { send(PhoneMessage.relay(relays).encoded()) } }

    /// PH12: the Mac is going away. `.quit` then ends the connection (the gateway still
    /// delivers these last words); `.sleep` leaves it to drop when the Mac sleeps.
    public func bye(_ reason: PhoneByeReason) {
        guard greeted, !stopped else { return }
        send(PhoneMessage.bye(reason: reason).encoded())
        if reason == .quit { stop(); close() }
    }

    /// The Mac woke and this connection survived it: the `bye(.sleep)` before is void.
    public func back() { if greeted && !stopped { send(PhoneMessage.back.encoded()) } }

    /// The connection closed: stop relaying and give back every held size (`lost`: once
    /// the phone had time to come back).
    public func stop(lost: Bool = false) {
        guard !stopped else { return }
        stopped = true
        // A phone from before PH19 leaves without a word: it's gone, not lost.
        for id in terminals.keys { closeTerminal(id, lost: lost && features.contains(.flow)) }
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
    public func refuse(_ message: String, _ why: PhoneRefusal? = nil) { refuse(message, why, lost: false) }

    /// The phone is back on a newer connection, which this one makes room for.
    public func replaced() { refuse("This phone connected again.", nil, lost: true) }

    private func refuse(_ message: String, _ why: PhoneRefusal?, lost: Bool) {
        // Refused once is enough: the connection may take up to 2 s to close.
        guard !stopped else { return }
        send(PhoneMessage.error(message: message, code: why?.rawValue).encoded())
        stop(lost: lost)
        close()
    }

    // MARK: The terminal's size (PH15)

    private func use(_ id: String, grid: TerminalGrid, take: Bool = true) {
        grids[id] = grid
        host?.phoneUsesSize(id, phoneID: phoneID, connection: connectionID, grid: grid, take: take)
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

    private func leaveSize(_ id: String, lost: Bool = false) {
        toldSizes[id] = nil; resizes[id] = nil; wanted[id] = nil
        if grids.removeValue(forKey: id) != nil { host?.phoneLeavesSize(id, connection: connectionID, lost: lost) }
    }

    /// PH19: output was skipped, so what the agent drew may not all be on the phone.
    private func outputSkipped(_ id: String) {
        var redraw = redraws[id] ?? Redraw()
        if redraw.answering { redraw.cut = true } else { redraw.needed = redraw.needed ?? .now }
        redraws[id] = redraw
    }

    /// Once the answer to a redraw is through: when some of it was skipped, the agent is
    /// asked again, as that may have been other output that changed only a part of the
    /// screen. But an agent that prints its whole conversation each time would put a slow
    /// phone behind for ever: after a few in a row, its answer's end, the newest screen, is
    /// enough.
    private func answerIsThrough(_ redraw: inout Redraw) {
        redraw.answering = false
        redraw.cuts = redraw.cut ? redraw.cuts + 1 : 0
        if redraw.cut, redraw.cuts < Self.mostCuts { redraw.needed = redraw.needed ?? .now }
        if redraw.cuts == Self.mostCuts { redraw.cuts = 0 }
        redraw.cut = false
    }

    /// A row less and back has the agent draw everything again. Seldom, but in the end
    /// always, while the terminal has this phone's size.
    private func redrawIfDue(_ id: String) {
        guard var redraw = redraws[id] else { return }
        let keepsUp = strained[id].map { $0.duration(to: .now) > Self.calm } ?? true
        let since = redraw.last?.duration(to: .now) ?? .seconds(3600)
        // Behind for longer than that, it isn't one answer.
        if redraw.answering, keepsUp && since > Self.answered || since > Self.redrawAgain {
            answerIsThrough(&redraw)
            redraws[id] = redraw
        }
        guard let needed = redraw.needed, keepsUp || needed.duration(to: .now) > Self.redrawWait,
              since > Self.redrawAgain, let told = toldSizes[id], told.yours, told.grid.rows > 1, let link = host?.phoneLink(for: id) else { return }
        redraws[id] = Redraw(needed: nil, last: .now, answering: keepsUp, cuts: keepsUp ? redraw.cuts : 0)
        let previous = resizes[id], grid = told.grid
        resizes[id] = Task { [weak self] in
            await previous?.value
            for rows in [grid.rows - 1, grid.rows] {
                guard let self, !self.stopped, let told = self.toldSizes[id], told.yours, told.grid == grid else { return }
                try? await link.resize(columns: grid.columns, rows: rows)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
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
    private func open(_ id: String, grid: TerminalGrid, take: Bool, after: PhoneOutputPosition?) {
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
        behindSince[id] = nil
        hurried[id] = nil
        strained[id] = nil
        redraws[id] = after?.redraw == true ? Redraw(needed: .now) : nil
        terminals[id] = Task { [weak self] in
            // The size first, so the agent's redraw for it follows the history.
            await resize?.value
            await self?.relayTerminal(id, after: after)
        }
    }

    private func relayTerminal(_ id: String, after start: PhoneOutputPosition?) async {
        let flow = features.contains(.flow)
        var position = PhoneOutputPosition(seq: start?.seq ?? 0, plus: start?.plus ?? 0)
        var opened = false
        // `refused`: the failures that weren't only slow.
        var failures = 0, refused = 0, toldInterrupted = false
        while !Task.isCancelled {
            let active = host?.phoneTaskIsActive(id) ?? false
            let asked = ContinuousClock.now
            // Asked for each time: a computer that came back has a new one.
            let link = host?.phoneLink(for: id)
            var page: PhoneOutputPage
            var skipped: PhoneOutput.CatchUp?
            // A look's own time isn't the phone's doing: a slow computer cuts nothing.
            let level = window.hasRoom
            do {
                guard let link else { throw RuntimeFailure(Self.computerAway) }
                // The first look answers at once, so the phone knows its terminal is live.
                page = try await link.output(after: position.seq, wait: active && opened)
                if level, let since = behindSince[id] { behindSince[id] = since + asked.duration(to: .now) }
                let tooMuch = behindLimit(id) == Self.atOnce && page.chunks.reduce(0) { $0 + $1.bytes.count } > window.limit / 4
                if flow, opened, page.truncated || tooMuch || isFarBehind(id) { (page, skipped) = try await catchUp(link, from: position) }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let host else { return }
                failures += 1
                behindSince[id] = nil  // nothing to read isn't the phone's doing either
                if !RuntimeClient.isAwaitingReply(error) { refused += 1 }
                // One late answer says nothing yet.
                if refused > 0 || failures > 1 {
                    let listed = host.phoneTasks().contains { $0.id == id }
                    let understands = features.contains(.interrupted)
                    if failures > 2 && !listed || refused > 2 && !active && link != nil
                        || !understands && refused >= Self.failuresForOlderPhones {
                        send(PhoneMessage.ended(id: id, message: listed ? Self.words(error) : Self.taskGone).encoded())
                        terminalFinished(id)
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
            guard !Task.isCancelled else { return }
            if active, failures > 0 || grids[id] == nil { applySize(id) }
            failures = 0; refused = 0
            if toldInterrupted {
                toldInterrupted = false
                send(PhoneMessage.interrupted(id: id, message: nil).encoded())
            }
            // What the phone asked to go on from is gone: from the start of what's left.
            var fresh = false, startedAgain = false
            if page.truncated, skipped == nil {
                fresh = !opened && start != nil
                startedAgain = fresh
                position = .init(seq: max(position.seq, (page.firstAvailable ?? position.seq + 1) - 1))
            }
            var pieces = PhoneOutput.pieces(page.chunks, after: position, first: flow ? window.next : nil,
                                            size: flow ? window.piece : PhoneProtocol.pieceBytes)
            if let skipped {
                let last = page.chunks.last.map { PhoneOutputPosition(seq: $0.seq) } ?? position
                pieces = [(skipped.start, skipped.end.isEmpty ? last : position), (skipped.end, last)].filter { !$0.0.isEmpty }
            }
            // Even nothing new is said once: the terminal is live.
            if flow, !opened, pieces.isEmpty { pieces = [(Data(), position)] }
            opened = true
            if behindSince[id] == nil, !pieces.isEmpty { behindSince[id] = .now }
            var broken = false
            // Told with each place from the skipped part on, until the agent was asked.
            let owed = startedAgain || skipped?.skipped == true || redraws[id]?.isOwed == true
            if page.more || skipped != nil { strained[id] = .now }
            for (index, (bytes, end)) in pieces.enumerated() {
                if flow, !window.hasRoom { strained[id] = .now }
                guard await room(flow) else { return }
                // It took too long: leave the rest, and go to the newest.
                if skipped == nil, flow, isFarBehind(id) { broken = true; break }
                let encoded = bytes.count * 4 / 3
                send(PhoneMessage.output(id: id, data: bytes, n: flow ? window.send(encoded) : nil, end: flow ? .init(seq: end.seq, plus: end.plus, redraw: owed) : nil,
                                         fresh: fresh, more: page.more || index + 1 < pieces.count).encoded())
                fresh = false
                position = end
            }
            if broken { continue }
            if !page.more { behindSince[id] = nil }
            if startedAgain || skipped?.skipped == true { outputSkipped(id) }
            redrawIfDue(id)
            // Asked again: it may have been resumed during the look.
            if !active && !page.more && host?.phoneTaskIsActive(id) != true {
                send(PhoneMessage.ended(id: id, message: nil).encoded())
                terminalFinished(id)
                return
            }
            if !page.more && page.chunks.isEmpty && asked.duration(to: .now) < .seconds(1) {
                try? await Task.sleep(for: Self.emptyPollPause)
            }
        }
    }

    private func behind(_ id: String) -> Duration { behindSince[id]?.duration(to: .now) ?? .zero }
    private func behindLimit(_ id: String) -> Duration {
        // An answer to a redraw came too long before: no 20 s for the next.
        let most = redraws[id].map { $0.answering && $0.cuts > 0 } == true ? min(Self.typedBehind, Self.farBehind) : Self.farBehind
        guard let hurry = hurried[id], hurry.until > .now else { return most }
        return min(hurry.limit, most)
    }
    private func isFarBehind(_ id: String) -> Bool { behind(id) > behindLimit(id) }

    private func hurry(_ id: String) {
        let lately = hurried[id].map { $0.limit == Self.atOnce && $0.until.duration(to: .now) < .seconds(10) } ?? false
        hurried[id] = lately || behind(id) > Self.outruns ? (.now + .seconds(2), Self.atOnce) : (.now + Self.farBehind, Self.typedBehind)
    }

    /// Reads on to the newest output and keeps its end: a quarter of a second of this
    /// link, at least a screenful. An agent that prints as fast as it's read, on a busy or
    /// a far computer, has no newest: the phone gets the last of what a second reads.
    private func catchUp(_ link: any PhoneTerminalLink, from start: PhoneOutputPosition) async throws -> (PhoneOutputPage, PhoneOutput.CatchUp) {
        var position = start
        var skipping = PhoneOutput.CatchUp(keep: max(8 << 10, window.limit / 4))
        // The runtime keeps 1 MiB, a page holds 256 chunks: tiny ones take many pages, and
        // the next look goes on from here.
        let began = ContinuousClock.now
        while true {
            let page = try await link.output(after: position.seq, wait: false)
            if page.truncated {
                skipping.lost()
                position = .init(seq: max(position.seq, (page.firstAvailable ?? position.seq + 1) - 1))
            }
            for chunk in page.chunks where chunk.seq > position.seq {
                skipping.add(chunk.bytes.dropFirst(position.plus))
                position = .init(seq: chunk.seq)
            }
            if !page.more || began.duration(to: .now) > Self.catchUpFor {
                let last = PhoneOutputPage.Chunk(seq: position.seq, bytes: Data())
                return (PhoneOutputPage(chunks: [last], firstAvailable: page.firstAvailable, truncated: false, more: page.more), skipping)
            }
        }
    }

    /// Waits until more output may be sent; false once the terminal is closed.
    private func room(_ flow: Bool) async -> Bool {
        await drained()
        while flow, !window.hasRoom, !Task.isCancelled, !stopped {
            await withCheckedContinuation { roomWaiters.append($0) }
        }
        return !Task.isCancelled && !stopped
    }

    private func wakeRoomWaiters() {
        let waiters = roomWaiters
        roomWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func terminalFinished(_ id: String) {
        guard terminals.removeValue(forKey: id) != nil else { return }
        leaveSize(id)
    }

    private func closeTerminal(_ id: String, lost: Bool = false) {
        guard let task = terminals.removeValue(forKey: id) else { return }
        task.cancel()
        wakeRoomWaiters()
        leaveSize(id, lost: lost)
    }

    private func input(_ id: String, _ data: Data, _ n: Int?) {
        guard !data.isEmpty else { return }
        guard terminals[id] != nil, let link = host?.phoneLink(for: id) else {
            if n != nil { typed(id, n, terminals[id] == nil ? "The task isn’t running." : Self.computerAway) }
            return
        }
        // Typing on this phone makes it the device in use.
        if let grid = grids[id], host?.phoneSize(id)?.connection != connectionID, !TerminalInput.isReport(data) { use(id, grid: grid) }
        if !TerminalInput.isScrolling(data), !TerminalInput.isReport(data) { hurry(id) }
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
