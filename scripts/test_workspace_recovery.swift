import AtlasCore
import Foundation

private struct Failure: Error { let message: String }
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw Failure(message: message) }
}
private let baseline = String(repeating: "a", count: 40)
private func session(_ id: String, project: String = "project", path: String = "/private/original", branch: String = "original-branch",
                     base: String = baseline, state: SessionState = .exited, archived: Bool = false) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string(project), "title": .string("Original history"),
        "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([]), "workspace": .string(path),
        "branch": .string(branch), "base_commit": .string(base), "state": .string(state.rawValue), "created_at": .number(1),
        "attention": .bool(false), "archived": .bool(archived)]).decode(SessionRecord.self)
}
private func report(_ id: String, kind: String = "legacy", reason: String = "owner_missing", owned: Bool = false) -> JSONValue {
    .object(["version": .number(1), "session_id": .string(id), "kind": .string(kind), "reason": .string(reason),
        "message": .string("Original workspace evidence"), "base_commit": .string(baseline), "creation_base_commit": .string(baseline),
        "owned": .bool(owned), "filesystem_identity_verified": .bool(true), "mutation_performed": .bool(false), "observed_at": .number(1)])
}
private func outcome(_ id: String, operation: WorkspaceRecoveryOperation) -> JSONValue {
    var value: [String: JSONValue] = ["version": .number(1), "session_id": .string(id), "mutation_performed": .bool(true)]
    switch operation {
    case .adopt, .reconcile:
        value["kind"] = .string(operation == .adopt ? "adopted" : "retained"); value["base_commit"] = .string(baseline)
    case .recordIncomplete:
        value["kind"] = .string("incomplete"); value["reason"] = .string("checkout_missing")
        value["annotation_recorded"] = .bool(true); value["cleanup_authorized"] = .bool(false)
    case .inspect: break
    }
    return .object(value)
}

/// Replies are independently released; ignores task cancellation like admitted RPCs.
private actor ControlledLoader: WorkspaceRecoveryLoading {
    private var pending: [String: [CheckedContinuation<JSONValue, any Error>]] = [:]
    private var calls: [String] = []
    func inspect(sessionID: String) async throws -> WorkspaceInspection {
        try await WorkspaceInspection(response: read("inspect/" + sessionID), sessionID: sessionID)
    }
    func recover(sessionID: String, operation: WorkspaceRecoveryOperation) async throws -> WorkspaceRecoveryOutcome {
        try await WorkspaceRecoveryOutcome(response: read(operation.rawValue + "/" + sessionID), sessionID: sessionID, operation: operation)
    }
    private func read(_ key: String) async throws -> JSONValue {
        calls.append(key)
        return try await withCheckedThrowingContinuation { pending[key, default: []].append($0) }
    }
    func count() -> Int { calls.count }
    func wait(_ key: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while pending[key]?.isEmpty != false {
            if ContinuousClock.now > deadline { throw Failure(message: "Request never arrived: " + key) }
            await Task.yield()
        }
    }
    func finish(_ key: String, _ response: JSONValue) { pending[key]!.removeFirst().resume(returning: response) }
    func fail(_ key: String) { pending[key]!.removeFirst().resume(throwing: RuntimeFailure("Uncertain outcome; request still pending.")) }
}

private struct TimedBridgeLoader: WorkspaceRecoveryLoading {
    let client: RuntimeClient
    func inspect(sessionID: String) async throws -> WorkspaceInspection { try await client.inspectWorkspace(sessionID: sessionID, timeout: 0.05) }
    func recover(sessionID: String, operation: WorkspaceRecoveryOperation) async throws -> WorkspaceRecoveryOutcome {
        try await client.recoverWorkspace(sessionID: sessionID, operation: operation, timeout: 0.05)
    }
}

@main struct RecoveryFixture {
    private static let all = WorkspaceRecoveryCapabilities(advertised: Set(WorkspaceRecoveryOperation.allCases.map(\.capability)))
    @MainActor private static func ready(_ ids: [String]) throws -> (WorkspaceRecoveryModel, ControlledLoader) {
        let model = WorkspaceRecoveryModel(), loader = ControlledLoader()
        model.connect(loader: loader, capabilities: all); model.update(sessions: try ids.map { try session($0) })
        return (model, loader)
    }
    @MainActor private static func inspect(_ model: WorkspaceRecoveryModel, _ loader: ControlledLoader, _ id: String,
                                          kind: String = "legacy", reason: String = "owner_missing", owned: Bool = false) async throws {
        model.select(sessionID: id)
        let task = Task { await model.inspect(sessionID: id) }
        try await loader.wait("inspect/" + id)
        await loader.finish("inspect/" + id, report(id, kind: kind, reason: reason, owned: owned)); await task.value
    }

    @MainActor static func main() async throws {
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased(), c = UUID().uuidString.lowercased()
        do {
            let (model, loader) = try ready([a])
            model.connect(loader: loader, capabilities: WorkspaceRecoveryCapabilities())
            model.select(sessionID: a); await model.inspect(sessionID: a)
            model.connect(loader: loader, capabilities: all)
            for record in [try session(a, state: .running), try session(a, archived: true)] {
                model.update(sessions: [record]); await model.inspect(sessionID: a); model.prepareConfirmation(sessionID: a)
            }
            await model.inspect(sessionID: b)
            try check(await loader.count() == 0 && model.confirmation == nil, "unsupported/active/archived/missing request sent")
            model.update(sessions: [try session(a)])
            model.connect(loader: loader, capabilities: WorkspaceRecoveryCapabilities(advertised: [WorkspaceRecoveryOperation.inspect.capability]))
            try await inspect(model, loader, a)
            try check(model.suggestedAction(sessionID: a) == nil, "partial runtime granted adoption")
            print("PASS unsupported, active, archived, missing and partial-capability histories issue no mutation")
        }
        do {
            let (model, loader) = try ready([a])
            try await inspect(model, loader, a)
            try check(model.suggestedAction(sessionID: a) == .adopt, "known original legacy action unavailable")
            model.prepareConfirmation(sessionID: a); let canceled = model.confirmation!.id
            model.cancelConfirmation(); await model.confirm(id: canceled)
            try check(await loader.count() == 1, "cancel sent mutation")
            model.prepareConfirmation(sessionID: a); let stale = model.confirmation!.id
            try await inspect(model, loader, a, kind: "conflict", reason: "owner_conflict", owned: true)
            await model.confirm(id: stale)
            try check(await loader.count() == 2 && model.suggestedAction(sessionID: a) == nil, "old report confirmation survived refresh")
            print("PASS explicit inspection, separately captured confirmation, cancel and stale-report refusal")
        }
        do {
            let (model, loader) = try ready([a])
            try await inspect(model, loader, a)
            model.prepareConfirmation(sessionID: a); let id = model.confirmation!.id
            let mutation = Task { await model.confirm(id: id) }; try await loader.wait("adopt/" + a)
            try check(model.snapshot(sessionID: a).inspection == nil && model.confirmation == nil,
                      "mutation retained advisory permission")
            await loader.fail("adopt/" + a); await mutation.value
            try check(model.snapshot(sessionID: a).inspection == nil && model.suggestedAction(sessionID: a) == nil &&
                      model.snapshot(sessionID: a).error != nil && model.inFlightCount == 0, "uncertain failure kept action or loader slot")
            try check(await loader.count() == 2, "failed action auto refreshed or retried")
            try await inspect(model, loader, a)
            model.prepareConfirmation(sessionID: a); let confirmed = model.confirmation!.id
            let success = Task { await model.confirm(id: confirmed) }; try await loader.wait("adopt/" + a)
            await loader.finish("adopt/" + a, outcome(a, operation: .adopt))
            try await loader.wait("inspect/" + a)
            await loader.finish("inspect/" + a, report(a, kind: "retained", reason: "ready", owned: true)); await success.value
            try check(model.snapshot(sessionID: a).outcome != nil && model.snapshot(sessionID: a).inspection?.kind == .retained &&
                      model.suggestedAction(sessionID: a) == nil && model.inFlightCount == 0, "success paired refresh lost outcome or admission")
            print("PASS every mutation invalidates report; uncertain failure never retries; success pairs read-only refresh")
        }
        do {
            let (model, loader) = try ready([a, b, c])
            model.select(sessionID: a); let first = Task { await model.inspect(sessionID: a) }; try await loader.wait("inspect/" + a)
            model.select(sessionID: b); let second = Task { await model.inspect(sessionID: b) }; try await loader.wait("inspect/" + b)
            model.select(sessionID: c); await model.inspect(sessionID: c)
            try check(await loader.count() == 2 && model.inFlightCount == 2 && model.snapshot(sessionID: c).error != nil,
                      "navigation evicted pending admission or exceeded two loaders")
            model.select(sessionID: a); await model.inspect(sessionID: a)
            try check(await loader.count() == 2, "duplicate invalidated request admitted")
            await loader.finish("inspect/" + a, report(a)); await first.value
            await loader.finish("inspect/" + b, report(b)); await second.value
            try check(model.snapshot(sessionID: a).inspection == nil && model.snapshot(sessionID: b).inspection == nil,
                      "late navigation reply republished")
            try await inspect(model, loader, c)
            try check(model.inFlightCount == 0 && model.snapshot(sessionID: c).inspection?.sessionID == c, "released slots did not admit current history")
            print("PASS selection changes discard old replies while retaining two-loader and same-session bounds")
        }
        do {
            let variants = [try session(a, project: "other"), try session(a, path: "/private/replacement"),
                try session(a, branch: "replacement"), try session(a, base: String(repeating: "b", count: 40)),
                try session(a, state: .stopped), try session(a, state: .running), try session(a, archived: true)]
            for changed in variants {
                let (model, loader) = try ready([a]); try await inspect(model, loader, a)
                model.prepareConfirmation(sessionID: a); let captured = model.confirmation!.id
                model.update(sessions: [changed]); await model.confirm(id: captured)
                try check(await loader.count() == 1 && model.snapshot(sessionID: a).inspection == nil && model.confirmation == nil,
                          "identity/lifecycle change retained old report or confirmation")
            }
            let (model, loader) = try ready([a]); model.select(sessionID: a)
            let held = Task { await model.inspect(sessionID: a) }; try await loader.wait("inspect/" + a)
            model.update(sessions: []); await loader.finish("inspect/" + a, report(a)); await held.value
            try check(model.snapshots.isEmpty && model.inFlightCount == 0, "removed history received late report")
            print("PASS project, path, branch, baseline, state, archive and removed membership invalidate evidence")
        }
        do {
            let (model, old) = try ready([a]); model.select(sessionID: a)
            let held = Task { await model.inspect(sessionID: a) }; try await old.wait("inspect/" + a)
            let replacement = ControlledLoader(); model.connect(loader: replacement, capabilities: all)
            let fresh = Task { await model.inspect(sessionID: a) }
            await fresh.value
            try check(await replacement.count() == 0 && model.inFlightCount == 1, "replacement released old admitted loader")
            await old.finish("inspect/" + a, report(a)); await held.value
            try check(model.snapshot(sessionID: a).inspection == nil && model.inFlightCount == 0, "old connection republished")
            try await inspect(model, replacement, a)
            model.prepareConfirmation(sessionID: a); let captured = model.confirmation!.id
            model.disconnect(); await model.confirm(id: captured)
            try check(await replacement.count() == 1 && model.snapshots.isEmpty && !model.available, "disconnect retained mutation permission")
            print("PASS connection replacement and shutdown discard results and confirmations without releasing held work")
        }
        do {
            let ids = (0..<40).map { _ in UUID().uuidString.lowercased() }
            let (model, loader) = try ready(ids)
            for id in ids { try await inspect(model, loader, id); try check(model.snapshots.count <= 16, "cache exceeded sixteen histories") }
            try check(await loader.count() == 40 && model.snapshots.count == 16 && model.inFlightCount == 0,
                      "selection invalidation leaked cache or requests")
            print("PASS forty explicit histories stay within cache and loader bounds; no startup or update requests")
        }
        do {
            let (model, loader) = try ready([a]); model.select(sessionID: a)
            let canceled = Task { await model.inspect(sessionID: a) }; try await loader.wait("inspect/" + a)
            canceled.cancel(); await loader.finish("inspect/" + a, report(a)); await canceled.value
            try check(model.snapshot(sessionID: a).inspection == nil && model.inFlightCount == 0 && !model.snapshot(sessionID: a).busy,
                      "canceled loader published or retained presentation busy state")
            print("PASS canceled presentation rejects a delayed reply and releases only completed loader admission")
        }
        do {
            let operations = WorkspaceRecoveryOperation.allCases
            for mask in 0..<16 {
                let advertised = Set(operations.enumerated().compactMap { (mask & (1 << $0.offset)) != 0 ? $0.element.capability : nil })
                let model = WorkspaceRecoveryModel(), loader = ControlledLoader()
                model.connect(loader: loader, capabilities: WorkspaceRecoveryCapabilities(advertised: advertised))
                model.update(sessions: [try session(a)]); model.select(sessionID: a)
                guard advertised.contains(WorkspaceRecoveryOperation.inspect.capability) else {
                    await model.inspect(sessionID: a); try check(await loader.count() == 0, "missing inspect capability sent wire request"); continue
                }
                for (kind, reason, owned, expected) in [
                    ("legacy", "owner_missing", false, WorkspaceRecoveryOperation.adopt),
                    ("materialized", "creation_unfinished", true, .reconcile),
                    ("incomplete", "materialization_incomplete", false, .recordIncomplete)] {
                    try await inspect(model, loader, a, kind: kind, reason: reason, owned: owned)
                    try check(model.suggestedAction(sessionID: a) == (advertised.contains(expected.capability) ? expected : nil),
                              "app offered an unadvertised or incorrect metadata action")
                }
                try await inspect(model, loader, a, kind: "unavailable", reason: "future_unknown", owned: true)
                try check(model.suggestedAction(sessionID: a) == nil, "unknown report granted mutation")
            }
            print("PASS all sixteen app capability combinations gate exact legacy, materialized and incomplete actions")
        }
        do {
            let (model, loader) = try ready([a]); model.select(sessionID: a)
            let held = Task { await model.inspect(sessionID: a) }; try await loader.wait("inspect/" + a)
            model.update(sessions: [try session(a, base: String(repeating: "b", count: 40))])
            await loader.finish("inspect/" + a, report(a)); await held.value
            try check(model.snapshot(sessionID: a).inspection == nil && model.inFlightCount == 0,
                      "late report from old baseline became current evidence")
            print("PASS identity changes during a held request discard its old-baseline reply")
        }
        do {
            let (model, loader) = try ready([a]); model.select(sessionID: a)
            let wrong = Task { await model.inspect(sessionID: a) }; try await loader.wait("inspect/" + a)
            await loader.finish("inspect/" + a, report(b)); await wrong.value
            model.prepareConfirmation(sessionID: a)
            try check(model.snapshot(sessionID: a).inspection == nil && model.snapshot(sessionID: a).error != nil && model.confirmation == nil,
                      "mismatched inspection became an action")
            try await inspect(model, loader, a)
            model.prepareConfirmation(sessionID: a); let captured = model.confirmation!.id
            let wrongAction = Task { await model.confirm(id: captured) }; try await loader.wait("adopt/" + a)
            await loader.finish("adopt/" + a, outcome(b, operation: .adopt)); await wrongAction.value
            try check(await loader.count() == 3 && model.snapshot(sessionID: a).inspection == nil &&
                      model.snapshot(sessionID: a).outcome == nil && model.suggestedAction(sessionID: a) == nil,
                      "mismatched action kept authority or auto-refreshed")
            print("PASS mismatched report and outcome fail locally without mutation authority or replay")
        }
        try await realBridge(a, b, c)
    }

    @MainActor private static func realBridge(_ a: String, _ b: String, _ c: String) async throws {
        let fixtureRoot = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"] ?? FileManager.default.currentDirectoryPath + "/build/test-fixtures"
        let root = URL(fileURLWithPath: fixtureRoot).appendingPathComponent("recovery-model-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("bridge.py")
        let source = #"""
#!/usr/bin/env python3
import json,os,sys
data=sys.argv[sys.argv.index('--data-dir')+1]
held=[];immediate=False
def send(q,r):
 print(json.dumps({'version':1,'id':q['id'],'result':r}),flush=True)
def report(q):
 return {'version':1,'session_id':q['params']['id'],'kind':'retained','reason':'ready','message':'Retained fixture',
 'base_commit':'a'*40,'creation_base_commit':'a'*40,'owned':True,'filesystem_identity_verified':True,'mutation_performed':False,'observed_at':1}
for line in sys.stdin:
 q=json.loads(line);m=q['method']
 with open(os.path.join(data,'wire.log'),'a') as f:f.write(m+'\n')
 if m=='hello':send(q,{'protocol_version':1,'capabilities':['workspace_inspection_v1','workspace_legacy_adoption_v1']})
 elif m=='session.workspace.inspect':
  if immediate:send(q,report(q))
  else:held.append(q)
 elif m=='fixture.release':
  for h in held:send(h,report(h))
  held=[];immediate=True;send(q,True)
 elif m in ['ping','session.input','session.stop']:send(q,{'pid':os.getpid()})
 elif m=='shutdown':send(q,True);break
 else:send(q,True)
"""#
        try source.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let client = try RuntimeClient(executable: executable, dataDirectory: root)
        do {
            try await client.handshake()
            let originalPID = try await client.request("ping")
            let model = WorkspaceRecoveryModel()
            model.connect(loader: TimedBridgeLoader(client: client), capabilities: await client.workspaceRecoveryCapabilities())
            model.update(sessions: [try session(a), try session(b), try session(c)])
            model.select(sessionID: a); await model.inspect(sessionID: a)
            try check(model.inFlightCount == 0 && model.snapshot(sessionID: a).error != nil, "local deadline failed to settle presentation")
            await model.inspect(sessionID: a)
            model.select(sessionID: b); await model.inspect(sessionID: b)
            model.select(sessionID: c); await model.inspect(sessionID: c)
            let input = try await client.request("session.input", params: .object(["id": .string(c), "data": .string("same bridge input")]))
            let stop = try await client.request("session.stop", params: .object(["id": .string(c)]))
            let before = try String(contentsOf: root.appendingPathComponent("wire.log"), encoding: .utf8).split(separator: "\n")
            try check(input["pid"] == originalPID["pid"] && stop["pid"] == originalPID["pid"] && before.filter { $0 == "session.workspace.inspect" }.count == 2,
                      "UI timeout bypassed retained same-session/two-wire admission or stopped controls")
            _ = try await client.request("fixture.release")
            try check(model.snapshot(sessionID: a).inspection == nil && model.snapshot(sessionID: b).inspection == nil,
                      "late actual wire results republished old UI answers")
            await model.inspect(sessionID: c)
            try check(model.snapshot(sessionID: c).inspection?.sessionID == c && model.inFlightCount == 0,
                      "late wire release failed to permit explicit refresh")
            try await client.shutdown()
            print("PASS real bridge local deadlines retain actual wire bounds, allow input/Stop and admit later explicit refresh")
        } catch {
            try? await client.shutdown(); throw error
        }
    }
}
