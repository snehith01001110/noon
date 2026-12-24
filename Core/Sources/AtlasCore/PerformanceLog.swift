import Darwin
import Foundation
import os

/// SP0: what the speed sprint's bars need, counted while Noon runs. Views and the
/// store bump counters, the terminal stamps a keystroke's echo and a task switch, the
/// runtime client times each reply's decode. Help → "Save Performance Report…"
/// writes them out (`PerformanceReport`). Counters and histograms are fixed arrays
/// behind one unfair lock (decodes and the probe arrive off the main thread):
/// recording an event allocates nothing. "Start Recording Performance" resets them
/// and turns on what costs more: the 8 ms main-thread probe, the gesture split and
/// the CPU samples. Nothing recorded names a project, a file, a prompt or output.
public enum PerformanceCounter: Int, CaseIterable, Sendable {
    case bodyContentView, bodyAgentTaskRow, bodySessionInspector, bodyWorkspaceCanvasView
    /// Publishes. SP4b: the store no longer forwards its sub-models, so each sub-model's
    /// own publish is counted under its name (`publish.WorkspaceModel` …), and
    /// `publish.AtlasStore.*` is the store's own: while applying a snapshot, an activity
    /// page, or anything else (`own`).
    case publishWorkspace, publishWorkbench, publishInspection, publishActivity, publishReviews
    case publishFiles, publishRecovery, publishMap, publishSnapshot, publishOwn
    case terminalFeedChunks, terminalFeedBytes
    /// A switched-to terminal drawn without text before its first draw with text.
    case terminalSwitchBlankDraws
    /// SP4a: the Tasks list's rows container (its rows count `bodyAgentTaskRow`).
    case bodyTaskList
    /// SP7: frames of the window's one pulse clock (none while nothing pulses or the
    /// window is hidden).
    case pulseClockFrames
    /// PL8: Changes' whole-change scroll (its rows are lazy and counted nowhere).
    case bodyChangesScroll

    public var name: String {
        switch self {
        case .bodyContentView: "body.ContentView"
        case .bodyAgentTaskRow: "body.AgentTaskRow"
        case .bodySessionInspector: "body.SessionInspector"
        case .bodyWorkspaceCanvasView: "body.WorkspaceCanvasView"
        case .publishWorkspace: "publish.WorkspaceModel"
        case .publishWorkbench: "publish.WorkbenchModel"
        case .publishInspection: "publish.InspectionCoordinator"
        case .publishActivity: "publish.AtlasStore.activity"
        case .publishReviews: "publish.SessionReviewModel"
        case .publishFiles: "publish.FilesModel"
        case .publishRecovery: "publish.WorkspaceRecoveryModel"
        case .publishMap: "publish.ArchitectureMapController"
        case .publishSnapshot: "publish.AtlasStore.snapshot"
        case .publishOwn: "publish.AtlasStore.own"
        case .terminalFeedChunks: "terminal.feed.chunks"
        case .terminalFeedBytes: "terminal.feed.bytes"
        case .terminalSwitchBlankDraws: "terminal.switch.blank_draws"
        case .bodyTaskList: "body.TaskList"
        case .pulseClockFrames: "pulse.clock.frames"
        case .bodyChangesScroll: "body.ChangesScroll"
        }
    }
}

/// What the user is doing, set by the views and the terminal that start it.
public enum PerformanceGesture: Int, CaseIterable, Sendable {
    case idle, typing, drag, zoom, taskSwitch, launch
    public var name: String { self == .taskSwitch ? "switch" : "\(self)" }
    /// How long one event keeps the gesture current.
    var hold: Duration {
        switch self {
        case .typing: .seconds(1)
        case .drag: .milliseconds(250)
        case .zoom: .milliseconds(500)
        case .taskSwitch: .seconds(1)
        case .idle, .launch: .zero
        }
    }
}

public enum PerformanceLatency: Int, CaseIterable, Sendable {
    /// From the first key of a burst to: its `session.input` answered, the first output
    /// page asked for after that, the next draw of the fed output.
    case keystrokeSent, keystrokeOutput, keystrokeDrawn
    /// From a task's selection to its terminal's first draw with text.
    case taskSwitch

    public var name: String {
        switch self {
        case .keystrokeSent: "terminal.keystroke.sent"
        case .keystrokeOutput: "terminal.keystroke.output"
        case .keystrokeDrawn: "terminal.keystroke.drawn"
        case .taskSwitch: "terminal.switch.drawn"
        }
    }
}

public enum PerformanceLaunchStamp: Int, CaseIterable, Sendable {
    case window, snapshot, terminal
    public var name: String {
        switch self {
        case .window: "window_shown_ms"
        case .snapshot: "first_snapshot_ms"
        case .terminal: "terminal_drawn_ms"
        }
    }
}

/// Milliseconds in fixed buckets, and the last `capacity` values for percentiles.
public struct PerformanceHistogram: Sendable, Equatable {
    /// Upper bounds (ms, inclusive); one more bucket holds the rest.
    public static let bounds: [Double] = [1, 2, 4, 8, 16.7, 33.3, 50, 100, 250, 500, 1000]
    public private(set) var buckets: [Int]
    public private(set) var count = 0
    public private(set) var total = 0.0
    public private(set) var maximum = 0.0
    private var samples: [Double]
    private var next = 0

    public init(capacity: Int = 1024) {
        buckets = [Int](repeating: 0, count: Self.bounds.count + 1)
        samples = []
        samples.reserveCapacity(capacity)
        self.capacity = capacity
    }
    private let capacity: Int

    public mutating func record(_ milliseconds: Double) {
        let value = max(0, milliseconds)
        var index = 0
        while index < Self.bounds.count, value > Self.bounds[index] { index += 1 }
        buckets[index] += 1
        count += 1; total += value; maximum = max(maximum, value)
        guard capacity > 0 else { return }
        if samples.count < capacity { samples.append(value) } else { samples[next] = value }
        next = (next + 1) % capacity
    }

    /// The `q` quantile (0–1) of the kept values, nil with none kept.
    public func quantile(_ q: Double) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))]
    }

    /// How many values were over `milliseconds` (a bucket bound).
    public func over(_ milliseconds: Double) -> Int {
        zip([0] + Self.bounds, buckets).filter { $0.0 >= milliseconds }.reduce(0) { $0 + $1.1 }
    }
}

public final class PerformanceLog: @unchecked Sendable {
    public static let shared = PerformanceLog()
    /// One process sample every 5 s while recording.
    public static let cpuInterval: Duration = .seconds(5)
    static let cpuCapacity = 720

    struct CPUSample: Sendable, Equatable {
        var seconds: Double, app: Double, runtime: Double?, idle: Bool
    }

    struct State: Sendable {
        var counters = [Int](repeating: 0, count: PerformanceCounter.allCases.count)
        var gestureCounters = [Int](repeating: 0, count: PerformanceCounter.allCases.count * PerformanceGesture.allCases.count)
        // Each its own storage (`map`, not `repeating:`), so recording never copies one.
        var latencies = PerformanceLatency.allCases.map { _ in PerformanceHistogram() }
        var decodes: [String: PerformanceHistogram] = [:]
        var probes = PerformanceGesture.allCases.map { _ in PerformanceHistogram(capacity: 0) }
        var gestureSeconds = [Double](repeating: 0, count: PerformanceGesture.allCases.count)
        var hitchActivities: [String: Int] = [:]
        var deadlines = [ContinuousClock.Instant?](repeating: nil, count: PerformanceGesture.allCases.count)
        var lastActive: ContinuousClock.Instant?
        var lastProbe: ContinuousClock.Instant?
        var recording = false
        /// The fine probe runs only around gestures (`armProbe`); idle CPU is sampled
        /// with it off since `probeOffSince`.
        var probeRunning = false
        var probeOffSince: ContinuousClock.Instant?
        var since: Date
        var sinceInstant: ContinuousClock.Instant
        var switching: (start: ContinuousClock.Instant, sessionID: String, blank: Bool)?
        var launch = [Double?](repeating: nil, count: PerformanceLaunchStamp.allCases.count)
        var cpu: [CPUSample] = []
        var cpuLast: (at: ContinuousClock.Instant, app: UInt64, runtime: UInt64?, runtimePID: Int32?)?
    }

    let clock = ContinuousClock()
    let state: OSAllocatedUnfairLock<State>
    /// The process's start, for the launch stamps.
    public let processStart: Date
    let launchStartInstant: ContinuousClock.Instant
    /// The runtime's process, for its CPU share (set by the app).
    public var runtimeProcessID: Int32? {
        get { runtimeLock.withLock { $0 } }
        set { runtimeLock.withLock { $0 = newValue } }
    }
    private let runtimeLock = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    /// PL1: the last starts' stamps (TaskStartTiming.swift).
    let startStamps = OSAllocatedUnfairLock(initialState: TaskStartStamps())
    private let sampling = DispatchQueue(label: "dev.thenoonlight.atlas.performance", qos: .utility)
    private var probe: MainThreadWatchdog?
    private var cpuTimer: DispatchSourceTimer?

    init(processStart: Date = PerformanceLog.processStartDate() ?? Date()) {
        let now = ContinuousClock().now
        self.processStart = processStart
        launchStartInstant = now - .milliseconds(Int(max(0, Date().timeIntervalSince(processStart)) * 1000))
        state = OSAllocatedUnfairLock(initialState: State(since: Date(), sinceInstant: now))
    }

    // MARK: Events

    /// A view's body ran (`let _ = PerformanceLog.pass(.contentView)`).
    @inline(__always) public static func pass(_ counter: PerformanceCounter) { shared.count(counter) }

    public func count(_ counter: PerformanceCounter, by amount: Int = 1) {
        state.withLock { state in
            state.counters[counter.rawValue] &+= amount
            guard state.recording else { return }
            let gesture = Self.gesture(state, at: clock.now, launchStart: launchStartInstant)
            state.gestureCounters[gesture.rawValue * PerformanceCounter.allCases.count + counter.rawValue] &+= amount
        }
    }

    /// A sub-model published (SP4b: observed directly by its views, never forwarded
    /// through the store), counted under its name.
    public func subModelPublished(_ model: PerformanceCounter) { count(model) }

    /// The store's own `objectWillChange`.
    public func storePublished() {
        switch MainThreadActivity.name {
        case "refresh": count(.publishSnapshot)
        case "activity": count(.publishActivity)
        default: count(.publishOwn)
        }
    }

    public func feed(bytes: Int) {
        count(.terminalFeedChunks)
        count(.terminalFeedBytes, by: bytes)
    }

    public func note(_ gesture: PerformanceGesture) {
        guard gesture != .idle, gesture != .launch else { return }
        let now = clock.now
        state.withLock { state in
            let until = now + gesture.hold
            state.deadlines[gesture.rawValue] = until
            state.lastActive = max(state.lastActive ?? until, until)
        }
        armProbe()
    }

    public func record(_ latency: PerformanceLatency, since start: ContinuousClock.Instant) {
        let milliseconds = Self.milliseconds(start.duration(to: clock.now))
        state.withLock { $0.latencies[latency.rawValue].record(milliseconds) }
    }

    /// One reply's decode on the runtime client's queue, by its method's prefix.
    public func recordDecode(prefix: String, milliseconds: Double) {
        state.withLock { state in
            if state.decodes[prefix] == nil { state.decodes[prefix] = PerformanceHistogram(capacity: 256) }
            state.decodes[prefix]?.record(milliseconds)
        }
    }

    /// A task was selected: closed by its terminal's first draw with text.
    public func beginSwitch(to sessionID: String) {
        let now = clock.now
        note(.taskSwitch)
        state.withLock { $0.switching = (now, sessionID, false) }
    }

    /// A terminal is about to draw (`viewWillDraw`).
    public func terminalWillDraw(sessionID: String?, hasContent: Bool) {
        let now = clock.now
        // PL1: a starting task's terminal's first frame with text.
        if hasContent, let sessionID { startStamps.withLock { $0.terminalFrame(sessionID, at: now) } }
        state.withLock { state in
            if hasContent, state.launch[PerformanceLaunchStamp.terminal.rawValue] == nil {
                state.launch[PerformanceLaunchStamp.terminal.rawValue] = Self.milliseconds(launchStartInstant.duration(to: now))
            }
            guard let switching = state.switching, switching.sessionID == sessionID else { return }
            if switching.start.duration(to: now) > .seconds(5) { state.switching = nil; return }
            if hasContent {
                state.latencies[PerformanceLatency.taskSwitch.rawValue].record(Self.milliseconds(switching.start.duration(to: now)))
                state.switching = nil
                state.deadlines[PerformanceGesture.taskSwitch.rawValue] = nil
            } else if !switching.blank {
                state.counters[PerformanceCounter.terminalSwitchBlankDraws.rawValue] += 1
                state.switching?.blank = true
            }
        }
    }

    /// The first time each launch moment happens in this process.
    public func stamp(_ moment: PerformanceLaunchStamp) {
        let now = clock.now
        state.withLock { state in
            guard state.launch[moment.rawValue] == nil else { return }
            state.launch[moment.rawValue] = Self.milliseconds(launchStartInstant.duration(to: now))
        }
    }

    // MARK: Recording

    public var isRecording: Bool { state.withLock { $0.recording } }

    /// How long the fine probe keeps running after the last gesture.
    static let probeTail: Duration = .seconds(1)

    /// Resets every counter and starts the CPU samples; the probe runs during the
    /// launch and each gesture only.
    public func startRecording() {
        let now = clock.now
        state.withLock { state in
            let launch = state.launch
            state = State(since: Date(), sinceInstant: now)
            state.launch = launch
            state.recording = true
            state.probeOffSince = now
        }
        sampling.sync {
            endProbe()
            cpuTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: sampling)
            timer.schedule(deadline: .now(), repeating: .seconds(5), leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.sampleCPU() }
            timer.resume()
            cpuTimer = timer
        }
        if Self.gesture(state.withLock { $0 }, at: now, launchStart: launchStartInstant) == .launch { armProbe() }
    }

    public func stopRecording() {
        state.withLock { $0.recording = false; $0.probeRunning = false }
        sampling.sync {
            endProbe()
            cpuTimer?.cancel(); cpuTimer = nil
        }
    }

    /// Starts the 8 ms probe while recording, if it isn't running (a gesture began).
    /// About 125 wakes a second: it runs only until `probeTail` after the gesture.
    func armProbe() {
        let start = state.withLock { state -> Bool in
            guard state.recording, !state.probeRunning else { return false }
            state.probeRunning = true
            return true
        }
        guard start else { return }
        sampling.async { [weak self] in
            guard let self, probe == nil, state.withLock({ $0.recording && $0.probeRunning }) else { return }
            let watchdog = MainThreadWatchdog(threshold: .microseconds(16_700), sampleAfter: .seconds(1_000_000), interval: .milliseconds(8),
                                              report: { _ in }, observe: { [weak self] waited, activity in self?.recordProbe(waited, activity: activity) })
            watchdog.start()
            probe = watchdog
        }
    }

    /// Stops the probe once no gesture has been current for `probeTail`.
    func disarmProbe() {
        sampling.async { [weak self] in
            guard let self else { return }
            let now = clock.now
            let stop = state.withLock { state -> Bool in
                guard state.probeRunning, Self.gesture(state, at: now, launchStart: launchStartInstant) == .idle,
                      (state.lastActive ?? state.sinceInstant) + Self.probeTail <= now else { return false }
                state.probeRunning = false; state.probeOffSince = now
                return true
            }
            if stop { endProbe() }
        }
    }

    /// On `sampling`. The probe takes a last answer as it stops, which `recordProbe` notes:
    /// cleared after it, so the next probe's gesture doesn't count from there.
    private func endProbe() {
        probe?.stop(); probe = nil
        state.withLock { $0.lastProbe = nil }
    }

    public var isProbing: Bool { state.withLock { $0.probeRunning } }

    func recordProbe(_ waited: Duration, activity: String?) {
        let now = clock.now
        let milliseconds = Self.milliseconds(waited)
        let idle = state.withLock { state -> Bool in
            guard state.recording else { return false }
            let gesture = Self.gesture(state, at: now, launchStart: launchStartInstant)
            state.probes[gesture.rawValue].record(milliseconds)
            if let last = state.lastProbe { state.gestureSeconds[gesture.rawValue] += Self.milliseconds(last.duration(to: now)) / 1000 }
            state.lastProbe = now
            if milliseconds > 16.7 { state.hitchActivities[activity ?? "unlabelled", default: 0] += 1 }
            return gesture == .idle && (state.lastActive ?? state.sinceInstant) + Self.probeTail <= now
        }
        if idle { disarmProbe() }
    }

    /// CPU time of the app and the runtime since the last sample, as a share of one core.
    func sampleCPU() {
        let now = clock.now
        let pid = runtimeProcessID
        guard let app = Self.cpuNanoseconds(getpid()) else { return }
        let runtime = pid.flatMap(Self.cpuNanoseconds)
        state.withLock { state in
            defer { state.cpuLast = (now, app, runtime, pid) }
            guard state.recording, let last = state.cpuLast else { return }
            let wall = Self.milliseconds(last.at.duration(to: now)) * 1_000_000
            guard wall > 0 else { return }
            let runtimeShare: Double? = if let runtime, let previous = last.runtime, last.runtimePID == pid, runtime >= previous {
                Double(runtime - previous) / wall * 100
            } else { nil }
            // Idle: no gesture and the probe off for the whole window, so its wakes aren't counted.
            let idle = (state.lastActive.map { $0 < last.at } ?? true) && !state.probeRunning
                && (state.probeOffSince.map { $0 <= last.at } ?? false)
                && Self.gesture(state, at: last.at, launchStart: launchStartInstant) == .idle
            let sample = CPUSample(seconds: Self.milliseconds(state.sinceInstant.duration(to: now)) / 1000,
                                   app: Double(app &- last.app) / wall * 100, runtime: runtimeShare, idle: idle)
            if state.cpu.count >= Self.cpuCapacity { state.cpu.removeFirst() }
            state.cpu.append(sample)
        }
    }

    // MARK: Helpers

    static func gesture(_ state: State, at now: ContinuousClock.Instant, launchStart: ContinuousClock.Instant) -> PerformanceGesture {
        for gesture in [PerformanceGesture.taskSwitch, .drag, .zoom, .typing] {
            if let until = state.deadlines[gesture.rawValue], until > now { return gesture }
        }
        if state.launch[PerformanceLaunchStamp.terminal.rawValue] == nil, launchStart.duration(to: now) < .seconds(20) { return .launch }
        return .idle
    }

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// User and system CPU time of a process (ns), nil when macOS refuses.
    static func cpuNanoseconds(_ pid: Int32) -> UInt64? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard status == 0 else { return nil }
        // The times are in Mach absolute units (not nanoseconds on Apple silicon).
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = info.ri_user_time &+ info.ri_system_time
        return ticks &* UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
    }

    /// When this process started (the kernel's record), for the launch stamps.
    public static func processStartDate() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }
}
