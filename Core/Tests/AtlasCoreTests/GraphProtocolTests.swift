import Foundation
import Testing
@testable import AtlasCore

@Test func groupingMeaningUsesExactInventoryOriginAndNeverInfersArchitectureFromName() throws {
    let cases: [(String, String?, String)] = [
        ("logical", "user", "Named area"), ("logical", "python_module_family", "Python module family"),
        ("directory", "python_package", "Python package folder"), ("directory", "directory_fallback", "Directory"),
        ("directory", "source_layout", "Source group"), ("directory", "supabase_layout", "Source group"),
        ("directory", nil, "Source group"), ("directory", "future", "Source group"),
        ("directory", "user", "Source group")
    ]
    for (kind, origin, label) in cases {
        var input: [String: Any] = ["id": "dir:p:c3RvcmFnZQ", "name": "Service database", "kind": kind, "file_count": 4]
        if let origin { input["origin"] = origin }
        let area = try JSONDecoder().decode(GraphArea.self, from: JSONSerialization.data(withJSONObject: input))
        #expect(area.groupingLabel == label)
        #expect(area.declaredRole == nil)
        #expect(area.fileCount == 4)
        #expect(area.groupingDescription != nil)
        if origin == nil || origin == "future" || (kind == "directory" && origin == "user") {
            #expect(area.groupingDescription == "Grouping basis unavailable.")
        }
    }
}

@Test func declaredRolesRequireClosedVocabularyUserProvenanceAndNamedAreas() throws {
    let base: [String: Any] = ["id": "logical:p:00000000-0000-0000-0000-000000000001", "name": "Named", "kind": "logical", "origin": "user", "file_count": 0]
    for role in GraphDeclaredRole.allCases {
        var input = base
        input["declared_role"] = ["role": role.rawValue, "provenance": "user"]
        let area = try JSONDecoder().decode(GraphArea.self, from: JSONSerialization.data(withJSONObject: input))
        #expect(area.declaredRole?.role == role)
        #expect(area.declaredRole?.provenanceLabel == "Declared by you")
        #expect(area.groupingLabel == "Named area")
    }
    let invalid: [[String: Any]] = [
        ["role": "database", "provenance": "user"], ["role": "service", "provenance": "inferred"], ["role": "module"]
    ]
    for declaration in invalid {
        var input = base; input["declared_role"] = declaration
        let data = try JSONSerialization.data(withJSONObject: input)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(GraphArea.self, from: data) }
    }
    for (kind, origin, id) in [("directory", "source_layout", "dir:p:a"), ("logical", "python_module_family", "module-family:p:a")] {
        var input = base; input["kind"] = kind; input["origin"] = origin; input["id"] = id
        input["declared_role"] = ["role": "service", "provenance": "user"]
        let data = try JSONSerialization.data(withJSONObject: input)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(GraphArea.self, from: data) }
    }
    let legacy = try JSONDecoder().decode(GraphConfiguration.self, from: Data(#"{"revision":"0","areas":{},"memberships":{}}"#.utf8))
    #expect(legacy.roles.isEmpty)
    let orphan = Data(#"{"revision":"1","areas":{},"memberships":{},"roles":{"logical:p:x":"service"}}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(GraphConfiguration.self, from: orphan) }
    let invalidNull = Data(#"{"revision":"1","areas":{},"memberships":{},"roles":null}"#.utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(GraphConfiguration.self, from: invalidNull) }
}

@Test func automaticModuleFamiliesKeepDistinctIdentityAndExplainTheirGrouping() throws {
    let json = #"{"id":"module-family:p:c3JjL2FwcC9tZWRpYQ","name":"media modules","kind":"logical","file_count":3,"parent_path":"src/app","origin":"python_module_family"}"#
    let area = try JSONDecoder().decode(GraphArea.self, from: Data(json.utf8))
    #expect(area.kind == .logical)
    #expect(area.id.hasPrefix("module-family:"))
    #expect(area.parentPath == "src/app")
    #expect(area.groupingDescription == "Python modules grouped by their shared filename prefix.")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_PREVIOUS_MERGE_FIX_RUNTIME"] != nil, "Set the verified archive for role capability negotiation"))
func legacyRuntimeGroupingDoesNotImplyDeclaredRoleSupport() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_PREVIOUS_MERGE_FIX_RUNTIME"] else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-role-legacy-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root)
    try await client.handshake()
    #expect(await client.supportsGraphConfiguration())
    #expect(await client.graphSchemaVersion() == 2)
    #expect(await client.supportsGraphDeclaredRoles() == false)
    try await client.shutdown()
}

@Test func graphPagesRejectUnknownSchemaAndPreserveOpaqueIdentities() throws {
    let page = #"{"schema_version":1,"project_id":"p","revision":"r","area_id":"dir:p:Lg","files":[{"id":"file:p:YmFkLf8uanM","path":"bad-�.js","kind":"regular"},{"id":"file:p:YmFkLf4uanM","path":"bad-�.js","kind":"symlink"}],"total_count":2,"next_cursor":null}"#
    let decoded = try JSONDecoder().decode(GraphFilesPage.self, from: Data(page.utf8))
    #expect(decoded.files[0].path == decoded.files[1].path)
    #expect(decoded.files[0].id != decoded.files[1].id)
    #expect(decoded.files[1].kind == .symlink)
    #expect(decoded.nextCursor == nil)
    let future = page.replacingOccurrences(of: "\"schema_version\":1", with: "\"schema_version\":3")
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(GraphFilesPage.self, from: Data(future.utf8)) }
}

@Test func evidenceContractDecodesImportDirectionAndSourceLocation() throws {
    let json = #"{"schema_version":1,"project_id":"p","revision":"r","edge_id":"edge:p:a-b","evidence":[{"id":"evidence:p:1","source_file_id":"file:p:a","source_location":{"line":3,"column":8},"import_specifier":"../b.js","target_file_id":"file:p:b","resolver_kind":"relative_explicit"}],"total_count":1,"next_cursor":"opaque"}"#
    let page = try JSONDecoder().decode(GraphEvidencePage.self, from: Data(json.utf8))
    #expect(page.evidence[0].sourceFileID == "file:p:a")
    #expect(page.evidence[0].targetFileID == "file:p:b")
    #expect(page.evidence[0].sourceLocation?.line == 3)
    #expect(page.nextCursor == "opaque")
    let future = json.replacingOccurrences(of: "\"schema_version\":1", with: "\"schema_version\":3")
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(GraphEvidencePage.self, from: Data(future.utf8)) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for the Rust graph bridge fixture"))
func graphBridgeDecodesRustInventoryAndPaginatedMembership() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-graph-\(UUID())")
    let repo = root.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo.appendingPathComponent("src/client"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("fixture\n".utf8).write(to: repo.appendingPathComponent("README.md"))
    try Data("import './next.js'\n".utf8).write(to: repo.appendingPathComponent("src/client/app.js"))
    try Data("export default 1\n".utf8).write(to: repo.appendingPathComponent("src/client/next.js"))
    for args in [["init", "-q", "-b", "main"], ["config", "user.email", "graph@example.invalid"],
                 ["config", "user.name", "Graph fixture"], ["add", "."], ["commit", "-qm", "fixture"]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repo.path] + args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RuntimeFailure("Git fixture setup failed") }
    }
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
    do {
        try await client.handshake()
        #expect(await client.graphSchemaVersion() == 2)
        #expect(await client.supportsGraphConfiguration())
        #expect(await client.supportsGraphDeclaredRoles())
        #expect(await client.supportsGraphCoverage())
        let added = try await client.request("project.add", params: .object(["path": .string(repo.path)]))
        let id = try #require(added["id"].string)
        let raw = try await client.request("project.graph", params: .object(["id": .string(id)]), timeout: 25)
        let graph = try raw.decode(ProjectGraphSnapshot.self)
        #expect(graph.coverage == .completeForSupportedScope)
        #expect(graph.edges.count == 1)
        #expect(graph.fileCount == 3)
        #expect(graph.diagnostics.isEmpty)
        let area = try #require(graph.areas.first { $0.name == "src/client" })
        #expect(area.fileCount == 2)
        let edge = try #require(graph.edges.first)
        #expect(edge.sourceAreaID == area.id)
        #expect(edge.targetAreaID == area.id)
        #expect(edge.evidenceCount == 1)
        #expect(edge.evidenceSample.first?.importSpecifier == "./next.js")
        let evidence = try await client.request("project.graph.evidence", params: .object([
            "id": .string(id), "revision": .string(graph.revision), "edge_id": .string(edge.id)
        ]), timeout: 25).decode(GraphEvidencePage.self)
        #expect(evidence.evidence.first?.id == edge.evidenceSample.first?.id)
        #expect(evidence.evidence.first?.sourceLocation?.line == 1)
        #expect(evidence.nextCursor == nil)
        let params: JSONValue = .object(["id": .string(id), "revision": .string(graph.revision), "area_id": .string(area.id), "limit": .number(1)])
        let first = try await client.request("project.graph.files", params: params, timeout: 25).decode(GraphFilesPage.self)
        let cursor = try #require(first.nextCursor)
        let second = try await client.request("project.graph.files", params: .object([
            "id": .string(id), "revision": .string(graph.revision), "area_id": .string(area.id), "cursor": .string(cursor), "limit": .number(1)
        ]), timeout: 25).decode(GraphFilesPage.self)
        #expect(Set((first.files + second.files).map(\.path)) == ["src/client/app.js", "src/client/next.js"])
        #expect(first.files[0].id != second.files[0].id)
        #expect(second.nextCursor == nil)
        var future = raw
        if case .object(var fields) = future { fields["schema_version"] = .number(3); future = .object(fields) }
        #expect(throws: DecodingError.self) { try future.decode(ProjectGraphSnapshot.self) }
        let retained = try await client.request("project.graph", params: .object(["id": .string(id), "schema_version": .number(2)]), timeout: 25).decode(ProjectGraphSnapshot.self)
        #expect(retained.schemaVersion == 2)
        #expect(retained.generation == retained.revision)
        #expect(retained.configurationRevision == "0")
        #expect(retained.indexState?.state == "ready")
        #expect(retained.scopeCoverage == nil)
        let covered = try await client.request("project.graph", params: .object([
            "id": .string(id), "schema_version": .number(2), "coverage_version": .number(1)
        ]), timeout: 25).decode(ProjectGraphSnapshot.self)
        let report = try #require(covered.scopeCoverage)
        #expect(report.revision == covered.revision)
        #expect(report.fileCount == 3)
        #expect(report.summaryLabel == "1 language · static subsets")
        let javascript = try #require(report.scopes.flatMap(\.languages).first { $0.id == "javascript" })
        #expect(javascript.fileCount == 2)
        #expect(javascript.verifiedReferenceCount == 1)
        #expect(javascript.status == "partial")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("src/client/app.js"))
        let saved = try await client.request("project.graph.files", params: .object([
            "id": .string(id), "schema_version": .number(2), "revision": .string(retained.revision), "area_id": .string(area.id)
        ]), timeout: 25).decode(GraphFilesPage.self)
        #expect(saved.schemaVersion == 2)
        #expect(saved.files.count == 2)
        // Restore for the independent legacy map compatibility check.
        try Data("import './next.js'\n".utf8).write(to: repo.appendingPathComponent("src/client/app.js"))
        let legacy = try await client.request("project.map", params: .object(["id": .string(id)]), timeout: 25).decode(ProjectMap.self)
        #expect(legacy.fileCount == graph.fileCount)
        try await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}

@Test func swiftEvidenceRetainsDeclarationAndCompilerProvenance() throws {
    let syntax = #"{"id":"proof","source_file_id":"file:p:a","source_location":{"line":3,"column":8},"import_specifier":"Store","target_file_id":"file:p:b","resolver_kind":"swift_unique_explicit_type","target_location":{"line":1,"column":8},"module_evidence_file_id":"file:p:manifest","target_module":"App"}"#
    let record = try JSONDecoder().decode(GraphEvidence.self, from: Data(syntax.utf8))
    #expect(record.targetLocation?.line == 1)
    #expect(record.moduleEvidenceFileID == "file:p:manifest")
    #expect(record.targetModule == "App")
    #expect(record.symbolUSR == nil)
    let compiler = syntax.replacingOccurrences(of: "swift_unique_explicit_type", with: "swift_indexstoredb_imported").replacingOccurrences(of: "\"target_module\":\"App\"", with: "\"target_module\":\"App\",\"symbol_usr\":\"s:App.Store\"")
    let imported = try JSONDecoder().decode(GraphEvidence.self, from: Data(compiler.utf8))
    #expect(imported.symbolUSR == "s:App.Store")
}

@Test func webEvidenceRetainsConfigurationAndResourceSuffix() throws {
    let proof = #"{"id":"proof","source_file_id":"file:p:a","source_location":{"line":3,"column":8},"import_specifier":"@model/Store","target_file_id":"file:p:b","resolver_kind":"typescript_paths","configuration_file_ids":["file:p:base","file:p:config"],"specifier_suffix":"?raw"}"#
    let record = try JSONDecoder().decode(GraphEvidence.self, from: Data(proof.utf8))
    #expect(record.configurationFileIDs == ["file:p:base", "file:p:config"])
    #expect(record.specifierSuffix == "?raw")
    #expect(record.targetLocation == nil)
    let legacy = proof.replacingOccurrences(of: #","configuration_file_ids":["file:p:base","file:p:config"],"specifier_suffix":"?raw""#, with: "")
    let older = try JSONDecoder().decode(GraphEvidence.self, from: Data(legacy.utf8))
    #expect(older.configurationFileIDs == nil)
    #expect(older.specifierSuffix == nil)
}
