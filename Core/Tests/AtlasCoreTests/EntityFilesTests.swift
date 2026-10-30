import Foundation
import Testing
@testable import AtlasCore

// WB0: `project.architecture.files` and `files.find` replies, their wrappers and
// their capabilities.

private func responder(capabilities: String, replies: String = "{}") throws -> (RuntimeClient, URL) {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let executable = directory.appendingPathComponent("responder")
    let script = """
    #!/usr/bin/env python3
    import json, sys
    replies = \(replies)
    for line in sys.stdin:
        r = json.loads(line)
        if r['method'] == 'hello':
            result = {'protocol_version': 1, 'capabilities': \(capabilities)}
        else:
            result = replies.get(r['method'], {})
            if callable(result):
                result = result(r['params'])
        print(json.dumps({'version': 1, 'id': r['id'], 'result': result}), flush=True)
        if r['method'] == 'shutdown': break
    """
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return (try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state")), directory)
}

@Test func handshakeAdvertisesEntityFilesAndFindOnlyWithTheirCapabilities() async throws {
    for (capabilities, files, find) in [("['architecture_files_v1', 'files_find_v1']", true, true),
                                        ("['architecture_files_v1']", true, false),
                                        ("['files_find_v1']", false, true), ("[]", false, false)] {
        let (client, directory) = try responder(capabilities: capabilities)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await client.supportsArchitectureFiles() == false)
        #expect(await client.supportsFilesFind() == false)
        try await client.handshake()
        #expect(await client.supportsArchitectureFiles() == files)
        #expect(await client.supportsFilesFind() == find)
        try await client.shutdown()
    }
}

@Test func entityFilesPagesDecode() throws {
    let reply: JSONValue = .object([
        "publication_id": .string("sha256:1"), "entity_id": .string("structure:dir:YQ"),
        "files": .array([
            .object(["id": .string("YS9iLnB5"), "path": .string("a/b.py"), "kind": .string("file"), "size": .number(12), "source": .bool(true)]),
            .object(["id": .string("YS9j"), "path": .string("a/c"), "kind": .string("door"), "source": .bool(false)]),
        ]),
        "next_cursor": .string("Zm9v"), "truncated": .bool(false), "observed_at": .number(5),
    ])
    let page = try reply.decode(ArchitectureEntityFiles.self)
    #expect(page.publicationID == "sha256:1" && page.entityID == "structure:dir:YQ")
    #expect(page.files == [ArchitectureEntityFile(id: "YS9iLnB5", path: "a/b.py", size: 12, source: true),
                           ArchitectureEntityFile(id: "YS9j", path: "a/c", kind: .other)])
    #expect(page.nextCursor == "Zm9v" && !page.truncated && page.observedAt == 5)
    // The id is a Files id: it names the same raw path.
    #expect(FilesNavigation.rawPath(fileID: page.files[0].id) == Array("a/b.py".utf8))
    let last = try JSONValue.object(["publication_id": .string("p"), "entity_id": .string("e"), "files": .array([])])
        .decode(ArchitectureEntityFiles.self)
    #expect(last.nextCursor == nil && last.files.isEmpty && !last.truncated)
    #expect(throws: (any Error).self) { try JSONValue.object(["entity_id": .string("e"), "files": .array([])]).decode(ArchitectureEntityFiles.self) }
}

@Test func fileFindResultsDecode() throws {
    let reply: JSONValue = .object([
        "root_path": .string("/r"),
        "matches": .array([
            .object(["id": .string("c3JjL2FwcC5qcw=="), "path": .string("src/app.js"), "kind": .string("file"), "score": .number(174)]),
            .object(["id": .string("bA=="), "path": .string("l"), "kind": .string("symlink"), "score": .number(-3)]),
        ]),
        "scanned": .number(7), "matched": .number(2), "truncated": .bool(true), "observed_at": .number(9),
    ])
    let result = try reply.decode(FileFindResult.self)
    #expect(result.rootPath == "/r" && result.scanned == 7 && result.matched == 2 && result.truncated && result.observedAt == 9)
    #expect(result.matches == [FileFindMatch(id: "c3JjL2FwcC5qcw==", path: "src/app.js", score: 174),
                               FileFindMatch(id: "bA==", path: "l", kind: .symlink, score: -3)])
    let bare = try JSONValue.object(["root_path": .string("/r"), "matches": .array([]), "scanned": .number(0)]).decode(FileFindResult.self)
    #expect(bare.matched == nil && !bare.truncated)
}

@Test func wrappersSendTheirParametersAndCheckTheReply() async throws {
    let replies = """
    {
        'files.find': lambda p: {'root_path': '/r', 'scanned': 1, 'matched': 1, 'truncated': False, 'observed_at': 1,
                                 'matches': [{'id': 'eA==', 'path': json.dumps(p, sort_keys=True), 'kind': 'file', 'score': 1}]},
        'project.architecture.files': lambda p: {'publication_id': p.get('publication_id', 'sha256:default'),
                                                 'entity_id': 'other' if p.get('cursor') == 'wrong' else p['entity_id'],
                                                 'files': [{'id': 'eA==', 'path': json.dumps(p, sort_keys=True), 'kind': 'file', 'size': 1, 'source': False}],
                                                 'truncated': False, 'observed_at': 1},
    }
    """
    let (client, directory) = try responder(capabilities: "['architecture_files_v1', 'files_find_v1']", replies: replies)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await client.handshake()
    let found = try await client.findFiles(root: .session("s"), query: "sajs", limit: 5)
    #expect(found.matches.first?.path == #"{"limit": 5, "query": "sajs", "root": {"session": "s"}}"#)
    let page = try await client.architectureFiles(projectID: "p", entityID: "e", publicationID: "sha256:x", cursor: "c", limit: 2)
    #expect(page.files.first?.path == #"{"cursor": "c", "entity_id": "e", "id": "p", "limit": 2, "publication_id": "sha256:x"}"#)
    let current = try await client.architectureFiles(projectID: "p", entityID: "e")
    #expect(current.publicationID == "sha256:default")
    await #expect(throws: (any Error).self) { try await client.architectureFiles(projectID: "p", entityID: "e", cursor: "wrong") }
    try await client.shutdown()
}
