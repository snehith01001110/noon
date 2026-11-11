import Foundation
import CryptoKit
import Darwin

public struct SSHHost: Codable, Hashable, Identifiable, Sendable {
    public var id: String { alias }
    public let alias: String
    public let hostName: String?
    public let user: String?
    public let port: Int?
    public var destination: String { hostName ?? alias }
    public init(alias: String, hostName: String? = nil, user: String? = nil, port: Int? = nil) throws {
        for value in [alias, hostName, user].compactMap({ $0 }) {
            guard !value.isEmpty, value.utf8.count <= 255, !value.hasPrefix("-"),
                  !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
                  !value.contains("/") else { throw RuntimeFailure("Enter a valid SSH host and user.") }
        }
        guard !(hostName ?? alias).contains("@") else { throw RuntimeFailure("Enter the SSH user separately from its host.") }
        if let port, !(1...65535).contains(port) { throw RuntimeFailure("The SSH port must be between 1 and 65535.") }
        self.alias = alias; self.hostName = hostName; self.user = user; self.port = port
    }
    public func validated() throws -> SSHHost { try SSHHost(alias: alias, hostName: hostName, user: user, port: port) }
    public var socketName: String {
        let fields = [alias, hostName ?? "", user ?? "", port.map(String.init) ?? ""]
        return SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
    public var logName: String { "hosts/\(socketName).log" }
}

/// One bounded, atomic document. Decoding never bypasses SSHHost's validation.
public actor HostStore {
    private struct Document: Codable { let schemaVersion: Int; let hosts: [SSHHost] }
    public let url: URL
    public init(dataDirectory: URL) { url = dataDirectory.appendingPathComponent("hosts-v1.json") }
    public func load() throws -> [SSHHost] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= 65536 else { throw RuntimeFailure("The saved computers file is too large.") }
        let doc = try JSONDecoder().decode(Document.self, from: data)
        guard doc.schemaVersion == 1, Set(doc.hosts.map(\.alias)).count == doc.hosts.count else {
            throw RuntimeFailure("The saved computers file has an unsupported format.")
        }
        return try doc.hosts.map { try $0.validated() }
    }
    public func save(_ hosts: [SSHHost]) throws {
        _ = try hosts.map { try $0.validated() }
        guard Set(hosts.map(\.alias)).count == hosts.count else { throw RuntimeFailure("A computer with that name is already saved.") }
        let data = try JSONEncoder().encode(Document(schemaVersion: 1, hosts: hosts))
        guard data.count <= 65536 else { throw RuntimeFailure("Too many computers to save.") }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public enum ShellQuote {
    public static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    /// OpenSSH sends one command to the login shell. Quote that shell's argument
    /// too; expansions (including $HOME) happen only inside the fixed sh script.
    public static func command(_ script: String) -> String { "sh -c " + quote(script) }
}

public enum SSHConfigReader {
    /// Suggestions only. OpenSSH itself resolves identities, proxies and options.
    public static func hosts(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [SSHHost] {
        var names: [String] = [], visited = Set<String>(), matching = false, bytes = 0
        let base = home.appendingPathComponent(".ssh")
        func visit(_ file: URL, depth: Int) {
            guard depth <= 8, visited.count < 1024, visited.insert(file.standardizedFileURL.path).inserted,
                  let data = try? Data(contentsOf: file), data.count <= 1_048_576,
                  bytes + data.count <= 1_048_576 else { return }
            bytes += data.count
            for line in String(decoding: data, as: UTF8.self).components(separatedBy: .newlines) {
                let words = tokens(line); guard let key = words.first?.lowercased() else { continue }
                if key == "match" { matching = true; continue }
                if key == "host" {
                    matching = false
                    for name in words.dropFirst() where !name.contains(where: { "*?!".contains($0) }) {
                        if (try? SSHHost(alias: name)) != nil, !names.contains(name) { names.append(name) }
                    }
                } else if key == "include", !matching {
                    for pattern in words.dropFirst() {
                        let path = pattern.hasPrefix("~/") ? home.appendingPathComponent(String(pattern.dropFirst(2))).path
                            : pattern.hasPrefix("/") ? pattern : base.appendingPathComponent(pattern).path
                        var result = glob_t()
                        if glob(path, 0, nil, &result) == 0, let paths = result.gl_pathv {
                            for index in 0..<min(Int(result.gl_pathc), 1024) {
                                if let p = paths[index] { visit(URL(fileURLWithPath: String(cString: p)), depth: depth + 1) }
                            }
                        }
                        globfree(&result)
                    }
                }
            }
        }
        visit(base.appendingPathComponent("config"), depth: 0)
        return names.compactMap { try? SSHHost(alias: $0) }
    }
    static func tokens(_ line: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, escaped = false
        for c in line {
            if escaped { word.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
            if c == "\"" || c == "'" { quote = c; continue }
            if c == "#" { break }
            if c.isWhitespace || c == "=" { if !word.isEmpty { words.append(word); word = "" } }
            else { word.append(c) }
        }
        if !word.isEmpty { words.append(word) }
        return words
    }
}
