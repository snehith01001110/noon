import Foundation

/// An agent as the app shows it: a number (its slot), which also picks its color, held
/// while its task is listed, and a name the user may change. Presentation only: the
/// runtime never sees it, and the task's prompt stays its title.
public struct AgentIdentity: Codable, Equatable, Sendable {
    public let sessionID: String
    public let slot: Int
    /// A name the user chose, or nil for "Agent <slot>".
    public let name: String?
    public init(sessionID: String, slot: Int, name: String? = nil) {
        self.sessionID = sessionID; self.slot = slot; self.name = name
    }
    public var displayName: String { name ?? "Agent \(slot)" }
}

/// Agents' colours, in slot order (the app's `AtlasTheme.agentPalette`): aqua,
/// pink, green, blue, violet, teal. UI3: none near amber (selection and
/// waiting), ember (amber under the pointer) or red (errors).
public enum AgentPalette {
    public static let colors: [UInt32] = [0x7daea3, 0xd3869b, 0xa9b665, 0x7c9fd4, 0xb497d6, 0x89b482]
    /// A colour's hue, 0–1.
    public static func hue(_ value: UInt32) -> Double {
        let r = Double(value >> 16 & 255) / 255, g = Double(value >> 8 & 255) / 255, b = Double(value & 255) / 255
        let high = max(r, g, b), low = min(r, g, b), d = high - low
        guard d > 0 else { return 0 }
        let h = high == r ? ((g - b) / d).truncatingRemainder(dividingBy: 6) : high == g ? (b - r) / d + 2 : (r - g) / d + 4
        return (h / 6 + 1).truncatingRemainder(dividingBy: 1)
    }
}

/// Every listed task's identity. A task keeps its slot until it is removed; a new task
/// takes the lowest free slot, so numbers stay small and an agent's color never changes
/// while it exists. Slots are shared by all projects, so two listed agents never share
/// a number (names are the user's, and colors repeat after 12 slots).
public struct AgentRoster: Equatable, Sendable {
    public static let maximumNameLength = 40
    /// Also a byte bound: one letter with many combining marks is a single Character.
    public static let maximumNameBytes = 160
    public private(set) var identities: [String: AgentIdentity] = [:]

    public init(_ identities: [AgentIdentity] = []) {
        for identity in identities { self.identities[identity.sessionID] = identity }
    }

    public subscript(sessionID: String) -> AgentIdentity? { identities[sessionID] }

    /// Keeps the identities of `held` sessions (tasks still listed, not removed) and
    /// numbers new ones in creation order. Returns whether anything changed.
    @discardableResult
    public mutating func reconcile(held: [(sessionID: String, createdAt: Int64)]) -> Bool {
        let ids = Set(held.map(\.sessionID))
        var next = identities.filter { ids.contains($0.key) }
        var taken = Set(next.values.map(\.slot))
        let fresh = held.filter { next[$0.sessionID] == nil }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : SceneOrder.precedes($0.sessionID, $1.sessionID) }
        var slot = 1
        for session in fresh where next[session.sessionID] == nil {
            while taken.contains(slot) { slot += 1 }
            next[session.sessionID] = AgentIdentity(sessionID: session.sessionID, slot: slot)
            taken.insert(slot)
        }
        guard next != identities else { return false }
        identities = next
        return true
    }

    /// Renames a listed agent. The name is cleaned as `cleanedName`; an empty one, or
    /// its own default, restores "Agent <slot>". Returns whether anything changed.
    @discardableResult
    public mutating func rename(sessionID: String, to raw: String) -> Bool {
        guard let identity = identities[sessionID] else { return false }
        let name = Self.cleanedName(raw).flatMap { $0 == "Agent \(identity.slot)" ? nil : $0 }
        guard name != identity.name else { return false }
        identities[sessionID] = AgentIdentity(sessionID: sessionID, slot: identity.slot, name: name)
        return true
    }

    /// One line, trimmed, at most `maximumNameLength` characters and `maximumNameBytes`
    /// bytes; nil when empty. Cleaning a clean name changes nothing.
    public static func cleanedName(_ raw: String) -> String? {
        var name = raw
        // A line separator before a combining mark becomes a space the mark then joins,
        // so one pass can leave work for the next: repeat until nothing changes.
        for _ in 0..<8 {
            let line = String(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var next = String(line.prefix(maximumNameLength)).trimmingCharacters(in: .whitespaces)
            while next.utf8.count > maximumNameBytes { next.removeLast() }
            next = next.trimmingCharacters(in: .whitespaces)
            if next == name { break }
            name = next
        }
        return name.isEmpty ? nil : name
    }
}

public enum AgentIdentityStorageError: Error, LocalizedError {
    case invalidFile
    public var errorDescription: String? {
        "Noon couldn’t read its saved agent names, so agents were numbered again. The old file was kept beside the new one."
    }
}

/// `agent-identities-v1.json` in the app's data folder. Names are cosmetic, so an
/// unreadable file never blocks Atlas: the app sets it aside and starts again.
public struct AgentIdentityStorage: Sendable {
    public let fileURL: URL
    public var setAsideURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("agent-identities-v1.invalid.json") }
    static let byteLimit = 256 * 1024
    private struct Document: Codable {
        let schemaVersion: Int
        let agents: [AgentIdentity]
    }

    public init(dataDirectory: URL) { fileURL = dataDirectory.appendingPathComponent("agent-identities-v1.json") }

    /// An empty roster when there is no file yet.
    public func load() throws -> AgentRoster {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return AgentRoster() }
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= Self.byteLimit else { throw AgentIdentityStorageError.invalidFile }
        let bytes = try Data(contentsOf: fileURL)
        guard bytes.count <= Self.byteLimit, let document = try? JSONDecoder().decode(Document.self, from: bytes),
              document.schemaVersion == 1 else { throw AgentIdentityStorageError.invalidFile }
        var sessions = Set<String>(), slots = Set<Int>()
        for agent in document.agents {
            guard !agent.sessionID.isEmpty, agent.sessionID.utf8.count <= 128, sessions.insert(agent.sessionID).inserted,
                  agent.slot >= 1, agent.slot <= 1_000_000, slots.insert(agent.slot).inserted else { throw AgentIdentityStorageError.invalidFile }
        }
        // A name this version would write differently is cleaned, never a reason to
        // renumber every agent.
        return AgentRoster(document.agents.map {
            AgentIdentity(sessionID: $0.sessionID, slot: $0.slot, name: $0.name.flatMap(AgentRoster.cleanedName))
        })
    }

    public func save(_ roster: AgentRoster) throws {
        let agents = roster.identities.values.sorted { $0.slot < $1.slot }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Document(schemaVersion: 1, agents: agents))
        guard bytes.count <= Self.byteLimit else { throw AgentIdentityStorageError.invalidFile }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try WorkspacePreferenceFile.write(bytes, to: fileURL)
    }

    /// Moves an unreadable file aside (replacing an older one) so the next save starts afresh.
    public func setAside() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: setAsideURL.path) { try manager.removeItem(at: setAsideURL) }
        try manager.moveItem(at: fileURL, to: setAsideURL)
    }
}
