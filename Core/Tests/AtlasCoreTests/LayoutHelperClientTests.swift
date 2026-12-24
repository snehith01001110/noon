import Darwin
import Foundation
import Testing
@testable import AtlasCore

// These tests drive the real `atlas-layout` helper. `scripts/verify.sh` builds it and sets
// ATLAS_LAYOUT_HELPER / ATLAS_LAYOUT_ELK; the live-session test also needs ATLAS_RUNTIME.
private let environment = ProcessInfo.processInfo.environment
private let helperAvailable = environment["ATLAS_LAYOUT_HELPER"] != nil && environment["ATLAS_LAYOUT_ELK"] != nil
private let sceneFixtures = ["fastapi-overview", "fastapi-backend-focus", "synthetic-30-overview", "synthetic-12-focus"]

private func configuration(hooks: Bool = false, deadline: Int = 5_000) -> LayoutHelperClient.Configuration {
    var configuration = LayoutHelperClient.Configuration(
        executable: URL(fileURLWithPath: environment["ATLAS_LAYOUT_HELPER"]!), bundle: URL(fileURLWithPath: environment["ATLAS_LAYOUT_ELK"]!),
        environment: hooks ? ["PATH": "/usr/bin:/bin", "ATLAS_LAYOUT_TEST_HOOKS": "1"] : nil)
    configuration.deadlineMilliseconds = deadline
    return configuration
}

private func sceneFixture(_ name: String) throws -> SceneLayoutInput {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/SceneLayout"))
    return try SceneLayoutInput.decode(Data(contentsOf: url))
}

private func processExists(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

/// SIGKILLs `pid` only while it still runs the helper executable. Callers use deadlines far
/// longer than the kill delay, so the helper cannot have exited (and its PID been reused)
/// first; the path check guards against signalling any other process regardless.
private func killHelper(_ pid: pid_t, signal: Int32 = SIGKILL) {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { Issue.record("helper \(pid) already gone"); return }
    let path = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    let expected = URL(fileURLWithPath: environment["ATLAS_LAYOUT_HELPER"]!).resolvingSymlinksInPath().path
    guard path == expected else { Issue.record("PID \(pid) runs \(path), not the helper"); return }
    kill(pid, signal)
}

private func permuted(_ input: SceneLayoutInput, seed: UInt64) -> SceneLayoutInput {
    var state = seed
    func next(_ limit: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(limit))
    }
    func shuffle<T>(_ values: [T]) -> [T] {
        var result = values
        for index in result.indices.reversed() where index > 0 { result.swapAt(index, next(index + 1)) }
        return result
    }
    var result = input
    result.nodes = shuffle(input.nodes.map { node in
        var node = node
        node.children = shuffle(node.children); node.ports = shuffle(node.ports)
        return node
    })
    result.edges = shuffle(input.edges)
    return result
}

@Test(.enabled(if: helperAvailable, "Set ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func helperLaysOutFixturesIdenticallyInSeparateProcesses() async throws {
    let first = LayoutHelperClient(configuration: configuration()), second = LayoutHelperClient(configuration: configuration())
    defer { first.shutdown(); second.shutdown() }
    for name in sceneFixtures {
        let input = try sceneFixture(name)
        let geometry = try await first.layout(input)
        try SceneValidator.validate(geometry, for: input)
        #expect(geometry.viewKey.engineID == LayoutHelperProtocol.engineID && geometry.viewKey.engineVersion == LayoutHelperProtocol.engineVersion)
        #expect(geometry.viewKey.engineEnvironment.hasPrefix("jsc="))
        let reply = try #require(first.lastReply)
        #expect(reply.status == .ok && (reply.layoutMilliseconds ?? -1) >= 0 && (reply.maxResidentBytes ?? 0) > 0)
        #expect(try await second.layout(input).canonicalJSON() == geometry.canonicalJSON())
        for seed in UInt64(1) ... 20 {
            #expect(try await first.layout(permuted(input, seed: seed)).canonicalJSON() == geometry.canonicalJSON())
        }
    }
    let pids = [first.helperProcessID, second.helperProcessID]
    #expect(pids[0] != nil && pids[1] != nil && pids[0] != pids[1])
    let overview = try await first.layout(sceneFixture("fastapi-overview"))
    #expect(overview.width <= 1_100 && overview.height <= 650)
}

@Test(.enabled(if: helperAvailable, "Set ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func helperFailuresAreReportedWithoutAHelperForInvalidInput() async throws {
    let client = LayoutHelperClient(configuration: configuration())
    defer { client.shutdown() }
    var invalid = try sceneFixture("fastapi-overview")
    invalid.edges[0].target = "missing"
    await #expect(throws: SceneLayoutError.self) { _ = try await client.layout(invalid) }
    #expect(client.helperProcessID == nil)

    var missing = configuration()
    missing.executable = URL(fileURLWithPath: "/nonexistent/atlas-layout")
    await #expect(throws: LayoutHelperError.self) { _ = try await LayoutHelperClient(configuration: missing).layout(sceneFixture("fastapi-overview")) }

    let directory = atlasFixtureDirectory.appendingPathComponent("layout-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var bytes = try Data(contentsOf: URL(fileURLWithPath: environment["ATLAS_LAYOUT_ELK"]!))
    bytes.append(contentsOf: Array(";globalThis.tampered = 1;".utf8))
    let tampered = directory.appendingPathComponent("elk.bundled.js")
    try bytes.write(to: tampered)
    var mismatched = configuration()
    mismatched.bundle = tampered
    do {
        _ = try await LayoutHelperClient(configuration: mismatched).layout(sceneFixture("fastapi-overview"))
        Issue.record("A tampered bundle must not be evaluated")
    } catch let LayoutHelperError.helperExited(detail) {
        #expect(detail.contains("SHA-256") && detail.contains("exit 66"))
    }
}

@Test(.enabled(if: helperAvailable, "Set ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func hungCrashedAndKilledHelpersAreContainedAndRestarted() async throws {
    let input = try sceneFixture("fastapi-overview")
    let expected = try await LayoutHelperClient(configuration: configuration()).layout(input).canonicalJSON()
    let client = LayoutHelperClient(configuration: configuration(hooks: true, deadline: 800))
    defer { client.shutdown() }
    let clock = ContinuousClock()
    _ = try await client.layout(input)

    // An uninterruptible JavaScript loop: the helper's native watchdog answers and exits.
    var pid = try #require(client.helperProcessID)
    var start = clock.now
    do { _ = try await client.layout(input, order: .canonical, hook: .javaScriptHang); Issue.record("hang must fail") }
    catch let LayoutHelperError.helperFailed(code, _) { #expect(code == "deadline") }
    #expect(clock.now - start < .seconds(3))
    #expect(!processExists(pid) && client.helperProcessID == nil)
    #expect(try await client.layout(input).canonicalJSON() == expected)

    // A helper that ignores SIGTERM and stops answering: the client's SIGKILL ends it.
    pid = try #require(client.helperProcessID)
    start = clock.now
    do { _ = try await client.layout(input, order: .canonical, hook: .processHang); Issue.record("hang must fail") }
    catch LayoutHelperError.deadlineExceeded(let milliseconds) { #expect(milliseconds == 800) }
    #expect(clock.now - start < .seconds(4))
    #expect(!processExists(pid))
    #expect(try await client.layout(input).canonicalJSON() == expected)

    // A helper that exits mid-request.
    pid = try #require(client.helperProcessID)
    do { _ = try await client.layout(input, order: .canonical, hook: .crash); Issue.record("crash must fail") }
    catch let LayoutHelperError.helperExited(detail) { #expect(detail.contains("exit 70")) }
    #expect(!processExists(pid))
    #expect(try await client.layout(input).canonicalJSON() == expected)

    // SIGKILL from outside during a layout.
    let patient = LayoutHelperClient(configuration: configuration(hooks: true, deadline: 10_000))
    defer { patient.shutdown() }
    _ = try await patient.layout(input)
    pid = try #require(patient.helperProcessID)
    start = clock.now
    let pending = Task { try await patient.layout(input, order: .canonical, hook: .javaScriptHang) }
    try await Task.sleep(for: .milliseconds(300))
    killHelper(pid)
    do { _ = try await pending.value; Issue.record("killed helper must fail") }
    catch let LayoutHelperError.helperExited(detail) { #expect(detail.contains("signal 9")) }
    #expect(clock.now - start < .seconds(3))
    #expect(try await patient.layout(input).canonicalJSON() == expected)
    #expect(patient.helperProcessID != pid)
}

@Test(.enabled(if: helperAvailable, "Set ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func requestsAreSerializedAndTheHelperRefusesASecondInFlight() async throws {
    let client = LayoutHelperClient(configuration: configuration())
    defer { client.shutdown() }
    let inputs = try sceneFixtures.map(sceneFixture)
    let results = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
        for (index, input) in inputs.enumerated() { group.addTask { (index, try await client.layout(input).canonicalJSON()) } }
        return try await group.reduce(into: [Int: Data]()) { $0[$1.0] = $1.1 }
    }
    for (index, input) in inputs.enumerated() {
        #expect(results[index] == (try await LayoutHelperClient(configuration: configuration()).layout(input).canonicalJSON()))
    }

    // Raw protocol: a second request while one is running is refused with `busy`.
    let helper = try HelperProcess(configuration: configuration(hooks: true))
    defer { helper.terminate(grace: 1) }
    let payload = try SceneValidator.validate(inputs[0]).input.canonicalJSON()
    let hang = LayoutHelperProtocol.Request(id: 1, deadlineMilliseconds: 1_000, hook: .javaScriptHang)
    let second = LayoutHelperProtocol.Request(id: 2, deadlineMilliseconds: 1_000)
    let limit = DispatchTime.now() + .seconds(5)
    try helper.write(hang.headerLine() + Data([10]) + payload + Data([10]), until: limit)
    try await Task.sleep(for: .milliseconds(200))
    try helper.write(second.headerLine() + Data([10]) + payload + Data([10]), until: limit)
    let busy = try LayoutHelperProtocol.Reply.decode(helper.readLine(limit: 4_096, until: limit))
    #expect(busy.id == 2 && busy.status == .error && busy.code == "busy")
    let deadline = try LayoutHelperProtocol.Reply.decode(helper.readLine(limit: 4_096, until: limit))
    #expect(deadline.id == 1 && deadline.code == "deadline")
}

@Test func helperProtocolLinesAreStrict() throws {
    let request = LayoutHelperProtocol.Request(id: 7, deadlineMilliseconds: 1_500, order: .asGiven, hook: .crash)
    #expect(String(decoding: request.headerLine(), as: UTF8.self) == #"{"deadline_ms":1500,"hook":"crash","id":7,"order":"as-given"}"#)
    #expect(try LayoutHelperProtocol.Request.decode(request.headerLine()) == request)
    for bad in [#"{"deadline_ms":0,"id":1}"#, #"{"deadline_ms":60001,"id":1}"#, #"{"deadline_ms":10,"id":1,"extra":1}"#,
                #"{"deadline_ms":10,"id":1,"hook":"nope"}"#, #"{"id":1}"#] {
        #expect(throws: SceneLayoutError.self) { _ = try LayoutHelperProtocol.Request.decode(Data(bad.utf8)) }
    }
    let reply = LayoutHelperProtocol.Reply(id: 3, status: .error, code: "busy", message: String(repeating: "x", count: 5_000))
    let decoded = try LayoutHelperProtocol.Reply.decode(reply.statusLine())
    #expect(decoded.code == "busy" && decoded.message?.count == 1_000)
    #expect(throws: SceneLayoutError.self) { _ = try LayoutHelperProtocol.Reply.decode(Data(#"{"id":1,"status":"ok","extra":true}"#.utf8)) }
    let embedded = LayoutHelperClient.Configuration.embedded(bundle: Bundle(for: BundleMarker.self), environment: [:])
    #expect(embedded == nil)
    let overridden = LayoutHelperClient.Configuration.embedded(environment: ["ATLAS_LAYOUT_HELPER": "/h", "ATLAS_LAYOUT_ELK": "/e.js"])
    #expect(overridden?.executable.path == "/h" && overridden?.bundle.path == "/e.js")
}

final class BundleMarker {}

// MARK: - Live sessions

private func runGit(_ repository: URL, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", repository.path] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let diagnostic = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw RuntimeFailure(String(decoding: diagnostic, as: UTF8.self)) }
}

private func terminalText(_ client: RuntimeClient, _ session: String) async throws -> String {
    let response = try await client.request("session.output", params: .object(["id": .string(session), "after": .number(0)]))
    guard case .array(let chunks) = response["chunks"] else { throw RuntimeFailure("Missing terminal chunks") }
    let bytes = chunks.reduce(into: Data()) { result, chunk in
        if let encoded = chunk["data"].string, let data = Data(base64Encoded: encoded) { result.append(data) }
    }
    return String(decoding: bytes, as: UTF8.self)
}

private func awaitTerminal(_ marker: String, _ client: RuntimeClient, _ session: String) async throws {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
        if try await terminalText(client, session).contains(marker) { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw RuntimeFailure("Private terminal did not emit \(marker)")
}

private func exercise(_ client: RuntimeClient, _ sessions: [String], _ tag: String) async throws {
    for (index, id) in sessions.enumerated() {
        _ = try await client.request("session.resize", params: .object(["id": .string(id), "rows": .number(Double(30 + index)), "cols": .number(100)]))
        _ = try await client.request("session.input", params: .object(["id": .string(id), "data": .string(Data("\(tag)-\(index)\n".utf8).base64EncodedString())]))
        try await awaitTerminal("REPLY=\(tag)-\(index)", client, id)
    }
}

// The real runtime owns two private PTY sessions while the layout helper hangs, is
// killed and crashes. The helper is a separate process: sessions keep accepting input,
// resizing and stopping throughout. No provider is invoked.
@Test(.enabled(if: helperAvailable && environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME, ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func layoutHelperFailuresLeaveTwoLiveSessionsWorking() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let repository = directory.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    try Data("fixture\n".utf8).write(to: repository.appendingPathComponent("README.md"))
    for arguments in [["init", "-q", "-b", "main"], ["config", "user.name", "Atlas Fixture"],
                      ["config", "user.email", "atlas@example.invalid"], ["add", "README.md"], ["commit", "-qm", "fixture"]] {
        try runGit(repository, arguments)
    }
    let runtime = try RuntimeClient(executable: URL(fileURLWithPath: environment["ATLAS_RUNTIME"]!),
                                    dataDirectory: directory.appendingPathComponent("state"))
    let layout = LayoutHelperClient(configuration: configuration(hooks: true, deadline: 600))
    defer { layout.shutdown() }
    do {
        try await runtime.handshake()
        let project = try await runtime.request("project.add", params: .object(["path": .string(repository.path)]))
        let sessions = [UUID().uuidString.lowercased(), UUID().uuidString.lowercased()]
        for id in sessions {
            _ = try await runtime.request("session.start", params: .object([
                "id": .string(id), "project_id": project["id"], "title": .string("Private fixture"),
                "provider": .string("Shell"), "program": .string("/bin/sh"),
                "args": .array([.string("-c"), .string("printf 'PID=%s\\n' \"$$\"; while IFS= read -r line; do printf 'REPLY=%s\\n' \"$line\"; done")]),
            ]))
            try await awaitTerminal("PID=", runtime, id)
        }
        let input = try sceneFixture("fastapi-backend-focus")
        _ = try await layout.layout(input)
        for hook in [LayoutHelperProtocol.Hook.javaScriptHang, .processHang, .crash] {
            let pending = Task { try await layout.layout(input, order: .canonical, hook: hook) }
            try await exercise(runtime, sessions, "during-\(hook.rawValue)")
            await #expect(throws: LayoutHelperError.self) { _ = try await pending.value }
            try await exercise(runtime, sessions, "after-\(hook.rawValue)")
            _ = try await layout.layout(input)
        }
        // A separate client with a long deadline, so only the external SIGKILL can end its helper.
        let patient = LayoutHelperClient(configuration: configuration(hooks: true, deadline: 15_000))
        defer { patient.shutdown() }
        _ = try await patient.layout(input)
        let pid = try #require(patient.helperProcessID)
        let killed = Task { try await patient.layout(input, order: .canonical, hook: .javaScriptHang) }
        try await Task.sleep(for: .milliseconds(100))
        killHelper(pid)
        await #expect(throws: LayoutHelperError.self) { _ = try await killed.value }
        try await exercise(runtime, sessions, "after-sigkill")
        let snapshot = try await runtime.snapshot()
        #expect(sessions.allSatisfy { id in snapshot.sessions.first { $0.id == id }?.state == .running })
        _ = try await runtime.request("session.stop", params: .object(["id": .string(sessions[0])]))
        _ = try await runtime.request("session.input", params: .object(["id": .string(sessions[1]), "data": .string(Data("second-survives\n".utf8).base64EncodedString())]))
        try await awaitTerminal("REPLY=second-survives", runtime, sessions[1])
        _ = try await layout.layout(input)
        try runGit(repository, ["diff", "--exit-code", "HEAD"])
        try await runtime.shutdown()
    } catch { try? await runtime.shutdown(); throw error }
}

// MARK: - Review repairs

@Test(.enabled(if: helperAvailable, "Set ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func idleDeathRestartsAndIdleHelpersExit() async throws {
    let input = try sceneFixture("fastapi-overview")
    let client = LayoutHelperClient(configuration: configuration())
    defer { client.shutdown() }
    _ = try await client.layout(input)
    // A reused helper that dies after taking a request but before any reply byte is retried
    // once on a fresh helper: stop it, send the request (it sits in the pipe), then kill it.
    let frozen = try #require(client.helperProcessID)
    killHelper(frozen, signal: SIGSTOP)
    let racing = Task { try await client.layout(input) }
    try await Task.sleep(for: .milliseconds(400))
    killHelper(frozen)
    #expect(try await racing.value.viewKey.engineID == LayoutHelperProtocol.engineID)
    #expect(client.helperProcessID != frozen)

    // A helper killed while idle is replaced on the next request instead of failing it.
    let pid = try #require(client.helperProcessID)
    killHelper(pid)
    try await Task.sleep(for: .milliseconds(200))
    _ = try await client.layout(input)
    #expect(client.helperProcessID != pid)

    var idle = configuration()
    idle.idleShutdownSeconds = 0.3
    let quick = LayoutHelperClient(configuration: idle)
    defer { quick.shutdown() }
    _ = try await quick.layout(input)
    let idlePID = try #require(quick.helperProcessID)
    try await Task.sleep(for: .milliseconds(1_500))
    #expect(quick.helperProcessID == nil && !processExists(idlePID))
    _ = try await quick.layout(input)
    #expect(quick.helperProcessID != nil)

    // A helper whose peak resident size passes the threshold is replaced after its reply.
    var lean = configuration()
    lean.recycleResidentBytes = 1
    let recycled = LayoutHelperClient(configuration: lean)
    defer { recycled.shutdown() }
    let geometry = try await recycled.layout(input)
    #expect(geometry.viewKey.engineID == LayoutHelperProtocol.engineID && recycled.helperProcessID == nil)
    #expect((recycled.lastReply?.maxResidentBytes ?? 0) > 1)
    _ = try await recycled.layout(input)

    // Failed layouts report memory too, so they recycle as well.
    var failing = configuration(hooks: true)
    failing.recycleResidentBytes = 1
    let failed = LayoutHelperClient(configuration: failing)
    defer { failed.shutdown() }
    do { _ = try await failed.layout(input, order: .canonical, hook: .engineFailure); Issue.record("hook must fail") }
    catch let LayoutHelperError.helperFailed(code, _) { #expect(code == "layout-error") }
    #expect((failed.lastReply?.maxResidentBytes ?? 0) > 1 && failed.helperProcessID == nil)
}

@Test(.enabled(if: helperAvailable, "Set ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func watchdogAnswersOnTimeAndObserversNeverWait() async throws {
    let input = try sceneFixture("fastapi-overview")
    let client = LayoutHelperClient(configuration: configuration(hooks: true, deadline: 3_000))
    defer { client.shutdown() }
    let clock = ContinuousClock()
    var took: [Duration] = []
    // The strict watchdog answers within a few tens of milliseconds of the deadline. With the
    // whole suite running at once this process can be late to see it, so one of three must be.
    while took.count < 3, took.last.map({ $0 >= .milliseconds(3_400) }) ?? true {
        // A helper that has loaded: the one before ended with its deadline.
        _ = try await client.layout(input)
        let start = clock.now
        let pending = Task { try await client.layout(input, order: .canonical, hook: .javaScriptHang) }
        try await Task.sleep(for: .milliseconds(200))
        // Reading observable state does not wait for the in-flight layout.
        let observedAt = clock.now
        _ = client.helperProcessID; _ = client.lastReply
        #expect(clock.now - observedAt < .milliseconds(100))
        // Any other error is the client's own limit, a second later.
        do { _ = try await pending.value; Issue.record("hang must fail") }
        catch let LayoutHelperError.helperFailed(code, _) { #expect(code == "deadline") }
        took.append(clock.now - start)
    }
    #expect(took.contains { $0 < .milliseconds(3_400) }, "\(took)")
}

private struct FailingEngine: SceneLayoutEngine {
    var identity: SceneEngineIdentity { SceneEngineIdentity(id: "failing", version: "1") }
    func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry {
        throw LayoutHelperError.helperFailed(code: "layout-error", message: "ELK internal error: java.lang.IllegalStateException")
    }
}

private final class Reasons: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ error: any Error) { lock.withLock { values.append(String(describing: error)) } }
    var all: [String] { lock.withLock { values } }
}

@Test func fallbackUsesNativeForEngineFailuresButNeverForInvalidInput() async throws {
    let input = try sceneFixture("fastapi-backend-focus")
    let reasons = Reasons()
    let fallback = FallbackSceneLayout(primary: FailingEngine(), onFallback: { reasons.append($0) })
    let geometry = try await fallback.layout(input)
    #expect(geometry.viewKey.engineID == NativeSceneLayout.engineIdentity.id)
    try SceneValidator.validate(geometry, for: input)
    #expect(reasons.all.count == 1 && reasons.all[0].contains("IllegalStateException"))

    var invalid = input
    invalid.edges[0].target = "missing"
    await #expect(throws: SceneLayoutError.self) { _ = try await fallback.layout(invalid) }
    #expect(reasons.all.count == 1)

    let none = FallbackSceneLayout(primary: nil, onFallback: { reasons.append($0) })
    #expect(try await none.layout(input).viewKey.engineID == NativeSceneLayout.engineIdentity.id)
    #expect(none.identity == NativeSceneLayout.engineIdentity)
    #expect(FallbackSceneLayout.embedded(bundle: Bundle(for: BundleMarker.self), environment: [:]).primary == nil)
}

@Test(.enabled(if: helperAvailable, "Set ATLAS_LAYOUT_HELPER and ATLAS_LAYOUT_ELK"))
func fallbackPrefersTheHelperWhenItSucceeds() async throws {
    let fallback = FallbackSceneLayout(primary: LayoutHelperClient(configuration: configuration()))
    let geometry = try await fallback.layout(sceneFixture("fastapi-overview"))
    #expect(geometry.viewKey.engineID == LayoutHelperProtocol.engineID)
}
