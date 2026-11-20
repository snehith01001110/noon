import Foundation

/// SP0: what the app knows about itself when the report is saved. Counts only:
/// never a project's name or path, a prompt or a terminal's output.
public struct PerformanceReportContext: Sendable {
    public var configuration: String
    public var appVersion: String
    public var build: String
    public var projects: Int
    public var tasks: Int
    public var runningTasks: Int
    public init(configuration: String, appVersion: String, build: String, projects: Int, tasks: Int, runningTasks: Int) {
        self.configuration = configuration; self.appVersion = appVersion; self.build = build
        self.projects = projects; self.tasks = tasks; self.runningTasks = runningTasks
    }
}

/// The saved report: `perf-<date>.json` (this, encoded) and `perf-<date>.txt` (`text`).
/// Field names are what the SP tickets and the checklist's performance routine cite.
public struct PerformanceReport: Codable, Sendable, Equatable {
    public struct Histogram: Codable, Sendable, Equatable {
        public var count: Int
        public var p50: Double?
        public var p95: Double?
        public var max: Double
        public var mean: Double?
        /// Bucket upper bounds in ms ("+inf" for the last) and their counts.
        public var buckets: [String: Int]
    }
    public struct Probe: Codable, Sendable, Equatable {
        public var seconds: Double
        public var probes: Int
        public var over_16_7_ms: Int
        public var over_33_ms: Int
        public var over_50_ms: Int
        public var over_100_ms: Int
        public var over_250_ms: Int
    }
    public struct CPU: Codable, Sendable, Equatable {
        public var samples: Int
        public var app_percent: Double?
        public var runtime_percent: Double?
        public var idle_samples: Int
        public var idle_app_percent: Double?
        public var idle_runtime_percent: Double?
        /// Idle samples are taken with the 8 ms probe off (it runs only around gestures).
        public var idle_note = "idle samples: no gesture and the main-thread probe off for the whole 5 s"

        /// Every 5 s sample: seconds since recording began, app %, runtime %, idle.
        public var series: [[Double]]
    }
    public struct Bar: Codable, Sendable, Equatable {
        public var bar: String
        public var measured: String
        public var target: String
        /// "pass", "fail", or "not measured".
        public var status: String
    }

    public var schema = 1
    public var saved: String
    public var configuration: String
    public var app_version: String
    public var build: String
    public var macos: String
    public var processors: Int
    public var projects: Int
    public var tasks: Int
    public var running_tasks: Int
    /// Whether "Start Recording Performance" was on, and since when the counts run.
    public var recording: Bool
    public var duration_seconds: Double
    public var counters: [String: Int]
    /// While recording: the counters by gesture (idle, typing, drag, zoom, switch, launch).
    public var counters_by_gesture: [String: [String: Int]]
    public var gesture_seconds: [String: Double]
    public var latencies_ms: [String: Histogram]
    /// The runtime client's decode of each reply, by the method's prefix.
    public var decode_ms: [String: Histogram]
    /// The 8 ms main-thread probe while recording, by gesture.
    public var main_thread_probe: [String: Probe]
    /// The innermost labelled work (MainThreadActivity) when a probe waited over 16.7 ms.
    public var hitch_activities: [String: Int]
    public var launch: [String: Double]
    public var cpu: CPU
    public var bars: [Bar]
    /// PL1: the last task starts, newest first (absent from reports before it).
    public var starts: [Start]? = nil
}

extension PerformanceLog {
    /// The report of everything counted since launch or since recording began.
    public func report(_ context: PerformanceReportContext, now: Date = Date()) -> PerformanceReport {
        let snapshot = state.withLock { $0 }
        let duration = Self.milliseconds(snapshot.sinceInstant.duration(to: clock.now)) / 1000
        let counterCount = PerformanceCounter.allCases.count
        var byGesture: [String: [String: Int]] = [:]
        if snapshot.recording || snapshot.gestureSeconds.contains(where: { $0 > 0 }) {
            for gesture in PerformanceGesture.allCases {
                var counts: [String: Int] = [:]
                for counter in PerformanceCounter.allCases {
                    let value = snapshot.gestureCounters[gesture.rawValue * counterCount + counter.rawValue]
                    if value > 0 { counts[counter.name] = value }
                }
                byGesture[gesture.name] = counts
            }
        }
        var probes: [String: PerformanceReport.Probe] = [:]
        for gesture in PerformanceGesture.allCases where snapshot.probes[gesture.rawValue].count > 0 {
            let probe = snapshot.probes[gesture.rawValue]
            probes[gesture.name] = .init(seconds: Self.two(snapshot.gestureSeconds[gesture.rawValue]), probes: probe.count,
                                         over_16_7_ms: probe.over(16.7), over_33_ms: probe.over(33.3), over_50_ms: probe.over(50),
                                         over_100_ms: probe.over(100), over_250_ms: probe.over(250))
        }
        var launch: [String: Double] = [:]
        for moment in PerformanceLaunchStamp.allCases { if let value = snapshot.launch[moment.rawValue] { launch[moment.name] = Self.two(value) } }
        let idle = snapshot.cpu.filter(\.idle)
        let cpu = PerformanceReport.CPU(
            samples: snapshot.cpu.count, app_percent: Self.mean(snapshot.cpu.map(\.app)),
            runtime_percent: Self.mean(snapshot.cpu.compactMap(\.runtime)), idle_samples: idle.count,
            idle_app_percent: Self.mean(idle.map(\.app)), idle_runtime_percent: Self.mean(idle.compactMap(\.runtime)),
            series: snapshot.cpu.map { [Self.two($0.seconds), Self.two($0.app), Self.two($0.runtime ?? -1), $0.idle ? 1 : 0] })
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let formatter = ISO8601DateFormatter()
        var report = PerformanceReport(
            saved: formatter.string(from: now), configuration: context.configuration, app_version: context.appVersion, build: context.build,
            macos: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            processors: ProcessInfo.processInfo.activeProcessorCount,
            projects: context.projects, tasks: context.tasks, running_tasks: context.runningTasks,
            recording: snapshot.recording, duration_seconds: Self.two(duration),
            counters: Dictionary(uniqueKeysWithValues: PerformanceCounter.allCases.map { ($0.name, snapshot.counters[$0.rawValue]) }),
            counters_by_gesture: byGesture,
            gesture_seconds: Self.gestureSeconds(snapshot, duration: duration),
            latencies_ms: Dictionary(uniqueKeysWithValues: PerformanceLatency.allCases.map { ($0.name, Self.summary(snapshot.latencies[$0.rawValue])) }),
            decode_ms: snapshot.decodes.mapValues(Self.summary),
            main_thread_probe: probes, hitch_activities: snapshot.hitchActivities, launch: launch, cpu: cpu, bars: [])
        report.bars = Self.bars(report)
        let stamps = taskStarts
        if !stamps.isEmpty { report.starts = PerformanceReport.starts(stamps: stamps, timings: []) }
        return report
    }

    /// Seconds per gesture from the probe, which runs only around gestures; idle is
    /// the rest of the recording.
    static func gestureSeconds(_ state: State, duration: Double) -> [String: Double] {
        var seconds: [String: Double] = [:]
        for gesture in PerformanceGesture.allCases where gesture != .idle && state.gestureSeconds[gesture.rawValue] > 0 {
            seconds[gesture.name] = two(state.gestureSeconds[gesture.rawValue])
        }
        if state.recording || !seconds.isEmpty { seconds[PerformanceGesture.idle.name] = two(max(0, duration - seconds.values.reduce(0, +))) }
        return seconds
    }

    static func summary(_ histogram: PerformanceHistogram) -> PerformanceReport.Histogram {
        var buckets: [String: Int] = [:]
        for (index, count) in histogram.buckets.enumerated() where count > 0 {
            buckets[index < PerformanceHistogram.bounds.count ? "le_\(PerformanceHistogram.bounds[index])" : "le_inf"] = count
        }
        return .init(count: histogram.count, p50: histogram.quantile(0.5).map(two), p95: histogram.quantile(0.95).map(two),
                     max: two(histogram.maximum), mean: histogram.count > 0 ? two(histogram.total / Double(histogram.count)) : nil,
                     buckets: buckets)
    }

    static func two(_ value: Double) -> Double { (value * 100).rounded() / 100 }
    static func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : two(values.reduce(0, +) / Double(values.count)) }

    /// The speed bars (the SP sprint's targets, November 10), filled.
    static func bars(_ report: PerformanceReport) -> [PerformanceReport.Bar] {
        typealias Bar = PerformanceReport.Bar
        func ms(_ value: Double?) -> String { value.map { String(format: "%.1f ms", $0) } ?? "–" }
        func status(_ measured: Bool, _ pass: Bool) -> String { measured ? (pass ? "pass" : "fail") : "not measured" }
        var bars: [Bar] = []
        let output = report.latencies_ms[PerformanceLatency.keystrokeOutput.name]
        bars.append(Bar(bar: "Keystroke → first output bytes received", measured: "p50 \(ms(output?.p50)), p95 \(ms(output?.p95)) (n \(output?.count ?? 0))",
                        target: "p50 ≤ 20 ms, p95 ≤ 35 ms",
                        status: status((output?.count ?? 0) >= 20, (output?.p50 ?? .infinity) <= 20 && (output?.p95 ?? .infinity) <= 35)))
        let drawn = report.latencies_ms[PerformanceLatency.keystrokeDrawn.name]
        bars.append(Bar(bar: "Keystroke → glyph drawn", measured: "p95 \(ms(drawn?.p95)) (n \(drawn?.count ?? 0))", target: "p95 ≤ 33 ms",
                        status: status((drawn?.count ?? 0) >= 20, (drawn?.p95 ?? .infinity) <= 33)))
        let dragSeconds = report.gesture_seconds["drag"] ?? 0
        let dragPasses = report.counters_by_gesture["drag"]?[PerformanceCounter.bodyContentView.name] ?? 0
        let dragRate = dragSeconds > 0 ? Double(dragPasses) / dragSeconds * 5 : nil
        bars.append(Bar(bar: "Divider drag: window redraws per 5 s drag", measured: dragRate.map { String(format: "%.0f (%d in %.1f s)", $0, dragPasses, dragSeconds) } ?? "–",
                        target: "0", status: status(dragSeconds >= 2, dragPasses == 0)))
        let dragProbe = report.main_thread_probe["drag"]
        let dragShare = dragProbe.map { $0.probes > 0 ? Double($0.over_16_7_ms) / Double($0.probes) * 100 : 0 }
        bars.append(Bar(bar: "Divider drag: frames over 16.7 ms", measured: dragShare.map { String(format: "%.1f %%", $0) } ?? "–",
                        target: "≤ 3 %", status: status(dragSeconds >= 2, (dragShare ?? .infinity) <= 3)))
        let switching = report.latencies_ms[PerformanceLatency.taskSwitch.name]
        let blank = report.counters[PerformanceCounter.terminalSwitchBlankDraws.name] ?? 0
        bars.append(Bar(bar: "Task switch: click → terminal drawn with its content",
                        measured: "p95 \(ms(switching?.p95)), blank draws \(blank) (n \(switching?.count ?? 0))", target: "≤ 50 ms, no blank frame",
                        status: status((switching?.count ?? 0) >= 5, (switching?.p95 ?? .infinity) <= 50 && blank == 0)))
        let idleSeconds = report.gesture_seconds["idle"] ?? 0
        let idlePasses = report.counters_by_gesture["idle"]?[PerformanceCounter.bodyContentView.name] ?? 0
        let idleRate = idleSeconds > 0 ? Double(idlePasses) / idleSeconds * 60 : nil
        bars.append(Bar(bar: "Idle: window redraws per minute", measured: idleRate.map { String(format: "%.1f (%d in %.0f s)", $0, idlePasses, idleSeconds) } ?? "–",
                        target: "≤ 2", status: status(idleSeconds >= 30, (idleRate ?? .infinity) <= 2)))
        let idleCPU = "app \(report.cpu.idle_app_percent.map { String(format: "%.1f %%", $0) } ?? "–"), runtime \(report.cpu.idle_runtime_percent.map { String(format: "%.1f %%", $0) } ?? "–")"  // user-text: internal
        let idleMeasured = report.cpu.idle_samples >= 6 && report.cpu.idle_app_percent != nil && report.cpu.idle_runtime_percent != nil
        bars.append(Bar(bar: "Idle CPU, app + runtime (\(Plural.count(report.tasks, "task")))", measured: idleCPU, target: "≤ 2 % + ≤ 1 %",  // user-text: internal
                        status: status(idleMeasured && report.running_tasks < 20,
                                       (report.cpu.idle_app_percent ?? .infinity) <= 2 && (report.cpu.idle_runtime_percent ?? .infinity) <= 1)))
        let total = (report.cpu.idle_app_percent ?? 0) + (report.cpu.idle_runtime_percent ?? 0)
        bars.append(Bar(bar: "20 working agents, idle CPU", measured: report.running_tasks >= 20 ? String(format: "%.1f %% (%d running)", total, report.running_tasks) : "–",
                        target: "≤ 6 %", status: status(idleMeasured && report.running_tasks >= 20, total <= 6)))
        let minutes = report.main_thread_probe.values.reduce(0) { $0 + $1.seconds } / 60
        let over50 = report.main_thread_probe.values.reduce(0) { $0 + $1.over_50_ms }
        let over100 = report.main_thread_probe.values.reduce(0) { $0 + $1.over_100_ms }
        bars.append(Bar(bar: "Main-thread stalls per minute", measured: minutes > 0 ? String(format: "%.1f over 50 ms, %.1f over 100 ms", Double(over50) / minutes, Double(over100) / minutes) : "–",
                        target: "0 over 100 ms; ≤ 3 over 50 ms", status: status(minutes >= 1, over100 == 0 && Double(over50) / max(minutes, 1) <= 3)))
        let snapshot = report.launch[PerformanceLaunchStamp.snapshot.name]
        bars.append(Bar(bar: "Launch → projects and tasks visible", measured: ms(snapshot), target: "≤ 1.0 s",
                        status: status(snapshot != nil, (snapshot ?? .infinity) <= 1000)))
        let terminal = report.launch[PerformanceLaunchStamp.terminal.name]
        bars.append(Bar(bar: "Launch → selected terminal shows its replay", measured: ms(terminal), target: "≤ 1.5 s",
                        status: status(terminal != nil, (terminal ?? .infinity) <= 1500)))
        let largest = report.decode_ms.max { $0.value.max < $1.value.max }
        bars.append(Bar(bar: "A 6 MB map page's decode delays a terminal reply by",
                        measured: largest.map { "offline (measure_client_decode.sh); largest decode here \(ms($0.value.max)) (\($0.key))" } ?? "offline (measure_client_decode.sh)",
                        target: "≤ 5 ms", status: "not measured"))
        return bars
    }

    /// The report as text: the bars table first, then what it rests on.
    public static func text(_ report: PerformanceReport) -> String {
        var lines = ["Noon performance report, \(report.saved)",
                     "Noon \(report.app_version) (\(report.build)), \(report.configuration), macOS \(report.macos), \(report.processors) cores",
                     "\(Plural.count(report.projects, "project")), \(Plural.count(report.tasks, "task")) (\(report.running_tasks) running); "
                        + (report.recording ? "recorded for" : "counted since launch,") + String(format: " %.0f s", report.duration_seconds), "",
                     "| Bar | Measured | Target | Status |", "| --- | --- | --- | --- |"]
        lines += report.bars.map { "| \($0.bar) | \($0.measured) | \($0.target) | \($0.status) |" }
        lines += ["", "Counters:"] + report.counters.sorted { $0.key < $1.key }.map { "  \($0.key) \($0.value)" }
        lines += ["", "Latencies (ms):"] + report.latencies_ms.sorted { $0.key < $1.key }.map {
            "  \($0.key): n \($0.value.count), p50 \($0.value.p50.map { "\($0)" } ?? "–"), p95 \($0.value.p95.map { "\($0)" } ?? "–"), max \($0.value.max)"
        }
        lines += ["", "Launch (ms after the process started):"] + report.launch.sorted { $0.key < $1.key }.map { "  \($0.key) \($0.value)" }
        if let starts = report.starts, !starts.isEmpty {
            // PL1: each start, newest first: the runtime's phases and the app's stamps.
            lines += ["", "Task starts (newest first):"] + starts.map { start in
                let phases = (start.phase_order ?? []).compactMap { name in start.phases_s?[name].map { "\(name) \($0)" } }
                let app = [start.row_shown_ms.map { "row \($0) ms" }, start.terminal_first_frame_ms.map { "terminal \($0) ms" }].compactMap { $0 }
                return "  \(start.provider ?? "?"): " + (start.runtime_total_s.map { "\($0) s" } ?? "not timed by the runtime")  // user-text: internal
                    + (phases.isEmpty ? "" : " (" + phases.joined(separator: ", ") + ")")
                    + (app.isEmpty ? "" : "; from Return: " + app.joined(separator: ", "))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Keeps the newest `keep` report pairs in `directory` (Logs/: one per quit while recording).
    public static func prune(_ directory: URL, keep: Int = 5) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let reports = names.filter { $0.hasPrefix("perf-") && $0.hasSuffix(".json") }.sorted()
        for name in reports.dropLast(keep) {
            let base = directory.appendingPathComponent(String(name.dropLast(5)))
            try? FileManager.default.removeItem(at: base.appendingPathExtension("json"))
            try? FileManager.default.removeItem(at: base.appendingPathExtension("txt"))
        }
    }

    /// `perf-<date>.json` and `.txt` in `directory`; returns the JSON file.
    @discardableResult
    public static func write(_ report: PerformanceReport, to directory: URL, now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = directory.appendingPathComponent("perf-\(formatter.string(from: now))")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = base.appendingPathExtension("json")
        try encoder.encode(report).write(to: json, options: .atomic)
        try Data(text(report).utf8).write(to: base.appendingPathExtension("txt"), options: .atomic)
        return json
    }
}
