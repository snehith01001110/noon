import Foundation
import Testing
@testable import AtlasCore

// ED0: `files.read`'s digest and stamp, `files.write`'s reply, and RuntimeClient's
// save lane and large frames on the wire.

private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}
private let digest = String(repeating: "ab", count: 32)
private let stampJSON = #"{"dev":16777230,"ino":76659324,"size":4,"mtime":[1793347920,936120270],"ctime":[1793347920,959282223],"mode":33188}"#

// MARK: Decoding

@Test func fileContentDecodesItsDigestAndStamp() throws {
    let text = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":4,"kind":"text","truncated":false,"lossy":false,"observed_at":1,"content":"two\n","line_count":1,"digest":"\#(digest)","stamp":\#(stampJSON)}"#)
    #expect(text.digest == digest)
    #expect(text.stamp == FileStamp(dev: 16777230, ino: 76659324, size: 4, mtime: [1793347920, 936120270],
                                    ctime: [1793347920, 959282223], mode: 33188))
    // An older runtime, a null digest (truncated), and a digest that isn't one.
    let old = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":4,"kind":"text","content":"x"}"#)
    #expect(old.digest == nil && old.stamp == nil)
    let cut = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":4,"kind":"text","content":"x","digest":null,"stamp":\#(stampJSON)}"#)
    #expect(cut.digest == nil && cut.stamp != nil)
    let upper = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":4,"kind":"text","content":"x","digest":"\#(digest.uppercased())","stamp":{"dev":1}}"#)
    #expect(upper.digest == nil && upper.stamp == nil)
    // A poll whose digest differs is new content.
    #expect(!text.sameContent(as: FileContent(id: "YQ==", path: "a", size: 4, kind: .text, observedAt: 2, content: "two\n", lineCount: 1)))
}

@Test func fileWriteResultDecodesWrittenAndEveryRefusal() throws {
    let written = try decode(FileWriteResult.self, #"{"result":"written","digest":"\#(digest)","stamp":\#(stampJSON),"size":4,"observed_at":5}"#)
    #expect(written.succeeded && written.digest == digest && written.size == 4 && written.stamp?.ino == 76659324)
    for reason in ["path_invalid", "agent_working", "merging", "repository_operating", "workspace_unavailable",
                   "read_only", "in_the_way", "case_conflict", "changed_on_disk"] {
        let refused = try decode(FileWriteResult.self, #"{"result":"refused","reason":"\#(reason)","detail":"why"}"#)
        #expect(refused.outcome == .refused && refused.reason?.rawValue == reason && refused.detail == "why")
    }
    let changed = try decode(FileWriteResult.self, #"{"result":"refused","reason":"changed_on_disk","detail":"d","digest":"\#(digest)","stamp":\#(stampJSON)}"#)
    #expect(changed.reason == .changedOnDisk && changed.digest == digest && changed.stamp != nil)
}

@Test func fileWriteResultFailsClosed() throws {
    // Unknown results and reasons are never success, nor a known refusal.
    let future = try decode(FileWriteResult.self, #"{"result":"queued","digest":"\#(digest)","stamp":\#(stampJSON),"size":4}"#)
    #expect(future.outcome == .unknown && !future.succeeded)
    let reason = try decode(FileWriteResult.self, #"{"result":"refused","reason":"quota","detail":"x"}"#)
    #expect(reason.outcome == .unknown && reason.reason == .unknown)
    // A save claimed without what was saved is not a save.
    for json in [#"{"result":"written","stamp":\#(stampJSON),"size":4}"#,
                 #"{"result":"written","digest":"nope","stamp":\#(stampJSON),"size":4}"#,
                 #"{"result":"written","digest":"\#(digest)","size":4}"#,
                 #"{"result":"written","digest":"\#(digest)","stamp":\#(stampJSON)}"#] {
        #expect(try decode(FileWriteResult.self, json).outcome == .unknown, "\(json)")
    }
    #expect(FileDigest.isValid(digest) && !FileDigest.isValid(digest.uppercased()) && !FileDigest.isValid("ab"))
}

// MARK: RuntimeClient's save lane

private func withSaveRuntime(capabilities: [String] = ["frames_v2", "files_write_v1"],
                             _ body: (RuntimeClient, URL) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("save-runtime")
    // Records each request's method, params and frame size; holds a save whose
    // content is "hold" until "release".
    let script = #"""
    #!/usr/bin/env python3
    import base64, json, sys, pathlib
    root = pathlib.Path(__file__).parent
    capabilities = CAPABILITIES
    held = []
    def send(r, v):
        print(json.dumps({'version': 1, 'id': r['id'], 'result': v}), flush=True)
    for line in sys.stdin:
        r = json.loads(line)
        m, p = r['method'], r.get('params', {})
        if m == 'hello':
            send(r, {'protocol_version': 1, 'runtime_version': 'fixture', 'capabilities': capabilities}); continue
        with open(root / 'requests.jsonl', 'a') as f:
            f.write(json.dumps({'method': m, 'params': p, 'bytes': len(line)}) + '\n')
        if m == 'files.write':
            if base64.b64decode(p['base64']) == b'hold':
                held.append(r); continue
            send(r, {'result': 'written', 'digest': 'ab' * 32, 'size': len(base64.b64decode(p['base64'])), 'observed_at': 1,
                     'stamp': {'dev': 1, 'ino': 2, 'size': 3, 'mtime': [4, 5], 'ctime': [6, 7], 'mode': 33188}})
        elif m == 'release':
            for h in held:
                send(h, {'result': 'refused', 'reason': 'changed_on_disk', 'detail': 'late'})
            held.clear(); send(r, {})
        else:
            send(r, {})
            if m == 'shutdown': break
    """#.replacingOccurrences(of: "CAPABILITIES", with: "[" + capabilities.map { "'\($0)'" }.joined(separator: ", ") + "]")
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    do {
        try await client.handshake()
        try await body(client, directory.appendingPathComponent("requests.jsonl"))
        try? await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}
private func recorded(_ url: URL) throws -> [JSONValue] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
}
private let session = FilesRoot.session("11111111-2222-3333-4444-555555555555")

@Test func runtimeClientSendsSavesWithTheirExactParams() async throws {
    try await withSaveRuntime { client, log in
        #expect(await client.supportsFramesV2())
        #expect(await client.supportsFilesWrite())
        let saved = try await client.writeFile(root: session, fileID: id("a.txt"), data: Data("two\n".utf8), expectedDigest: digest)
        #expect(saved.succeeded && saved.size == 4 && saved.stamp?.ino == 2)
        let created = try await client.writeFile(root: .project("p1"), fileID: id("run.sh"), data: Data("#!/bin/sh\n".utf8),
                                                 expectedDigest: nil, mode: 0o755)
        #expect(created.succeeded)
        // The whole 2 MiB in one large frame.
        let big = Data(repeating: UInt8(ascii: "x"), count: FileWriteLimits.contentBytes)
        #expect(try await client.writeFile(root: session, fileID: id("big.txt"), data: big, expectedDigest: digest).succeeded)
        let requests = try recorded(log)
        #expect(requests.count == 3)
        #expect(requests[0]["method"] == .string("files.write"))
        #expect(requests[0]["params"] == .object([
            "root": .object(["session": .string("11111111-2222-3333-4444-555555555555")]), "id": .string(id("a.txt")),
            "base64": .string(Data("two\n".utf8).base64EncodedString()), "expected_digest": .string(digest)]))
        #expect(requests[1]["params"]["expected_digest"] == .string(""))
        #expect(requests[1]["params"]["mode"] == .number(493))
        #expect(requests[1]["params"]["root"] == .object(["project": .string("p1")]))
        if case .number(let bytes) = requests[2]["bytes"] { #expect(bytes > 2_700_000) } else { Issue.record("No frame size") }
        // Checked before sending: over 2 MiB, a malformed digest, a mode on a replacement.
        for (data, expected, mode) in [(big + Data([1]), Optional(digest), Optional<Int>.none), (Data("x".utf8), "AB", nil),
                                       (Data("x".utf8), digest, 0o755), (Data("x".utf8), nil, 0o777)] {
            do { _ = try await client.writeFile(root: session, fileID: id("a.txt"), data: data, expectedDigest: expected, mode: mode); Issue.record("Sent") }
            catch { #expect((error as? RuntimeFailure)?.code == "not_sent") }
        }
        #expect(try recorded(log).count == 3)
        // Other requests keep the 64 KiB bound.
        do { _ = try await client.request("ping", params: .object(["x": .string(String(repeating: "x", count: 70_000))])); Issue.record("Sent") }
        catch { #expect((error as? RuntimeFailure)?.code == RuntimeFailure.requestTooLarge) }
    }
}

@Test func aSlowSaveKeepsItsSlotAndTheConnection() async throws {
    try await withSaveRuntime { client, log in
        client.unresponsiveAfter = 0.2
        do { _ = try await client.writeFile(root: session, fileID: id("a.txt"), data: Data("hold".utf8), expectedDigest: digest, timeout: 0.05); Issue.record("Save should time out") }
        catch {
            #expect(RuntimeClient.isAwaitingReply(error))
            #expect(error.localizedDescription.contains("taking longer than expected"))
        }
        // Never sent again while it may still be writing; another file, another root and
        // other requests still go, and the late save never disconnects.
        do { _ = try await client.writeFile(root: session, fileID: id("a.txt"), data: Data("x".utf8), expectedDigest: digest); Issue.record("Second save of the file was sent") }
        catch { #expect((error as? RuntimeFailure)?.code == "not_sent" && error.localizedDescription.contains("still being saved")) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await client.writeFile(root: session, fileID: id("b.txt"), data: Data("x".utf8), expectedDigest: digest).succeeded)
        #expect(try await client.writeFile(root: .project("p1"), fileID: id("a.txt"), data: Data("x".utf8), expectedDigest: digest).succeeded)
        _ = try await client.request("ping")
        #expect(await client.isConnected())
        _ = try await client.request("release")
        var freed = false
        for _ in 0..<100 {
            if let saved = try? await client.writeFile(root: session, fileID: id("a.txt"), data: Data("x".utf8), expectedDigest: digest) {
                freed = saved.succeeded; break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(freed)
        #expect(try recorded(log).filter { $0["method"] == .string("files.write") && $0["params"]["id"] == .string(id("a.txt")) }.count == 3)
    }
}

@Test func savesNeedTheCapabilityAndLargeFramesNeedFramesV2() async throws {
    try await withSaveRuntime(capabilities: ["files_write_v1"]) { client, log in
        #expect(!(await client.supportsFramesV2()))
        #expect(!(await client.supportsFilesWrite()))
        do { _ = try await client.writeFile(root: session, fileID: id("a.txt"), data: Data("x".utf8), expectedDigest: digest); Issue.record("Sent") }
        catch { #expect((error as? RuntimeFailure)?.code == "not_sent" && error.localizedDescription.contains("can’t save")) }
        // A frame an older runtime would end the connection on is never sent.
        do { _ = try await client.writeFile(root: session, fileID: id("a.txt"), data: Data(count: 100_000), expectedDigest: digest); Issue.record("Sent") }
        catch { #expect((error as? RuntimeFailure)?.code == RuntimeFailure.requestTooLarge) }
        let sent = try recorded(log)
        #expect(sent.isEmpty)
        #expect(await client.isConnected())
    }
    try await withSaveRuntime(capabilities: ["frames_v2"]) { client, _ in
        #expect(await client.supportsFramesV2())
        #expect(!(await client.supportsFilesWrite()))
    }
}
