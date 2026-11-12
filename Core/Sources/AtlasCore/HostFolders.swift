import Foundation

public struct HostFolder: Decodable, Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let gitRepository: Bool
    public let symlink: Bool
    public let readable: Bool
    enum CodingKeys: String, CodingKey { case name, path, symlink, readable; case gitRepository = "git_repository" }
}
public struct HostFolders: Decodable, Sendable {
    public let path: String
    public let folders: [HostFolder]
    public let truncated: Bool
    public let gitRepository: Bool?
    enum CodingKeys: String, CodingKey { case path, folders, truncated; case gitRepository = "git_repository" }
}
public extension RuntimeClient {
    func hostFolders(path: String? = nil, hidden: Bool = false) async throws -> HostFolders {
        guard await supportsHostFolders() else { throw RuntimeFailure("This computer needs a newer version of Noon's helper to browse folders.") }
        var params: [String: JSONValue] = ["hidden": .bool(hidden)]
        if let path { params["path"] = .string(path) }
        return try await request("host.folders", params: .object(params), timeout: 10).decode(HostFolders.self)
    }
}
public extension SSHHost {
    /// An SSH config alias or user@host[:port]. Brackets disambiguate an IPv6
    /// address with a port. Arguments are passed separately to OpenSSH.
    static func parse(_ input: String) throws -> SSHHost {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = input.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { throw RuntimeFailure("Enter an SSH alias or user@host[:port].") }
        let user = parts.count == 2 ? String(parts[0]) : nil
        var host = String(parts.last ?? ""), port: Int?
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { throw RuntimeFailure("Close the IPv6 address with ], then add :port if needed.") }
            let address = String(host[host.index(after: host.startIndex)..<close])
            let suffix = String(host[host.index(after: close)...])
            guard address.contains(":"), suffix.isEmpty || suffix.hasPrefix(":") else { throw RuntimeFailure("Enter [IPv6-address]:port.") }
            if !suffix.isEmpty {
                guard let parsed = Int(suffix.dropFirst()) else { throw RuntimeFailure("Enter a numeric SSH port.") }; port = parsed
            }
            host = address
        } else if host.filter({ $0 == ":" }).count == 1 {
            let values = host.split(separator: ":", omittingEmptySubsequences: false)
            guard let parsed = Int(values[1]) else { throw RuntimeFailure("Enter a numeric SSH port.") }
            host = String(values[0]); port = parsed
        }
        // An alias alone keeps normal ~/.ssh/config matching.
        if user == nil && port == nil && !input.hasPrefix("[") { return try SSHHost(alias: input) }
        return try SSHHost(alias: input, hostName: host, user: user, port: port)
    }
}
