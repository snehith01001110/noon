import Foundation
import Testing
@testable import AtlasCore

@Test func reviewConcurrentRejectedHelloCannotRestoreOlderPermission() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("responder")
    let script = #"""
#!/usr/bin/env python3
import json, sys, pathlib, time, threading
root=pathlib.Path(__file__).parent
held=None
count=0
lock=threading.Lock()
def send(r,v):
    with lock: print(json.dumps({'version':1,'id':r['id'],'result':v}),flush=True)
for line in sys.stdin:
    r=json.loads(line)
    if r['method']=='hello':
        count+=1
        if count==1:
            held=r
            (root/'held').touch()
            continue
        send(r,{'protocol_version':2,'capabilities':['workspace_inspection_v1']})
    elif r['method']=='release':
        send(held,{'protocol_version':1,'capabilities':['workspace_inspection_v1']})
        send(r,{})
    else:
        send(r,{})
        if r['method']=='shutdown': break
"""#
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    let older = Task { try await client.handshake() }
    let deadline=Date().addingTimeInterval(30)  // a busy Mac starts Python slowly
    while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("held").path) {
        guard Date()<deadline else { throw RuntimeFailure("Held hello not received") }
        try await Task.sleep(for:.milliseconds(5))
    }
    do { try await client.handshake(); Issue.record("Rejected newer hello accepted") }
    catch { #expect(error.localizedDescription.contains("Unsupported Noon runtime")) }
    let afterRejection=await client.workspaceRecoveryCapabilities()
    #expect(!afterRejection.supports(.inspect))
    _ = try await client.request("release")
    try await older.value
    let final=await client.workspaceRecoveryCapabilities()
    #expect(!final.supports(.inspect), "Older in-flight hello restores workspace support after newer protocol rejection")
    try await client.shutdown()
}

@Test func concurrentValidHandshakeKeepsNewestIndependentCapabilities() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("responder")
    let script = #"""
#!/usr/bin/env python3
import json, sys, pathlib, time, threading
root=pathlib.Path(__file__).parent
held=None
count=0
lock=threading.Lock()
def send(r,v):
    with lock: print(json.dumps({'version':1,'id':r['id'],'result':v}),flush=True)
for line in sys.stdin:
    r=json.loads(line)
    if r['method']=='hello':
        count+=1
        if count==1:
            held=r
            (root/'held').touch()
            continue
        send(r,{'protocol_version':1,'capabilities':['workspace_legacy_adoption_v1']})
    elif r['method']=='release':
        send(held,{'protocol_version':1,'capabilities':['workspace_inspection_v1']})
        send(r,{})
    else:
        send(r,{})
        if r['method']=='shutdown': break
"""#
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    let older = Task { try await client.handshake() }
    let deadline=Date().addingTimeInterval(30)  // a busy Mac starts Python slowly
    while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("held").path) {
        guard Date()<deadline else { throw RuntimeFailure("Held hello not received") }
        try await Task.sleep(for:.milliseconds(5))
    }
    try await client.handshake()
    let afterRejection=await client.workspaceRecoveryCapabilities()
    #expect(!afterRejection.supports(.inspect) && afterRejection.supports(.adopt))
    _ = try await client.request("release")
    try await older.value
    let final=await client.workspaceRecoveryCapabilities()
    #expect(!final.supports(.inspect) && final.supports(.adopt), "Older hello replaced the newer independent capability set")
    try await client.shutdown()
}
