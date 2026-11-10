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
/// `interval` from a queue of its own; the main thread stamps its answer, so
/// a busy watchdog queue never counts, and the clock stops while the Mac
/// sleeps. An answer later than `threshold` is a stall, reported with its
/// length and what the main thread was doing when it crossed the threshold.
/// A stall still going after `sampleAfter` is reported at once as ongoing
/// (a freeze that never ends still leaves a line) and asks for one sample.
public final class MainThreadWatchdog: @unchecked Sendable {
    public struct Stall: Sendable, Equatable {
        public let seconds: Double
        public let activity: String?
        /// Still not answering (reported at `sampleAfter`).
        public var ongoing = false
    }

    private let queue = DispatchQueue(label: "dev.thenoonlight.atlas.watchdog", qos: .userInitiated)
    private let clock = SuspendingClock()
    private let threshold: Duration, sampleAfter: Duration, interval: Duration
    private let ping: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let activityName: @Sendable () -> String?
    private let report: @Sendable (Stall) -> Void
    private let sample: (@Sendable (String?) -> Void)?
    /// Every answer's wait, with the activity when it passed `threshold` (SP0's probe).
    private let observe: (@Sendable (Duration, String?) -> Void)?
    // Touched only on `queue`.
    private var timer: DispatchSourceTimer?
    private var sent: SuspendingClock.Instant?
    private var activity: String?
    private var sampled = false

    public init(threshold: Duration = .milliseconds(250), sampleAfter: Duration = .seconds(2),
                interval: Duration = .milliseconds(100),
                ping: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
                activityName: @escaping @Sendable () -> String? = { MainThreadActivity.name },
                report: @escaping @Sendable (Stall) -> Void, sample: (@Sendable (String?) -> Void)? = nil,
                observe: (@Sendable (Duration, String?) -> Void)? = nil) {
        self.threshold = threshold; self.sampleAfter = sampleAfter; self.interval = interval
        self.ping = ping; self.activityName = activityName; self.report = report; self.sample = sample; self.observe = observe
    }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let nanoseconds = Int(interval.components.seconds * 1_000_000_000 + interval.components.attoseconds / 1_000_000_000)
            timer.schedule(deadline: .now(), repeating: .nanoseconds(nanoseconds), leeway: .nanoseconds(min(10_000_000, nanoseconds / 2)))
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
            let clock = clock
            ping { [weak self] in
                let answeredAt = clock.now  // on the main thread
                guard let self else { return }
                queue.async { self.answered(sentAt: now, at: answeredAt) }
            }
            return
        }
        let waited = sent.duration(to: now)
        if waited >= threshold, activity == nil { activity = activityName() }
        if waited >= sampleAfter, !sampled {
            sampled = true
            let name = activity ?? activityName()
            report(Stall(seconds: Self.seconds(waited), activity: name, ongoing: true))
            sample?(name)
        }
    }

    private func answered(sentAt: SuspendingClock.Instant, at answeredAt: SuspendingClock.Instant) {
        guard sent == sentAt else { return }
        sent = nil
        let waited = sentAt.duration(to: answeredAt)
        observe?(waited, waited >= threshold ? activity : nil)
        guard waited >= threshold else { return }
        report(Stall(seconds: Self.seconds(waited), activity: activity ?? activityName()))
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// Writes stalls into the app's log (`Logs/runtime.log`, the file Help → Reveal
/// Logs shows) and keeps a few samples of long ones beside it (PF2). Samples
/// come from `/usr/bin/sample`; when macOS refuses one, the log says so.
public final class StallRecorder: @unchecked Sendable {
    public static let sampleLimit = 3
    public static let sampleSpacing: TimeInterval = 600

    private let log: RuntimeLogFile
    private let queue = DispatchQueue(label: "dev.thenoonlight.atlas.stalls", qos: .utility)
    private let processID: Int32
    private let sampler: URL
    private let summaryInterval: TimeInterval
    private var lastSample: Date?
    // Stalls under a second, written as one line per `summaryInterval` so
    // frequent short ones never push the task history out of the log.
    private var shortCount = 0
    private var shortLongest: MainThreadWatchdog.Stall?
    private var summaryScheduled = false

    public init(dataDirectory: URL, processID: Int32 = ProcessInfo.processInfo.processIdentifier,
                sampler: URL = URL(fileURLWithPath: "/usr/bin/sample"), summaryInterval: TimeInterval = 10) {
        log = RuntimeLogFile(dataDirectory: dataDirectory)
        self.processID = processID
        self.sampler = sampler
        self.summaryInterval = summaryInterval
    }

    public var directory: URL { log.directory }

    public func record(_ stall: MainThreadWatchdog.Stall) {
        queue.async { [self] in
            let place = stall.activity.map { " (in \($0))" } ?? ""
            if stall.ongoing {
                log.note(String(format: "main thread not answering for %.2f s so far", stall.seconds) + place)
            } else if stall.seconds >= 1 {
                log.note(String(format: "main thread stalled %.2f s", stall.seconds) + place)
            } else {
                shortCount += 1
                if stall.seconds > (shortLongest?.seconds ?? 0) { shortLongest = stall }
                guard !summaryScheduled else { return }
                summaryScheduled = true
                queue.asyncAfter(deadline: .now() + summaryInterval) { [self] in writeSummary() }
            }
        }
    }

    private func writeSummary() {
        summaryScheduled = false
        guard shortCount > 0, let longest = shortLongest else { return }
        let place = longest.activity.map { " (in \($0))" } ?? ""
        log.note(shortCount == 1
            ? String(format: "main thread stalled %.2f s", longest.seconds) + place
            : String(format: "main thread stalled %d times under 1 s in %.0f s, longest %.2f s", shortCount, summaryInterval, longest.seconds) + place)
        shortCount = 0; shortLongest = nil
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
                    let place = activity.map { " (in \($0))" } ?? ""
                    log.note(saved ? "sampled the stall\(place) into \(file.lastPathComponent)"
                                   : "couldn't sample the stall\(place) (sample exited \(finished.terminationStatus))")
                    prune()
                }
            }
            do { try process.run() } catch {
                log.note("couldn't sample the stall\(activity.map { " (in \($0))" } ?? ""): \(error.localizedDescription)")
            }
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
