import Foundation
import Testing
@testable import AtlasCore

private func freshDataDirectory() throws -> URL {
    let directory = atlasFixtureDirectory.appendingPathComponent("log-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}
private func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
private func mode(_ url: URL) throws -> Int {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@Test func linesAreStampedJoinedAcrossChunksAndPrivate() throws {
    let data = try freshDataDirectory(); defer { try? FileManager.default.removeItem(at: data) }
    let log = RuntimeLogFile(dataDirectory: data, clock: { Date(timeIntervalSince1970: 1_792_000_000) })
    log.note("Atlas 0.1.0 connected")
    log.append(Data("session a: sta".utf8)); log.append(Data("rted (Shell)\nsession a: exited".utf8))
    #expect(!text(log.url).contains("exited"), "an unfinished line waits for its newline")
    log.append(Data(" with exit code 0\n".utf8))
    log.append(Data("no newline at the end".utf8)); log.finish()
    let lines = text(log.url).split(separator: "\n").map(String.init)
    #expect(lines.count == 4)
    #expect(lines[0].hasSuffix(" Atlas: Atlas 0.1.0 connected"))
    #expect(lines[1].hasSuffix(" session a: started (Shell)"))
    #expect(lines[2].hasSuffix(" session a: exited with exit code 0"))
    #expect(lines[3].hasSuffix(" no newline at the end"))
    // An ISO 8601 time with the local offset starts each line.
    #expect(lines.allSatisfy { $0.first == "2" && $0.contains("T") })
    #expect(try mode(log.url) == 0o600 && mode(log.directory) == 0o700)
}

@Test func theLogStaysUnderItsLimitWithOnePreviousCopy() throws {
    let data = try freshDataDirectory(); defer { try? FileManager.default.removeItem(at: data) }
    let log = RuntimeLogFile(dataDirectory: data, limit: 4096)
    for index in 0..<200 { log.append(Data("line \(index) \(String(repeating: "x", count: 40))\n".utf8)) }
    let current = try Data(contentsOf: log.url), previous = try Data(contentsOf: log.previousURL)
    #expect(current.count <= 4096 && previous.count <= 4096 && previous.count > 3000)
    #expect(text(log.url).contains("line 199 ") && !text(log.previousURL).contains("line 199 "))
    #expect(!text(log.url).contains("line 0 ") && !text(log.previousURL).contains("line 0 "), "older copies are gone")
    let names = try FileManager.default.contentsOfDirectory(atPath: log.directory.path).sorted()
    #expect(names == ["runtime.log", "runtime.log.1"])
    // A line longer than 16 KiB is written in bounded pieces.
    let long = RuntimeLogFile(dataDirectory: data, limit: 1 << 20)
    long.append(Data(String(repeating: "y", count: 40_000).utf8))
    let pieces = { text(long.url).split(separator: "\n").filter { $0.hasSuffix("yyyy") }.map { $0.split(separator: " ").last!.count } }
    #expect(pieces() == [16_384, 16_384], "full pieces are written at once")
    long.finish()
    #expect(pieces() == [16_384, 16_384, 7_232])
}

@Test func theLogNeverRecreatesTheDataFolderOrFollowsALink() throws {
    let data = try freshDataDirectory(); defer { try? FileManager.default.removeItem(at: data) }
    let removed = data.appendingPathComponent("removed-data", isDirectory: true)
    let gone = RuntimeLogFile(dataDirectory: removed)
    gone.note("after Remove All Atlas Data"); gone.append(Data("late line\n".utf8))
    #expect(!FileManager.default.fileExists(atPath: removed.path))
    let log = RuntimeLogFile(dataDirectory: data)
    try FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
    let target = data.appendingPathComponent("elsewhere")
    try Data().write(to: target)
    try FileManager.default.createSymbolicLink(at: log.url, withDestinationURL: target)
    log.note("must not land in the link's target")
    #expect(try Data(contentsOf: target).isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for the live log test"))
func theTaskServicesDiagnosticsReachTheLogFile() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    let data = try freshDataDirectory(); defer { try? FileManager.default.removeItem(at: data) }
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: data)
    try await client.handshake()
    try await client.shutdown()
    #expect(await client.waitForExit(seconds: 10))
    let log = RuntimeLogFile(dataDirectory: data)
    let deadline = Date().addingTimeInterval(5)
    while !text(log.url).contains("serving, process"), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
    let written = text(log.url)
    #expect(written.contains(" atlas-runtime ") && written.contains(" serving, process "), "the runtime's own line")
    #expect(written.contains(" Atlas: Atlas ") && written.contains(" connected to task service "), "Atlas's connection line")
    #expect(written.contains("Atlas: Disconnected from the task service: Atlas shut down"))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for the live log test"))
func aRequestedShutdownIsLoggedAsSuchEvenWhenTheOutputClosesFirst() async throws {
    // The task service's output closing and Atlas's own record of the stop race on
    // the client's queue; under load the closing used to win, logging a normal quit
    // as "Runtime disconnected" (RC4). Repeated to give the race chances to lose.
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    for _ in 0..<5 {
        let data = try freshDataDirectory(); defer { try? FileManager.default.removeItem(at: data) }
        let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: data)
        try await client.handshake()
        try await client.shutdown()
        #expect(await client.waitForExit(seconds: 10))
        let log = RuntimeLogFile(dataDirectory: data)
        let deadline = Date().addingTimeInterval(5)
        while !text(log.url).contains("Disconnected from the task service"), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let written = text(log.url)
        #expect(written.contains("Atlas: Disconnected from the task service: Atlas shut down"), "\(written)")
        #expect(!written.contains("Runtime disconnected"))
    }
}

@Test func routineLinesStayOutOfTheDisconnectMessage() throws {
    let data = try freshDataDirectory(); defer { try? FileManager.default.removeItem(at: data) }
    let log = RuntimeLogFile(dataDirectory: data)
    log.append(Data("atlas-runtime 0.1.0 serving, process 7\nsession a: started (Shell)\n".utf8))
    log.append(Data("session a: failed: Too many task workspaces.\natlas-runtime: database is locked\n".utf8))
    #expect(String(decoding: log.notable, as: UTF8.self) == "atlas-runtime: database is locked\n")
    #expect(text(log.url).contains("session a: started (Shell)"), "the file keeps every line")
    #expect(AtlasIssue("Runtime disconnected. " + String(decoding: log.notable, as: UTF8.self)).needsWorkspaceCleanup == false)
}

@Test func rotationStaysBoundedWhenRenamingFailsOrTwoClientsWrite() throws {
    let data = try freshDataDirectory(); defer { try? FileManager.default.removeItem(at: data) }
    let blocked = RuntimeLogFile(dataDirectory: data, limit: 2048)
    // A folder where the previous copy goes makes the rename fail.
    try FileManager.default.createDirectory(at: blocked.previousURL.appendingPathComponent("keep"), withIntermediateDirectories: true)
    for index in 0..<200 { blocked.append(Data("blocked \(index) \(String(repeating: "x", count: 40))\n".utf8)) }
    #expect(try Data(contentsOf: blocked.url).count <= 2048)
    try FileManager.default.removeItem(at: blocked.previousURL)
    // A reconnect overlaps two clients' logs on one file.
    let first = RuntimeLogFile(dataDirectory: data, limit: 2048), second = RuntimeLogFile(dataDirectory: data, limit: 2048)
    for index in 0..<300 {
        (index % 2 == 0 ? first : second).append(Data("writer \(index % 2) line \(index) \(String(repeating: "z", count: 30))\n".utf8))
    }
    #expect(try Data(contentsOf: first.url).count <= 2048 && Data(contentsOf: first.previousURL).count <= 2048)
    #expect(text(first.url).contains("line 299 ") && text(first.url).contains("line 298 "), "both write to the current file")
    #expect(try FileManager.default.contentsOfDirectory(atPath: first.directory.path).sorted() == ["runtime.log", "runtime.log.1"])
}
