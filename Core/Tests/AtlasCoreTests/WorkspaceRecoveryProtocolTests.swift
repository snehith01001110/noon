import Foundation
import Testing
@testable import AtlasCore

private let historyID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private let otherHistoryID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
private let baseline = String(repeating: "a", count: 40)
private func report(kind: String = "retained", reason: String = "verified", owned: Bool = true,
                    overrides: [String: JSONValue] = [:]) -> JSONValue {
    var fields: [String: JSONValue] = [
        "version": .number(1), "session_id": .string(historyID), "kind": .string(kind),
        "reason": .string(reason), "message": .string("Original workspace and history retained."),
        "base_commit": .string(baseline), "creation_base_commit": .string(baseline),
        "owned": .bool(owned), "filesystem_identity_verified": .bool(kind == "retained"),
        "mutation_performed": .bool(false), "observed_at": .number(1),
    ]
    fields.merge(overrides, uniquingKeysWith: { _, new in new })
    return .object(fields)
}

@Test func workspaceReportsRequireVersionExactSessionAndBoundedTypedEvidence() throws {
    let valid = try WorkspaceInspection(response: report(), sessionID: historyID)
    #expect(valid.sessionID == historyID && valid.kind == .retained && valid.baseCommit == baseline)
    #expect(valid.owned && valid.filesystemIdentityVerified && valid.observedAt == 1)
    for overrides: [String: JSONValue] in [
        ["version": .number(2)], ["version": .string("1")], ["session_id": .string(otherHistoryID)],
        ["kind": .string("future")], ["owned": .null], ["filesystem_identity_verified": .string("true")],
        ["mutation_performed": .bool(true)], ["mutation_performed": .null],
        ["observed_at": .number(-1)], ["observed_at": .number(1.5)], ["observed_at": .number(Double(Int64.max))],
        ["reason": .string("")], ["reason": .string(String(repeating: "x", count: 129))],
        ["message": .string(String(repeating: "x", count: 2049))],
        ["base_commit": .string("HEAD")], ["creation_base_commit": .string("not-a-commit")],
        ["future_unbounded": .string(String(repeating: "x", count: 32 * 1024))],
    ] {
        #expect(throws: RuntimeFailure.self) { try WorkspaceInspection(response: report(overrides: overrides), sessionID: historyID) }
    }
    #expect(throws: RuntimeFailure.self) { try WorkspaceInspection(response: report(), sessionID: "not-a-uuid") }
    let missing = try WorkspaceInspection(response: report(kind: "incomplete", reason: "materialization_incomplete", owned: false,
        overrides: ["base_commit": .null, "creation_base_commit": .null]), sessionID: historyID)
    #expect(missing.baseCommit == nil && missing.creationBaseCommit == nil)
    let futureField = try WorkspaceInspection(response: report(overrides: ["future_field": .bool(true)]), sessionID: historyID)
    #expect(futureField.kind == .retained)
    let sha256 = String(repeating: "b", count: 64)
    #expect(try WorkspaceInspection(response: report(overrides: ["base_commit": .string(sha256)]), sessionID: historyID).baseCommit == sha256)
}

@Test func suggestedRecoveryRequiresExactKnownDiagnosticStoppedStateAndIndependentCapabilities() throws {
    let scenarios: [(String, String, Bool, WorkspaceRecoveryOperation?)] = [
        ("legacy", "owner_missing", false, .adopt),
        ("legacy", "worktree_binding_missing", true, .reconcile),
        ("materialized", "creation_unfinished", true, .reconcile),
        ("materialized", "baseline_unpersisted", true, .reconcile),
        ("incomplete", "materialization_incomplete", false, .recordIncomplete),
        ("legacy", "owner_missing", true, nil),
        ("materialized", "creation_unfinished", false, nil),
        ("materialized", "baseline_unpersisted", false, nil),
        ("retained", "verified", true, nil), ("conflict", "session_metadata_conflict", false, nil),
        ("unavailable", "evidence_unavailable", false, nil), ("preparing", "workspace_preparing", false, nil),
        ("incomplete", "future_reason", false, nil), ("legacy", "future_reason", false, nil),
    ]
    for (kind, reason, owned, expected) in scenarios {
        let observation = try WorkspaceInspection(response: report(kind: kind, reason: reason, owned: owned), sessionID: historyID)
        for mask in 0..<16 {
            let advertised = Set(WorkspaceRecoveryOperation.allCases.enumerated().filter { mask & (1 << $0.offset) != 0 }.map { $0.element.capability })
            let capabilities = WorkspaceRecoveryCapabilities(advertised: advertised)
            let permitted = expected.flatMap { capabilities.supports(.inspect) && capabilities.supports($0) ? $0 : nil }
            for state in [SessionState.stopped, .exited, .failed, .interrupted] {
                #expect(observation.suggestedAction(capabilities: capabilities, state: state) == permitted)
            }
            for state in [SessionState.preparing, .running, .stopping] {
                #expect(observation.suggestedAction(capabilities: capabilities, state: state) == nil)
            }
        }
    }
}

@Test func recoveryOutcomesBindOperationSessionAndNeverAuthorizeCleanup() throws {
    for operation in [WorkspaceRecoveryOperation.reconcile, .adopt] {
        let kind = operation == .reconcile ? "retained" : "adopted"
        let valid = JSONValue.object(["version": .number(1), "session_id": .string(historyID), "kind": .string(kind),
                                     "mutation_performed": .bool(true), "base_commit": .string(baseline)])
        let outcome = try WorkspaceRecoveryOutcome(response: valid, sessionID: historyID, operation: operation)
        #expect(outcome.operation == operation && outcome.mutationPerformed && outcome.baseCommit == baseline)
        #expect(throws: RuntimeFailure.self) { try WorkspaceRecoveryOutcome(response: valid, sessionID: otherHistoryID, operation: operation) }
        #expect(throws: RuntimeFailure.self) { try WorkspaceRecoveryOutcome(response: valid, sessionID: historyID, operation: operation == .adopt ? .reconcile : .adopt) }
        if case .object(var fields) = valid {
            fields["base_commit"] = .null
            #expect(throws: RuntimeFailure.self) { try WorkspaceRecoveryOutcome(response: .object(fields), sessionID: historyID, operation: operation) }
        }
    }
    let values: [String: JSONValue] = ["version": .number(1), "session_id": .string(historyID), "kind": .string("incomplete"),
        "mutation_performed": .bool(false), "annotation_recorded": .bool(true), "cleanup_authorized": .bool(false), "reason": .string("checkout_missing")]
    let incomplete = try WorkspaceRecoveryOutcome(response: .object(values), sessionID: historyID, operation: .recordIncomplete)
    #expect(!incomplete.mutationPerformed && incomplete.baseCommit == nil && incomplete.reason == "checkout_missing")
    for (key, value): (String, JSONValue) in [("version", .number(2)), ("session_id", .string(otherHistoryID)),
                                            ("kind", .string("retained")), ("annotation_recorded", .bool(false)),
                                            ("cleanup_authorized", .bool(true)), ("cleanup_authorized", .null),
                                            ("reason", .string("future_reason")), ("mutation_performed", .string("false"))] {
        var fields = values; fields[key] = value
        #expect(throws: RuntimeFailure.self) { try WorkspaceRecoveryOutcome(response: .object(fields), sessionID: historyID, operation: .recordIncomplete) }
    }
    #expect(throws: RuntimeFailure.self) { try WorkspaceRecoveryOutcome(response: .object(values), sessionID: historyID, operation: .inspect) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for actual workspace bridge acceptance"))
func actualWorkspaceBridgeRetainsStoppedHistoryAndDecodesExplicitNoOpRecovery() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    let root = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    let repo = root.appendingPathComponent("Workspace bridge DEMO")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ arguments: [String]) throws {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repo.path] + arguments
        let diagnostic = Pipe(); process.standardOutput = diagnostic; process.standardError = diagnostic
        try process.run(); let output = diagnostic.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RuntimeFailure("Private Git fixture failed: \(String(decoding: output, as: UTF8.self))") }
    }
    try git(["init", "-qb", "main"]); try git(["config", "user.name", "Atlas Fixture"])
    try git(["config", "user.email", "fixture@atlas.invalid"]); try git(["commit", "--allow-empty", "-qm", "private baseline"])
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
    do {
        try await client.handshake()
        let capabilities = await client.workspaceRecoveryCapabilities()
        #expect(WorkspaceRecoveryOperation.allCases.allSatisfy { capabilities.supports($0) })
        let project = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string!
        let id = UUID().uuidString.lowercased()
        _ = try await client.request("session.start", params: .object([
            "id": .string(id), "project_id": .string(project), "title": .string("Workspace bridge DEMO"),
            "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([.string("-c"), .string("printf C1_RETAINED_HISTORY")])]))
        let deadline = Date().addingTimeInterval(10)
        var history: SessionRecord?
        repeat {
            history = try await client.snapshot().sessions.first { $0.id == id }
            if history?.state == .exited { break }
            guard Date() < deadline else { throw RuntimeFailure("Private history did not exit") }
            try await Task.sleep(for: .milliseconds(20))
        } while true
        let before = try await client.request("snapshot")
        let outputBefore = try await client.request("session.output", params: .object(["id": .string(id), "after": .number(0)]))
        let observation = try await client.inspectWorkspace(sessionID: id)
        #expect(observation.kind == .retained && observation.reason == "verified" && observation.owned && observation.filesystemIdentityVerified)
        #expect(observation.baseCommit == history?.baseCommit && observation.creationBaseCommit == history?.baseCommit)
        #expect(observation.suggestedAction(capabilities: capabilities, state: .exited) == nil)
        let reconciled = try await client.recoverWorkspace(sessionID: id, operation: .reconcile)
        #expect(!reconciled.mutationPerformed && reconciled.baseCommit == history?.baseCommit)
        #expect(try await client.request("snapshot") == before)
        #expect(try await client.request("session.output", params: .object(["id": .string(id), "after": .number(0)])) == outputBefore)
        try await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}
