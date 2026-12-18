import Foundation

// PH7: runs `noon-phone-gateway` (noon-phone/link/src/gateway.rs,
// docs/PHONE_ANYWHERE_SPRINT.md) and talks to it in JSON lines. The gateway takes
// the phones' connections over iroh and joins each to its phone's socket, which
// `PhoneSocketServer` serves. It exits when its standard input closes, so it never
// outlives Noon. One that dies unasked is started again with backoff, and is told
// again which phones it lets in and which pairings are open.

public final class PhoneGateway: @unchecked Sendable {
    public struct Ready: Equatable, Sendable {
        /// The Mac's endpoint ID: what the QR code names.
        public let id: String
        /// The one relay it keeps a connection to, as the phone must dial it.
        public let relay: String?
        public let addrs: [String]
        /// Whether it reached its relay (if false, only direct paths work).
        public let online: Bool
    }

    public enum Event: Equatable, Sendable {
        case ready(Ready)
        /// The phone that presented an open pairing's secret, by its endpoint ID.
        case paired(phone: String, endpoint: String)
        case error(String)
        /// It exited; `restarting` says whether it will be started again.
        case exited(status: Int32, restarting: Bool)
    }

    public let executable: URL
    public let dataDirectory: URL
    public let relay: String?
    /// Tests only: the local relay's certificate, the only root trusted for it.
    public let relayRoot: URL?
    /// Called on the gateway's own queue.
    public var onEvent: @Sendable (Event) -> Void = { _ in }

    private let queue = DispatchQueue(label: "dev.thenoonlight.atlas.phone-gateway")
    private var process: Process?
    private var input: FileHandle?
    private var pending = Data()
    private var wanted = false
    private var failures = 0
    private var startedAt = Date.distantPast
    private var restart: DispatchWorkItem?
    private var allowed: [String: String] = [:]
    private var pairings: [String: (secret: Data, expires: Date)] = [:]

    /// Backoff after an unasked exit: 1, 2, 4, 8, 15, then 30 s. A gateway that ran
    /// a minute starts the count again.
    static func backoff(afterFailures failures: Int) -> TimeInterval {
        [1, 2, 4, 8, 15, 30][min(max(failures - 1, 0), 5)]
    }

    public init(executable: URL, dataDirectory: URL, relay: String?, relayRoot: URL? = nil) {
        self.executable = executable; self.dataDirectory = dataDirectory; self.relay = relay; self.relayRoot = relayRoot
    }

    public var isRunning: Bool { queue.sync { process?.isRunning ?? false } }

    public func start() {
        queue.async { [self] in
            guard !wanted else { return }
            wanted = true; failures = 0
            launch()
        }
    }

    /// Closes its input, so it closes its connections and exits; ended outright if
    /// it hasn't within 3 s.
    public func stop() {
        queue.async { [self] in
            wanted = false
            restart?.cancel(); restart = nil
            guard let process else { return }
            try? input?.close(); input = nil
            queue.asyncAfter(deadline: .now() + 3) { if process.isRunning { process.terminate() } }
        }
    }

    /// The phones let in, endpoint ID → phone ID. Replaces the list; a phone left
    /// out loses its connections.
    public func setAllowed(_ phones: [String: String]) {
        queue.async { [self] in
            allowed = phones
            send(["type": "allow", "phones": phones])
        }
    }

    public func addPairing(phone: String, secret: Data, lifetime: TimeInterval) {
        queue.async { [self] in
            pairings[phone] = (secret, Date().addingTimeInterval(lifetime))
            sendPairing(phone)
        }
    }

    public func cancelPairing(phone: String) {
        queue.async { [self] in
            pairings[phone] = nil
            send(["type": "cancel_pairing", "phone": phone])
        }
    }

    // MARK: The process

    private func launch() {
        let process = Process()
        process.executableURL = executable
        var arguments = ["--data", dataDirectory.path]
        if let relay { arguments += ["--relay", relay] }
        if let relayRoot { arguments += ["--relay-root", relayRoot.path] }
        process.arguments = arguments
        let stdin = Pipe(), stdout = Pipe()
        // A dead gateway must surface as EPIPE, never as SIGPIPE ending the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = stdin
        process.standardOutput = stdout
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { self?.received(data) }
        }
        process.terminationHandler = { [weak self] ended in
            stdout.fileHandleForReading.readabilityHandler = nil
            self?.queue.async { self?.exited(ended) }
        }
        do {
            try process.run()
        } catch {
            onEvent(.error("Couldn’t start Noon’s phone gateway: \(error.localizedDescription)"))
            scheduleRestart()
            return
        }
        self.process = process
        input = stdin.fileHandleForWriting
        pending = Data()
        startedAt = Date()
        // A restarted gateway knows nothing: tell it again.
        if !allowed.isEmpty { send(["type": "allow", "phones": allowed]) }
        for phone in pairings.keys { sendPairing(phone) }
    }

    private func exited(_ ended: Process) {
        guard ended === process else { return }
        process = nil
        try? input?.close(); input = nil
        let restarting = wanted
        onEvent(.exited(status: ended.terminationStatus, restarting: restarting))
        if restarting { scheduleRestart() }
    }

    private func scheduleRestart() {
        if Date().timeIntervalSince(startedAt) > 60 { failures = 0 }
        failures += 1
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.wanted, self.process == nil else { return }
            self.launch()
        }
        restart = item
        queue.asyncAfter(deadline: .now() + Self.backoff(afterFailures: failures), execute: item)
    }

    private func sendPairing(_ phone: String) {
        guard let pairing = pairings[phone] else { return }
        let left = pairing.expires.timeIntervalSinceNow
        guard left > 0 else { pairings[phone] = nil; return }
        send(["type": "pairing", "phone": phone, "secret": pairing.secret.base64EncodedString(),
              "expires_ms": Int(left * 1000)])
    }

    private func send(_ command: [String: Any]) {
        guard let input, var line = try? JSONSerialization.data(withJSONObject: command, options: [.sortedKeys]) else { return }
        line.append(0x0a)
        // A gateway that just died: its exit restarts it, and the restart replays.
        try? input.write(contentsOf: line)
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0a) {
            let line = pending[pending.startIndex..<newline]
            pending = Data(pending[pending.index(after: newline)...])
            if let event = Self.event(from: Data(line)) { onEvent(event) }
        }
        // A gateway that writes a line longer than this is broken; drop it.
        if pending.count > 1 << 20 { pending = Data() }
    }

    static func event(from line: Data) -> Event? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "ready":
            guard let id = object["id"] as? String else { return nil }
            return .ready(Ready(id: id, relay: object["relay"] as? String, addrs: object["addrs"] as? [String] ?? [],
                                online: object["online"] as? Bool ?? false))
        case "paired":
            guard let phone = object["phone"] as? String, let endpoint = object["endpoint"] as? String else { return nil }
            return .paired(phone: phone, endpoint: endpoint)
        case "error":
            return .error(object["message"] as? String ?? "")
        default:
            return nil
        }
    }
}
