import Foundation
import Testing
@testable import AtlasCore

private let context = PerformanceReportContext(configuration: "Release", appVersion: "0.2.0", build: "3",
                                               projects: 2, tasks: 10, runningTasks: 5)

@Suite(.serialized)
struct PerformanceLogTests {
    @Test func countersCountAlwaysAndSplitByGestureOnlyWhileRecording() {
        let log = PerformanceLog(processStart: Date())
        log.count(.bodyContentView)
        log.count(.terminalFeedBytes, by: 4096)
        var report = log.report(context)
        #expect(report.counters["body.ContentView"] == 1)
        #expect(report.counters["terminal.feed.bytes"] == 4096)
        #expect(report.counters_by_gesture.isEmpty)
        #expect(report.recording == false)

        log.startRecording(); defer { log.stopRecording() }
        report = log.report(context)
        #expect(report.counters["body.ContentView"] == 0, "Start recording resets the counters")
        log.stamp(.terminal)  // launch over: events count as idle
        log.count(.bodyAgentTaskRow)
        log.note(.drag)
        log.count(.bodyContentView); log.count(.bodyContentView)
        report = log.report(context)
        #expect(report.counters["body.ContentView"] == 2)
        #expect(report.counters_by_gesture["drag"]?["body.ContentView"] == 2)
        #expect(report.counters_by_gesture["idle"]?["body.AgentTaskRow"] == 1)
        #expect(report.counters_by_gesture["idle"]?["body.ContentView"] == nil)
    }

    @Test func histogramsBucketAndKeepPercentiles() {
        var histogram = PerformanceHistogram(capacity: 4)
        for value in [0.5, 10, 20, 40, 300, 2000] { histogram.record(value) }
        #expect(histogram.count == 6)
        #expect(histogram.maximum == 2000)
        #expect(histogram.buckets[0] == 1)                                   // ≤ 1
        #expect(histogram.buckets[PerformanceHistogram.bounds.count] == 1)  // > 1000
        #expect(histogram.over(16.7) == 4)
        #expect(histogram.over(100) == 2)
        // The last four values only: 20, 40, 300, 2000.
        #expect(histogram.quantile(0.5) == 300)
        #expect(histogram.quantile(0) == 20)
        #expect(PerformanceHistogram(capacity: 0).quantile(0.5) == nil)
    }

    @Test func latenciesSwitchesAndLaunchStampsAreRecorded() {
        let log = PerformanceLog(processStart: Date().addingTimeInterval(-0.2))
        log.record(.keystrokeOutput, since: ContinuousClock.now - .milliseconds(30))
        log.beginSwitch(to: "task-b")
        log.terminalWillDraw(sessionID: "task-a", hasContent: true)   // the old task: ignored
        log.terminalWillDraw(sessionID: "task-b", hasContent: false)  // blank first
        log.terminalWillDraw(sessionID: "task-b", hasContent: false)  // one blank counted per switch
        log.terminalWillDraw(sessionID: "task-b", hasContent: true)
        log.terminalWillDraw(sessionID: "task-b", hasContent: true)   // closed already
        log.stamp(.snapshot); log.stamp(.snapshot)
        let report = log.report(context)
        let output = report.latencies_ms["terminal.keystroke.output"]
        #expect(output?.count == 1)
        #expect((output?.p50 ?? 0) >= 30)
        #expect(report.latencies_ms["terminal.switch.drawn"]?.count == 1)
        #expect(report.counters["terminal.switch.blank_draws"] == 1)
        // From the process's start (200 ms ago), once each.
        #expect((report.launch["first_snapshot_ms"] ?? 0) >= 200)
        #expect(report.launch["terminal_drawn_ms"] != nil)
        #expect(report.launch["window_shown_ms"] == nil)
    }

    @Test @MainActor func storePublishesAreCountedByOrigin() {
        let log = PerformanceLog(processStart: Date())
        // SP4b: a sub-model's publish is its own, never the store's.
        log.subModelPublished(.publishWorkspace)
        log.subModelPublished(.publishInspection)
        MainThreadActivity.run("activity") { log.storePublished() }
        MainThreadActivity.run("refresh") { log.storePublished() }
        log.storePublished()
        let counters = log.report(context).counters
        #expect(counters["publish.WorkspaceModel"] == 1)
        #expect(counters["publish.InspectionCoordinator"] == 1)
        #expect(counters["publish.AtlasStore.inspection"] == nil)
        #expect(counters["publish.AtlasStore.activity"] == 1)
        #expect(counters["publish.AtlasStore.snapshot"] == 1)
        #expect(counters["publish.AtlasStore.own"] == 1)
    }

    @Test func theProbeAndDecodesFillTheirSections() async throws {
        let log = PerformanceLog(processStart: Date())
        log.startRecording(); defer { log.stopRecording() }
        log.stamp(.terminal)
        log.recordProbe(.milliseconds(5), activity: nil)
        log.recordProbe(.milliseconds(60), activity: "terminal output")
        log.recordProbe(.milliseconds(120), activity: nil)
        log.recordDecode(prefix: "session", milliseconds: 0.3)
        log.recordDecode(prefix: "architecture", milliseconds: 700)
        try await Task.sleep(for: .milliseconds(100))
        let report = log.report(context)
        let idle = try #require(report.main_thread_probe["idle"])
        #expect(idle.probes >= 3)
        #expect(idle.over_50_ms >= 2 && idle.over_100_ms >= 1)
        #expect(report.hitch_activities["terminal output"] == 1)
        #expect(report.decode_ms["architecture"]?.max == 700)
        #expect(report.decode_ms["session"]?.count == 1)
    }

    @Test func cpuSamplesReadThisProcess() {
        #expect(PerformanceLog.cpuNanoseconds(getpid()) != nil)
        let log = PerformanceLog(processStart: Date())
        log.runtimeProcessID = getpid()
        log.startRecording(); defer { log.stopRecording() }
        log.sampleCPU(); log.sampleCPU()
        let cpu = log.report(context).cpu
        #expect(cpu.samples >= 1)
        #expect(cpu.app_percent != nil && cpu.runtime_percent != nil)
        #expect(cpu.series.first?.count == 4)
    }

    @Test func theReportHasItsShapeAndNoPathPromptOrOutput() throws {
        let log = PerformanceLog(processStart: Date())
        log.startRecording(); defer { log.stopRecording() }
        log.beginSwitch(to: "6f1c2a3e-0000-4000-8000-000000000001")
        log.terminalWillDraw(sessionID: "6f1c2a3e-0000-4000-8000-000000000001", hasContent: true)
        log.feed(bytes: 12)
        let report = log.report(context)
        let data = try JSONEncoder().encode(report)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["schema", "saved", "configuration", "app_version", "build", "macos", "processors", "projects", "tasks",
                    "running_tasks", "recording", "duration_seconds", "counters", "counters_by_gesture", "gesture_seconds",
                    "latencies_ms", "decode_ms", "main_thread_probe", "hitch_activities", "launch", "cpu", "bars"] {
            #expect(object[key] != nil, "missing \(key)")
        }
        #expect(Set((object["counters"] as? [String: Int])?.keys ?? [:].keys) == Set(PerformanceCounter.allCases.map(\.name)))
        #expect(report.bars.count == 12)
        #expect(report.bars.allSatisfy { ["pass", "fail", "not measured"].contains($0.status) })
        // Counts only: no session identity, path, or home folder anywhere.
        let json = String(decoding: data, as: UTF8.self)
        let text = PerformanceLog.text(report)
        for forbidden in ["6f1c2a3e", NSHomeDirectory(), "/Users/", "/private/"] {
            #expect(!json.contains(forbidden) && !text.contains(forbidden), "\(forbidden) in the report")
        }
        #expect(text.contains("| Keystroke → first output bytes received |"))
        let decoded = try JSONDecoder().decode(PerformanceReport.self, from: data)
        #expect(decoded == report)
    }

    @Test func theProbeRunsOnlyAroundGesturesSoIdleCPUExcludesIt() async throws {
        let log = PerformanceLog(processStart: Date().addingTimeInterval(-60))
        log.stamp(.terminal)  // launch over
        log.startRecording(); defer { log.stopRecording() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!log.isProbing, "idle: no probe")
        log.note(.drag)
        #expect(log.isProbing)
        // A gesture's hold (250 ms) and the probe's tail (1 s) later, it stops by itself.
        // The probe's answers need this process's main queue, which a test may not serve: stop it directly then.
        for _ in 0..<40 where log.isProbing {
            try await Task.sleep(for: .milliseconds(100))
            if !log.isProbing { break }
            log.recordProbe(.milliseconds(1), activity: nil)
        }
        #expect(!log.isProbing)
        let report = log.report(context)
        #expect(report.gesture_seconds["idle"] != nil)
        #expect(report.cpu.idle_note.contains("probe off"))
    }

    /// The probe takes a last answer as it stops; the next gesture must not count from it.
    /// On the main actor, so the main queue that answers the probe is served.
    @MainActor @Test func theTimeBetweenTwoGesturesIsNotTheSecondOnes() async throws {
        let log = PerformanceLog(processStart: Date().addingTimeInterval(-60))
        log.stamp(.terminal)  // launch over
        log.startRecording(); defer { log.stopRecording() }
        log.note(.typing)
        for _ in 0..<200 where log.isProbing { try await Task.sleep(for: .milliseconds(50)) }
        try #require(!log.isProbing)
        let first = log.report(context).gesture_seconds["typing"] ?? 0
        #expect(first > 0.5, "the probe wasn't answered: \(first) s")
        try await Task.sleep(for: .seconds(2))
        log.note(.typing)
        try await Task.sleep(for: .milliseconds(100))
        let both = log.report(context).gesture_seconds["typing"] ?? 0
        #expect(both - first < 1.5, "the gap counted as typing: \(first) s, then \(both) s")
    }

    @Test func logsKeepTheNewestFiveReports() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perf-prune-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for index in 0..<8 {
            for ext in ["json", "txt"] { try Data().write(to: directory.appendingPathComponent("perf-2026110\(index)-000000.\(ext)")) }
        }
        try Data().write(to: directory.appendingPathComponent("runtime.log"))
        PerformanceLog.prune(directory, keep: 5)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(names.count == 11)
        #expect(names.first == "perf-20261103-000000.json")
        #expect(names.contains("runtime.log"))
    }

    @Test func writingMakesTheJSONAndTextFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("perf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let report = PerformanceLog(processStart: Date()).report(context)
        let json = try PerformanceLog.write(report, to: directory)
        #expect(json.lastPathComponent.hasPrefix("perf-") && json.pathExtension == "json")
        #expect(FileManager.default.fileExists(atPath: json.deletingPathExtension().appendingPathExtension("txt").path))
    }
}
