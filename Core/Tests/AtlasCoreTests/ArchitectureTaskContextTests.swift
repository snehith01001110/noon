import Foundation
import Testing
@testable import AtlasCore

private func fastAPI() throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: "fastapi-compose.full", withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

private let project = "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44"

@Test func capturesSelectedSystemsInOrderFromThePublication() throws {
    let p = try fastAPI()
    let projection = ArchitectureProjection(p)
    let scene = projection.scene(ArchitectureSceneRequest(contextID: try #require(p.contexts.first { $0.isDefault }).id))
    let db = try #require(scene.cards.first { $0.title == "db" }?.entityID)
    let backend = try #require(scene.cards.first { $0.title == "backend" }?.entityID)
    let context = try #require(ArchitectureTaskContext.capture(projectID: project, publication: p, entityIDs: [db, backend, "compose:unknown", db]))
    #expect(context.systems.map(\.name) == ["db", "backend"] && context.publicationID == p.publicationID)
    #expect(context.systems[0].kind == "datastore" && context.systems[0].paths == p.entities.first { $0.id == db }?.ownedPaths)
    try context.validate(projectID: project)
    #expect(ArchitectureTaskContext.capture(projectID: project, publication: p, entityIDs: ["compose:none"]) == nil)
    let many = Array(p.entities.prefix(17).map(\.id))
    #expect(ArchitectureTaskContext.capture(projectID: project, publication: p, entityIDs: many) == nil)
    // Mirrors the runtime's structural rules.
    #expect(throws: (any Error).self) { try context.validate(projectID: "foreign") }
    let bad = [
        ArchitectureTaskContext.System(id: "Compose:x", name: "x", kind: "application", paths: []),
        ArchitectureTaskContext.System(id: "compose:x", name: "x\ny", kind: "application", paths: []),
        ArchitectureTaskContext.System(id: "compose:x", name: "x", kind: "role", paths: []),
        ArchitectureTaskContext.System(id: "compose:x", name: "x", kind: "application", paths: ["Li4vZXRj"]),
    ]
    for system in bad {
        #expect(throws: (any Error).self) { try ArchitectureTaskContext(projectID: project, publicationID: p.publicationID, systems: [system]).validate(projectID: project) }
    }
}

@Test func promptsAndRequestsMatchTheRuntime() throws {
    // The runtime's own unit test uses this exact capture and text.
    let context = ArchitectureTaskContext(projectID: "p", publicationID: "sha256:" + String(repeating: "a", count: 64), systems: [
        .init(id: "compose:d.Lg.s.YmFja2VuZA", name: "backend", kind: "application", paths: ["YmFja2VuZA"]),
    ])
    #expect(try ArchitectureTaskContext.effectivePrompt(instructions: "do it", scope: nil, context: context)
        == "do it\n\nNoon selected systems (context only; file access is unrestricted):\n[{\"kind\":\"application\",\"name\":\"backend\",\"paths\":[\"backend\"]}]")
    #expect(try ArchitectureTaskContext.effectivePrompt(instructions: "do it", scope: nil, context: nil) == nil)
    // Wire names match the runtime's.
    let json = try #require(String(data: JSONEncoder().encode(context), encoding: .utf8))
    #expect(json.contains("\"project_id\"") && json.contains("\"publication_id\"") && json.contains("\"systems\""))
    #expect(try JSONDecoder().decode(ArchitectureTaskContext.self, from: Data(json.utf8)) == context)
    // Without the capability the field is not sent at all (an older runtime refuses it).
    let without = try TaskRequest.draft(id: "d", projectID: "p", title: "t", provider: "Shell", scope: nil, context: context, contextSupported: false)
    #expect(without["requested_context"] == nil && without["requested_scope"] == .null)
    let with = try TaskRequest.draft(id: "d", projectID: "p", title: "t", provider: "Shell", scope: nil, context: context, contextSupported: true)
    #expect(with["requested_context"] == (try JSONValue.encode(context)))
}

@Test func selectedSystemsAnchorSessionsAndPrefillNewTasks() throws {
    let p = try fastAPI()
    let projection = ArchitectureProjection(p)
    let request = ArchitectureSceneRequest(contextID: try #require(p.contexts.first { $0.isDefault }).id)
    let scene = projection.scene(request)
    let backend = try #require(scene.cards.first { $0.title == "backend" })
    let placed = ArchitectureLaidOutScene(scene: scene, geometry: try NativeSceneLayout.layout(scene.input))
    let overlay = ArchitectureOverlay.build(placed, projection: projection, ownership: ArchitectureOwnershipIndex(p), sessions: [
        ArchitectureOverlaySession(sessionID: "s1", requestedEntityIDs: [backend.entityID]),
    ], now: 0)
    #expect(overlay.anchors["s1"] == backend.nodeID && overlay.badges[backend.nodeID]?.requestedBy == ["s1"])
    let resolved = TaskCreationContext.resolve(selection: .entity(projectID: "p", entityID: backend.entityID), canvasScope: .allProjects)
    #expect(resolved.projectID == "p" && resolved.entityID == backend.entityID)
}

@Test func theClientNegotiatesTaskContext() async throws {
    for advertised in [true, false] {
        let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("responder")
        let capabilities = advertised ? "['architecture_map_v1','architecture_task_context_v1']" : "['architecture_map_v1']"
        let script = """
        #!/usr/bin/env python3
        import json, sys
        for line in sys.stdin:
            r=json.loads(line)
            result={'protocol_version':1,'capabilities':\(capabilities)} if r['method']=='hello' else {}
            print(json.dumps({'version':1,'id':r['id'],'result':result}),flush=True)
            if r['method']=='shutdown': break
        """
        try Data((script + "\n").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
        try await client.handshake()
        #expect(await client.supportsTaskContext() == advertised)
        try await client.shutdown()
    }
}

/// A task started from areas, before systems replaced them: its popover marks those no system carries.
@Test func requestedAreasNotOnTheMapAreFoundByTheirSystemsKeys() throws {
    let p = try fastAPI()
    let group = try #require(p.entities.first { $0.kind == .sourceGroup && $0.legacyAreaKey != nil })
    let key = try #require(group.legacyAreaKey)
    let suffix = String(key.drop(while: { $0 != ":" }).dropFirst())
    let prefix = String(key.prefix(while: { $0 != ":" }))
    let area = "\(prefix):\(project):\(suffix)"
    let gone = "dir:\(project):bm9uZQ", foreign = "dir:foreign:x"
    let scope = TaskScope(projectID: project, areas: [area, gone, foreign].map { .init(id: $0, name: "Named") })
    #expect(scope.missingAreaIDs(in: p) == [gone, foreign])
}
