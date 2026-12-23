import Foundation

public typealias HostID = String
public enum RuntimeEndpoint: Hashable, Sendable {
    case local
    case host(HostID)
    public var hostID: HostID? { if case .host(let id) = self { return id }; return nil }
    var sortKey: String { hostID.map { "1:" + $0 } ?? "0:" }
}

/// Snapshot ownership survives a disconnected relay. Never route an unknown id
/// to the local runtime, and never replace a host's snapshot with an empty one
/// merely because its network connection failed.
public actor RuntimeDirectory {
    private var generations: [RuntimeEndpoint: Int] = [:]
    private var clients: [RuntimeEndpoint: RuntimeClient] = [:]
    private var appliedClients: [RuntimeEndpoint: ObjectIdentifier] = [:]
    private var snapshots: [RuntimeEndpoint: RuntimeSnapshot] = [:]
    private var projectOwners: [String: RuntimeEndpoint] = [:]
    private var sessionOwners: [String: RuntimeEndpoint] = [:]
    private var draftOwners: [String: RuntimeEndpoint] = [:]
    public init() {}
    @discardableResult public func register(_ client: RuntimeClient, for endpoint: RuntimeEndpoint, generation: Int? = nil) -> Bool {
        if let generation {
            let previous = generations[endpoint] ?? Int.min
            guard generation > previous || (generation == previous && clients[endpoint] === client) else { return false }
            generations[endpoint] = generation
        }
        clients[endpoint] = client
        return true
    }
    public func disconnect(_ client: RuntimeClient, from endpoint: RuntimeEndpoint) {
        if clients[endpoint] === client { clients.removeValue(forKey: endpoint) }
    }
    /// A late response from a superseded relay changes nothing. Cross-host UUID
    /// collisions are refused before any owner/snapshot is changed.
    @discardableResult public func apply(_ snapshot: RuntimeSnapshot, from endpoint: RuntimeEndpoint, client: RuntimeClient) throws -> Bool {
        guard clients[endpoint] === client else { return false }
        var next = snapshots; next[endpoint] = snapshot
        var projects: [String: RuntimeEndpoint] = [:], sessions: [String: RuntimeEndpoint] = [:], drafts: [String: RuntimeEndpoint] = [:]
        func insert(_ id: String, owner: RuntimeEndpoint, into map: inout [String: RuntimeEndpoint]) throws {
            guard !id.isEmpty, map[id] == nil else { throw RuntimeFailure("Two computers reported the same saved identity. Nothing was changed.") }
            map[id] = owner
        }
        for (owner, value) in next {
            for project in value.projects { try insert(project.id, owner: owner, into: &projects) }
            for session in value.sessions { try insert(session.id, owner: owner, into: &sessions) }
            for draft in value.drafts { try insert(draft.id, owner: owner, into: &drafts) }
        }
        for (owner, value) in next {
            for projectID in value.sessions.map(\.projectID) + value.drafts.map(\.projectID) {
                if let other = projects[projectID], other != owner {
                    throw RuntimeFailure("A task’s project belongs to another computer. Nothing was changed.")
                }
            }
        }
        snapshots = next; appliedClients[endpoint] = ObjectIdentifier(client)
        projectOwners = projects; sessionOwners = sessions; draftOwners = drafts
        return true
    }
    public func endpoint(forProject id: String) -> RuntimeEndpoint? { projectOwners[id] }
    public func endpoint(forSession id: String) -> RuntimeEndpoint? { sessionOwners[id] }
    public func endpoint(forDraft id: String) -> RuntimeEndpoint? { draftOwners[id] }
    public func snapshot(for endpoint: RuntimeEndpoint) -> RuntimeSnapshot? { snapshots[endpoint] }
    public func allSnapshots() -> [(RuntimeEndpoint, RuntimeSnapshot)] {
        snapshots.sorted { $0.key.sortKey < $1.key.sortKey }.map { ($0.key, $0.value) }
    }
    public func client(for endpoint: RuntimeEndpoint) throws -> RuntimeClient {
        guard let client = clients[endpoint] else {
            throw RuntimeFailure(endpoint.hostID.map { "Reconnecting to \($0)…" } ?? "Noon isn’t connected. Click Reconnect.")
        }
        return client
    }
    public func client(forProject id: String) throws -> RuntimeClient {
        guard let owner = projectOwners[id] else { throw RuntimeFailure("This project is still connecting.") }
        let client = try client(for: owner)
        guard appliedClients[owner] == ObjectIdentifier(client) else { throw RuntimeFailure("Waiting for this computer's current projects and tasks…") }
        return client
    }
    public func client(forSession id: String) throws -> RuntimeClient {
        guard let owner = sessionOwners[id] else { throw RuntimeFailure("This task is still connecting.") }
        let client = try client(for: owner)
        guard appliedClients[owner] == ObjectIdentifier(client) else { throw RuntimeFailure("Waiting for this computer's current projects and tasks…") }
        return client
    }
    public func client(forDraft id: String) throws -> RuntimeClient {
        guard let owner = draftOwners[id] else { throw RuntimeFailure("This draft is still connecting.") }
        let client = try client(for: owner)
        guard appliedClients[owner] == ObjectIdentifier(client) else { throw RuntimeFailure("Waiting for this computer's current projects and tasks…") }
        return client
    }
    public func client(for root: FilesRoot) throws -> RuntimeClient {
        switch root {
        case .project(let id): try client(forProject: id)
        case .session(let id): try client(forSession: id)
        case .computer(let id): try client(for: id.isEmpty ? .local : .host(id))
        }
    }
    /// Removing a host is explicit, and requires all its projects and active
    /// tasks to have been removed first. It never stops a relay or helper.
    public func forget(_ endpoint: RuntimeEndpoint) throws {
        if let snapshot = snapshots[endpoint], !snapshot.projects.isEmpty || snapshot.sessions.contains(where: { $0.state.isActive }) {
            throw RuntimeFailure("Remove this computer’s projects and finish its tasks first.")
        }
        snapshots.removeValue(forKey: endpoint); clients.removeValue(forKey: endpoint); generations.removeValue(forKey: endpoint); appliedClients.removeValue(forKey: endpoint)
        projectOwners = projectOwners.filter { $0.value != endpoint }
        sessionOwners = sessionOwners.filter { $0.value != endpoint }
        draftOwners = draftOwners.filter { $0.value != endpoint }
    }
}

/// One document area can keep files from several computers open. Every operation
/// resolves its own root once; selection changes never retarget an in-flight save.
public struct RoutedDocumentFileIO: DocumentFileIO {
    public let directory: RuntimeDirectory
    public init(directory: RuntimeDirectory) { self.directory = directory }
    public func readFile(root: FilesRoot, fileID: String) async throws -> FileContent {
        try await directory.client(for: root).readFile(root: root, fileID: fileID)
    }
    public func fileBytes(root: FilesRoot, fileID: String, progress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes {
        let client = try await directory.client(for: root)
        guard await client.supportsFilesBytes() else { throw RuntimeFailure(FileBytes.unavailable, code: "unavailable") }
        let local = try? await directory.client(for: .local)
        return try await client.fileBytes(root: root, fileID: fileID, piece: client === local ? FileBytes.localPiece : FileBytes.hostPiece, progress: progress)
    }
    public func writeFile(root: FilesRoot, fileID: String, data: Data, expectedDigest: String?, mode: Int?, timeout: TimeInterval) async throws -> FileWriteResult {
        let client = try await directory.client(for: root)
        guard await client.supportsFilesWrite() else { throw RuntimeFailure("This computer’s version of Noon can’t save files yet.") }
        return try await client.writeFile(root: root, fileID: fileID, data: data, expectedDigest: expectedDigest, mode: mode, timeout: timeout)
    }
}
