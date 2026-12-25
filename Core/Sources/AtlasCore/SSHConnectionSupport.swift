import Foundation
import CryptoKit
import Darwin

public enum HostConnectionState: Equatable, Sendable {
    case idle, connecting(HostConnectionStep), connected(build: String, update: HostHelperUpdate = .current)
    case reconnecting(attempt: Int, nextAt: Date), connectedElsewhere, failed(String)
}
public enum HostConnectionStep: Equatable, Sendable { case master, probe, install, attach }

public struct SSHConnectionConfiguration: Sendable {
    public var executable = URL(fileURLWithPath: "/usr/bin/ssh")
    public var configFile: URL?
    /// SH7 measurements did not meet the 30% map benefit required for a default.
    public var compression = false
    public var environment = ProcessInfo.processInfo.environment
    public var pollInterval: Duration = .milliseconds(250)
    public var monitorInterval: Duration = .seconds(1)
    public var masterTimeout: TimeInterval = 60
    public var heartbeatTimeout: TimeInterval = 5
    public var commandTimeout: TimeInterval = 60
    public var jitter: @Sendable () -> Double = { Double.random(in: 0.8...1.2) }
    public var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    public init() {}
    public static func backoff(attempt: Int, jitter: Double) -> TimeInterval {
        Double([1, 2, 4, 8, 16, 30, 60][min(max(attempt - 1, 0), 6)]) * min(max(jitter, 0.8), 1.2)
    }
}

public struct RemoteRuntimeBundle: Sendable {
    struct Manifest: Decodable {
        struct File: Decodable { let sha256: String; let size: Int }
        let build: String; let files: [String: File]
    }
    public let directory: URL
    public let build: String
    private let manifest: Manifest
    public init(directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        guard data.count <= 65536 else { throw RuntimeFailure("Noon’s SSH helper is damaged. Reinstall Noon.") }
        manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard !manifest.build.isEmpty, manifest.build.utf8.count <= 128, !manifest.build.hasPrefix("."),
              manifest.build.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 43, 95].contains($0) }) else {
            throw RuntimeFailure("Noon’s SSH helper is missing. Reinstall Noon.")
        }
        self.build = manifest.build; self.directory = directory
    }
    public func payload(machine: String) throws -> (data: Data, sha256: String) {
        let arch: String
        switch machine { case "x86_64": arch = "x86_64"; case "aarch64", "arm64": arch = "aarch64"; default: throw RuntimeFailure("Unsupported computer: \(machine)") }
        let name = "atlas-runtime-linux-\(arch).gz"  // user-text: internal
        guard let file = manifest.files[name], (1...12 * 1024 * 1024).contains(file.size) else { throw RuntimeFailure("Noon’s SSH helper is missing or damaged. Reinstall Noon.") }
        let data = try Data(contentsOf: directory.appendingPathComponent(name))
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == file.size, hash == file.sha256 else { throw RuntimeFailure("Noon’s SSH helper is damaged. Reinstall Noon.") }
        return (data, hash)
    }
    public func installer() throws -> Data { try Data(contentsOf: directory.appendingPathComponent("install.sh")) }
}

public struct SSHArguments: Sendable {
    public let host: SSHHost
    public let socket: URL
    public let configuration: SSHConnectionConfiguration
    public init(host: SSHHost, socket: URL, configuration: SSHConnectionConfiguration) { self.host = host; self.socket = socket; self.configuration = configuration }
    public var base: [String] { configuration.configFile.map { ["-F", $0.path] } ?? [] }
    public var destination: [String] {
        (host.port.map { ["-p", String($0)] } ?? []) + (host.user.map { ["-l", $0] } ?? []) + ["--", host.destination]
    }
    public func control(_ action: String, socket: URL? = nil) -> [String] {
        base + ["-S", (socket ?? self.socket).path, "-o", "ForwardAgent=no", "-o", "StrictHostKeyChecking=ask", "-o", "ClearAllForwardings=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=20", "-O", action] + destination
    }
    public var master: [String] {
        base + ["-o", "Compression=\(configuration.compression ? "yes" : "no")", "-N", "-M", "-S", socket.path, "-o", "ControlMaster=yes", "-o", "ControlPersist=no", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "-o", "ForwardAgent=no", "-o", "StrictHostKeyChecking=ask", "-o", "ClearAllForwardings=yes", "-o", "ConnectTimeout=20", "-o", "LogLevel=ERROR"] + destination
    }
    public func channel(_ script: String, socket: URL? = nil, reuseOnly: Bool = false) -> [String] {
        // OpenSSH tries the control socket first. If that socket disappears,
        // a secondary channel has no independent way to reach the host.
        let fallback = reuseOnly ? ["-o", "ProxyCommand=/usr/bin/false"] : []
        return base + fallback + ["-o", "Compression=\(configuration.compression ? "yes" : "no")", "-S", (socket ?? self.socket).path, "-o", "ControlMaster=no", "-o", "BatchMode=yes", "-o", "ForwardAgent=no", "-o", "StrictHostKeyChecking=ask", "-o", "ClearAllForwardings=yes", "-o", "ConnectTimeout=20", "-o", "LogLevel=ERROR", "-T"] + destination + [ShellQuote.command(script)]
    }
    public var resolvedConfiguration: [String] { base + ["-G", "-o", "ForwardAgent=no", "-o", "StrictHostKeyChecking=ask", "-o", "ClearAllForwardings=yes"] + destination }

    public static func socket(host: SSHHost, dataDirectory: URL) throws -> URL {
        let folder = dataDirectory.appendingPathComponent("ssh", isDirectory: true)
        try privateFolder(folder)
        let normal = folder.appendingPathComponent(host.socketName)
        if normal.path.utf8.count <= 103 { return normal }
        // Deep user homes must not make Unix socket creation impossible. Separate
        // app-data roots still get different sockets; the directory is uid-private.
        let short = URL(fileURLWithPath: "/tmp/noon-ssh-\(getuid())", isDirectory: true)
        try privateFolder(short)
        let rootID = SHA256.hash(data: Data(dataDirectory.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let result = short.appendingPathComponent(rootID + "-" + host.socketName)
        guard result.path.utf8.count <= 103 else { throw RuntimeFailure("The SSH control socket path is too long.") }
        return result
    }
    private static func privateFolder(_ url: URL) throws {
        if mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw RuntimeFailure("Couldn’t create Noon’s private SSH folder.") }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o077 == 0 else { throw RuntimeFailure("Noon’s SSH folder must be private (permissions 0700) and not a link.") }
    }
}
