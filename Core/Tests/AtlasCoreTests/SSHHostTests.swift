import Foundation
import Testing
import Darwin
@testable import AtlasCore

func sshTestDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("noon-ssh-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return url
}
@Test func sshQuotingRoundTripsThroughRealShell() async throws {
    for value in ["", "a'b", "a b", "$HOME", "`id`", "line\nnext", "héllo"] {
        let command = SSHCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf %s " + ShellQuote.quote(value)], environment: [:])
        let result = try await SSHCommands.run(command)
        #expect(result.status == 0); #expect(result.text == value)
    }
}
@Test func sshHostStoreRetainsValidatedFieldsAndRejectsUntrustedDocuments() async throws {
    let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
    let store = HostStore(dataDirectory: root)
    #expect(try await store.load().isEmpty)
    let host = try SSHHost(alias: "work", hostName: "::1", user: "user", port: 2222)
    try await store.save([host]); #expect(try await store.load() == [host])
    #expect(throws: RuntimeFailure.self) { try SSHHost(alias: "-oProxyCommand=bad") }
    #expect(throws: RuntimeFailure.self) { try SSHHost(alias: "work", port: 65536) }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(SSHHost.self, from: Data("{}".utf8)) }
    let bad = Data(#"{"schemaVersion":1,"hosts":[{"alias":"../bad"}]}"#.utf8)
    try bad.write(to: root.appendingPathComponent("hosts-v1.json"))
    await #expect(throws: RuntimeFailure.self) { try await store.load() }
    try Data(repeating: 32, count: 65537).write(to: root.appendingPathComponent("hosts-v1.json"))
    await #expect(throws: RuntimeFailure.self) { try await store.load() }
}
@Test func sshConfigSuggestionsRespectIncludesMatchPatternsAndCycles() throws {
    let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
    let ssh = root.appendingPathComponent(".ssh")
    try FileManager.default.createDirectory(at: ssh.appendingPathComponent("parts"), withIntermediateDirectories: true)
    try Data("Host first *.example !excluded\nInclude parts/*\nMatch user a\nInclude ignored\nHost \"last\" # hi\n".utf8).write(to: ssh.appendingPathComponent("config"))
    try Data("Host second\nInclude ~/.ssh/config\n".utf8).write(to: ssh.appendingPathComponent("parts/one"))
    try Data("Host ignored\n".utf8).write(to: ssh.appendingPathComponent("ignored"))
    #expect(SSHConfigReader.hosts(home: root).map(\.alias) == ["first", "second", "last"])
}
@Test func sshArgumentsNeverInterpolateHostAndUsePrivateBoundedSockets() throws {
    let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
    let host = try SSHHost(alias: "work", hostName: "example.com", user: "person", port: 2222)
    let deep = root.appendingPathComponent(String(repeating: "a", count: 150))
    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let socket = try SSHArguments.socket(host: host, dataDirectory: deep)
    #expect(socket.path.utf8.count <= 103)
    let args = SSHArguments(host: host, socket: socket, configuration: .init())
    #expect(Array(args.master.suffix(6)) == ["-p", "2222", "-l", "person", "--", "example.com"])
    #expect(args.master.contains("ForwardAgent=no")); #expect(args.master.contains("StrictHostKeyChecking=ask")); #expect(!args.master.contains("StrictHostKeyChecking=no"))
    #expect(args.channel("echo hi").contains("BatchMode=yes"))
    #expect(args.master.contains("Compression=no") && args.channel("echo hi").contains("Compression=no"))
    var compressed = SSHConnectionConfiguration(); compressed.compression = true
    let optedIn = SSHArguments(host: host, socket: socket, configuration: compressed)
    // Multiplexed relays inherit negotiation from the master: configure both.
    #expect(optedIn.master.contains("Compression=yes") && optedIn.channel("echo hi").contains("Compression=yes"))
    #expect(args.channel("echo hi").last == "sh -c 'echo hi'")
    var info = stat(); #expect(lstat(socket.deletingLastPathComponent().path, &info) == 0)
    #expect(info.st_mode & 0o777 == 0o700)
    #expect((1...9).map { SSHConnectionConfiguration.backoff(attempt: $0, jitter: 1) } == [1,2,4,8,16,30,60,60,60])
    #expect(SSHConnectionConfiguration.backoff(attempt: 1, jitter: 0) == 0.8)
}
/// One that ignores SIGTERM is killed a second later, and a descendant that keeps its
/// output open doesn't hold the answer.
@Test func sshControlCommandsThatIgnoreTerminationAreKilled() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-ssh-kill-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ready = folder.appendingPathComponent("ready")
    let script = "trap '' TERM; /bin/sleep 25 & echo $! > \"$0.part\"; mv \"$0.part\" \"$0\"; while :; do /bin/sleep 0.1; done"
    let command = SSHCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, ready.path], environment: [:], timeout: 60)
    let task = Task { try await SSHCommands.run(command) }
    let limit = ContinuousClock.now + .seconds(20)
    while !FileManager.default.fileExists(atPath: ready.path), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
    let descendant = try #require(Int32(String(contentsOf: ready, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    defer { kill(descendant, SIGKILL) }
    let start = ContinuousClock.now
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    let took = ContinuousClock.now - start
    // Not by SIGTERM (it would end at once), nor at the descendant's end (25 s).
    #expect(took > .milliseconds(900) && took < .seconds(15), "\(took)")
    #expect(kill(descendant, 0) == 0, "the descendant still holds the output")
}
@Test func sshControlCommandsCancelAndTimeoutWithFullPipes() async throws {
    let command = SSHCommand(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", "import sys,time;sys.stdout.write('x'*2000000);sys.stdout.flush();time.sleep(30)"], environment: [:], input: Data(repeating: 65, count: 2_000_000), timeout: 0.2)
    let start = Date()
    await #expect(throws: RuntimeFailure.self) { try await SSHCommands.run(command) }
    // Well before the command's 30 s sleep (unkilled, it fails at 30 s). With the whole
    // suite, the test process stalls about 2.5 s as it starts, idle tests included: the
    // old 3 s bound failed six times from November 13 (worst 4.85 s); 0.21 s alone.
    #expect(Date().timeIntervalSince(start) < 10)
    let task = Task { try await SSHCommands.run(command) }; task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}
