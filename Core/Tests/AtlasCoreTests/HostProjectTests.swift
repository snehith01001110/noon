import Foundation
import Testing
@testable import AtlasCore

@Test func sshAddressParsingKeepsConfigAliasesAndSeparatesManualFields() throws {
    let alias = try SSHHost.parse("  build-box  ")
    #expect(alias.alias == "build-box" && alias.hostName == nil && alias.user == nil && alias.port == nil)
    let manual = try SSHHost.parse("person@build.example:2222")
    #expect(manual.destination == "build.example" && manual.user == "person" && manual.port == 2222)
    let ipv6 = try SSHHost.parse("person@[2001:db8::1]:2022")
    #expect(ipv6.destination == "2001:db8::1" && ipv6.port == 2022)
    #expect(try SSHHost.parse("::1").destination == "::1")
    for bad in ["", "-oProxyCommand=bad", "user@@host", "user@", "user@host:0", "host:no", "host:65536", "[::1", "ssh://host", "host name"] {
        #expect(throws: RuntimeFailure.self) { try SSHHost.parse(bad) }
    }
}

@Test func externalTerminalCommandQuotesTheFolderUsesPrivateModeAndDeletesItself() async throws {
    let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("quoted ' $(not-executed) folder")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let fakeShell = root.appendingPathComponent("shell-fixture"), observed = root.appendingPathComponent("cwd")
    try Data("#!/bin/sh\nprintf '%s' \"$PWD\" > \"$NOON_FIXTURE_OUTPUT\"\n".utf8).write(to: fakeShell)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeShell.path)
    let command = try ExternalTerminalCommand.write(path: folder.path, host: nil, dataDirectory: root)
    #expect((try FileManager.default.attributesOfItem(atPath: command.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    let result = try await SSHCommands.run(SSHCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: [command.path],
        environment: ["PATH":"/usr/bin:/bin", "SHELL":fakeShell.path, "NOON_FIXTURE_OUTPUT":observed.path]))
    #expect(result.status == 0)
    #expect(!FileManager.default.fileExists(atPath: command.path))
    #expect(try String(contentsOf: observed, encoding: .utf8) == folder.path)
    let remote = try ExternalTerminalCommand.script(path: folder.path, host: SSHHost(alias: "fixture", hostName: "host", user: "person", port: 2022))
    let syntax = try await SSHCommands.run(SSHCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments:["-n"], environment:[:], input:Data(remote.utf8)))
    #expect(syntax.status == 0)
    let decoded = try await SSHCommands.run(SSHCommand(executable: URL(fileURLWithPath: "/usr/bin/python3"),
        arguments: ["-c", "import sys,shlex,json; text=sys.stdin.read().split('exec /bin/sh -c ',1)[1]; command=shlex.split(text)[0]; args=shlex.split(command); print(json.dumps({'args':args,'remote':shlex.split(args[-1])}))"],
        environment: [:], input: Data(remote.utf8)))
    let fields = try JSONDecoder().decode([String: [String]].self, from: decoded.output)
    let args = try #require(fields["args"]), remoteArgs = try #require(fields["remote"])
    #expect(remoteArgs.count > 1); #expect(remoteArgs[1] == folder.path)
    #expect(args.first == "/usr/bin/ssh"); #expect(args.contains("ForwardAgent=no"))
    let port = try #require(args.firstIndex(of: "-p")), destination = try #require(args.firstIndex(of: "--"))
    #expect(args[port + 1] == "2022"); #expect(args[destination + 1] == "host")
}
