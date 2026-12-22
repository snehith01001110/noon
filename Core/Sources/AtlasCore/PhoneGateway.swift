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
        /// Its main relay, as the phone must dial it.
        public let relay: String?
        public let addrs: [String]
        /// Whether it's connected to any relay (if false, only direct paths work).
        public let online: Bool
        /// Whether it's connected to each (PH23), by address without the token.
        public var relays: [String: Bool] = [:]
    }

    public enum Event: Equatable, Sendable {
        case ready(Ready)
        /// The phone that presented an open pairing's secret, by its endpoint ID.
        case paired(phone: String, endpoint: String)
        case error(String)
        /// PH21: its answer to `ask()`.
        case alive
        /// It exited; `restarting` says whether it will be started again. One ended by
        /// Noon exits with 0, however it went.
        case exited(status: Int32, restarting: Bool)
    }

    public let executable: URL
    public let dataDirectory: URL
    /// Tests only: the local relay's certificate, the only root trusted for it.
    public let relayRoot: URL?
    /// Called on the gateway's own queue: don't call `isRunning` from it.
    public var onEvent: @Sendable (Event) -> Void = { _ in }

    private let queue = DispatchQueue(label: "dev.thenoonlight.atlas.phone-gateway")
    private var process: Process?
    private var input: FileHandle?
    private var wanted = false
    /// The relays it keeps, the main one first.
    private var relays: [String] = []
    /// stop() was asked and the process hasn't exited yet: a start() waits for it,
    /// so two gateways never hold the Mac's key at once.
    private var stopping = false
    private var failures = 0
    private var startedAt = Date.distantPast
    private var retry: DispatchWorkItem?
    /// Nil until the app has said: the gateway then turns nobody away for good (PH18).
    private var allowed: [String: String]?
    /// Open pairings. A pairing is forgotten when it's used (`paired`), cancelled
    /// or expired, so a restarted gateway is never told a spent secret again.
    private var pairings: [String: (secret: Data, expires: UInt64)] = [:]

    /// Backoff after an unasked exit or a failed start: 1, 2, 4, 8, 15, then 30 s.
    /// A gateway that ran a minute starts the count again.
    static func backoff(afterFailures failures: Int) -> TimeInterval {
        [1, 2, 4, 8, 15, 30][min(max(failures - 1, 0), 5)]
    }

    /// Nanoseconds on a clock that keeps counting while the Mac sleeps, so a
    /// pairing's life is real time.
    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC) }

    public init(executable: URL, dataDirectory: URL, relayRoot: URL? = nil) {
        self.executable = executable; self.dataDirectory = dataDirectory; self.relayRoot = relayRoot
    }

    public var isRunning: Bool {
        dispatchPrecondition(condition: .notOnQueue(queue))
        return queue.sync { process?.isRunning ?? false }
    }

    /// Runs it on these relays. One running on others ends first, and one still stopping:
    /// a phone finds the next at the same port (PH21).
    public func start(relays: [String]) {
        queue.async { [self] in
            guard !wanted || relays != self.relays else { return }
            wanted = true; failures = 0
            self.relays = relays
            retry?.cancel(); retry = nil
            if process == nil { launch() } else { end() }
        }
    }

    /// Closes its input, so it closes its connections and exits; ended outright if
    /// it hasn't within 3 s.
    public func stop() {
        queue.async { [self] in
            wanted = false
            retry?.cancel(); retry = nil
            end()
        }
    }

    /// PH21: ends it as `stop()` does and starts it again, told the same phones and
    /// pairings. One waiting to be tried again is left to that.
    public func restart() {
        queue.async { [self] in if wanted { end() } }
    }

    /// PH21: one that works answers with `alive`.
    public func ask() { queue.async { [self] in send(["type": "status"]) } }

    private func end() {
        guard let process, !stopping else { return }
        stopping = true
        try? input?.close(); input = nil
        // SIGKILL: one stuck enough to need this may not heed less, and it has nothing to save.
        queue.asyncAfter(deadline: .now() + 3) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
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
            pairings[phone] = (secret, Self.now() + UInt64(max(lifetime, 0) * 1_000_000_000))
            sendPairing(phone)
        }
    }

    public func cancelPairing(phone: String) {
        queue.async { [self] in
            pairings[phone] = nil
            send(["type": "cancel_pairing", "phone": phone])
        }
    }

    /// PH8, PH23: runs `noon-phone-gateway --pick-relay` and returns the nearest two of
    /// `candidates` that answer (none: n0's public relays, for development and testing), or
    /// the one that did. Throws with the gateway's words when none answered.
    public static func pickRelays(executable: URL, candidates: [String] = [], relayRoot: URL? = nil,
                                  timeout: TimeInterval = 30) async throws -> PhoneRelays {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                var arguments = ["--pick-relay"]
                for candidate in candidates { arguments += ["--relay", candidate] }
                if let relayRoot { arguments += ["--relay-root", relayRoot.path] }
                process.arguments = arguments
                let stdout = Pipe(), stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(throwing: PickFailure("Couldn’t start Noon’s phone gateway: \(error.localizedDescription)"))
                    return
                }
                let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
                let output = stdout.fileHandleForReading.readDataToEndOfFile()
                let errors = stderr.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                deadline.cancel()
                if process.terminationStatus == 0,
                   let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
                   object["type"] as? String == "relays", let urls = object["urls"] as? [String], let main = urls.first {
                    continuation.resume(returning: PhoneRelays(main: main, spare: urls.dropFirst().first))
                    return
                }
                let why = String(data: errors, encoding: .utf8)?.split(separator: "\n").last
                    .map { String($0).replacingOccurrences(of: "noon-phone-gateway: ", with: "") }
                continuation.resume(throwing: PickFailure(why.map { "No relay answered: \($0)." } ?? "No relay answered."))
            }
        }
    }

    public struct PickFailure: LocalizedError {
        public let message: String
        init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: The process

    /// One launch's output, touched only on the gateway's queue.
    private final class Output: @unchecked Sendable {
        var stdout = Data()
        var stderr = Data()
    }

    /// Where the gateway reads its nth relay's token (noon-link's `token_env`).
    static func relayTokenVariable(_ n: Int) -> String { n == 0 ? "NOON_RELAY_TOKEN" : "NOON_RELAY_TOKEN_\(n + 1)" }

    /// `https://<name>/?token=<token>` as the address alone and its token.
    static func splitToken(_ relay: String) -> (address: String, token: String?) {
        guard let range = relay.range(of: "?token=") else { return (relay, nil) }
        return (String(relay[..<range.lowerBound]), String(relay[range.upperBound...]))
    }

    private func launch() {
        startedAt = Date()
        let process = Process()
        process.executableURL = executable
        var arguments = ["--data", dataDirectory.path]
        var environment = ProcessInfo.processInfo.environment
        for n in 0..<PhoneLinkBook.mostRelays { environment[Self.relayTokenVariable(n)] = nil }
        for (n, relay) in relays.enumerated() {
            // PH11's review: a relay's token goes in the environment, which macOS shows
            // only to the gateway's own user; any account can read its arguments.
            let (address, token) = Self.splitToken(relay)
            arguments += ["--relay", address]
            environment[Self.relayTokenVariable(n)] = token
        }
        if let relayRoot { arguments += ["--relay-root", relayRoot.path] }
        process.arguments = arguments
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        // A dead gateway must surface as EPIPE, never as SIGPIPE ending the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        // Noon's ends never reach another child (one started with forkpty would
        // otherwise hold the gateway's input open after Noon is gone).
        for handle in [stdin.fileHandleForWriting, stdout.fileHandleForReading, stderr.fileHandleForReading] {
            _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        }
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let output = Output()
        // At end of file a handler would be called again and again: it stops itself
        // (PH8's review: a gateway exiting after its object was released spun).
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            guard let self else { return }
            self.queue.async { self.received(data, into: output) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.queue.async {
                output.stderr.append(data)
                if output.stderr.count > 8192 { output.stderr = output.stderr.suffix(4096) }
            }
        }
        process.terminationHandler = { [weak self] ended in
            guard let self else {
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                return
            }
            self.queue.async { self.exited(ended, stdout: stdout, stderr: stderr, output: output) }
        }
        do {
            try process.run()
        } catch {
            onEvent(.error("Couldn’t start Noon’s phone gateway: \(error.localizedDescription)"))
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            scheduleRestart()
            return
        }
        self.process = process
        input = stdin.fileHandleForWriting
        // A restarted gateway knows nothing: tell it again.
        if let allowed { send(["type": "allow", "phones": allowed]) }
        for phone in pairings.keys { sendPairing(phone) }
    }

    private func exited(_ ended: Process, stdout: Pipe, stderr: Pipe, output: Output) {
        // What it wrote just before exiting may not have been read yet.
        for (pipe, isError) in [(stdout, false), (stderr, true)] {
            let handle = pipe.fileHandleForReading
            handle.readabilityHandler = nil
            let fd = handle.fileDescriptor
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var buffer = [UInt8](repeating: 0, count: 16384)
            while case let count = read(fd, &buffer, buffer.count), count > 0 {
                if isError { output.stderr.append(contentsOf: buffer[0..<count]) } else {
                    received(Data(buffer[0..<count]), into: output)
                }
            }
        }
        guard ended === process else { return }
        process = nil
        try? input?.close(); input = nil
        let wasStopping = stopping
        stopping = false
        let status = wasStopping ? 0 : ended.terminationStatus
        if status != 0, let why = String(data: output.stderr, encoding: .utf8)?
            .split(separator: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            onEvent(.error(String(why)))
        }
        onEvent(.exited(status: status, restarting: wanted))
        guard wanted else { return }
        // Stopped and started again: start once anything the old gateway wrote that's
        // still queued (a last `paired`) has been handled. Died unasked: back off.
        if wasStopping {
            failures = 0
            queue.async { [weak self] in
                guard let self, self.wanted, self.process == nil else { return }
                self.launch()
            }
        } else { scheduleRestart() }
    }

    private func scheduleRestart() {
        if Date().timeIntervalSince(startedAt) > 60 { failures = 0 }
        failures += 1
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.wanted, self.process == nil else { return }
            self.launch()
        }
        retry = item
        queue.asyncAfter(deadline: .now() + Self.backoff(afterFailures: failures), execute: item)
    }

    private func sendPairing(_ phone: String) {
        guard let pairing = pairings[phone] else { return }
        let now = Self.now()
        guard pairing.expires > now else { pairings[phone] = nil; return }
        send(["type": "pairing", "phone": phone, "secret": pairing.secret.base64EncodedString(),
              "expires_ms": Int((pairing.expires - now) / 1_000_000)])
    }

    private func send(_ command: [String: Any]) {
        guard let input, var line = try? JSONSerialization.data(withJSONObject: command, options: [.sortedKeys]) else { return }
        line.append(0x0a)
        // A gateway that just died: its exit restarts it, and the restart replays.
        try? input.write(contentsOf: line)
    }

    private func received(_ data: Data, into output: Output) {
        guard !data.isEmpty else { return }
        output.stdout.append(data)
        while let newline = output.stdout.firstIndex(of: 0x0a) {
            let line = Data(output.stdout[output.stdout.startIndex..<newline])
            output.stdout = Data(output.stdout[output.stdout.index(after: newline)...])
            guard let event = Self.event(from: line) else { continue }
            // A used pairing is spent: never told to a restarted gateway again, and
            // the phone is let in by a restarted one until the app sets the list.
            if case .paired(let phone, let endpoint) = event {
                pairings[phone] = nil
                allowed = (allowed ?? [:]).merging([endpoint: phone]) { $1 }
            }
            onEvent(event)
        }
        // A gateway that writes a line longer than this is broken; drop it.
        if output.stdout.count > 1 << 20 { output.stdout = Data() }
    }

    static func event(from line: Data) -> Event? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "ready":
            guard let id = object["id"] as? String else { return nil }
            var relays: [String: Bool] = [:]
            for relay in object["relays"] as? [[String: Any]] ?? [] {
                if let url = relay["url"] as? String { relays[PhoneRelays.address(url)] = relay["online"] as? Bool ?? false }
            }
            return .ready(Ready(id: id, relay: object["relay"] as? String, addrs: object["addrs"] as? [String] ?? [],
                                online: object["online"] as? Bool ?? false, relays: relays))
        case "paired":
            guard let phone = object["phone"] as? String, let endpoint = object["endpoint"] as? String else { return nil }
            return .paired(phone: phone, endpoint: endpoint)
        case "error":
            return .error(object["message"] as? String ?? "")
        case "alive":
            return .alive
        default:
            return nil
        }
    }
}
