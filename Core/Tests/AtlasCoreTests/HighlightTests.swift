import Foundation
import Testing
@testable import AtlasCore

// HL0: `files.read`'s highlight fields, `files.highlight`'s reply, and RuntimeClient's
// highlight requests on the wire.

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

// MARK: Decoding

@Test func fileContentDecodesLanguageAndSpans() throws {
    let read = try decode(FileContent.self, #"{"id":"YQ==","path":"a.swift","size":36,"kind":"text","content":"func foo() -> Int { return 1 } // c\n","language":"swift","highlights":[[0,4,"keyword"],[5,8,"function"],[14,17,"type"],[31,35,"comment"]],"highlights_truncated":false}"#)
    #expect(read.language == "swift")
    #expect(read.highlights == [HighlightSpan(start: 0, end: 4, kind: .keyword), HighlightSpan(start: 5, end: 8, kind: .function),
                                HighlightSpan(start: 14, end: 17, kind: .type), HighlightSpan(start: 31, end: 35, kind: .comment)])
    #expect(!read.highlightsTruncated)
    // An older runtime, or a read without `highlight`: nothing.
    let old = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x"}"#)
    #expect(old.language == nil && old.highlights == nil && !old.highlightsTruncated)
    // Too large for spans.
    let big = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x","language":"go","highlights":[],"highlights_truncated":true}"#)
    #expect(big.language == "go" && big.highlights == [] && big.highlightsTruncated)
    // Spans aren't content: a poll without them is the same file.
    #expect(read.sameContent(as: FileContent(id: "YQ==", path: "a.swift", size: 36, kind: .text,
                                             content: "func foo() -> Int { return 1 } // c\n")))
    // Every class the runtime sends is known.
    #expect(HighlightClass.allCases.map(\.rawValue) == ["keyword", "string", "comment", "number", "function", "type", "constant",
                                                        "property", "punctuation", "operator", "tag", "attribute", "variable", "embedded"])
}

@Test func highlightSpansFailClosed() throws {
    // Unknown classes, malformed spans and spans out of order are skipped; the rest stay.
    let json = #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x","language":"rust","highlights":[[0,2,"keyword"],[2,3,"sparkle"],"junk",[3,4],[3,4,"string",1],[3.5,4,"string"],["3","4","string"],[4,4,"number"],[5,4,"number"],[1,6,"type"],[6,9,"comment"],{"a":1},[9,10,"operator"]],"highlights_truncated":false}"#
    let read = try decode(FileContent.self, json)
    #expect(read.highlights == [HighlightSpan(start: 0, end: 2, kind: .keyword), HighlightSpan(start: 6, end: 9, kind: .comment),
                                HighlightSpan(start: 9, end: 10, kind: .operator)])
    // Not a list: no spans, and the file still reads.
    let odd = try decode(FileContent.self, #"{"id":"YQ==","path":"a","size":1,"kind":"text","content":"x","language":7,"highlights":{"x":1},"highlights_truncated":"no"}"#)
    #expect(odd.content == "x" && odd.language == nil && odd.highlights == nil && !odd.highlightsTruncated)
    let result = try decode(HighlightResult.self, #"{"language":"swift","highlights":[[0,1,"tag"],[0,1,"tag"]],"highlights_truncated":true,"observed_at":1}"#)
    #expect(result == HighlightResult(language: "swift", highlights: [HighlightSpan(start: 0, end: 1, kind: .tag)], highlightsTruncated: true))
    let empty = try decode(HighlightResult.self, #"{"language":"swift","highlights":null}"#)
    #expect(empty.highlights.isEmpty && !empty.highlightsTruncated)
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
    import json, sys, pathlib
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
            send(r, {'language': p['language'], 'highlights': [[0, 1, 'keyword']], 'highlights_truncated': False, 'observed_at': 1})
        elif m == 'files.read':
            reply = {'id': p['id'], 'path': 'a.swift', 'size': 1, 'kind': 'text', 'content': 'x', 'observed_at': 1}
            if p.get('highlight'):
                reply.update(language='swift', highlights=[[0, 1, 'variable']], highlights_truncated=False)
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
