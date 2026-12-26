import Foundation
import Testing
@testable import AtlasCore

/// A fake runtime that holds architecture reads until `release`, so timeouts and
/// reservations can be observed while controls keep working.
private func withArchitectureFixture(_ body: (RuntimeClient) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("architecture-runtime")
    let script = #"""
    #!/usr/bin/env python3
    import json, os, sys
    held, released = [], False
    def send(request, result=None):
        print(json.dumps({'version': 1, 'id': request['id'], 'result': result or {'pid': os.getpid(), 'held': len(held)}}), flush=True)
    for line in sys.stdin:
        request = json.loads(line)
        method = request['method']
        if method == 'hello':
            send(request, {'protocol_version': 1, 'capabilities': ['architecture_map_v1'], 'max_sessions': 8})
            continue
        if method.startswith('project.architecture.') or method == 'session.changes':
            if not released:
                held.append(request)
                continue
        if method == 'release':
            released = True
            for old in held:
                send(old)
            held.clear()
        send(request)
        if method == 'shutdown':
            break
    """#
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    do {
        try await body(client)
        try? await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}

@Test func slowArchitectureReadsFailLocallyAndKeepTheConnection() async throws {
    try await withArchitectureFixture { client in
        try await client.handshake()
        #expect(await client.supportsArchitectureMap())
        let before = try await client.request("ping")
        do { _ = try await client.readArchitecture(projectID: "fixture", timeout: 0.05); Issue.record("read should time out") }
        catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
        // The fatal path closes the connection; a local timeout must not.
        let during = try await client.request("ping")
        #expect(during["pid"] == before["pid"])
        // The timed-out request still holds its reservation: an identical one is refused.
        do { _ = try await client.readArchitecture(projectID: "fixture", timeout: 0.05); Issue.record("duplicate should be refused") }
        catch { #expect(error.localizedDescription.contains("still pending")) }
        // Three more distinct reads fill the bound of four; a fifth is refused.
        for project in ["a", "b", "c"] {
            do { _ = try await client.readArchitecture(projectID: project, timeout: 0.05) } catch {}
        }
        do { _ = try await client.readArchitecture(projectID: "d", timeout: 0.05); Issue.record("fifth read should be refused") }
        catch { #expect(error.localizedDescription.contains("Map requests are still pending")) }
        // Architecture reads do not consume the two repository-inspection slots.
        do { _ = try await client.request("session.changes", params: .object(["id": .string("g1")]), timeout: 0.05) } catch {
            #expect(error.localizedDescription.contains("timed out"))
        }
        _ = try await client.request("release")
        let after = try await client.request("ping")
        #expect(after["pid"] == before["pid"])
        _ = try await client.request("project.architecture.read", params: .object(["id": .string("d")]))
    }
}

@Test func architectureEvidenceUsesTheInspectionSlots() async throws {
    try await withArchitectureFixture { client in
        try await client.handshake()
        for identity in ["first", "second"] {
            do { _ = try await client.request("project.architecture.evidence", params: .object(["id": .string(identity)]), timeout: 0.05) }
            catch { #expect(error.localizedDescription.contains("timed out")) }
        }
        do { _ = try await client.request("session.changes", params: .object(["id": .string("third")]), timeout: 0.05); Issue.record("third inspection should be refused") }
        catch { #expect(error.localizedDescription.contains("Two repository reads")) }
        _ = try await client.request("release")
    }
}

@Test func assemblyRejectsAHeaderThatDoesNotMatchItsRecords() throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Runtime/fixtures/architecture/vectors/valid-base.json"))
    let full = try JSONDecoder().decode(JSONValue.self, from: data)
    guard case .object(var fields) = full else { Issue.record("fixture is not an object"); return }
    var records: [String: [JSONValue]] = [:]
    for name in ArchitecturePublication.collections {
        if case .array(let items) = fields.removeValue(forKey: name) { records[name] = items }
    }
    let header = try ArchitectureHeader(.object(fields))
    let publication = try ArchitecturePublication.assemble(header: header, records: records)
    #expect(publication.publicationID == header.publicationID)
    var dropped = records
    dropped["occurrences"] = Array((records["occurrences"] ?? []).dropLast())
    #expect(throws: ArchitectureError.self) { try ArchitecturePublication.assemble(header: header, records: dropped) }
}

/// EN2 review: a version 2 publication reassembled from its header and pages
/// keeps what this version doesn't know, and its hashes hold.
@Test func assemblyReadsAVersion2PublicationWithItsUnknownFields() throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Runtime/fixtures/architecture/vectors/valid-v2-extended.json"))
    let full = try JSONDecoder().decode(JSONValue.self, from: data)
    guard case .object(var fields) = full else { Issue.record("fixture is not an object"); return }
    var records: [String: [JSONValue]] = [:]
    for name in ArchitecturePublication.collections {
        if case .array(let items) = fields.removeValue(forKey: name) { records[name] = items }
    }
    let header = try ArchitectureHeader(.object(fields))
    let publication = try ArchitecturePublication.assemble(header: header, records: records)
    #expect(publication.publicationID == header.publicationID)
    #expect(publication.entities.contains { $0.kind.rawValue == "workflow" && !$0.kind.isKnown })
    #expect(publication.canonicalJSON() == data)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for the live architecture bridge"))
func liveRuntimePublishesAndTheClientReassemblesAVerifiedPublication() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    let root = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    let repo = root.appendingPathComponent("architecture bridge")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ arguments: [String]) throws {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repo.path] + arguments
        let output = Pipe(); process.standardOutput = output; process.standardError = output
        try process.run(); _ = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RuntimeFailure("git \(arguments) failed") }
    }
    try git(["init", "-qb", "main"]); try git(["config", "user.name", "Atlas Fixture"]); try git(["config", "user.email", "f@atlas.invalid"])
    try Data("fixture\n".utf8).write(to: repo.appendingPathComponent("README.md"))
    try git(["add", "-A"]); try git(["commit", "-qm", "baseline"])
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
    do {
        try await client.handshake()
        #expect(await client.supportsArchitectureMap())
        let project = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string ?? ""
        _ = try await client.refreshArchitecture(projectID: project)
        var read = try await client.readArchitecture(projectID: project)
        for _ in 0..<400 where read.structure == nil || read.job.state != "idle" {
            try await Task.sleep(nanoseconds: 50_000_000)
            read = try await client.readArchitecture(projectID: project)
        }
        let header = try #require(read.preferred)
        let publication = try await client.architecturePublication(projectID: project, header: header)
        #expect(Set(publication.entities.map(\.kind)) == [.repository, .sourceGroup])
        #expect(publication.entities.first { $0.kind == .repository }?.name == "architecture bridge")
        #expect(publication.owner(of: Array("README.md".utf8))?.name == "Project files")
        try? await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}
