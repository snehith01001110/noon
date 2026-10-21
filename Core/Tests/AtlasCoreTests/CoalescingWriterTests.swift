import Foundation
import Testing
@testable import AtlasCore

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

@Test func onlyTheNewestPendingSaveOfAKeyRunsAndFlushWaitsForAll() {
    let writer = CoalescingWriter(label: "test")
    let log = Log()
    let gate = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0)
    // The first save runs and blocks the queue, so the next ones are pending together.
    writer.enqueue("a") { started.signal(); gate.wait(); log.add("a1") }
    started.wait()
    writer.enqueue("a") { log.add("a2") }
    writer.enqueue("b") { log.add("b1") }
    writer.enqueue("a") { log.add("a3") }
    gate.signal()
    writer.flush()
    #expect(log.all == ["a1", "a3", "b1"] || log.all == ["a1", "b1", "a3"], "\(log.all)")
    #expect(!log.all.contains("a2"), "replaced before it started")
}

@Test func aFailedSaveReportsItsError() {
    struct Failure: Error {}
    let writer = CoalescingWriter(label: "test")
    let log = Log()
    writer.enqueue("a", { throw Failure() }, onError: { log.add("failed: \($0 is Failure)") })
    writer.flush()
    #expect(log.all == ["failed: true"])
}

@Test func noSaveRunsAfterTheWriterCloses() {
    let writer = CoalescingWriter(label: "test")
    let log = Log()
    writer.enqueue("a") { Thread.sleep(forTimeInterval: 0.05); log.add("before") }
    writer.close()
    #expect(log.all == ["before"], "close waits for saves already handed off")
    writer.enqueue("a") { log.add("after") }
    writer.flush()
    #expect(log.all == ["before"], "and refuses later ones")
}
