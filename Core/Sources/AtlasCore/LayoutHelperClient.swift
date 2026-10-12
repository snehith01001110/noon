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
    private var helper: HelperProcess?
    private var nextRequestID = 1
    private var lastReplyValue: LayoutHelperProtocol.Reply?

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
    public var lastReply: LayoutHelperProtocol.Reply? { queue.sync { lastReplyValue } }

    /// PID of the running helper, if any (tests use it to kill the helper mid-layout).
    public var helperProcessID: pid_t? { queue.sync { helper?.pid } }

    /// Closes the helper's input so it exits, killing it if it does not within the grace period.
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
        if helper == nil { helper = try HelperProcess(configuration: configuration) }
        guard let process = helper else { throw LayoutHelperError.unavailable("not started") }
        // The helper's own watchdog answers at `deadline`; the client allows a short margin for that reply.
        let limit = Date().addingTimeInterval(Double(deadline) / 1_000 + 0.5)
        do {
            try process.write(request.headerLine() + Data([10]) + payload + Data([10]), until: limit)
            let status = try process.readLine(limit: LayoutHelperProtocol.maxHeaderBytes, until: limit)
            let reply: LayoutHelperProtocol.Reply
            do { reply = try LayoutHelperProtocol.Reply.decode(status) }
            catch { throw LayoutHelperError.protocolViolation("unreadable status line") }
            guard reply.id == request.id else { throw LayoutHelperError.protocolViolation("reply for request \(reply.id), expected \(request.id)") }
            lastReplyValue = reply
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

    private func discardHelper() {
        helper?.terminate(grace: configuration.killGraceSeconds)
        helper = nil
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
        var stdinPipe: [Int32] = [0, 0], stdoutPipe: [Int32] = [0, 0], stderrPipe: [Int32] = [0, 0]
        guard pipe(&stdinPipe) == 0, pipe(&stdoutPipe) == 0, pipe(&stderrPipe) == 0 else {
            throw LayoutHelperError.unavailable("pipe: \(String(cString: strerror(errno)))")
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
        for fd in [input, output, stderrPipe[0]] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        for fd in [input, output] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        // A dead helper must surface as EPIPE, never as SIGPIPE in the app.
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        tail.drain(stderrPipe[0])
    }

    deinit {
        terminate(grace: 0)
        close(output)
    }

    func write(_ data: Data, until deadline: Date) throws {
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
    func readLine(limit: Int, until deadline: Date) throws -> Data {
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
            if count > 0 { pending.append(contentsOf: buffer[0 ..< count]); continue }
            if count == 0 { throw Failure.exited(exitDetail("closed its output")) }
            if errno == EINTR { continue }
            guard errno == EAGAIN else { throw Failure.io(String(cString: strerror(errno))) }
            try wait(for: output, events: Int16(POLLIN), until: deadline)
        }
    }

    private func wait(for fd: Int32, events: Int16, until deadline: Date) throws {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw Failure.timedOut }
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        let result = poll(&descriptor, 1, Int32(min(remaining * 1_000, 60_000).rounded(.up)))
        if result < 0 && errno != EINTR { throw Failure.io(String(cString: strerror(errno))) }
    }

    private func exitDetail(_ what: String) -> String {
        // Give an exiting helper a moment to be reaped and its stderr to drain, so the
        // status and its last diagnostic are reported.
        let end = Date().addingTimeInterval(0.5)
        while !reaped && Date() < end { if reap() { break }; usleep(5_000) }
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
        let end = Date().addingTimeInterval(grace)
        while !reap() && Date() < end { usleep(5_000) }
        if !reaped && closeInputFirst {
            kill(pid, SIGTERM)
            let termEnd = Date().addingTimeInterval(grace)
            while !reap() && Date() < termEnd { usleep(5_000) }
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
    func waitForEnd(until deadline: Date) {
        let remaining = max(0, deadline.timeIntervalSinceNow)
        if ended.wait(timeout: .now() + remaining) == .success { ended.signal() }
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
