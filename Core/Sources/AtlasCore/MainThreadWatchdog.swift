import Foundation
import os

/// What the main thread is busy with, for stall reports (PF2). Hot paths wrap
/// their work in `MainThreadActivity.run("name") { … }`; Instruments shows the
/// same names as signpost intervals ("MainThread").
public enum MainThreadActivity {
    private static let current = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static let signposter = OSSignposter(subsystem: "dev.thenoonlight.atlas", category: "MainThread")

    @discardableResult
    public static func run<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let label = "\(name)"
        let previous = current.withLock { now in
            let previous = now
            now = label
            return previous
        }
        let interval = signposter.beginInterval(name)
        defer {
            signposter.endInterval(name, interval)
            current.withLock { $0 = previous }
        }
        return try body()
    }

    /// The innermost labelled work running now, if any.
    public static var name: String? { current.withLock { $0 } }
}

/// Notices when the main thread stops answering (PF2). It is pinged every
/// `interval` from a queue of its own; an answer later than `threshold` is a
/// stall, reported with its length and what the main thread was doing when
/// it crossed the threshold. A stall still going after `sampleAfter` asks for
/// one sample of the app while it is stuck.
public final class MainThreadWatchdog: @unchecked Sendable {
    public struct Stall: Sendable, Equatable {
        public let seconds: Double
        public let activity: String?
    }

    private let queue = DispatchQueue(label: "dev.thenoonlight.atlas.watchdog", qos: .utility)
    private let clock = ContinuousClock()
    private let threshold: Duration, sampleAfter: Duration, interval: Duration
    private let ping: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let activityName: @Sendable () -> String?
    private let report: @Sendable (Stall) -> Void
    private let sample: (@Sendable (String?) -> Void)?
    // Touched only on `queue`.
    private var timer: DispatchSourceTimer?
    private var sent: ContinuousClock.Instant?
    private var activity: String?
    private var sampled = false

    public init(threshold: Duration = .milliseconds(250), sampleAfter: Duration = .seconds(2),
                interval: Duration = .milliseconds(100),
                ping: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
                activityName: @escaping @Sendable () -> String? = { MainThreadActivity.name },
                report: @escaping @Sendable (Stall) -> Void, sample: (@Sendable (String?) -> Void)? = nil) {
        self.threshold = threshold; self.sampleAfter = sampleAfter; self.interval = interval
        self.ping = ping; self.activityName = activityName; self.report = report; self.sample = sample
    }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let nanoseconds = Int(interval.components.seconds * 1_000_000_000 + interval.components.attoseconds / 1_000_000_000)
            timer.schedule(deadline: .now(), repeating: .nanoseconds(nanoseconds), leeway: .milliseconds(10))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    public func stop() {
        queue.sync { timer?.cancel(); timer = nil; sent = nil }
    }

    private func tick() {
        let now = clock.now
        guard let sent else {
            sent = now; activity = nil; sampled = false
            ping { [weak self] in self?.queue.async { self?.answered(sentAt: now) } }
            return
        }
        let waited = sent.duration(to: now)
        if waited >= threshold, activity == nil { activity = activityName() }
        if waited >= sampleAfter, !sampled {
            sampled = true
            sample?(activity ?? activityName())
        }
    }

    private func answered(sentAt: ContinuousClock.Instant) {
        guard sent == sentAt else { return }
        sent = nil
        let waited = sentAt.duration(to: clock.now)
        guard waited >= threshold else { return }
        let seconds = Double(waited.components.seconds) + Double(waited.components.attoseconds) / 1e18
        report(Stall(seconds: seconds, activity: activity ?? activityName()))
    }
}

/// Writes stalls into the app's log (`Logs/runtime.log`, the file Help → Reveal
/// Logs shows) and keeps a few samples of long ones beside it (PF2). Samples
/// come from `/usr/bin/sample`, which can read Atlas only in a debuggable
/// (Debug) build; elsewhere the log line says none was taken.
public final class StallRecorder: @unchecked Sendable {
    public static let sampleLimit = 3
    public static let sampleSpacing: TimeInterval = 600

    private let log: RuntimeLogFile
    private let queue = DispatchQueue(label: "dev.thenoonlight.atlas.stalls", qos: .utility)
    private let processID: Int32
    private let sampler: URL
    private var lastSample: Date?

    public init(dataDirectory: URL, processID: Int32 = ProcessInfo.processInfo.processIdentifier,
                sampler: URL = URL(fileURLWithPath: "/usr/bin/sample")) {
        log = RuntimeLogFile(dataDirectory: dataDirectory)
        self.processID = processID
        self.sampler = sampler
    }

    public var directory: URL { log.directory }

    public func record(_ stall: MainThreadWatchdog.Stall) {
        let text = String(format: "main thread stalled %.2f s", stall.seconds)
            + (stall.activity.map { " (in \($0))" } ?? "")
        queue.async { [self] in log.note(text) }
    }

    /// Samples the app for 3 s into `Logs/stall-<time>.txt`, at most once every
    /// ten minutes, keeping the newest three.
    public func sample(during activity: String?) {
        queue.async { [self] in
            let now = Date()
            if let lastSample, now.timeIntervalSince(lastSample) < Self.sampleSpacing { return }
            lastSample = now
            guard FileManager.default.fileExists(atPath: log.directory.path) else { return }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let file = log.directory.appendingPathComponent("stall-\(formatter.string(from: now)).txt")
            let process = Process()
            process.executableURL = sampler
            process.arguments = [String(processID), "3", "-file", file.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [self] finished in
                let saved = finished.terminationStatus == 0 && FileManager.default.fileExists(atPath: file.path)
                queue.async { [self] in
                    log.note(saved ? "sampled the stall\(activity.map { " (in \($0))" } ?? "") into \(file.lastPathComponent)"
                                   : "couldn't sample the stall (sample exited \(finished.terminationStatus))")
                    prune()
                }
            }
            do { try process.run() } catch { log.note("couldn't sample the stall: \(error.localizedDescription)") }
        }
    }

    /// Only the newest `sampleLimit` stall samples stay.
    func prune() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: log.directory.path)) ?? []
        let samples = names.filter { $0.hasPrefix("stall-") && $0.hasSuffix(".txt") }.sorted()
        for name in samples.dropLast(Self.sampleLimit) {
            try? FileManager.default.removeItem(at: log.directory.appendingPathComponent(name))
        }
    }

    /// Waits until queued writes are done (tests).
    func drain() { queue.sync {} }
}
