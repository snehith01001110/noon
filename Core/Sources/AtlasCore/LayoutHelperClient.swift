import Darwin
import Foundation

public enum LayoutHelperError: Error, Equatable, Sendable, CustomStringConvertible {
    case unavailable(String)
    case deadlineExceeded(milliseconds: Int)
    case helperExited(String)
    case helperFailed(code: String, message: String)
    case protocolViolation(String)
    case invalidGeometry(SceneLayoutError)

    public var description: String {
        switch self {
        case let .unavailable(detail): "The layout helper is unavailable: \(detail)"
        case let .deadlineExceeded(milliseconds): "Layout did not finish within \(milliseconds) ms."
        case let .helperExited(detail): "The layout helper stopped: \(detail)"
        case let .helperFailed(code, message): "Layout failed (\(code)): \(message)"
        case let .protocolViolation(detail): "The layout helper broke protocol: \(detail)"
        case let .invalidGeometry(error): "The layout helper returned invalid geometry: \(error)"
        }
    }
}

/// Runs scene layout in the separate `atlas-layout` process (ELK in JavaScriptCore), so no
/// JavaScript ever runs in the app or runtime process. One request is in flight at a time;
/// the helper starts lazily, is owned by PID, and is killed (SIGTERM, then SIGKILL after
/// the grace period) when a deadline passes or the protocol breaks. The next request
/// starts a fresh helper. Every reply is re-validated here against the request's input.
public final class LayoutHelperClient: SceneLayoutEngine, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var executable: URL
        public var bundle: URL
        /// Replaces the helper's environment; nil passes a minimal one (PATH and HOME).
        public var environment: [String: String]?
        public var deadlineMilliseconds = 5_000
        public var largeSceneDeadlineMilliseconds = 15_000
        public var largeSceneNodes = 500
        public var killGraceSeconds = 1.0
        /// An idle helper exits after this long and restarts on the next request, so its
        /// JIT heap (up to about 1.4 GiB at peak on dense scenes) is not held while the map is not changing.
        public var idleShutdownSeconds = 60.0
        /// A helper whose peak resident size passes this is replaced after its reply: JIT
        /// heaps reach 0.6–0.7 GiB at 100 nodes/300 edges and 1.1–1.4 GiB at 200/600.
        public var recycleResidentBytes = 768 * 1024 * 1024
        public init(executable: URL, bundle: URL, environment: [String: String]? = nil) {
            self.executable = executable; self.bundle = bundle; self.environment = environment
        }

        /// The helper and ELK bundle embedded in the running app, or the `ATLAS_LAYOUT_HELPER`
        /// and `ATLAS_LAYOUT_ELK` overrides.
        public static func embedded(bundle main: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> Configuration? {
            let executable = environment["ATLAS_LAYOUT_HELPER"].map { URL(fileURLWithPath: $0) }
                ?? main.url(forAuxiliaryExecutable: LayoutHelperProtocol.executableName)
            let elk = environment["ATLAS_LAYOUT_ELK"].map { URL(fileURLWithPath: $0) }
                ?? main.url(forResource: "elk.bundled", withExtension: "js", subdirectory: "elk")
            guard let executable, let elk else { return nil }
            return Configuration(executable: executable, bundle: elk)
        }
    }

    public var identity: SceneEngineIdentity {
        SceneEngineIdentity(id: LayoutHelperProtocol.engineID, version: LayoutHelperProtocol.engineVersion)
    }

    private let configuration: Configuration
    /// Confines all helper state; requests run one at a time in submission order.
    private let queue = DispatchQueue(label: "dev.atlas.layout-helper")
    private var helper: HelperProcess? {
        didSet { observed.withLock { observedPID = helper?.pid } }
    }
    private var nextRequestID = 1
    private var generation = 0
    /// Observable state is mirrored under its own lock so reading it never waits for a layout.
    private let observed = NSLock()
    private var observedPID: pid_t?
    private var observedReply: LayoutHelperProtocol.Reply?

    public init(configuration: Configuration) { self.configuration = configuration }

    deinit { helper?.terminate(grace: 0) }

    public func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry {
        try await layout(input, order: .canonical, hook: nil)
    }

    /// `order` and `hook` exist for measurement and containment tests; production uses `layout(_:)`.
    public func layout(_ input: SceneLayoutInput, order: LayoutHelperProtocol.Order, hook: LayoutHelperProtocol.Hook?,
                       original: SceneLayoutInput? = nil) async throws -> SceneGeometry {
        let scene = try SceneValidator.validate(input)
        // `as-given` sends the caller's order; everything else sends canonical bytes.
        let payload = order == .asGiven ? try Self.uncanonicalJSON(original ?? input) : scene.input.canonicalJSON()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try exchange(scene: scene, payload: payload, order: order, hook: hook) })
            }
        }
    }

    /// The most recent status line, for measurements (layout time and helper peak RSS).
    public var lastReply: LayoutHelperProtocol.Reply? { observed.withLock { observedReply } }

    /// PID of the running helper, if any (tests use it to kill the helper mid-layout).
    public var helperProcessID: pid_t? { observed.withLock { observedPID } }

    /// Closes the helper's input so it exits, killing it if it does not within the grace period.
    /// Waits for an in-flight layout, which is bounded by its deadline.
    public func shutdown() {
        queue.sync {
            helper?.terminate(grace: configuration.killGraceSeconds, closeInputFirst: true)
            helper = nil
        }
    }

    private func exchange(scene: ValidatedScene, payload: Data, order: LayoutHelperProtocol.Order,
                          hook: LayoutHelperProtocol.Hook?) throws -> SceneGeometry {
        let deadline = scene.input.nodes.count >= configuration.largeSceneNodes
            ? configuration.largeSceneDeadlineMilliseconds : configuration.deadlineMilliseconds
        let request = LayoutHelperProtocol.Request(id: nextRequestID, deadlineMilliseconds: deadline, order: order, hook: hook)
        nextRequestID += 1
        generation += 1
        defer { scheduleIdleShutdown() }
        // A helper that died while idle (killed, crashed or idle-exited) is replaced, not reported.
        if let current = helper, current.hasExited() { helper = nil }
        if helper == nil { helper = try HelperProcess(configuration: configuration) }
        guard var process = helper else { throw LayoutHelperError.unavailable("not started") }
        // The helper's watchdog answers at `deadline` after it starts serving; the client
        // allows a margin for startup and the reply. Deadlines use the monotonic clock.
        let limit = DispatchTime.now() + .milliseconds(deadline + 1_000)
        let frame = request.headerLine() + Data([10]) + payload + Data([10])
        process.beginExchange()
        do {
            do {
                try process.write(frame, until: limit)
            } catch HelperProcess.Failure.exited {
                // Died between the liveness check and the write: one fresh helper, once.
                discardHelper()
                helper = try HelperProcess(configuration: configuration)
                process = helper!
                process.beginExchange()
                try process.write(frame, until: limit)
            }
            var status: Data
            do {
                status = try process.readLine(limit: LayoutHelperProtocol.maxHeaderBytes, until: limit)
            } catch HelperProcess.Failure.exited where hook == nil && process.completedExchanges > 0 && !process.receivedOutputThisExchange {
                // A helper reused from earlier requests closed without a single byte of reply: it
                // died just before or while handling this request (including a crash this input
                // caused). Layout has no side effects, so one fresh helper retries it; a fresh
                // helper's own failure is reported as-is, so a repeatable crash still surfaces.
                // Requests carrying a test hook break the helper on purpose and are never retried.
                discardHelper()
                helper = try HelperProcess(configuration: configuration)
                process = helper!
                process.beginExchange()
                try process.write(frame, until: limit)
                status = try process.readLine(limit: LayoutHelperProtocol.maxHeaderBytes, until: limit)
            }
            let reply: LayoutHelperProtocol.Reply
            do { reply = try LayoutHelperProtocol.Reply.decode(status) }
            catch { throw LayoutHelperError.protocolViolation("unreadable status line") }
            guard reply.id == request.id else { throw LayoutHelperError.protocolViolation("reply for request \(reply.id), expected \(request.id)") }
            observed.withLock { observedReply = reply }
            process.completedExchanges += 1
            // Recycle a helper whose JIT heap has grown large; the next request starts a fresh one.
            defer { if (reply.maxResidentBytes ?? 0) > configuration.recycleResidentBytes { discardHelper(closeInputFirst: true) } }
            guard reply.status == .ok else {
                let code = reply.code ?? "error"
                // A deadline reply means the helper is exiting; anything else leaves it usable.
                if code == "deadline" { discardHelper() }
                throw LayoutHelperError.helperFailed(code: code, message: reply.message ?? "")
            }
            let bytes = try process.readLine(limit: SceneLayoutLimits.maxOutputBytes, until: limit)
            let geometry: SceneGeometry
            do {
                geometry = try SceneGeometry.decode(bytes)
                try SceneValidator.validate(geometry, for: scene)
            } catch let error as SceneLayoutError { throw LayoutHelperError.invalidGeometry(error) }
            guard geometry.viewKey.engineID == LayoutHelperProtocol.engineID,
                  geometry.viewKey.engineVersion == LayoutHelperProtocol.engineVersion else {
                throw LayoutHelperError.protocolViolation("unexpected engine \(geometry.viewKey.engineID) \(geometry.viewKey.engineVersion)")
            }
            return geometry
        } catch let error as HelperProcess.Failure {
            discardHelper()
            switch error {
            case .timedOut: throw LayoutHelperError.deadlineExceeded(milliseconds: deadline)
            case let .exited(detail): throw LayoutHelperError.helperExited(detail)
            case let .oversized(limit): throw LayoutHelperError.protocolViolation("reply line exceeds \(limit) bytes")
            case let .io(detail): throw LayoutHelperError.helperExited(detail)
            }
        } catch let error as LayoutHelperError {
            if case .helperFailed = error {} else { discardHelper() }
            throw error
        }
    }

    private func discardHelper(closeInputFirst: Bool = false) {
        helper?.terminate(grace: configuration.killGraceSeconds, closeInputFirst: closeInputFirst)
        helper = nil
    }

    private func scheduleIdleShutdown() {
        let current = generation
        queue.asyncAfter(deadline: .now() + configuration.idleShutdownSeconds) { [weak self] in
            guard let self, self.generation == current, let helper = self.helper else { return }
            helper.terminate(grace: self.configuration.killGraceSeconds, closeInputFirst: true)
            self.helper = nil
        }
    }

    /// Serializes `input` in its given order (measurement only; still strictly decodable).
    static func uncanonicalJSON(_ input: SceneLayoutInput) throws -> Data {
        var w = CanonicalJSONWriter()
        w.raw("{\"bin_table_version\":"); w.int(SceneBinTable.version)
        w.raw(",\"edges\":[")
        for (index, edge) in input.edges.enumerated() {
            if index > 0 { w.raw(",") }
            w.raw("{\"id\":"); w.string(edge.id)
            if let label = edge.labelBin { w.raw(",\"label_bin\":"); w.string(label.rawValue) }
            w.raw(",\"source\":"); w.string(edge.source)
            if let port = edge.sourcePort { w.raw(",\"source_port\":"); w.string(port) }
            w.raw(",\"target\":"); w.string(edge.target)
            if let port = edge.targetPort { w.raw(",\"target_port\":"); w.string(port) }
            w.raw("}")
        }
        w.raw("],\"nodes\":[")
        for (index, node) in input.nodes.enumerated() {
            if index > 0 { w.raw(",") }
            w.raw("{\"children\":[")
            for (childIndex, child) in node.children.enumerated() { if childIndex > 0 { w.raw(",") }; w.string(child) }
            w.raw("],\"id\":"); w.string(node.id)
            w.raw(",\"kind\":"); w.string(node.kind.rawValue)
            w.raw(",\"ports\":[")
            for (portIndex, port) in node.ports.enumerated() {
                if portIndex > 0 { w.raw(",") }
                w.raw("{\"id\":"); w.string(port.id)
                if let side = port.side { w.raw(",\"side\":"); w.string(side.rawValue) }
                w.raw("}")
            }
            w.raw("]")
            if let bin = node.sizeBin { w.raw(",\"size_bin\":"); w.string(bin.rawValue) }
            w.raw("}")
        }
        w.raw("],\"options\":{\"direction\":"); w.string(input.options.direction.rawValue)
        w.raw(",\"profile\":"); w.string(input.options.profile.rawValue)
        w.raw("},\"schema\":"); w.string(SceneLayoutInput.schema)
        w.raw(",\"schema_version\":"); w.int(SceneLayoutInput.schemaVersion)
        w.raw("}")
        return Data(w.bytes)
    }
}

/// One spawned helper: owned PID, non-blocking pipes, bounded stderr tail. Not thread-safe;
/// `LayoutHelperClient` confines it to its queue (the stderr tail has its own lock).
final class HelperProcess: @unchecked Sendable {
    enum Failure: Error { case timedOut, exited(String), oversized(Int), io(String) }

    let pid: pid_t
    private var input: Int32
    private let output: Int32
    private var pending = Data()
    private var reaped = false
    private let tail = StderrTail()

    init(configuration: LayoutHelperClient.Configuration) throws {
        let path = configuration.executable.path
        guard FileManager.default.isExecutableFile(atPath: path) else { throw LayoutHelperError.unavailable("no executable at \(path)") }
        var stdinPipe: [Int32] = [-1, -1], stdoutPipe: [Int32] = [-1, -1], stderrPipe: [Int32] = [-1, -1]
        func closeAll() { for fd in stdinPipe + stdoutPipe + stderrPipe where fd >= 0 { close(fd) } }
        for index in 0 ..< 3 {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else {
                let reason = String(cString: strerror(errno))
                closeAll()
                throw LayoutHelperError.unavailable("pipe: \(reason)")
            }
            // Move each end above the standard descriptors, close-on-exec at once, so no concurrent
            // spawn inherits them and every dup2 onto 0–2 really happens (a host with fd 0 closed
            // would otherwise get its own pipe end back as fd 0, and the dup2 would be a no-op).
            for slot in 0 ..< 2 {
                let moved = fcntl(fds[slot], F_DUPFD_CLOEXEC, 3)
                guard moved >= 0 else {
                    let reason = String(cString: strerror(errno))
                    close(fds[0]); close(fds[1]); closeAll()
                    throw LayoutHelperError.unavailable("fcntl: \(reason)")
                }
                close(fds[slot])
                fds[slot] = moved
            }
            switch index {
            case 0: stdinPipe = fds
            case 1: stdoutPipe = fds
            default: stderrPipe = fds
            }
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Only fds 0–2 reach the helper; signals start from their defaults with nothing blocked.
        var defaults = sigset_t(), empty = sigset_t()
        sigfillset(&defaults); sigemptyset(&empty)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &empty)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        let environment = configuration.environment ?? [
            "PATH": "/usr/bin:/bin", "HOME": ProcessInfo.processInfo.environment["HOME"] ?? "/",
        ]
        let arguments = [path, "--elk", configuration.bundle.path]
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.keys.sorted().map { strdup("\($0)=\(environment[$0]!)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, path, &actions, &attributes, argv, envp)
        for fd in [stdinPipe[0], stdoutPipe[1], stderrPipe[1]] { close(fd) }
        guard result == 0 else {
            for fd in [stdinPipe[1], stdoutPipe[0], stderrPipe[0]] { close(fd) }
            throw LayoutHelperError.unavailable("spawn: \(String(cString: strerror(result)))")
        }
        pid = child
        input = stdinPipe[1]
        output = stdoutPipe[0]
        for fd in [input, output] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        // A dead helper must surface as EPIPE, never as SIGPIPE in the app.
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        tail.drain(stderrPipe[0])
    }

    deinit {
        terminate(grace: 0)
        close(output)
    }

    /// True once the helper has exited (reaping it); a live helper is left untouched.
    func hasExited() -> Bool { reap() }

    func write(_ data: Data, until deadline: DispatchTime) throws {
        var offset = 0
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            while offset < buffer.count {
                let written = Darwin.write(input, buffer.baseAddress! + offset, buffer.count - offset)
                if written > 0 { offset += written; continue }
                if written < 0 && errno == EINTR { continue }
                guard written < 0 && errno == EAGAIN else { throw Failure.exited(exitDetail("could not write request")) }
                try wait(for: input, events: Int16(POLLOUT), until: deadline)
            }
        }
    }

    /// One newline-terminated line of at most `limit` bytes.
    /// Exchanges that ended with a status line; a helper with none was spawned for this request.
    var completedExchanges = 0
    /// Whether any byte arrived from the helper since `beginExchange()`.
    private(set) var receivedOutputThisExchange = false

    func beginExchange() { receivedOutputThisExchange = !pending.isEmpty }

    func readLine(limit: Int, until deadline: DispatchTime) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if let newline = pending.firstIndex(of: 10) {
                let line = Data(pending[pending.startIndex ..< newline])
                pending.removeSubrange(pending.startIndex ... newline)
                guard line.count <= limit else { throw Failure.oversized(limit) }
                return line
            }
            guard pending.count <= limit else { throw Failure.oversized(limit) }
            let count = Darwin.read(output, &buffer, buffer.count)
            if count > 0 { pending.append(contentsOf: buffer[0 ..< count]); receivedOutputThisExchange = true; continue }
            if count == 0 { throw Failure.exited(exitDetail("closed its output")) }
            if errno == EINTR { continue }
            guard errno == EAGAIN else { throw Failure.io(String(cString: strerror(errno))) }
            try wait(for: output, events: Int16(POLLIN), until: deadline)
        }
    }

    private func wait(for fd: Int32, events: Int16, until deadline: DispatchTime) throws {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline.uptimeNanoseconds > now else { throw Failure.timedOut }
        let remaining = Double(deadline.uptimeNanoseconds - now) / 1e6
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        let result = poll(&descriptor, 1, Int32(min(remaining, 60_000).rounded(.up)))
        if result < 0 && errno != EINTR { throw Failure.io(String(cString: strerror(errno))) }
    }

    private func exitDetail(_ what: String) -> String {
        // Give an exiting helper a moment to be reaped and its stderr to drain, so the
        // status and its last diagnostic are reported.
        let end = DispatchTime.now() + .milliseconds(500)
        while !reaped && DispatchTime.now() < end { if reap() { break }; usleep(5_000) }
        tail.waitForEnd(until: end)
        let diagnostics = tail.text
        return [what, status.map { "(\($0))" }, diagnostics.isEmpty ? nil : diagnostics].compactMap { $0 }.joined(separator: " ")
    }

    private var status: String?

    /// Non-blocking waitpid on our own child only.
    @discardableResult private func reap() -> Bool {
        guard !reaped else { return true }
        var code: Int32 = 0
        let result = waitpid(pid, &code, WNOHANG)
        if result == -1 && errno == ECHILD {
            // Already collected elsewhere; never spin on a child we no longer own.
            reaped = true
            status = "already reaped"
            return true
        }
        guard result == pid else { return false }
        reaped = true
        let signal = code & 0x7f
        status = signal == 0 ? "exit \((code >> 8) & 0xff)" : "signal \(signal)"
        return true
    }

    /// SIGTERM (or closing input first), then SIGKILL once `grace` passes; always reaps.
    func terminate(grace: Double, closeInputFirst: Bool = false) {
        guard !reaped else { closeInput(); return }
        if closeInputFirst { closeInput() } else { kill(pid, SIGTERM) }
        let end = DispatchTime.now() + grace
        while !reap() && DispatchTime.now() < end { usleep(5_000) }
        if !reaped && closeInputFirst {
            kill(pid, SIGTERM)
            let termEnd = DispatchTime.now() + grace
            while !reap() && DispatchTime.now() < termEnd { usleep(5_000) }
        }
        if !reaped {
            kill(pid, SIGKILL)
            while !reap() { usleep(1_000) }
        }
        closeInput()
    }

    private func closeInput() {
        if input >= 0 { close(input); input = -1 }
    }
}

/// Last 8 KiB of the helper's stderr, drained on a background thread until EOF.
final class StderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private let ended = DispatchSemaphore(value: 0)

    /// Waits (bounded) until the helper's stderr reaches end of file.
    func waitForEnd(until deadline: DispatchTime) {
        if ended.wait(timeout: deadline) == .success { ended.signal() }
    }

    var text: String { lock.withLock { String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } }

    func drain(_ fd: Int32) {
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    lock.withLock {
                        bytes.append(contentsOf: buffer[0 ..< count])
                        if bytes.count > 8_192 { bytes = Data(bytes.suffix(8_192)) }
                    }
                } else if count < 0 && errno == EINTR { continue } else { break }
            }
            close(fd)
            ended.signal()
        }
    }
}
