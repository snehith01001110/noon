import Foundation
import Testing
@testable import AtlasCore

/// Collects what the watchdog reports, from its queue.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var stalls: [MainThreadWatchdog.Stall] = []
    private var samples: [String?] = []
    func add(_ stall: MainThreadWatchdog.Stall) { lock.withLock { stalls.append(stall) } }
    func addSample(_ activity: String?) { lock.withLock { samples.append(activity) } }
    var all: ([MainThreadWatchdog.Stall], [String?]) { lock.withLock { (stalls, samples) } }
}

/// A "main thread" that answers each ping after `delay`.
private func watchdog(answering delay: @escaping @Sendable () -> TimeInterval, reports: Reports) -> MainThreadWatchdog {
    let main = DispatchQueue(label: "fake main")
    return MainThreadWatchdog(
        threshold: .milliseconds(80), sampleAfter: .milliseconds(400), interval: .milliseconds(20),
        ping: { answer in main.asyncAfter(deadline: .now() + delay(), execute: answer) },
        activityName: { "canvas overlays" },
        report: { reports.add($0) }, sample: { reports.addSample($0) })
}

@Test func aMainThreadThatAnswersPromptlyReportsNothing() async throws {
    let reports = Reports()
    let dog = watchdog(answering: { 0.001 }, reports: reports)
    dog.start()
    try await Task.sleep(for: .milliseconds(400))
    dog.stop()
    #expect(reports.all.0.isEmpty)
    #expect(reports.all.1.isEmpty)
}

@Test func aStallIsReportedWithItsLengthAndActivity() async throws {
    let reports = Reports()
    let first = OSAllocatedUnfairLockBox(true)
    let dog = watchdog(answering: { first.take() ? 0.25 : 0.001 }, reports: reports)
    dog.start()
    try await Task.sleep(for: .milliseconds(600))
    dog.stop()
    let (stalls, samples) = reports.all
    #expect(stalls.count == 1)
    #expect(stalls.first.map { $0.seconds >= 0.24 && $0.seconds < 0.5 } == true, "\(stalls)")
    #expect(stalls.first?.activity == "canvas overlays")
    #expect(samples.isEmpty, "shorter than sampleAfter")
}

@Test func aLongStallAsksForOneSampleWhileItLasts() async throws {
    let reports = Reports()
    let first = OSAllocatedUnfairLockBox(true)
    let dog = watchdog(answering: { first.take() ? 0.7 : 0.001 }, reports: reports)
    dog.start()
    try await Task.sleep(for: .milliseconds(1000))
    dog.stop()
    let (stalls, samples) = reports.all
    #expect(samples == ["canvas overlays"])
    // Reported as it passes `sampleAfter` (a freeze that never ends still
    // leaves a line), then with its full length once the main thread answers.
    #expect(stalls.count == 2, "\(stalls)")
    #expect(stalls.first.map { $0.ongoing && $0.seconds >= 0.4 && $0.activity == "canvas overlays" } == true)
    #expect(stalls.last.map { !$0.ongoing && $0.seconds >= 0.69 } == true)
}

@Test func labelledWorkNamesTheInnermostActivityAndRestoresTheOuter() {
    #expect(MainThreadActivity.name == nil)
    MainThreadActivity.run("refresh") {
        #expect(MainThreadActivity.name == "refresh")
        MainThreadActivity.run("persist preferences") {
            #expect(MainThreadActivity.name == "persist preferences")
        }
        #expect(MainThreadActivity.name == "refresh")
    }
    #expect(MainThreadActivity.name == nil)
}

private func logText(_ recorder: StallRecorder) -> String {
    recorder.drain()
    return (try? String(contentsOf: recorder.directory.appendingPathComponent("runtime.log"), encoding: .utf8)) ?? ""
}

@Test func shortStallsShareOneLineAndLongOnesAreWrittenAtOnce() throws {
    let data = atlasFixtureDirectory.appendingPathComponent("stalls-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: data) }
    let recorder = StallRecorder(dataDirectory: data, summaryInterval: 1)
    recorder.record(.init(seconds: 0.3, activity: "refresh"))
    recorder.record(.init(seconds: 0.6, activity: "map overlays"))
    recorder.record(.init(seconds: 0.4, activity: "refresh"))
    recorder.record(.init(seconds: 2.5, activity: "terminal output", ongoing: true))
    recorder.record(.init(seconds: 1.5, activity: "save layout"))
    var text = logText(recorder)
    #expect(text.contains("Noon: main thread not answering for 2.50 s so far (in terminal output)"))
    #expect(text.contains("Noon: main thread stalled 1.50 s (in save layout)"))
    #expect(!text.contains("0.30"), "short stalls wait for their summary")
    Thread.sleep(forTimeInterval: 1.3)
    text = logText(recorder)
    #expect(text.contains("Noon: main thread stalled 3 times under 1 s in 1 s, longest 0.60 s (in map overlays)"))
    #expect(text.components(separatedBy: "\n").filter { $0.contains("Noon: main thread") }.count == 3)
}

@Test func stallsGoToTheLogAndOnlyThreeSamplesStay() throws {
    let data = atlasFixtureDirectory.appendingPathComponent("stalls-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: data) }
    // A stand-in for /usr/bin/sample that writes the file it's given.
    let fake = data.appendingPathComponent("fake-sample")
    try Data("#!/bin/sh\necho sampled > \"$4\"\n".utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    let recorder = StallRecorder(dataDirectory: data, processID: 1, sampler: fake)
    recorder.record(.init(seconds: 1.234, activity: "terminal output"))
    recorder.drain()
    let log = try String(contentsOf: recorder.directory.appendingPathComponent("runtime.log"), encoding: .utf8)
    #expect(log.contains("Noon: main thread stalled 1.23 s (in terminal output)"))
    for name in ["stall-20261001-000001.txt", "stall-20261001-000002.txt", "stall-20261001-000003.txt", "stall-20261001-000004.txt"] {
        try Data().write(to: recorder.directory.appendingPathComponent(name))
    }
    recorder.sample(during: "refresh")
    recorder.sample(during: "refresh")  // within ten minutes: skipped
    let deadline = Date().addingTimeInterval(5)
    var text = ""
    while !text.contains("sampled the stall"), Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
        recorder.drain()
        text = (try? String(contentsOf: recorder.directory.appendingPathComponent("runtime.log"), encoding: .utf8)) ?? ""
    }
    #expect(text.contains("sampled the stall (in refresh) into stall-"))
    #expect(text.components(separatedBy: "sampled the stall").count == 2, "one sample per ten minutes")
    let samples = try FileManager.default.contentsOfDirectory(atPath: recorder.directory.path).filter { $0.hasPrefix("stall-") }.sorted()
    #expect(samples.count == 3)
    #expect(!samples.contains("stall-20261001-000001.txt"), "the oldest are pruned")
}

/// A Bool that is true for the first `take()` only.
private final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func take() -> Bool { lock.withLock { let current = value; value = false; return current } }
}

/// SP0: the performance probe sees every answer's wait, and the activity of a slow one.
@Test func theObserverSeesEveryAnswerAndTheActivityOfSlowOnes() async throws {
    let seen = Observed()
    let first = OSAllocatedUnfairLockBox(true)
    let main = DispatchQueue(label: "fake main")
    let dog = MainThreadWatchdog(threshold: .milliseconds(40), sampleAfter: .seconds(60), interval: .milliseconds(8),
                                 ping: { answer in main.asyncAfter(deadline: .now() + (first.take() ? 1 : 0.001), execute: answer) },
                                 activityName: { "terminal output" }, report: { _ in },
                                 observe: { waited, activity in seen.add(waited, activity) })
    dog.start()
    // Until five answers came: a slow Mac needs longer for them, and looks less often, so the
    // first takes a whole second.
    let end = ContinuousClock.now + .seconds(15)
    while seen.all.count < 5, .now < end { try await Task.sleep(for: .milliseconds(20)) }
    dog.stop()
    let all = seen.all
    #expect(all.count >= 5, "\(all.count) answers")
    #expect(all.first.map { $0.0 >= .milliseconds(900) && $0.1 == "terminal output" } == true)
    #expect(all.dropFirst().allSatisfy { $0.0 >= .milliseconds(40) || $0.1 == nil })
}

private final class Observed: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(Duration, String?)] = []
    func add(_ waited: Duration, _ activity: String?) { lock.withLock { values.append((waited, activity)) } }
    var all: [(Duration, String?)] { lock.withLock { values } }
}
