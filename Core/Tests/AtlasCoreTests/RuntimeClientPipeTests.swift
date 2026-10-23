import Foundation
import Testing
@testable import AtlasCore

// A runtime whose input has no reader any more (it died, or the user ended it
// in Activity Monitor) must fail the request, never end the app with SIGPIPE.
@Test func aRuntimeThatClosedItsInputFailsTheRequestInsteadOfTheApp() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("closed-input-runtime")
    // Closes its input and stays alive with its output open, so the client sees
    // no EOF and its next write has no reader.
    try Data("#!/bin/sh\nexec 0<&-\nsleep 5\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    try await Task.sleep(for: .milliseconds(300))
    await #expect(throws: (any Error).self) { try await client.request("hello") }
    try? await client.shutdown()
}
