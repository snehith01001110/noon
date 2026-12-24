import Darwin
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
/// `interval` from a thread of its own; the main thread stamps its answer, so
/// a busy watchdog never counts, and the clock stops while the Mac sleeps.
/// A thread, not a dispatch queue: in the freeze of December 23 the process's
/// idle worker threads had been suspended, and a queue's timer went with them
/// (scripts/test_stall_watch.sh). An answer later than `threshold` is a stall, reported with its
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

    private let clock = SuspendingClock()
    private let threshold: Duration, sampleAfter: Duration, interval: Duration
    private let ping: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let activityName: @Sendable () -> String?
    private let report: @Sendable (Stall) -> Void
    private let sample: (@Sendable (String?) -> Void)?
    /// Every answer's wait, with the activity when it passed `threshold` (SP0's probe).
    private let observe: (@Sendable (Duration, String?) -> Void)?
    /// The main thread's last answer. It only stamps it: a report never runs, or is waited for, there.
    private let answer = OSAllocatedUnfairLock<(sent: SuspendingClock.Instant, at: SuspendingClock.Instant)?>(initialState: nil)
    /// Held for a whole turn, reports included: once `stop()` returns, nothing more is reported.
    private let turn = NSLock()
    // Touched only while holding `turn`.
    private var run: UInt?
    private var runs: UInt = 0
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
        turn.withLock {
            guard run == nil else { return }
            runs += 1
            run = runs
            let thread = Thread { [weak self, interval, runs] in
                let step = Self.ticks(interval)
                var next = mach_absolute_time()
                while autoreleasepool(invoking: { self?.tick(runs) == true }) {
                    next = max(next + step, mach_absolute_time())
                    mach_wait_until(next)
                }
            }
            thread.name = "dev.thenoonlight.atlas.watchdog"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    /// Its thread ends by itself within `interval`.
    public func stop() {
        turn.withLock {
            guard run != nil else { return }
            takeAnswer()
            run = nil; sent = nil
        }
    }

    /// One look; false once this run was stopped.
    private func tick(_ run: UInt) -> Bool {
        turn.withLock {
            guard self.run == run else { return false }
            takeAnswer()
            let now = clock.now
            guard let sent else {
                sent = now; activity = nil; sampled = false
                ping { [answer, clock] in
                    let answeredAt = clock.now  // on the main thread
                    answer.withLock { $0 = (now, answeredAt) }
                }
                return true
            }
            let waited = sent.duration(to: now)
            if waited >= threshold, activity == nil { activity = activityName() }
            if waited >= sampleAfter, !sampled {
                sampled = true
                let name = activity ?? activityName()
                report(Stall(seconds: Self.seconds(waited), activity: name, ongoing: true))
                sample?(name)
            }
            return true
        }
    }

    /// Reports the ping's wait if the main thread has answered it.
    private func takeAnswer() {
        guard let sent, let answered = answer.withLock({ $0 }), answered.sent == sent else { return }
        self.sent = nil
        let waited = sent.duration(to: answered.at)
        observe?(waited, waited >= threshold ? activity : nil)
        guard waited >= threshold else { return }
        report(Stall(seconds: Self.seconds(waited), activity: activity ?? activityName()))
    }

    private static func ticks(_ duration: Duration) -> UInt64 {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return UInt64(max(0, seconds(duration)) * 1e9 * Double(base.denom) / Double(base.numer))
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// Writes stalls into the app's log (`Logs/runtime.log`, the file Help → Reveal
/// Logs shows) and keeps a few samples of long ones beside it (PF2). Samples
/// come from `/usr/bin/sample`; when macOS refuses one, the log says so. A stall
/// is written, and its sample started, on the caller's thread (the watchdog's), so
/// that a freeze is told also when no worker thread is there to do it.
public final class StallRecorder: @unchecked Sendable {
    public static let sampleLimit = 3
    public static let sampleSpacing: TimeInterval = 600

    private let log: RuntimeLogFile
    private let lock = NSLock()
    /// Only for the summary's delay. Its own queue, not a global one: a busy pool can't hold it up.
    private let summaries = DispatchQueue(label: "dev.thenoonlight.atlas.stalls", qos: .utility)
    private let processID: Int32
    private let sampler: URL
    private let summaryInterval: TimeInterval
    // Touched only while holding `lock`, as is `log`.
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
        lock.withLock {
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
                summaries.asyncAfter(deadline: .now() + summaryInterval) { [self] in
                    lock.withLock { writeSummary() }
                }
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
        let place = activity.map { " (in \($0))" } ?? ""
        let chosen: URL? = lock.withLock {
            let now = Date()
            if let lastSample, now.timeIntervalSince(lastSample) < Self.sampleSpacing { return nil }
            lastSample = now
            guard FileManager.default.fileExists(atPath: log.directory.path) else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            return log.directory.appendingPathComponent("stall-\(formatter.string(from: now)).txt")
        }
        guard let file = chosen else { return }
        let process = Process()
        process.executableURL = sampler
        process.arguments = [String(processID), "3", "-file", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [self] finished in
            let saved = finished.terminationStatus == 0 && FileManager.default.fileExists(atPath: file.path)
            lock.withLock {
                log.note(saved ? "sampled the stall\(place) into \(file.lastPathComponent)"
                               : "couldn't sample the stall\(place) (sample exited \(finished.terminationStatus))")
                prune()
            }
        }
        do { try process.run() } catch {
            lock.withLock { log.note("couldn't sample the stall\(place): \(error.localizedDescription)") }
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

    /// Waits until a write under way is done (tests).
    func drain() { lock.withLock {} }
}
