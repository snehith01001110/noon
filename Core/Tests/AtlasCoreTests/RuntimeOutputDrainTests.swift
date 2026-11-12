import Foundation
import Testing
@testable import AtlasCore

private final class ReaderGate: @unchecked Sendable {
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var blocked = false
    var isBlocked: Bool { lock.withLock { blocked } }
    func hold() { lock.withLock { blocked = true }; release.wait() }
}
@Test func processExitCannotHideAReplacementFrameBeforeStdoutDrains() async throws {
    let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
    let gate = ReaderGate()
    let script = "import json;print(json.dumps({'version':1,'id':'','error':{'code':'replaced','message':'Another Noon connected.'}}),flush=True)"
    let client = try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script], environment: [:], dataDirectory: root, logName: "fixture.log"), beforeOutputDelivery: gate.hold)
    defer { gate.release.signal(); client.disconnect() }
    #expect(await client.waitForExit(seconds: 5))
    let deadline = Date().addingTimeInterval(5)
    while !gate.isBlocked { #expect(Date() < deadline); if Date() >= deadline { return }; try await Task.sleep(for: .milliseconds(10)) }
    // Deterministically force the old, unsafe observation: exited child, reader
    // holds its final frame, state queue is empty and its reason is still nil.
    #expect(await client.disconnectionFailure() == nil)
    #expect(await client.waitForOutputEnd(seconds: 0.05) == false)
    let cancelled = Task { await client.waitForOutputEnd(seconds: 30) }; cancelled.cancel()
    #expect(await cancelled.value == false)
    gate.release.signal()
    #expect(await client.waitForOutputEnd(seconds: 5))
    #expect(await client.disconnectionFailure()?.code == "replaced")
}
