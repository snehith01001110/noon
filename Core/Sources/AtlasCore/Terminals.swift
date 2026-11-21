import Foundation

// T1: the user's own terminals (`terminal.*`, capability `terminals_v1`): a login shell
// in a project's checkout or a task's workspace, owned by that computer's task service
// and never a task. Their output, input and size go through the task terminals'
// transport (`RuntimeTerminalTransport`, kind `.terminal`); these open, list and close them.

/// One terminal as `terminal.open` and `terminal.list` describe it.
public struct UserTerminal: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    /// Where it was opened (nil for a root a later runtime adds).
    public let root: FilesRoot?
    public let folder: String
    public let title: String
    public let ended: Bool
    /// The shell's exit code once it ended; nil while it runs, or when a signal ended it.
    public let exitCode: Int?
    public let createdAt: Int64

    enum CodingKeys: String, CodingKey { case id, root, folder, title, ended; case exitCode = "exit_code", createdAt = "created_at" }
    public init(id: String, root: FilesRoot?, folder: String, title: String, ended: Bool = false, exitCode: Int? = nil, createdAt: Int64 = 0) {
        self.id = id; self.root = root; self.folder = folder; self.title = title; self.ended = ended; self.exitCode = exitCode
        self.createdAt = createdAt
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        ended = try c.decodeIfPresent(Bool.self, forKey: .ended) ?? false
        exitCode = try c.decodeIfPresent(Int.self, forKey: .exitCode)
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        let rootValue = try c.decodeIfPresent([String: String].self, forKey: .root) ?? [:]
        root = rootValue["session"].map(FilesRoot.session) ?? rootValue["project"].map(FilesRoot.project)
    }
}

/// `terminal.list`: every terminal the computer keeps, running or ended.
public struct UserTerminalList: Decodable, Equatable, Sendable {
    public let terminals: [UserTerminal]
    public let running: Int
    public let limit: Int
}

public extension RuntimeClient {
    /// Opens the account's login shell in `root`'s folder, `columns` × `rows`; `id` is the
    /// caller's (letters, digits and dashes).
    func openTerminal(id: String, root: FilesRoot, columns: Int, rows: Int) async throws -> UserTerminal {
        try await request("terminal.open", params: .object([
            "id": .string(id), "root": root.param, "cols": .number(Double(columns)), "rows": .number(Double(rows)),
        ]), timeout: 15, as: UserTerminal.self)
    }
    func listTerminals() async throws -> UserTerminalList {
        try await request("terminal.list", timeout: 10, as: UserTerminalList.self)
    }
    /// Hangs the terminal up (the shell and what runs in front of it), and forgets it.
    func closeTerminal(id: String) async throws {
        _ = try await request("terminal.close", params: .object(["id": .string(id)]), timeout: 10)
    }
}
