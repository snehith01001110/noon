import AtlasCore
import Darwin
import Foundation
import JavaScriptCore

/// The helper's request loop. Requests are read on the calling thread and laid out on a
/// worker thread; a second request that arrives while one is running is refused with
/// `busy`. A native watchdog answers `deadline` and exits the process if a layout
/// overruns, so no JavaScript (not even `for (;;) {}`) can hold the helper past it.
public final class HelperServer: @unchecked Sendable {
    private let host: ELKHost
    private let hooksEnabled: Bool
    private let environment: String
    private let worker = DispatchQueue(label: "dev.atlas.layout.worker")
    private let lock = NSLock()
    /// Guarded by `lock`: the request being laid out, or nil.
    private var active: Int?

    public init(host: ELKHost, hooksEnabled: Bool) {
        self.host = host
        self.hooksEnabled = hooksEnabled
        let jsc = Bundle(identifier: "com.apple.JavaScriptCore")?.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        environment = "jsc=\(jsc);os=\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    /// Serves until standard input closes.
    public func run() -> Never {
        var framer = LineFramer(limit: SceneLayoutLimits.maxInputBytes)
        var header: Data?
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(0, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { worker.sync {}; exit(0) }
            let lines: [Data]
            do { lines = try framer.append(Data(buffer[0 ..< count])) } catch {
                reply(LayoutHelperProtocol.Reply(id: 0, status: .error, code: "protocol", message: "request line exceeds the input limit"))
                exit(65)
            }
            for line in lines {
                guard let pendingHeader = header else { header = line; continue }
                header = nil
                accept(header: pendingHeader, payload: line)
            }
        }
    }

    private func accept(header: Data, payload: Data) {
        let request: LayoutHelperProtocol.Request
        do { request = try LayoutHelperProtocol.Request.decode(header) } catch {
            reply(LayoutHelperProtocol.Reply(id: 0, status: .error, code: "protocol", message: "unreadable request header: \(error)"))
            return
        }
        let admitted = lock.withLock { () -> Bool in
            guard active == nil else { return false }
            active = request.id
            return true
        }
        guard admitted else {
            reply(LayoutHelperProtocol.Reply(id: request.id, status: .error, code: "busy", message: "another layout is in progress"))
            return
        }
        worker.async { [self] in serve(request, payload: payload) }
    }

    private func serve(_ request: LayoutHelperProtocol.Request, payload: Data) {
        let started = Date()
        let deadline = started.addingTimeInterval(Double(request.deadlineMilliseconds) / 1_000)
        let hook = hooksEnabled ? request.hook : nil
        if hook == .processHang {
            // Test hook: stop answering and ignore SIGTERM; only the client's SIGKILL ends this.
            signal(SIGTERM, SIG_IGN)
            while true { sleep(60) }
        }
        armWatchdog(request.id, deadline: deadline)
        if hook == .crash { exit(70) }
        if hook == .javaScriptHang { host.hang() }
        if hook == .engineFailure {
            finish(request.id, LayoutHelperProtocol.Reply(id: request.id, status: .error, code: "layout-error", message: "test hook",
                                                          maxResidentBytes: Self.peakResidentBytes()))
            return
        }
        let original: SceneLayoutInput, scene: ValidatedScene
        do {
            original = try SceneLayoutInput.decode(payload)
            scene = try SceneValidator.validate(original)
        } catch {
            // Only input problems use `invalid-scene`; the client does not fall back for them.
            finish(request.id, LayoutHelperProtocol.Reply(id: request.id, status: .error, code: "invalid-scene", message: String(describing: error)))
            return
        }
        do {
            let ordering = request.order == .asGiven ? ELKGraph.Ordering.asGiven(scene, original: original) : .canonical(scene)
            let graph = try ELKGraph.json(for: scene, ordering: ordering)
            let result = try host.layout(graph, deadline: deadline)
            let geometry = try ELKGraph.geometry(from: result, scene: scene, environment: environment)
            let bytes = try geometry.canonicalJSON()
            finish(request.id, LayoutHelperProtocol.Reply(id: request.id, status: .ok, layoutMilliseconds: Date().timeIntervalSince(started) * 1_000,
                                                          maxResidentBytes: Self.peakResidentBytes()), geometry: bytes)
        } catch let error as SceneLayoutError {
            // ELK's output failed SM01 validation: an engine problem, not an input problem.
            finish(request.id, LayoutHelperProtocol.Reply(id: request.id, status: .error, code: "invalid-geometry", message: error.description,
                                                          maxResidentBytes: Self.peakResidentBytes()))
        } catch let error as ELKGraph.ConversionError {
            finish(request.id, LayoutHelperProtocol.Reply(id: request.id, status: .error, code: "invalid-geometry", message: error.description,
                                                          maxResidentBytes: Self.peakResidentBytes()))
        } catch let error as ELKHost.HostError {
            finish(request.id, LayoutHelperProtocol.Reply(id: request.id, status: .error, code: error.code, message: error.description,
                                                          maxResidentBytes: Self.peakResidentBytes()))
        } catch {
            finish(request.id, LayoutHelperProtocol.Reply(id: request.id, status: .error, code: "layout-error", message: String(describing: error),
                                                          maxResidentBytes: Self.peakResidentBytes()))
        }
    }

    /// Strict, zero-leeway timer on its own queue; JavaScript cannot block it. (A default
    /// `asyncAfter` fired up to ~7% late, past the client's reply margin at long deadlines.)
    private var watchdog: DispatchSourceTimer?

    private func armWatchdog(_ id: Int, deadline: Date) {
        let delay = max(0, deadline.timeIntervalSinceNow)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "dev.atlas.layout.watchdog", qos: .userInteractive))
        timer.schedule(deadline: .now() + delay, leeway: .nanoseconds(0))
        lock.withLock { watchdog?.cancel(); watchdog = timer }
        timer.setEventHandler { [self] in
            // Check and answer under one lock hold, so a finishing layout cannot also reply.
            lock.lock()
            guard active == id else { lock.unlock(); return }
            active = nil
            var bytes = LayoutHelperProtocol.Reply(id: id, status: .error, code: "deadline",
                                                   message: "layout passed its deadline; the helper is exiting").statusLine()
            bytes.append(10)
            Self.write(bytes)
            _exit(75)
        }
        timer.resume()
    }

    private func finish(_ id: Int, _ status: LayoutHelperProtocol.Reply, geometry: Data? = nil) {
        lock.withLock {
            // The watchdog may already have answered this request.
            guard active == id else { return }
            active = nil
            watchdog?.cancel()
            watchdog = nil
            var bytes = status.statusLine()
            bytes.append(10)
            if let geometry { bytes.append(geometry); bytes.append(10) }
            Self.write(bytes)
        }
    }

    private func reply(_ status: LayoutHelperProtocol.Reply) {
        lock.withLock {
            var bytes = status.statusLine()
            bytes.append(10)
            Self.write(bytes)
        }
    }

    private static func write(_ data: Data) {
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(1, buffer.baseAddress! + offset, buffer.count - offset)
                if written > 0 { offset += written } else if written < 0 && errno == EINTR { continue } else { exit(74) }
            }
        }
    }

    static func peakResidentBytes() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Int(usage.ru_maxrss) // bytes on macOS
    }
}
