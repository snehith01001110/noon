import Foundation

// PH2: one phone connection's side on the Mac. It lists the tasks the Agents list
// shows, relays the terminal the phone opens (`session.output` pages out,
// `session.input` and `session.resize` in), and holds that terminal's PTY at the phone's
// size while it is open, as tmux's newest client does.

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
    func phoneHoldSize(_ sessionID: String)
    func phoneReleaseSize(_ sessionID: String)
}

@MainActor public final class PhoneRelay {
    public let connectionID: Int
    /// The phone whose socket this connection came in on.
    public let phoneID: String
    private weak var host: (any PhoneRelayHost)?
    private let send: @Sendable (Data) -> Void
    private let close: @Sendable () -> Void
    private var greeted = false
    private var lastTasks: [PhoneTask]?
    private var terminals: [String: Task<Void, Never>] = [:]
    private var inputTail: Task<Void, Never>?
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
            guard case let .hello(version, device) = message else { return }
            guard host.phoneIsPaired(phoneID) else {
                refuse("This phone isn't paired with Noon on this Mac. Pair it again in Noon’s Settings.")
                return
            }
            guard version == PhoneProtocol.version else {
                refuse(version > PhoneProtocol.version ? "Update Noon on this Mac to use this phone app."
                                                       : "Update Noon on your iPhone to use it with this Mac.")
                return
            }
            greeted = true
            host.phoneDidConnect(phoneID: phoneID, device: String(device.prefix(64)), connectionID: connectionID)
            send(PhoneMessage.welcome(version: PhoneProtocol.version, mac: host.phoneMacName).encoded())
            refreshTasks()
            return
        }
        switch message {
        case let .open(id, cols, rows): open(id, columns: cols, rows: rows)
        case let .input(id, data): input(id, data)
        case let .resize(id, cols, rows):
            guard terminals[id] != nil, let link = host.phoneLink(for: id) else { return }
            let size = Self.clamp(cols, rows)
            Task { try? await link.resize(columns: size.columns, rows: size.rows) }
        case let .close(id): closeTerminal(id)
        case let .relayHeard(url):
            host.phoneHeardRelay(phoneID: phoneID, url: url)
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
        inputTail?.cancel()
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

    /// Ends this connection with a message the phone shows.
    public func refuse(_ message: String) {
        // Refused once is enough: the connection may take up to 2 s to close.
        guard !stopped else { return }
        send(PhoneMessage.error(message: message).encoded())
        stop()
        close()
    }

    static func clamp(_ columns: Int, _ rows: Int) -> (columns: Int, rows: Int) {
        (min(500, max(1, columns)), min(500, max(1, rows)))
    }

    private func open(_ id: String, columns: Int, rows: Int) {
        guard let host else { return }
        closeTerminal(id)
        guard let link = host.phoneLink(for: id) else {
            send(PhoneMessage.ended(id: id, message: "Noon can’t reach this task’s computer right now.").encoded())
            return
        }
        let size = Self.clamp(columns, rows)
        let active = host.phoneTaskIsActive(id)
        if active { host.phoneHoldSize(id) }
        terminals[id] = Task { [weak self, send] in
            // The size first, so the agent's redraw for it follows the history.
            if active { try? await link.resize(columns: size.columns, rows: size.rows) }
            var after: Int64 = 0
            while !Task.isCancelled {
                let requestedAfterEnd = !(self?.host?.phoneTaskIsActive(id) ?? false)
                let asked = ContinuousClock.now
                let page: PhoneOutputPage
                do { page = try await link.output(after: after, wait: !requestedAfterEnd) }
                catch is CancellationError { return }
                catch where RuntimeClient.isAwaitingReply(error) {
                    try? await Task.sleep(for: .seconds(1)); continue
                }
                catch {
                    guard !Task.isCancelled else { return }
                    send(PhoneMessage.ended(id: id, message: error.localizedDescription).encoded())
                    self?.terminalFinished(id)
                    return
                }
                guard !Task.isCancelled else { return }
                if page.truncated { after = max(after, (page.firstAvailable ?? after + 1) - 1) }
                var bytes = Data()
                for chunk in page.chunks where chunk.seq > after {
                    bytes.append(chunk.bytes); after = chunk.seq
                    if bytes.count >= PhoneProtocol.maxOutputBytes {
                        send(PhoneMessage.output(id: id, data: bytes).encoded()); bytes = Data()
                    }
                }
                if !bytes.isEmpty { send(PhoneMessage.output(id: id, data: bytes).encoded()) }
                if requestedAfterEnd && !page.more {
                    send(PhoneMessage.ended(id: id, message: nil).encoded())
                    self?.terminalFinished(id)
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
        host?.phoneReleaseSize(id)
    }

    private func closeTerminal(_ id: String) {
        guard let task = terminals.removeValue(forKey: id) else { return }
        task.cancel()
        host?.phoneReleaseSize(id)
    }

    private func input(_ id: String, _ data: Data) {
        guard terminals[id] != nil, !data.isEmpty, let link = host?.phoneLink(for: id) else { return }
        let previous = inputTail
        inputTail = Task { [send] in
            await previous?.value
            var offset = 0
            while offset < data.count {
                let end = min(data.count, offset + PhoneProtocol.maxInputBytes)
                do { try await link.input(data.subdata(in: offset..<end)) }
                catch is CancellationError { return }
                catch {
                    send(PhoneMessage.error(message: "Your typing didn’t reach the agent: \(error.localizedDescription)").encoded())
                    return
                }
                offset = end
            }
        }
    }
}
