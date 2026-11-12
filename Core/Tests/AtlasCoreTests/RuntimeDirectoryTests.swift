import Foundation
import Testing
@testable import AtlasCore

private func routeSnapshot(project: String, session: String) throws -> RuntimeSnapshot {
    try JSONDecoder().decode(RuntimeSnapshot.self, from: JSONSerialization.data(withJSONObject: [
        "projects":[["id":project,"name":project,"path":"/remote/"+project,"folder_present":true]],
        "drafts":[],"sessions":[["id":session,"project_id":project,"title":"fixture","provider":"Shell","program":"/bin/sh","args":[],"workspace":"/remote/workspace","branch":"atlas/fixture","state":"running","created_at":1,"attention":false]]
    ]))
}
private func routeClient(_ root: URL, _ name: String) throws -> RuntimeClient {
    let script = root.appendingPathComponent(name + ".py")
    let code = """
    import sys,json
    for line in sys.stdin:
      q=json.loads(line)
      print(json.dumps({'version':1,'id':q['id'],'result':{'owner':'\(name)'}}),flush=True)
    """
    try Data(code.utf8).write(to: script)
    return try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments:[script.path],environment:[:],dataDirectory:root,logName:name+".log"))
}
@Suite(.serialized) struct RuntimeDirectoryTests {
    @Test func requestsRouteToTheOwningRuntimeAndDisconnectedSnapshotsRemain() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let local = try routeClient(root,"local"), remote = try routeClient(root,"remote")
        defer { local.disconnect();remote.disconnect() }
        let directory = RuntimeDirectory(), host = RuntimeEndpoint.host("fixture")
        await directory.register(local,for:.local);await directory.register(remote,for:host)
        try await directory.apply(routeSnapshot(project:"p1",session:"s1"),from:.local,client:local)
        try await directory.apply(routeSnapshot(project:"p2",session:"s2"),from:host,client:remote)
        let a = try await directory.client(forSession:"s1").request("session.input")
        let b = try await directory.client(forSession:"s2").request("session.input")
        #expect(a["owner"] == .string("local")); #expect(b["owner"] == .string("remote"))
        #expect(await directory.allSnapshots().count == 2)
        await directory.disconnect(remote,from:host)
        #expect(await directory.snapshot(for:host)?.sessions.first?.state == .running)
        await #expect(throws:RuntimeFailure.self) { try await directory.client(forSession:"s2") }
        #expect(try await directory.client(forProject:"p1") === local)
        await #expect(throws:RuntimeFailure.self) { try await directory.client(forProject:"unknown") }
        await #expect(throws:RuntimeFailure.self) { try await directory.forget(host) }
    }
    @Test func collisionsAndOldRepliesCannotChangeOwnership() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let local = try routeClient(root,"local"), remote = try routeClient(root,"remote"), next = try routeClient(root,"next")
        defer {local.disconnect();remote.disconnect();next.disconnect()}
        let directory=RuntimeDirectory(),host=RuntimeEndpoint.host("fixture")
        await directory.register(local,for:.local);await directory.register(remote,for:host)
        try await directory.apply(routeSnapshot(project:"p1",session:"s1"),from:.local,client:local)
        await #expect(throws:RuntimeFailure.self) { try await directory.apply(routeSnapshot(project:"p1",session:"s2"),from:host,client:remote) }
        #expect(await directory.endpoint(forProject:"p1") == .local)
        await directory.register(next,for:host,generation:2)
        #expect(await !directory.register(remote,for:host,generation:1))
        #expect(try await !directory.apply(routeSnapshot(project:"stale",session:"stale"),from:host,client:remote))
        await directory.disconnect(remote,from:host)
        await #expect(throws: RuntimeFailure.self) { try await directory.client(forSession:"s2") }
        #expect(try await directory.client(for:host) === next)
        #expect(await directory.endpoint(forProject:"stale") == nil)
        try await directory.apply(routeSnapshot(project:"p2",session:"s2"),from:host,client:next)
        await directory.register(remote,for:host,generation:3)
        await #expect(throws:RuntimeFailure.self) { try await directory.client(forSession:"s2") }
        try await directory.apply(routeSnapshot(project:"p2",session:"s2"),from:host,client:remote)
        #expect(try await directory.client(forSession:"s2") === remote)
    }
    @Test func hostFolderPresenceUsesTheReportedComputerAndOlderRecordsStillDecode() throws {
        let project=try routeSnapshot(project:"p",session:"s").projects[0]
        #expect(project.folderPresent == true)
        #expect(!ArchitectureMapStatus.folderMissing(.notMapped,path:"/not/on/the/mac",folderPresent:project.folderPresent,exists:{_ in false}))
        #expect(ArchitectureMapStatus.folderMissing(.notMapped,path:"/not/on/the/mac",folderPresent:false,exists:{_ in true}))
        let old=try JSONDecoder().decode(ProjectRecord.self,from:Data(#"{"id":"p","name":"p","path":"/old"}"#.utf8))
        #expect(old.folderPresent == nil)
    }
}
