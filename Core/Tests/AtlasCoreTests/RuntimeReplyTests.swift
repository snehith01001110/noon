import Foundation
import Testing
@testable import AtlasCore

// SP2: the client frames replies on its state queue and finds each one's `id` in its
// first bytes; the reply is decoded by whoever asked.

private let uuid = "0F4E8C2A-5B7D-4E61-9A3C-2D1B0E9F8A76"

@Test func aReplysIdIsReadFromItsLeadingMembersOnly() {
    func scan(_ text: String) -> String? { RuntimeReplyPrefix.scan(Data(text.utf8))?.id }
    // The runtime's order, and an older order with `version` first.
    #expect(scan(#"{"id":"\#(uuid)","version":1,"result":{"a":1}}"#) == uuid)
    #expect(RuntimeReplyPrefix.scan(Data(#"{"id":"\#(uuid)","version":1,"result":{}}"#.utf8))?.version == 1)
    #expect(scan(#"{"version":1,"id":"\#(uuid)","result":{"a":1}}"#) == uuid)
    #expect(scan(#" { "version" : 1 , "id" : "abc" , "result" : null }"#) == "abc")
    // An `id` inside a nested value or after one is never taken.
    #expect(scan(#"{"result":{"id":"\#(uuid)"},"version":1,"id":"other"}"#) == nil)
    #expect(scan(#"{"version":1,"result":[{"id":"x"}],"id":"y"}"#) == nil)
    // Nor inside a string, nor one with escapes, nor past the first 64 bytes.
    #expect(scan(#"{"note":"\"id\":\"x\"","id":"y"}"#) == nil)
    #expect(scan(#"{"id":"a\"b","version":1}"#) == nil)
    #expect(scan(#"{"padding":"\#(String(repeating: "x", count: 60))","id":"\#(uuid)"}"#) == nil)
    // An ambiguous prefix (two ids) or a non-string id goes to the full decode.
    #expect(scan(#"{"id":"a","id":"b","version":1}"#) == nil)
    #expect(scan(#"{"id":7,"version":1}"#) == nil)
    #expect(scan("") == nil && scan("[]") == nil && scan(#"{"id":"#) == nil)
}

@Test func aReplyWhoseFullDecodeNamesAnotherIdIsDroppedAndReported() throws {
    let reported = LockedMessages()
    func reply(_ text: String, id: String) -> RuntimeReplyData {
        RuntimeReplyData(frame: Data(text.utf8), id: id, prefix: "test", report: { message, fatal in reported.append("\(fatal):\(message)") })
    }
    // A prefix that said `b`, a body that (decoded in full) says `a`.
    let forged = reply(#"{"id":"a","version":1,"result":{"x":1}}"#, id: "b")
    #expect(throws: (any Error).self) { try forged.json() }
    #expect(reported.all.contains { $0.hasPrefix("false:") && $0.contains("doesn't match") })
    // Another protocol version is fatal; a runtime error is the runtime's error.
    #expect(throws: (any Error).self) { try reply(#"{"id":"a","version":2,"result":{}}"#, id: "a").json() }
    #expect(reported.all.contains { $0.hasPrefix("true:") })
    do { _ = try reply(#"{"id":"a","version":1,"error":{"code":"busy","message":"later"}}"#, id: "a").json(); Issue.record("no error") }
    catch let failure as RuntimeFailure { #expect(failure.code == "busy" && failure.message == "later") }
    // `"result": null` is a reply; a missing result is not.
    #expect(try reply(#"{"id":"a","version":1,"result":null}"#, id: "a").json() == .null)
    #expect(throws: (any Error).self) { try reply(#"{"id":"a","version":1}"#, id: "a").json() }
    // A malformed body fails its request and is reported, not the connection.
    #expect(throws: (any Error).self) { try reply(#"{"id":"a","version":1,"result":{"#, id: "a").json() }
    #expect(reported.all.contains { $0.contains("couldn’t be read") })
    // Typed results decode straight from the frame.
    struct Point: Decodable, Equatable { let x: Int }
    #expect(try reply(#"{"id":"a","version":1,"result":{"x":9007199254740993}}"#, id: "a").decode(Point.self) == Point(x: 9_007_199_254_740_993))
}

private final class LockedMessages: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func append(_ message: String) { lock.lock(); messages.append(message); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return messages }
}

/// A stand-in runtime written in Python, in a fresh folder, and a client connected to it.
private func standIn(_ name: String, _ body: String) throws -> (RuntimeClient, URL) {
    let directory = atlasFixtureDirectory.appendingPathComponent("sp2-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let executable = directory.appendingPathComponent("runtime")
    try Data(("#!/usr/bin/env python3\nimport json, sys\n" + body).utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return (try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state")), directory)
}

private actor Arrivals {
    var order: [String] = []
    func note(_ name: String) { order.append(name) }
}

// The SP2 bar as a test: a 100-byte reply arriving right after a 6 MB one is delivered
// without waiting for the 6 MB reply's decode.
@Test func aSmallReplyAfterABigOneIsDeliveredWithoutWaitingForItsDecode() async throws {
    let (client, directory) = try standIn("bar", """
    files = [[i // 40, f"src/module-{i // 400}/file-{i}.swift", -1, 1, -1] for i in range(120_000)]
    big = None
    def write(message):
        sys.stdout.buffer.write(json.dumps(message, separators=(",", ":")).encode() + b"\\n"); sys.stdout.buffer.flush()
    for line in sys.stdin.buffer:
        request = json.loads(line)
        if request["method"] == "big":
            big = request["id"]; continue
        write({"id": big, "version": 1, "result": {"files": files}})
        write({"id": request["id"], "version": 1, "result": {"chunks": []}})
    """)
    defer { try? FileManager.default.removeItem(at: directory) }
    let arrivals = Arrivals()
    let big = Task { let page = try await client.request("big", timeout: 60); await arrivals.note("big"); return page }
    try await Task.sleep(for: .milliseconds(100))
    let small = try await client.request("session.output", params: .object(["id": .string("s"), "after": .number(0)]), timeout: 60)
    await arrivals.note("small")
    let page = try await big.value
    #expect(small["chunks"] == .array([]))
    if case .array(let files) = page["files"] { #expect(files.count == 120_000) } else { Issue.record("no files") }
    #expect(await arrivals.order == ["small", "big"])
}

// An older runtime that writes `id` after `result`: the full envelope decode finds it.
@Test func anOlderRuntimesRepliesAreMatchedByAFullDecode() async throws {
    let (client, directory) = try standIn("old", """
    for line in sys.stdin.buffer:
        request = json.loads(line)
        reply = json.dumps({"result": {"echo": request["method"], "id": "nested"}, "version": 1, "id": request["id"]})
        sys.stdout.buffer.write(reply.encode() + b"\\n"); sys.stdout.buffer.flush()
    """)
    defer { try? FileManager.default.removeItem(at: directory) }
    let reply = try await client.request("ping")
    #expect(reply["echo"].string == "ping" && reply["id"].string == "nested")
    #expect(await client.isConnected())
}

// SP1 review: with the client's 32-request bound full, a terminal's input is still
// sent, complete and in order (a refused chunk was lost and the next one sent).
@Test func typedInputArrivesCompleteAndInOrderWithTheRequestBoundFull() async throws {
    let (client, directory) = try standIn("cap", """
    received = []
    for line in sys.stdin.buffer:
        request = json.loads(line)
        if request["method"] == "hold": continue
        if request["method"] == "session.input": received.append(request["params"]["data"])
        reply = {"id": request["id"], "version": 1, "result": "".join(received)}
        sys.stdout.buffer.write(json.dumps(reply).encode() + b"\\n"); sys.stdout.buffer.flush()
    """)
    defer { try? FileManager.default.removeItem(at: directory) }
    // 32 requests the stand-in never answers fill the bound.
    let held = (0..<32).map { _ in client.submit("hold", params: .object([:]), timeout: 60) }
    for reply in held { #expect(await reply.sent()) }
    let refused = client.submit("dump", params: .object([:]), timeout: 60)
    #expect(await refused.sent() == false)
    // 2,000 one-character inputs from one serial context, two in flight at a time.
    let keys = (0..<2000).map { String(UnicodeScalar(UInt8(65 + $0 % 26))) }
    var inFlight: [RuntimeReply] = []
    for key in keys {
        let reply = client.submit("session.input", params: .object(["data": .string(key)]))
        #expect(await reply.sent())
        inFlight.append(reply)
        if inFlight.count == 2 { _ = try await inFlight.removeFirst().value() }
    }
    for reply in inFlight { _ = try await reply.value() }
    #expect(await client.isConnected())
    // The bound still holds for everything else; the stand-in got every key, in order.
    do { _ = try await client.request("dump"); Issue.record("the bound let a request through") }
    catch let failure as RuntimeFailure { #expect(failure.code == "pending") }
    let typed = try await client.submit("session.input", params: .object(["data": .string("")])).value()
    #expect(typed == .string(keys.joined()))
    _ = held
}

// ST8: the user's own terminals (`terminal.*`) get the lanes task terminals have: with the
// 32-request bound full, a key and a held poll are both sent, and the poll takes no slot.
@Test func aUsersTerminalTypesAndWaitsForOutputWithTheRequestBoundFull() async throws {
    let (client, directory) = try standIn("terminal-lanes", """
    held = []
    for line in sys.stdin.buffer:
        request = json.loads(line)
        if request["method"] == "hold" or "wait_ms" in request.get("params", {}): held.append(request); continue
        result = [r["method"] + ":" + str(r["params"].get("wait_ms", "")) for r in held if r["method"] != "hold"]
        for answered in ([r for r in held if r["method"] == "hold"][:1] if request["params"].get("data") == "free" else []):
            held.remove(answered)
            sys.stdout.buffer.write(json.dumps({"id": answered["id"], "version": 1, "result": None}).encode() + b"\\n")
        sys.stdout.buffer.write(json.dumps({"id": request["id"], "version": 1, "result": result}).encode() + b"\\n"); sys.stdout.buffer.flush()
    """)
    defer { try? FileManager.default.removeItem(at: directory) }
    let hold = (0..<32).map { _ in client.submit("hold", params: .object([:]), timeout: 60) }
    for reply in hold { #expect(await reply.sent()) }
    #expect(await client.submit("dump", params: .object([:]), timeout: 60).sent() == false)
    let poll = JSONValue.object(["id": .string("own"), "after": .number(0), "wait_ms": .number(2000)])
    #expect(await client.submit("terminal.output", params: poll, timeout: 60).sent())
    let input = { (data: String) in JSONValue.object(["id": .string("own"), "data": .string(data)]) }
    let typed = try await client.request("terminal.input", params: input("a"))
    #expect(typed == .array([.string("terminal.output:2000")]))
    // One slot freed is one slot free: the held poll isn't counted.
    _ = try await client.request("terminal.input", params: input("free"))
    _ = try await hold[0].value()
    #expect(await client.submit("dump", params: .object([:]), timeout: 60).sent())
    // A poll answered late keeps its terminal's lane, as a task's does: the next isn't piled on it.
    let late = JSONValue.object(["id": .string("late"), "after": .number(0), "wait_ms": .number(2000)])
    for code in ["local_timeout", "pending"] {
        do { _ = try await client.request("terminal.output", params: late, timeout: 0.05); Issue.record("a held poll was answered") }
        catch let failure as RuntimeFailure { #expect(failure.code == code) }
    }
    #expect(await client.isConnected())
}
