import Foundation
import Testing
@testable import AtlasCore

// HL0: `files.read`'s highlight fields, `files.highlight`'s reply, and RuntimeClient's
// highlight requests on the wire.

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

/// `highlights` on the wire: base64 of little-endian (u32 start, u32 end, u8 class) records.
private func packed(_ spans: [(Int, Int, Int)], trailing: [UInt8] = []) -> String {
    var data = Data()
    for (start, end, code) in spans {
        for value in [start, end] { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        data.append(UInt8(code))
    }
    data.append(contentsOf: trailing)
    return data.base64EncodedString()
}

// MARK: Decoding

@Test func fileContentDecodesLanguageAndSpans() throws {
    let read = try decode(FileContent.self, #"{"id":"YQ==","path":"a.swift","size":36,"kind":"text","content":"func foo() -> Int { return 1 } // c\n","language":"swift","highlights":"\#(packed([(0, 4, 0), (5, 8, 4), (14, 17, 5), (31, 35, 2)]))","highlights_truncated":false}"#)
    #expect(read.language == "swift")
    #expect(read.highlights == [HighlightSpan(start: 0, end: 4, kind: .keyword), HighlightSpan(start: 5, end: 8, kind: .function),
                                HighlightSpan(start: 14, end: 17, kind: .type), HighlightSpan(start: 31, end: 35, kind: .comment)])
    #expect(!read.highlightsTruncated)
    // An older runtime, or a read without `highlight`: nothing.
    let old = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x"}"#)
    #expect(old.language == nil && old.highlights == nil && !old.highlightsTruncated)
    // Too large for spans.
    let big = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x","language":"go","highlights":"","highlights_truncated":true}"#)
    #expect(big.language == "go" && big.highlights == [] && big.highlightsTruncated)
    // Spans aren't content: a poll without them is the same file.
    #expect(read.sameContent(as: FileContent(id: "YQ==", path: "a.swift", size: 36, kind: .text,
                                             content: "func foo() -> Int { return 1 } // c\n")))
    // Every class the runtime sends is known.
    #expect(HighlightClass.allCases.map(\.rawValue) == ["keyword", "string", "comment", "number", "function", "type", "constant",
                                                        "property", "punctuation", "operator", "tag", "attribute", "variable", "embedded"])
}

@Test func highlightSpansFailClosed() throws {
    // Unknown class codes, empty or reversed ranges and spans out of order are skipped;
    // a trailing partial record is ignored; the rest stay.
    let spans = packed([(0, 2, 0), (2, 3, 14), (2, 3, 255), (4, 4, 3), (5, 4, 3), (1, 6, 5), (6, 9, 2), (9, 10, 9)],
                       trailing: [1, 2, 3, 4])
    let json = #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x","language":"rust","highlights":"\#(spans)","highlights_truncated":false}"#
    let read = try decode(FileContent.self, json)
    #expect(read.highlights == [HighlightSpan(start: 0, end: 2, kind: .keyword), HighlightSpan(start: 6, end: 9, kind: .comment),
                                HighlightSpan(start: 9, end: 10, kind: .operator)])
    // Not base64, or not a string: no spans, and the file still reads.
    for value in [#""@@not base64""#, #"[[0,1,"keyword"]]"#, #"{"x":1}"#] {
        let odd = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x","language":7,"highlights":\#(value),"highlights_truncated":"no"}"#)
        #expect(odd.content == "x" && odd.language == nil && odd.highlights == nil && !odd.highlightsTruncated)
    }
    // The largest offsets a u32 holds decode exactly.
    let high = try decode(HighlightResult.self, #"{"language":"swift","highlights":"\#(packed([(0, 1, 13), (4_000_000_000, 4_294_967_295, 10)]))"}"#)
    #expect(high.highlights == [HighlightSpan(start: 0, end: 1, kind: .embedded), HighlightSpan(start: 4_000_000_000, end: 4_294_967_295, kind: .tag)])
    let result = try decode(HighlightResult.self, #"{"language":"swift","highlights":"\#(packed([(0, 1, 10), (0, 1, 10)]))","highlights_truncated":true,"observed_at":1}"#)
    #expect(result == HighlightResult(language: "swift", highlights: [HighlightSpan(start: 0, end: 1, kind: .tag)], highlightsTruncated: true))
    let empty = try decode(HighlightResult.self, #"{"language":"swift","highlights":null}"#)
    #expect(empty.highlights.isEmpty && !empty.highlightsTruncated)
}

// MARK: The client path's cost (HL0 review)

/// Frames `line` (with its newline) in 8 KiB reads, as `RuntimeClient` does, then parses
/// the envelope as its queue does: the work every other reply waits behind.
private func clientPath(_ line: Data) throws -> (framing: Duration, envelope: Duration, result: JSONValue) {
    var framer = LineFramer()
    var frames: [Data] = []
    let clock = ContinuousClock()
    let framing = try clock.measure {
        var offset = 0
        while offset < line.count {
            let end = min(offset + 8192, line.count)
            frames += try framer.append(line.subdata(in: offset..<end))
            offset = end
        }
    }
    #expect(frames.count == 1)
    var response: RPCResponse?
    let envelope = try clock.measure { response = try JSONDecoder().decode(RPCResponse.self, from: frames[0]) }
    return (framing, envelope, try #require(response?.result))
}
private func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

@Test func framingIsLinearInTheReplySize() throws {
    // A maximal 8 MiB line in 8 KiB reads: the old framer rescanned the whole pending
    // line per read (about 1,000 × 4 MiB here).
    var line = Data(repeating: UInt8(ascii: "x"), count: 8 * 1024 * 1024 - 1)
    line.append(10)
    var framer = LineFramer()
    let clock = ContinuousClock()
    var count = 0
    let elapsed = try clock.measure {
        var offset = 0
        while offset < line.count {
            let end = min(offset + 8192, line.count)
            count += try framer.append(line.subdata(in: offset..<end)).count
            offset = end
        }
    }
    #expect(count == 1)
    print("HL0 framing 8 MiB in 8 KiB reads: \(ms(elapsed)) ms")
    #expect(ms(elapsed) < 250)
    // Lines split anywhere, several per read, still frame exactly.
    var many = LineFramer()
    var got: [Data] = []
    let text = Data("a\nbb\n\nccc\nd".utf8)
    for byte in text { got += try many.append(Data([byte])) }
    got += try many.append(Data("d\ne\nf".utf8))
    #expect(got.map { String(decoding: $0, as: UTF8.self) } == ["a", "bb", "", "ccc", "dd", "e"])
}

@Test func aMaximalHighlightedReplyIsCheapOnTheClientQueue() throws {
    // 512 KiB of control characters (six bytes of JSON each) and 100,000 spans.
    let content = String(repeating: "\u{1}", count: HighlightLimits.contentBytes)
    let spans = packed((0..<100_000).map { ($0 * 5, $0 * 5 + 3, $0 % 14) })
    let reply = JSONValue.object([
        "version": .number(1), "id": .string("r1"),
        "result": .object(["id": .string("YQ=="), "path": .string("a.swift"), "size": .number(Double(HighlightLimits.contentBytes)),
                           "kind": .string("text"), "truncated": .bool(false), "lossy": .bool(false), "observed_at": .number(1),
                           "content": .string(content), "line_count": .number(1), "language": .string("swift"),
                           "highlights": .string(spans), "highlights_truncated": .bool(true)]),
    ])
    var line = try JSONEncoder().encode(reply)
    line.append(10)
    #expect(line.count > 4_000_000 && line.count < 8 * 1024 * 1024)
    let (framing, envelope, result) = try clientPath(line)
    // Off the queue: the caller's decode, spans unpacked.
    var decoded: FileContent?
    let unpacking = try ContinuousClock().measure { decoded = try result.decode(FileContent.self) }
    #expect(decoded?.highlights?.count == 100_000 && decoded?.content?.utf8.count == HighlightLimits.contentBytes)
    print("HL0 maximal highlighted reply (\(line.count) bytes): framing \(ms(framing)) ms, envelope \(ms(envelope)) ms on the queue; FileContent decode \(ms(unpacking)) ms off it")
    #expect(ms(framing) < 250 && ms(envelope) < 500)
    // A plain 2 MiB read (no spans).
    let plain = JSONValue.object([
        "version": .number(1), "id": .string("r2"),
        "result": .object(["id": .string("YQ=="), "path": .string("a.txt"), "kind": .string("text"),
                           "content": .string(String(repeating: "x", count: 2 * 1024 * 1024))]),
    ])
    var plainLine = try JSONEncoder().encode(plain)
    plainLine.append(10)
    let (plainFraming, plainEnvelope, _) = try clientPath(plainLine)
    print("HL0 plain 2 MiB read: framing \(ms(plainFraming)) ms, envelope \(ms(plainEnvelope)) ms")
    #expect(ms(plainFraming) < 250 && ms(plainEnvelope) < 500)
}

// MARK: RuntimeClient

private func withHighlightRuntime(capabilities: [String], _ body: (RuntimeClient, URL) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("highlight-runtime")
    // Records each request's method, params and frame size.
    let script = #"""
    #!/usr/bin/env python3
    import base64, json, struct, sys, pathlib
    root = pathlib.Path(__file__).parent
    capabilities = CAPABILITIES
    def send(r, v):
        print(json.dumps({'version': 1, 'id': r['id'], 'result': v}), flush=True)
    for line in sys.stdin:
        r = json.loads(line)
        m, p = r['method'], r.get('params', {})
        if m == 'hello':
            send(r, {'protocol_version': 1, 'runtime_version': 'fixture', 'capabilities': capabilities}); continue
        with open(root / 'requests.jsonl', 'a') as f:
            f.write(json.dumps({'method': m, 'params': p, 'bytes': len(line)}) + '\n')
        if m == 'files.highlight':
            send(r, {'language': p['language'], 'highlights': base64.b64encode(struct.pack('<IIB', 0, 1, 0)).decode(),
                     'highlights_truncated': False, 'observed_at': 1})
        elif m == 'files.read':
            reply = {'id': p['id'], 'path': 'a.swift', 'size': 1, 'kind': 'text', 'content': 'x', 'observed_at': 1}
            if p.get('highlight'):
                reply.update(language='swift', highlights=base64.b64encode(struct.pack('<IIB', 0, 1, 12)).decode(),
                             highlights_truncated=False)
            send(r, reply)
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

@Test func runtimeClientSendsHighlightRequests() async throws {
    try await withHighlightRuntime(capabilities: ["frames_v2", "files_highlight_v1"]) { client, log in
        #expect(await client.supportsReadHighlights())
        #expect(await client.supportsFilesHighlight())
        let root = FilesRoot.project("p1")
        let plain = try await client.readFile(root: root, fileID: "YQ==", highlight: false)
        #expect(plain.highlights == nil)
        let read = try await client.readFile(root: root, fileID: "YQ==", highlight: true)
        #expect(read.language == "swift" && read.highlights == [HighlightSpan(start: 0, end: 1, kind: .variable)])
        let spans = try await client.highlight(language: "swift", content: "let x = 1\n")
        #expect(spans.highlights == [HighlightSpan(start: 0, end: 1, kind: .keyword)])
        // Up to 512 KiB, escaped past 64 KiB, in one large frame.
        let controls = String(repeating: "\u{1}", count: HighlightLimits.contentBytes)
        _ = try await client.highlight(language: "typescript", content: controls)
        // Over 512 KiB, or an unknown language: never sent.
        let over = try await client.highlight(language: "swift", content: controls + "x")
        #expect(over == HighlightResult(language: "swift", highlights: [], highlightsTruncated: true))
        do { _ = try await client.highlight(language: "cobol", content: "x"); Issue.record("Sent") }
        catch { #expect((error as? RuntimeFailure)?.code == "not_sent") }
        let requests = try recorded(log)
        #expect(requests.count == 4)
        #expect(requests[0]["params"] == .object(["root": .object(["project": .string("p1")]), "id": .string("YQ==")]))
        #expect(requests[1]["params"]["highlight"] == .bool(true))
        #expect(requests[2]["method"] == .string("files.highlight"))
        #expect(requests[2]["params"] == .object(["language": .string("swift"), "content": .string("let x = 1\n")]))
        #expect(requests[3]["params"]["language"] == .string("typescript"))
        if case .number(let bytes) = requests[3]["bytes"] { #expect(bytes > 3_000_000) } else { Issue.record("No frame size") }
    }
}

@Test func reHighlightingNeedsTheCapabilityAndFramesV2() async throws {
    // Spans with a read work without the large frame; re-highlighting doesn't.
    try await withHighlightRuntime(capabilities: ["files_highlight_v1"]) { client, log in
        #expect(await client.supportsReadHighlights())
        #expect(!(await client.supportsFilesHighlight()))
        let read = try await client.readFile(root: .project("p1"), fileID: "YQ==", highlight: true)
        #expect(read.highlights?.count == 1)
        do { _ = try await client.highlight(language: "swift", content: "x"); Issue.record("Sent") }
        catch { #expect((error as? RuntimeFailure)?.code == "not_sent") }
        let sent = try recorded(log).map { $0["method"] }
        #expect(sent == [.string("files.read")])
    }
    try await withHighlightRuntime(capabilities: ["frames_v2"]) { client, log in
        #expect(!(await client.supportsReadHighlights()))
        #expect(!(await client.supportsFilesHighlight()))
        do { _ = try await client.highlight(language: "swift", content: "x"); Issue.record("Sent") }
        catch { #expect((error as? RuntimeFailure)?.code == "not_sent") }
        let sent = try recorded(log)
        #expect(sent.isEmpty)
        #expect(await client.isConnected())
    }
}
