import AppKit
@testable import AtlasCore
import Foundation
import SwiftTerm

// ST1 (#199): typing, resizing and reopening a task's terminal on a computer reached
// over SSH, through the app's own code. Compiled into the AtlasTerminal module
// (`measure_ssh_typing.sh`) and started by `measure_ssh_typing.py`, which owns the
// private Linux host, its stand-in tasks and the shaped link, and prints the table.
//
// What is the app's own: `SSHArguments`' master and channel, a `RuntimeClient` over that
// channel, `TerminalRegistry` with a `TerminalPresentation` for every running task (the
// one in the off-screen window is shown, the others poll hidden, as tasks visited
// earlier do), `RuntimeTerminalTransport` under each, and keys given to
// `send(source:data:)`. Beside the terminals it sends what the app sends a host on a
// timer: `snapshot` a second after the last (`RuntimeConnection`), `hello` and
// `ssh -O check` each second (`HostConnection`'s monitor), `activity.read` every half
// second, and `session.changes` every 3 s for 16 tasks, two at a time
// (`InspectionCoordinator` with the tasks' rows on screen).
//
// What it leaves out: the store and SwiftUI (so the main thread's share here is the
// terminal's and the decoding's only), the map's and repository's reads (one a project
// each 30–60 s), what agents were told of each other (`project.coordination.read`, when
// that changed), Files listings, and a real agent.
//
// Timings are taken where a page of output reaches the terminal's output loop (a
// transport that wraps the app's and passes everything through):
// - echo: from the moment a key was due (8 a second) to the loop's next request after
//   it fed the page holding that key's echo. `PerformanceLog`'s own figures are
//   reported beside it; they time the first key of a burst, so they under-read once
//   echoes take longer than the gap between keys.
// - resize: from the pane's new size to the agent's first frame drawn for it, fed.
// - reopen: a fresh emulator for a running task, as a resumed task gets (the registry's
//   next generation): from its making to the first page with nothing stored after it.
//
// `--tee FILE CMD…` is the same binary between the client and `ssh`: it passes bytes
// both ways untouched and writes how many each request kind took to FILE.

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

/// As the Python side's `stats`: p95 is the value at ceil(0.95 n).
private func stats(_ values: [Double]) -> [String: Any] {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return ["n": 0] }
    let at = { (q: Double) in sorted[max(0, min(sorted.count - 1, Int((Double(sorted.count) * q).rounded(.up)) - 1))] }
    return ["n": sorted.count, "p50": at(0.5), "p95": at(0.95), "max": sorted[sorted.count - 1]]
}

private func histogram(_ value: PerformanceHistogram) -> [String: Any] {
    ["n": value.count, "p50": value.quantile(0.5) ?? NSNull(), "p95": value.quantile(0.95) ?? NSNull(), "max": value.maximum]
}

/// Numbers as JSON prints them exactly (3 decimals), not as binary doubles.
private func printable(_ value: Any) -> Any {
    switch value {
    case let number as Double: NSDecimalNumber(string: String(format: "%.3f", number))
    case let dictionary as [String: Any]: dictionary.mapValues(printable)
    case let array as [Any]: array.map(printable)
    default: value
    }
}

private func say(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

// MARK: - `--tee`: the bytes of each request kind

/// Requests are named by method, and by task for a terminal's (`session.output:<id>`).
private final class TeeCounts: @unchecked Sendable {
    private struct Kind { var requests = 0, up = 0, replies = 0, down = 0 }
    private let lock = NSLock()
    private var kinds: [String: Kind] = [:]
    private var asked: [String: String] = [:]

    func request(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let id = object["id"] as? String, let method = object["method"] as? String else {
            lock.withLock { kinds["unparsed", default: Kind()].up += line.count }
            return
        }
        let parameters = object["params"] as? [String: Any]
        var kind = method
        if method == "session.output" {
            if parameters?["before"] != nil { kind = "session.output.history" }
            if parameters?["tail_bytes"] != nil { kind = "session.output.preview" }
            if parameters?["preview_if_behind"] != nil { kind = "session.output.catch_up" }
        }
        if method.hasPrefix("session."), let task = parameters?["id"] as? String { kind += ":" + task }
        lock.withLock {
            asked[id] = kind
            kinds[kind, default: Kind()].requests += 1
            kinds[kind, default: Kind()].up += line.count
        }
    }

    func kind(ofReply id: String?) -> String {
        guard let id else { return "unknown" }
        return lock.withLock { asked.removeValue(forKey: id) ?? "unknown" }
    }

    func reply(_ kind: String, bytes: Int, ended: Bool) {
        lock.withLock {
            kinds[kind, default: Kind()].down += bytes
            if ended { kinds[kind, default: Kind()].replies += 1 }
        }
    }

    func write(to path: String) {
        let snapshot = lock.withLock { kinds }
        let object: [String: Any] = [
            "at": ProcessInfo.processInfo.systemUptime,
            "kinds": snapshot.mapValues { ["requests": $0.requests, "up": $0.up, "replies": $0.replies, "down": $0.down] },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

private enum Tee {
    static func writeAll(_ descriptor: Int32, _ buffer: UnsafeRawBufferPointer) -> Bool {
        var offset = 0
        while offset < buffer.count {
            let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
            if written > 0 { offset += written } else if errno != EINTR { return false }
        }
        return true
    }

    /// The reply's `id`, which the runtime writes first; an older one may write it last.
    static func identity(in bytes: [UInt8]) -> String? {
        let key = Array("\"id\":\"".utf8)
        guard bytes.count > key.count else { return nil }
        var index = 0
        while index + key.count < bytes.count {
            if bytes[index] == key[0], Array(bytes[index..<index + key.count]) == key {
                let start = index + key.count
                guard let end = bytes[start...].firstIndex(of: 34) else { return nil }
                return String(decoding: bytes[start..<end], as: UTF8.self)
            }
            index += 1
        }
        return nil
    }

    static func run(statsPath: String, command: [String]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        let counts = TeeCounts()
        let child = Process()
        let toChild = Pipe(), fromChild = Pipe()
        child.executableURL = URL(fileURLWithPath: command[0])
        child.arguments = Array(command.dropFirst())
        child.standardInput = toChild; child.standardOutput = fromChild; child.standardError = FileHandle.standardError
        do { try child.run() } catch {
            FileHandle.standardError.write(Data("tee: \(error.localizedDescription)\n".utf8)); exit(127)
        }
        try? toChild.fileHandleForReading.close()
        try? fromChild.fileHandleForWriting.close()
        let childInput = toChild.fileHandleForWriting.fileDescriptor
        let childOutput = fromChild.fileHandleForReading.fileDescriptor

        let up = Thread {
            var buffer = [UInt8](repeating: 0, count: 65536)
            var line = Data()
            while true {
                let count = Darwin.read(0, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                // On its way first; counted after.
                guard buffer.withUnsafeBytes({ writeAll(childInput, UnsafeRawBufferPointer(rebasing: $0[..<count])) }) else { break }
                var start = 0
                for index in 0..<count where buffer[index] == 10 {
                    line.append(contentsOf: buffer[start...index]); start = index + 1
                    counts.request(line); line.removeAll(keepingCapacity: true)
                }
                if start < count { line.append(contentsOf: buffer[start..<count]) }
            }
            Darwin.close(childInput)
        }
        up.qualityOfService = .userInitiated; up.start()

        let writer = Thread {
            while true { Thread.sleep(forTimeInterval: 0.1); counts.write(to: statsPath) }
        }
        writer.qualityOfService = .utility; writer.start()

        var buffer = [UInt8](repeating: 0, count: 65536)
        var head: [UInt8] = [], tail: [UInt8] = []
        var kind: String?, unattributed = 0
        while true {
            let count = Darwin.read(childOutput, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            guard buffer.withUnsafeBytes({ writeAll(1, UnsafeRawBufferPointer(rebasing: $0[..<count])) }) else { break }
            var start = 0
            while start < count {
                let newline = buffer[start..<count].firstIndex(of: 10)
                let stop = newline.map { $0 + 1 } ?? count
                if kind == nil {
                    if head.count < 160 { head.append(contentsOf: buffer[start..<min(stop, start + 160 - head.count)]) }
                    tail.append(contentsOf: buffer[max(start, stop - 160)..<stop]); if tail.count > 160 { tail.removeFirst(tail.count - 160) }
                    if let id = identity(in: head) { kind = counts.kind(ofReply: id) }
                    else if newline != nil { kind = counts.kind(ofReply: identity(in: tail)) }
                }
                if let kind { counts.reply(kind, bytes: stop - start + unattributed, ended: newline != nil); unattributed = 0 }
                else { unattributed += stop - start }
                if newline != nil { kind = nil; head.removeAll(keepingCapacity: true); tail.removeAll(keepingCapacity: true) }
                start = stop
            }
        }
        child.waitUntilExit()
        counts.write(to: statsPath)
        exit(child.terminationStatus)
    }
}

// MARK: - What the measured terminals' transport saw

@MainActor
private final class Recorder {
    struct Terminal {
        var pages = 0, bytes = 0
        var cursor: Int64 = 0
        var previewBytes: Int?
        var previewArrived: ContinuousClock.Instant?
        /// A page with nothing stored after it (the live edge) came, and the loop asked again.
        var liveArrived = false
        var live: ContinuousClock.Instant?
        var tail = Data()
    }
    struct Watch {
        let sessionID: String, marker: Data
        var arrived: ContinuousClock.Instant?, fed: ContinuousClock.Instant?
    }
    var terminals: [String: Terminal] = [:]
    var errors: [String] = []
    var pipelinedPages = 0
    /// Each task's current emulator: a replaced one's last page, still on its way, isn't the new one's.
    private var tokens: [String: Int] = [:]
    private var lastToken = 0

    var typed = ""
    var ready = Data()
    /// The typed terminal's output; its keys' echoes follow `ready` in it.
    private var stream = Data()
    private var echoesStart: Int?
    var keys: [UInt8] = []
    var arrived: [ContinuousClock.Instant] = []
    var fed: [ContinuousClock.Instant] = []
    var mismatch: String?
    var isReady: Bool { echoesStart != nil }

    var watch: Watch?
    var resizeTarget: String?
    var resizeAsked: ContinuousClock.Instant?, resizeAnswered: ContinuousClock.Instant?

    /// A new emulator for the task: its history starts again.
    func open(_ id: String) -> Int {
        lastToken += 1
        tokens[id] = lastToken; terminals[id] = Terminal()
        return lastToken
    }

    /// The output loop asks again: what it was handed before is in the emulator.
    func asked(_ id: String, token: Int) {
        guard tokens[id] == token else { return }
        let now = ContinuousClock.now
        if id == typed { while fed.count < arrived.count { fed.append(now) } }
        if terminals[id]?.liveArrived == true, terminals[id]?.live == nil { terminals[id]?.live = now }
        if watch?.sessionID == id, watch?.arrived != nil, watch?.fed == nil { watch?.fed = now }
    }

    func page(_ id: String, token: Int, _ page: TerminalOutputPage, after: Int64?, pipelined: Bool = false, preview: Bool = false) {
        guard tokens[id] == token else { return }
        let now = ContinuousClock.now
        var terminal = terminals[id] ?? Terminal()
        let cursor = after ?? terminal.cursor
        let fresh = page.chunks.filter { $0.seq > cursor }
        terminal.cursor = fresh.last?.seq ?? cursor
        if pipelined && id == typed { pipelinedPages += 1 }
        terminal.pages += 1
        var text = terminal.tail
        for chunk in fresh { terminal.bytes += chunk.bytes.count; text.append(chunk.bytes) }
        if preview {
            terminal.previewBytes = fresh.reduce(0) { $0 + $1.bytes.count }
            terminal.previewArrived = now
        }
        if id == typed {
            for chunk in fresh { stream.append(chunk.bytes) }
            if echoesStart == nil, let range = stream.range(of: ready) { echoesStart = range.upperBound }
            if let echoesStart {
                let echoed = stream.count - echoesStart
                while arrived.count < echoed {
                    let index = arrived.count
                    if index >= keys.count { mismatch = mismatch ?? "output no key asked for, at \(index)" }
                    else if stream[stream.startIndex + echoesStart + index] != keys[index] { mismatch = mismatch ?? "key \(index) echoed as another byte" }
                    arrived.append(now)
                }
            }
        }
        if watch?.sessionID == id, watch?.arrived == nil, let marker = watch?.marker, text.range(of: marker) != nil { watch?.arrived = now }
        terminal.tail = Data(text.suffix(48))
        if !page.hasMore { terminal.liveArrived = true }
        terminals[id] = terminal
    }
}

/// The app's transport, with every page and request noted on its way through.
@MainActor
private final class MeasuringTransport: TerminalTransport {
    private let inner: RuntimeTerminalTransport
    private let recorder: Recorder
    private let token: Int
    init(_ client: RuntimeClient, recorder: Recorder, sessionID: String, taskRun: Int) {
        inner = RuntimeTerminalTransport(client, instance: Int64(taskRun)); self.recorder = recorder
        token = recorder.open(sessionID)
    }
    func outputWait() async -> Duration? { await inner.outputWait() }
    func newestOutput(sessionID: String) async throws -> TerminalOutputPage? {
        guard let page = try await inner.newestOutput(sessionID: sessionID) else { return nil }
        recorder.page(sessionID, token: token, page, after: 0, preview: true)
        return page
    }
    func catchUpOutput(sessionID: String, after: Int64, pageBytes: Int) async throws -> TerminalOutputPage? {
        recorder.asked(sessionID, token: token)
        guard let page = try await inner.catchUpOutput(sessionID: sessionID, after: after, pageBytes: pageBytes) else { return nil }
        if !page.catchUpPreview { recorder.page(sessionID, token: token, page, after: after) }
        return page
    }
    func earlierOutput(sessionID: String, after: Int64, before: Int64, bytes: Int) async throws -> TerminalOutputPage? {
        try await inner.earlierOutput(sessionID: sessionID, after: after, before: before, bytes: bytes)
    }
    func output(sessionID: String, after: Int64, wait: Duration?, pageBytes: Int?) async throws -> TerminalOutputPage {
        recorder.asked(sessionID, token: token)
        // The app's transport is off the main actor from the request to the decoded chunks
        // and comes back with one hop; returning from here to the loop adds none.
        let page = try await inner.output(sessionID: sessionID, after: after, wait: wait, pageBytes: pageBytes)
        recorder.page(sessionID, token: token, page, after: after)
        return page
    }
    func outputPoll(sessionID: String, stream: String, after: Int64?, wait: Duration) -> TerminalOutputPoll? {
        guard let poll = inner.outputPoll(sessionID: sessionID, stream: stream, after: after, wait: wait) else { return nil }
        return TerminalOutputPoll { @MainActor [recorder, token] in
            recorder.asked(sessionID, token: token)
            let page = try await poll.value()
            recorder.page(sessionID, token: token, page, after: after, pipelined: true)
            return page
        }
    }
    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt { await inner.input(sessionID: sessionID, bytes: bytes) }
    func resize(sessionID: String, columns: Int, rows: Int) async throws {
        let tracked = recorder.resizeTarget == sessionID && recorder.resizeAsked == nil
        if tracked {
            recorder.resizeAsked = .now
            recorder.watch = Recorder.Watch(sessionID: sessionID, marker: Data("size \(rows)x\(columns) ".utf8))
        }
        try await inner.resize(sessionID: sessionID, columns: columns, rows: rows)
        if tracked { recorder.resizeAnswered = .now }
    }
}

// MARK: - The run

private struct Config: Decodable {
    /// `ssh -F`; nil for a host of the user's own configuration (`--host`).
    var sshConfig: String?
    var host: String
    /// A scratch folder: the control socket and the client's log.
    var data: String
    /// What the channel runs: the helper's `attach`.
    var script: String
    var compression: Bool
    var terminalLane: Bool?
    var typed: String, resized: String, reopened: String, scrolled: String
    /// Every stand-in agent's task, to tell their bytes from the idle shells'.
    var agents: [String]
    var ready: String
    var keys: Int, keysPerSecond: Double
    var resizes: Int, reopens: Int, scrollFrames: Int
    /// The most seconds to wait for the terminals' histories before typing.
    var settle: Double
    var tee: String
}

private struct Failed: Error, CustomStringConvertible { let description: String; init(_ text: String) { description = text } }
/// The app's client gave the connection up (its heartbeat went unanswered): the row's result, not a failure to measure.
private struct Dropped: Error {}

@MainActor
private func waitUntil(_ label: String, seconds: Double, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

/// Runs a short command off the main thread; its exit status.
private func status(_ executable: URL, _ arguments: [String], environment: [String: String]) async -> Int32 {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = executable; process.arguments = arguments; process.environment = environment
            process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            do { try process.run(); process.waitUntilExit(); continuation.resume(returning: process.terminationStatus) }
            catch { continuation.resume(returning: -1) }
        }
    }
}

/// The main thread's own CPU time so far, in seconds (called on it).
@MainActor
private func mainThreadCPU() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
    let thread = mach_thread_self()
    defer { mach_port_deallocate(mach_task_self_, thread) }
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6
        + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
}

private struct TeeSample {
    let at: Double
    let kinds: [String: [String: Int]]
    static func read(_ path: String) -> TeeSample? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = object["at"] as? Double, let kinds = object["kinds"] as? [String: [String: Int]] else { return nil }
        return TeeSample(at: at, kinds: kinds)
    }
}

@MainActor
private final class Run {
    let config: Config
    let recorder = Recorder()
    let registry = TerminalRegistry()
    var client: RuntimeClient!
    var arguments: SSHArguments!
    var ssh = SSHConnectionConfiguration()
    var master: Process?
    var window: NSWindow!
    var host: TerminalHostView!
    var sessions: [SessionRecord] = []
    var running: [SessionRecord] { sessions.filter { $0.state == .running && $0.archived != true } }
    var snapshotCount = 0
    var background: [Task<Void, Never>] = []
    var report: [String: Any] = [:]
    var opened = ContinuousClock.now
    var phase = "connecting"
    /// Set once, when the client closes the connection as the app's would.
    var dropped: [String: Any]?

    init(_ config: Config) { self.config = config }

    func drop(_ why: String) {
        guard dropped == nil else { return }
        dropped = ["after_s": milliseconds(opened.duration(to: .now)) / 1000, "during": phase, "why": why, "visited": recorder.terminals.count]
    }
    func alive() throws { if dropped != nil { throw Dropped() } }
    func begin(_ name: String) throws { try alive(); phase = name; say("PHASE \(name) begin") }

    func present(_ id: String, generation: Int = 0) -> TerminalPresentation {
        // The registry makes the transport only for a new emulator.
        let taskRun = sessions.first(where: { $0.id == id })?.resumes ?? 0
        return registry.presentation(identity: client, transport: MeasuringTransport(client, recorder: recorder, sessionID: id, taskRun: taskRun),
                                     sessionID: id, state: .running, generation: generation)
    }

    func connect() async throws {
        let data = URL(fileURLWithPath: config.data, isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let target = try SSHHost(alias: config.host)
        ssh.configFile = config.sshConfig.map { URL(fileURLWithPath: $0) }
        ssh.compression = config.compression
        arguments = SSHArguments(host: target, socket: try SSHArguments.socket(host: target, dataDirectory: data), configuration: ssh)
        let started = ContinuousClock.now
        let master = Process()
        master.executableURL = ssh.executable; master.arguments = arguments.master; master.environment = ssh.environment
        master.standardInput = FileHandle.nullDevice; master.standardOutput = FileHandle.nullDevice; master.standardError = FileHandle.standardError
        try master.run()
        self.master = master
        var up = false
        for _ in 0..<240 {
            if await status(ssh.executable, arguments.control("check"), environment: ssh.environment) == 0 { up = true; break }
            guard master.isRunning else { throw Failed("ssh ended before its connection was up") }
            try await Task.sleep(for: ssh.pollInterval)
        }
        guard up else { throw Failed("ssh's connection wasn't up within a minute") }
        let connected = ContinuousClock.now
        // The channel as `HostConnection.establish` opens it, with the counter in between.
        let own = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        client = try RuntimeClient(transport: .process(executable: own, arguments: ["--tee", config.tee, ssh.executable.path] + arguments.channel(config.script),
                                                       environment: ssh.environment, dataDirectory: data, logName: "host.log"), isSSHHost: true)
        registry.onError = { [recorder] in recorder.errors.append($0) }
        // `HostConnection`, then `RuntimeConnection.start`.
        try await client.handshake()
        opened = .now
        _ = try await client.request("hello", timeout: 60)
        let hello = try await client.request("hello")
        if config.terminalLane != false {
            let args = ["--tee", config.tee + ".terminal", ssh.executable.path]
                + arguments.channel(config.script + " --lane terminal", reuseOnly: true)
            let terminalTransport = RuntimeTransport.process(executable: own, arguments: args,
                environment: ssh.environment, dataDirectory: data, logName: "host-terminal.log")
            _ = try? await client.connectTerminalLane(hello: hello, transport: terminalTransport)
        }
        let answered = ContinuousClock.now
        _ = try? await client.checkTools()
        let first = try await client.snapshot()
        sessions = first.sessions; snapshotCount = 1
        let snapshotAt = ContinuousClock.now
        // The typed task's terminal first, as the one on screen is (`TerminalRegistry.update`'s `selected`).
        recorder.typed = config.typed; recorder.ready = Data(config.ready.utf8)
        guard running.contains(where: { $0.id == config.typed }) else { throw Failed("the typed task isn't running on the host") }
        let typed = present(config.typed)
        host.bind(typed); host.layoutSubtreeIfNeeded()
        registry.update(client: client, sessions: sessions, selected: config.typed)
        startBackground(hello: hello)
        var capabilities: [String] = []
        if case .array(let values) = hello["capabilities"] { capabilities = values.compactMap(\.string) }
        report["connect"] = [
            "master_ms": milliseconds(started.duration(to: connected)),
            "hello_ms": milliseconds(connected.duration(to: answered)),
            "first_snapshot_ms": milliseconds(connected.duration(to: snapshotAt)),
            "tasks": sessions.count, "running": running.count,
            "helper": hello["build"].string ?? hello["runtime_version"].string ?? "unknown",
            "health": capabilities.contains("runtime_health_v1"), "output_wait": capabilities.contains("output_wait_v1"),
            "terminal_lane": client.hasTerminalLane,
            "output_next": client.hasTerminalLane && capabilities.contains("output_next_v1"),
        ] as [String: Any]
        // The shown terminal's history first, as at launch. Then every other running task's, one
        // after the other, as someone looking through their tasks does: on to the next when
        // this one's newest screen is there, or after five seconds of waiting for it. A terminal
        // reads only while shown, as it does over SSH in the app.
        let ids = running.map(\.id)
        let typedLive = await waitUntil("typed history", seconds: config.settle) {
            (self.recorder.terminals[self.config.typed]?.live != nil && self.recorder.isReady) || self.dropped != nil
        }
        for id in ids where id != config.typed && dropped == nil {
            host.bind(present(id))
            host.layoutSubtreeIfNeeded()
            _ = await waitUntil("history", seconds: 5) { self.recorder.terminals[id]?.live != nil || self.dropped != nil }
        }
        host.bind(typed)
        host.layoutSubtreeIfNeeded()
        let allLive = dropped == nil && ids.allSatisfy { recorder.terminals[$0]?.live != nil }
        var connect = report["connect"] as! [String: Any]
        connect["typed_history_ms"] = typedLive ? milliseconds(snapshotAt.duration(to: recorder.terminals[config.typed]!.live!)) as Any : NSNull()
        connect["all_histories_ms"] = allLive ? ids.compactMap { self.recorder.terminals[$0]?.live }.map { milliseconds(snapshotAt.duration(to: $0)) }.max() as Any : NSNull()
        connect["history_bytes"] = ids.reduce(0) { $0 + (recorder.terminals[$1]?.bytes ?? 0) }
        report["connect"] = connect
        try alive()
        guard recorder.isReady else { throw Failed("the typed task's terminal never showed '\(config.ready)'") }
        // Whatever the histories left on the way has arrived before anything is timed.
        try await Task.sleep(for: .seconds(2))
        try alive()
    }

    /// What the app sends a host on its timers, beside the terminals.
    func startBackground(hello: JSONValue) {
        let client = client!, registry = registry, typed = config.typed
        let etags: Bool
        if case .array(let capabilities) = hello["capabilities"] {
            etags = capabilities.contains(.string("snapshot_etag_v1"))
        } else { etags = false }
        // `RuntimeConnection.start`: a snapshot a second after the last one's reply.
        background.append(Task { @MainActor [weak self] in
            var etag: String?
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                do {
                    guard let self, !Task.isCancelled else { return }
                    let next: RuntimeSnapshot
                    if etags {
                        switch try await client.snapshotUpdate(since: etag) {
                        case .unchanged: self.snapshotCount += 1; continue
                        case let .touches(_, tag):
                            etag = tag
                            self.snapshotCount += 1
                            continue
                        case let .changed(snapshot, tag): next = snapshot; etag = tag
                        }
                    } else { next = try await client.snapshot() }
                    guard !Task.isCancelled else { return }
                    self.sessions = next.sessions; self.snapshotCount += 1
                    registry.update(client: client, sessions: next.sessions, selected: typed)
                } catch where RuntimeClient.isAwaitingReply(error) {
                } catch { self?.drop(error.localizedDescription); return }
            }
        })
        // `HostConnection.run`'s monitor: a real round trip, then the control socket.
        let (executable, check, environment, interval, timeout) = (ssh.executable, arguments.control("check"), ssh.environment, ssh.monitorInterval, ssh.heartbeatTimeout)
        background.append(Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                do { _ = try await client.request("hello", timeout: timeout) }
                catch { self?.drop(error.localizedDescription); return }
                if await status(executable, check, environment: environment) != 0 { self?.drop("ssh's control socket stopped answering"); return }
            }
        })
        // `InspectionCoordinator.start`: activity, then half a second.
        background.append(Task { @MainActor in
            guard await client.supportsActivity() else { return }
            var cursor: String?
            while !Task.isCancelled {
                if let page = try? await client.activity(cursor: cursor) { cursor = page.nextCursor }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        })
        // `InspectionCoordinator.tick`: each of 16 tasks' Changes when 3 s have passed since its
        // last answer (the selected task's, and those whose rows are on screen), two on
        // the wire at once (`RuntimeClient`'s lane).
        let wanted = Array(([typed] + running.map(\.id).filter { $0 != typed }).prefix(16))
        background.append(Task { @MainActor in
            var finishedAt: [String: ContinuousClock.Instant] = [:]
            var pending: [String] = []
            var flying = Set<String>()
            let done = AsyncStream<String>.makeStream()
            func pump() {
                while flying.count < 2, !pending.isEmpty {
                    let id = pending.removeFirst()
                    flying.insert(id)
                    Task { @MainActor in
                        _ = try? await client.requestReply("session.changes", params: .object(["id": .string(id)]), timeout: 25)
                        done.continuation.yield(id)
                    }
                }
            }
            let finished = Task { @MainActor in
                for await id in done.stream { flying.remove(id); finishedAt[id] = .now; pump() }
            }
            defer { finished.cancel() }
            while !Task.isCancelled {
                let now = ContinuousClock.now
                for id in wanted where !pending.contains(id) && !flying.contains(id) {
                    if finishedAt[id].map({ $0.duration(to: now) >= .seconds(3) }) ?? true { pending.append(id) }
                }
                pump()
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        })
    }

    // MARK: Typing

    func transportSample() -> TeeSample? {
        guard let primary = TeeSample.read(config.tee) else { return nil }
        guard let terminal = TeeSample.read(config.tee + ".terminal") else { return primary }
        let kinds = primary.kinds.merging(terminal.kinds) { $0.merging($1, uniquingKeysWith: +) }
        return TeeSample(at: max(primary.at, terminal.at), kinds: kinds)
    }

    /// Bytes a second by what they were for, between two of the counter's samples.
    func traffic(from before: TeeSample?, to after: TeeSample?, shown: String, seconds whole: Double? = nil) -> [String: Any] {
        guard let before, let after, after.at > before.at else { return ["missing": true] }
        let seconds = whole ?? after.at - before.at
        let agents = Set(config.agents)
        var groups: [String: [String: Double]] = [:]
        for (kind, counts) in after.kinds {
            let earlier = before.kinds[kind] ?? [:]
            let parts = kind.split(separator: ":", maxSplits: 1).map(String.init)
            let method = parts[0], task = parts.count > 1 ? parts[1] : nil
            let group: String
            switch method {
            case "session.output.history": group = "terminal history"
            case "session.output.preview": group = "terminal preview"
            case "session.output.catch_up": group = "terminal catch-up probe"
            case "session.output":
                group = task == shown ? "shown terminal's output" : task.map(agents.contains) == true ? "hidden agents' output"
                    : task == config.typed ? "typed terminal's output (hidden)" : "idle terminals' output"
            case "session.input": group = "keys"
            case "session.resize": group = "resizes"
            case "session.changes": group = "Changes"
            case "snapshot": group = "snapshot"
            case "activity.read": group = "activity"
            case "hello": group = "heartbeat"
            default: group = "other"
            }
            for (field, value) in counts {
                groups[group, default: [:]][field, default: 0] += Double(value - (earlier[field] ?? 0)) / seconds
            }
        }
        var total = ["up": 0.0, "down": 0.0, "requests": 0.0]
        for value in groups.values { for field in total.keys { total[field]! += value[field] ?? 0 } }
        var result: [String: Any] = groups
        result["total"] = total
        result["seconds"] = seconds
        return result
    }

    func typing() async throws {
        let presentation = present(config.typed)
        host.bind(presentation); host.layoutSubtreeIfNeeded()
        guard presentation.isShown else { throw Failed("the typed terminal isn't shown in the off-screen window") }
        let health = ((report["connect"] as? [String: Any])?["health"] as? Bool) == true
        if health { _ = try? await client.request("runtime.health", params: .object(["reset": .bool(true)])) }
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789".utf8)
        var due: [ContinuousClock.Instant] = [], late: [Double] = []
        try begin("typing")
        PerformanceLog.shared.startRecording()
        let teeBefore = transportSample()
        let (cpuBefore, snapshotsBefore) = (mainThreadCPU(), snapshotCount)
        let pipelinedBefore = recorder.pipelinedPages
        let start = ContinuousClock.now + .milliseconds(100)
        for index in 0..<config.keys {
            let moment = start + .microseconds(Int(Double(index) * 1_000_000 / config.keysPerSecond))
            try await Task.sleep(until: moment, tolerance: .zero, clock: .continuous)
            if dropped != nil { break }
            let key = alphabet[index % alphabet.count]
            due.append(moment); late.append(milliseconds(moment.duration(to: .now)))
            recorder.keys.append(key)
            presentation.send(source: presentation.terminalView, data: [key][...])
        }
        let typedUntil = ContinuousClock.now
        // Echoes still on their way count; one that never comes is lost.
        _ = await waitUntil("echoes", seconds: 20) { self.recorder.fed.count >= due.count || self.recorder.mismatch != nil || self.dropped != nil }
        let cpuAfter = mainThreadCPU()
        let ended = ContinuousClock.now
        let log = PerformanceLog.shared.state.withLock { $0 }
        PerformanceLog.shared.stopRecording()
        try? await Task.sleep(for: .milliseconds(150))
        let teeAfter = transportSample()
        say("PHASE typing end")
        let echoed = min(recorder.fed.count, due.count)
        let typing = PerformanceGesture.typing.rawValue
        var result: [String: Any] = [
            "keys": due.count, "echoed": echoed, "lost": due.count - echoed,
            "echo_ms": stats((0..<echoed).map { milliseconds(due[$0].duration(to: self.recorder.fed[$0])) }),
            "arrived_ms": stats((0..<min(recorder.arrived.count, due.count)).map { milliseconds(due[$0].duration(to: self.recorder.arrived[$0])) }),
            "send_late_ms": stats(late),
            "seconds": milliseconds(start.duration(to: ended)) / 1000,
            "typing_seconds": milliseconds(start.duration(to: typedUntil)) / 1000,
            "snapshots": snapshotCount - snapshotsBefore,
            "pipelined_pages": recorder.pipelinedPages - pipelinedBefore,
            "app": [
                "keystroke_sent_ms": histogram(log.latencies[PerformanceLatency.keystrokeSent.rawValue]),
                "keystroke_output_ms": histogram(log.latencies[PerformanceLatency.keystrokeOutput.rawValue]),
                "keystroke_drawn_ms": histogram(log.latencies[PerformanceLatency.keystrokeDrawn.rawValue]),
            ],
            "main_thread": [
                "busy_share": (cpuAfter - cpuBefore) / max(0.001, milliseconds(start.duration(to: ended)) / 1000),
                "probe": ["n": log.probes[typing].count, "max_ms": log.probes[typing].maximum,
                          "over_16_7_ms": log.probes[typing].over(16.7), "over_50_ms": log.probes[typing].over(50)],
                "hitches": log.hitchActivities,
                "fed_bytes": log.counters[PerformanceCounter.terminalFeedBytes.rawValue],
                "fed_chunks": log.counters[PerformanceCounter.terminalFeedChunks.rawValue],
            ] as [String: Any],
            "bytes_per_second": traffic(from: teeBefore, to: teeAfter, shown: config.typed),
        ]
        if let mismatch = recorder.mismatch { result["mismatch"] = mismatch }
        report["typing"] = result
        try alive()
        if health, let value = try? await client.request("runtime.health") {
            report["health"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        }
    }

    // MARK: Resizing

    func grid(_ presentation: TerminalPresentation) -> String {
        let terminal = presentation.terminalView.getTerminal()
        return "size \(terminal.rows)x\(terminal.cols) "
    }

    func resizing() async throws {
        guard config.resizes > 0 else { return }
        try begin("resize")
        let teeBefore = transportSample()
        let presentation = present(config.resized)
        // This presentation was visited at connect and hidden for the typing phase.
        // Give it a new grid on reattach, so an older frame cannot satisfy the watch.
        let firstShownAt = ContinuousClock.now
        host.bind(presentation)
        window.setContentSize(NSSize(width: 880, height: 550)); host.layoutSubtreeIfNeeded()
        let marker = grid(presentation)
        recorder.watch = Recorder.Watch(sessionID: config.resized, marker: Data(marker.utf8))
        var previewed: ContinuousClock.Instant?
        _ = await waitUntil("reattached terminal at its new size", seconds: 30) {
            if previewed == nil, let terminal = self.host.catchUpPreview?.getTerminal(),
               (0..<terminal.rows).contains(where: { terminal.getLine(row: $0)?.translateToString().contains(marker) == true }) {
                previewed = .now
            }
            return self.recorder.watch?.fed != nil || self.dropped != nil
        }
        let shown = recorder.watch?.fed
        recorder.watch = nil
        var toRequest: [Double] = [], toAnswer: [Double] = [], toRedraw: [Double] = []
        var lost = shown == nil ? 1 : 0
        let show = shown.map { milliseconds(firstShownAt.duration(to: $0)) }
        let sizes = [NSSize(width: 820, height: 520), NSSize(width: 1000, height: 640)]
        for index in 0..<config.resizes {
            try await Task.sleep(for: .milliseconds(1500))
            try alive()
            recorder.resizeAsked = nil; recorder.resizeAnswered = nil
            recorder.resizeTarget = config.resized
            defer { recorder.resizeTarget = nil; recorder.watch = nil }
            let moment = ContinuousClock.now
            window.setContentSize(sizes[index % 2]); host.layoutSubtreeIfNeeded()
            // The host may still show the old grid while a resize settles.
            // The transport records the size that was sent to the helper.
            _ = await waitUntil("redraw at the sent size", seconds: 30) {
                self.recorder.watch?.fed != nil || self.dropped != nil
            }
            if let at = recorder.watch?.fed {
                toRedraw.append(milliseconds(moment.duration(to: at)))
                if let asked = recorder.resizeAsked { toRequest.append(milliseconds(moment.duration(to: asked))) }
                if let answered = recorder.resizeAnswered { toAnswer.append(milliseconds(moment.duration(to: answered))) }
            } else { lost += 1 }
        }
        try? await Task.sleep(for: .milliseconds(150))
        report["resize"] = [
            "first_show_ms": show as Any? ?? NSNull(),
            "first_preview_ms": previewed.map { milliseconds(firstShownAt.duration(to: $0)) } as Any? ?? NSNull(),
            "to_request_ms": stats(toRequest), "to_answer_ms": stats(toAnswer),
            "to_redraw_ms": stats(toRedraw), "lost": lost,
            "bytes_per_second": traffic(from: teeBefore, to: transportSample(), shown: config.resized),
        ] as [String: Any]
        say("PHASE resize end")
        try alive()
    }

    // MARK: Reopening (a resumed task's fresh emulator)

    func reopening() async throws {
        guard config.reopens > 0 else { return }
        try begin("reopen")
        let teeBefore = transportSample()
        var toNewest: [Double] = [], toPreview: [Double] = [], bytes: [Double] = [], previewBytes: [Double] = [], lost = 0
        var firstNewest: Double?
        for generation in 1...config.reopens {
            try await Task.sleep(for: .milliseconds(1000))
            if dropped != nil { break }
            let moment = ContinuousClock.now
            let presentation = present(config.reopened, generation: generation)
            host.bind(presentation); host.layoutSubtreeIfNeeded()
            let drew = await waitUntil("newest screen", seconds: 60, {
                if self.dropped != nil { return true }
                guard self.recorder.terminals[self.config.reopened]?.live != nil else { return false }
                let terminal = presentation.terminalView.getTerminal()
                return (0..<terminal.rows).contains { row in
                    guard let line = terminal.getLine(row: row)?.translateToString(trimRight: true) else { return false }
                    // A fixture frame or a numbered line from it must be visible.
                    return line.hasPrefix("working frame ") || line.split(separator: " ").first?.allSatisfy(\.isNumber) == true
                }
            })
            if let terminal = recorder.terminals[config.reopened] {
                if let preview = terminal.previewBytes { previewBytes.append(Double(preview)) }
                if let arrived = terminal.previewArrived { toPreview.append(milliseconds(moment.duration(to: arrived))) }
                if drew && dropped == nil {
                    let elapsed = milliseconds(moment.duration(to: .now))
                    if generation == 1 { firstNewest = elapsed }
                    toNewest.append(elapsed); bytes.append(Double(terminal.bytes))
                } else { lost += 1 }
            } else { lost += 1 }
            if dropped != nil { break }
        }
        try? await Task.sleep(for: .milliseconds(150))
        report["reopen"] = [
            "to_newest_ms": stats(toNewest), "first_newest_ms": firstNewest as Any? ?? NSNull(),
            "to_preview_ms": stats(toPreview), "history_bytes": stats(bytes), "preview_bytes": stats(previewBytes), "lost": lost,
            "bytes_per_second": traffic(from: teeBefore, to: transportSample(), shown: config.reopened),
        ] as [String: Any]
        say("PHASE reopen end")
        try alive()
    }

    // MARK: Scrolling a terminal's own history

    /// The Mac's work alone: three lines a frame up through the history and back, each
    /// frame drawn at once (into a bitmap nobody looks at, so the drawing is done within
    /// the frame and timed), while the task keeps writing.
    func scrolling() async throws {
        guard config.scrollFrames > 0 else { return }
        let presentation = present(config.scrolled, generation: config.scrolled == config.reopened ? config.reopens : 0)
        host.bind(presentation); host.layoutSubtreeIfNeeded()
        _ = await waitUntil("history", seconds: 30) { self.recorder.terminals[self.config.scrolled]?.live != nil || self.dropped != nil }
        try await Task.sleep(for: .milliseconds(500))
        let view = presentation.terminalView
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failed("the terminal can't be drawn off screen") }
        try begin("scroll")
        PerformanceLog.shared.startRecording()
        let cpuBefore = mainThreadCPU()
        var frames: [Double] = [], late: [Double] = []
        var highest = view.scrollPosition, lowest = view.scrollPosition
        let start = ContinuousClock.now
        for frame in 0..<config.scrollFrames {
            let moment = start + .microseconds(frame * 16_667)
            try await Task.sleep(until: moment, tolerance: .zero, clock: .continuous)
            let began = ContinuousClock.now
            late.append(milliseconds(moment.duration(to: began)))
            PerformanceLog.shared.note(.drag)
            if frame < config.scrollFrames / 2 { view.scrollUp(lines: 3) } else { view.scrollDown(lines: 3) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            frames.append(milliseconds(began.duration(to: .now)))
            highest = max(highest, view.scrollPosition); lowest = min(lowest, view.scrollPosition)
        }
        let ended = ContinuousClock.now
        let log = PerformanceLog.shared.state.withLock { $0 }
        PerformanceLog.shared.stopRecording()
        let drag = PerformanceGesture.drag.rawValue
        report["scroll"] = [
            "frame_ms": stats(frames), "late_ms": stats(late), "frames": frames.count,
            "over_16_7_ms": frames.filter { $0 > 16.7 }.count, "late_over_16_7_ms": late.filter { $0 > 16.7 }.count,
            "can_scroll": view.canScroll, "moved": highest - lowest,
            // The scroller's thumb is the screen's share of all lines kept.
            "history_lines": view.scrollThumbsize > 0 ? Int((Double(view.getTerminal().rows) / Double(view.scrollThumbsize)).rounded()) : 0,
            "busy_share": (mainThreadCPU() - cpuBefore) / max(0.001, milliseconds(start.duration(to: ended)) / 1000),
            "probe": ["n": log.probes[drag].count, "max_ms": log.probes[drag].maximum, "over_16_7_ms": log.probes[drag].over(16.7)],
            "hitches": log.hitchActivities,
        ] as [String: Any]
        say("PHASE scroll end")
    }

    func close() async {
        for task in background { task.cancel() }
        registry.dispose()
        client?.disconnect()
        if let master, master.isRunning {
            _ = await status(ssh.executable, arguments.control("exit"), environment: ssh.environment)
            if master.isRunning { master.terminate() }
        }
        window?.close()
    }
}

@main
@MainActor
struct MeasureSSHTyping {
    static func main() async {
        let arguments = CommandLine.arguments
        if arguments.count >= 4, arguments[1] == "--tee" { Tee.run(statsPath: arguments[2], command: Array(arguments[3...])) }
        guard arguments.count == 2, let data = FileManager.default.contents(atPath: arguments[1]) else {
            FileHandle.standardError.write(Data("usage: measure-ssh-typing CONFIG.json (see scripts/measure_ssh_typing.py)\n".utf8)); exit(2)
        }
        let config: Config
        do {
            let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
            config = try decoder.decode(Config.self, from: data)
        } catch { FileHandle.standardError.write(Data("config: \(error)\n".utf8)); exit(2) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let run = Run(config)
        // Off screen, so nothing is shown to the user; ordered in, it draws and counts as visible.
        // Borderless: AppKit puts a titled window on a screen as it is made.
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = TerminalHostView(frame: window.contentView!.bounds)
        window.contentView = host
        window.orderFront(nil)
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
            window.close(); FileHandle.standardError.write(Data("the measurement's window would show on a screen\n".utf8)); exit(2)
        }
        run.window = window; run.host = host
        var failure: String?
        do {
            try await run.connect()
            try await run.typing()
            try await run.resizing()
            try await run.reopening()
            try await run.scrolling()
        } catch is Dropped {
        } catch { failure = "\(error)" }
        // Each message once, with how often it came (a dropped connection fails every request after it).
        var counts: [String: Int] = [:], order: [String] = []
        for error in run.recorder.errors { if counts[error] == nil { order.append(error) }; counts[error, default: 0] += 1 }
        run.report["errors"] = order.prefix(12).map { counts[$0]! > 1 ? "\($0) (\(counts[$0]!) times)" : $0 }
        if var dropped = run.dropped {
            // What the channel carried over the connection's whole life.
            dropped["bytes_per_second"] = run.traffic(from: TeeSample(at: 0, kinds: [:]), to: run.transportSample(), shown: config.typed, seconds: dropped["after_s"] as? Double)
            run.report["dropped"] = dropped
        }
        if let failure { run.report["failed"] = failure }
        await run.close()
        let json = (try? JSONSerialization.data(withJSONObject: printable(run.report), options: [.sortedKeys])) ?? Data("{}".utf8)
        say("REPORT " + String(decoding: json, as: UTF8.self))
        exit(failure == nil ? 0 : 1)
    }
}
