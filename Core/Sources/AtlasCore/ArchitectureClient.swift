import Foundation

// Client side of `architecture_map_v1` (SM05). `read` returns publication headers;
// a whole publication is fetched page by page through `records`, reassembled and
// validated in full, hashes included, before anything uses it.

extension ArchitectureJSON {
    /// Converts a decoded runtime reply. Numbers must be exact non-negative integers
    /// (≤ 2^53−1) and `null` is not allowed, as in the byte-level parser.
    init(_ value: JSONValue) throws {
        switch value {
        case .object(let fields):
            var map: [[UInt8]: ArchitectureJSON] = [:]
            for (key, field) in fields { map[Array(key.utf8)] = try ArchitectureJSON(field) }
            self = .object(map)
        case .array(let items): self = .array(try items.map(ArchitectureJSON.init))
        case .string(let text): self = .string(text)
        case .bool(let flag): self = .bool(flag)
        case .number(let number):
            guard number >= 0, number <= Double(ArchitectureJSON.maxInteger), number.rounded(.towardZero) == number else {
                throw ArchitectureError(.invalidValue, "number \(number) is not a non-negative integer")
            }
            self = .integer(UInt64(number))
        case .null: throw ArchitectureError(.invalidValue, "null is not allowed")
        }
    }
}

public struct ArchitectureJob: Sendable, Equatable {
    public let generation: UInt64
    /// `idle`, `queued`, `running`, `retrying` or `failed`.
    public let state: String
    public let tierRunning: String?
    public let reason: String?

    public init(_ value: JSONValue) throws {
        guard case .number(let generation) = value["generation"], let state = value["state"].string else {
            throw ArchitectureError(.invalidValue, "invalid architecture job")
        }
        self.generation = UInt64(max(0, generation))
        self.state = state
        tierRunning = value["tier_running"].string
        reason = value["reason"].string
    }
}

/// A publication without its record arrays.
public struct ArchitectureHeader: Sendable, Equatable {
    public let publicationID: String
    public let semanticRevision: String
    public let tier: ArchitectureTier
    public let generation: UInt64
    let raw: JSONValue

    public init(_ value: JSONValue) throws {
        guard let publicationID = value["publication_id"].string, let semanticRevision = value["semantic_revision"].string,
              let tier = value["tier"].string.flatMap(ArchitectureTier.init(rawValue:)), case .number(let generation) = value["generation"]
        else { throw ArchitectureError(.invalidValue, "invalid architecture publication header") }
        self.publicationID = publicationID
        self.semanticRevision = semanticRevision
        self.tier = tier
        self.generation = UInt64(max(0, generation))
        raw = value
    }
}

/// A profile's admission bounds, as the runtime reports them (SM27).
public struct ArchitectureProfileLimits: Sendable, Equatable {
    public let maxFiles: Int
    public let maxFileBytes: Int
    public let maxBytes: Int

    init?(_ value: JSONValue) {
        guard case .number(let files) = value["max_files"], case .number(let file) = value["max_kept_file_bytes"],
              case .number(let total) = value["max_kept_bytes"], let files = Int(exactly: files),
              let file = Int(exactly: file), let total = Int(exactly: total), files >= 0, file >= 0, total >= 0 else { return nil }
        maxFiles = files
        maxFileBytes = file
        maxBytes = total
    }
}

/// A project's map settings (SM27): "Read everything", and what each choice reads.
public struct ArchitectureSettings: Sendable, Equatable {
    public let readEverything: Bool
    public let defaultLimits: ArchitectureProfileLimits?
    public let everythingLimits: ArchitectureProfileLimits?

    public init?(_ value: JSONValue) {
        guard case .bool(let readEverything) = value["read_everything"] else { return nil }
        self.readEverything = readEverything
        defaultLimits = ArchitectureProfileLimits(value["limits"]["default"])
        everythingLimits = ArchitectureProfileLimits(value["limits"]["everything"])
    }
}

/// What the run behind the current full map took (SM27).
public struct ArchitectureRunCost: Sendable, Equatable {
    public let milliseconds: Int
    public let peakMemoryBytes: Int
    /// The analysis profile: `default` or `everything`.
    public let profile: String

    public init?(_ value: JSONValue) {
        guard case .number(let ms) = value["milliseconds"], case .number(let peak) = value["peak_memory_bytes"],
              let profile = value["profile"].string, let ms = Int(exactly: ms), let peak = Int(exactly: peak),
              ms >= 0, peak >= 0 else { return nil }
        milliseconds = ms
        peakMemoryBytes = peak
        self.profile = profile
    }
}

public struct ArchitectureRead: Sendable, Equatable {
    public let job: ArchitectureJob
    public let structure: ArchitectureHeader?
    public let full: ArchitectureHeader?
    /// Absent from runtimes before SM27.
    public let settings: ArchitectureSettings?
    public let lastRun: ArchitectureRunCost?

    /// The contract's default tier: `full` if its generation is at least the
    /// structure tier's, otherwise `structure`.
    public var preferred: ArchitectureHeader? {
        guard let full else { return structure }
        guard let structure else { return full }
        return full.generation >= structure.generation ? full : structure
    }

    public init(_ value: JSONValue) throws {
        job = try ArchitectureJob(value["job"])
        structure = value["structure"] == .null ? nil : try ArchitectureHeader(value["structure"])
        full = value["full"] == .null ? nil : try ArchitectureHeader(value["full"])
        settings = ArchitectureSettings(value["settings"])
        lastRun = ArchitectureRunCost(value["last_run"])
    }
}

public struct ArchitectureChildren: Sendable {
    public let entities: [ArchitectureEntity]
    public let relations: [ArchitectureRelation]
    public let boundary: [ArchitectureEntity]
    public let relationsTruncated: Bool
    public let nextCursor: String?
}

public struct ArchitectureEvidenceItem: Sendable {
    public let evidence: ArchitectureEvidence
    public let claim: String?
    public let stale: Bool
    public let excerpt: String?
    public let truncated: Bool
}

public struct ArchitectureEvidencePage: Sendable {
    public let items: [ArchitectureEvidenceItem]
    public let nextCursor: String?
}

extension ArchitecturePublication {
    static let collections = ["entities", "relations", "evidence", "contexts", "coverage", "occurrences"]

    /// Builds a publication from its header and every record page, then decodes and
    /// validates it exactly as a whole document; the hashes must match the header.
    public static func assemble(header: ArchitectureHeader, records: [String: [JSONValue]]) throws -> ArchitecturePublication {
        guard case .object(var fields) = header.raw else { throw ArchitectureError(.invalidValue, "header is not an object") }
        for name in collections {
            guard fields[name] == nil else { throw ArchitectureError(.invalidValue, "header carries \(name)") }
            fields[name] = .array(records[name] ?? [])
        }
        let document = try ArchitectureJSON(.object(fields))
        try ArchitectureDecoder.envelope(document)
        let publication = try ArchitectureDecoder.publication(document)
        try ArchitectureValidator.validate(publication)
        guard publication.publicationID == header.publicationID else {
            throw ArchitectureError(.hashMismatch, "reassembled publication does not match its header")
        }
        return publication
    }
}

extension RuntimeClient {
    public func refreshArchitecture(projectID: String, timeout: TimeInterval = 15) async throws -> ArchitectureJob {
        try ArchitectureJob(try await request("project.architecture.refresh", params: .object(["id": .string(projectID)]), timeout: timeout)["job"])
    }

    /// Turns "Read everything" on or off for a project (SM27); a change starts a run.
    public func setArchitectureReadEverything(projectID: String, enabled: Bool, timeout: TimeInterval = 15) async throws -> ArchitectureSettings {
        let reply = try await request("project.architecture.settings",
                                      params: .object(["id": .string(projectID), "read_everything": .bool(enabled)]), timeout: timeout)
        guard let settings = ArchitectureSettings(reply) else { throw ArchitectureError(.invalidValue, "invalid architecture settings") }
        return settings
    }

    public func readArchitecture(projectID: String, timeout: TimeInterval = 15) async throws -> ArchitectureRead {
        try ArchitectureRead(try await request("project.architecture.read", params: .object(["id": .string(projectID)]), timeout: timeout))
    }

    /// Fetches every record page of `header`'s publication and validates the result.
    public func architecturePublication(projectID: String, header: ArchitectureHeader, timeout: TimeInterval = 15) async throws -> ArchitecturePublication {
        var records: [String: [JSONValue]] = [:]
        for name in ArchitecturePublication.collections {
            var cursor: String?
            var collected: [JSONValue] = []
            repeat {
                var params: [String: JSONValue] = ["id": .string(projectID), "publication_id": .string(header.publicationID), "collection": .string(name)]
                if let cursor { params["cursor"] = .string(cursor) }
                let page = try await request("project.architecture.records", params: .object(params), timeout: timeout)
                guard case .array(let items) = page["records"] else { throw ArchitectureError(.invalidValue, "invalid records page") }
                if cursor != nil, items.isEmpty { throw ArchitectureError(.invalidValue, "empty continuation page") }
                collected += items
                cursor = page["next_cursor"].string
            } while cursor != nil
            records[name] = collected
        }
        return try ArchitecturePublication.assemble(header: header, records: records)
    }

    public func architectureChildren(projectID: String, publicationID: String, entityID: String, contextID: String? = nil,
                                     cursor: String? = nil, limit: Int = 200, timeout: TimeInterval = 15) async throws -> ArchitectureChildren {
        var params: [String: JSONValue] = ["id": .string(projectID), "publication_id": .string(publicationID),
                                           "entity_id": .string(entityID), "limit": .number(Double(limit))]
        if let contextID { params["context_id"] = .string(contextID) }
        if let cursor { params["cursor"] = .string(cursor) }
        let page = try await request("project.architecture.children", params: .object(params), timeout: timeout)
        func list<T>(_ key: String, _ decode: (ArchitectureJSON, String) throws -> T) throws -> [T] {
            guard case .array(let items) = page[key] else { throw ArchitectureError(.invalidValue, "invalid \(key)") }
            return try items.enumerated().map { try decode(ArchitectureJSON($0.element), "\(key)[\($0.offset)]") }
        }
        return ArchitectureChildren(entities: try list("entities", ArchitectureDecoder.entity),
                                    relations: try list("relations", ArchitectureDecoder.relation),
                                    boundary: try list("boundary", ArchitectureDecoder.entity),
                                    relationsTruncated: page["relations_truncated"] == .bool(true),
                                    nextCursor: page["next_cursor"].string)
    }

    /// Evidence for exactly one of `relationID` or `entityID`, re-read under the
    /// repository-inspection lane.
    public func architectureEvidence(projectID: String, publicationID: String, relationID: String? = nil, entityID: String? = nil,
                                     cursor: String? = nil, limit: Int = 20, timeout: TimeInterval = 25) async throws -> ArchitectureEvidencePage {
        var params: [String: JSONValue] = ["id": .string(projectID), "publication_id": .string(publicationID), "limit": .number(Double(limit))]
        if let relationID { params["relation_id"] = .string(relationID) }
        if let entityID { params["entity_id"] = .string(entityID) }
        if let cursor { params["cursor"] = .string(cursor) }
        let page = try await request("project.architecture.evidence", params: .object(params), timeout: timeout)
        guard case .array(let items) = page["items"] else { throw ArchitectureError(.invalidValue, "invalid evidence page") }
        let decoded = try items.enumerated().map { offset, item in
            guard case .bool(let stale) = item["stale"], case .bool(let truncated) = item["truncated"] else {
                throw ArchitectureError(.invalidValue, "invalid evidence item")
            }
            return ArchitectureEvidenceItem(evidence: try ArchitectureDecoder.evidence(ArchitectureJSON(item["evidence"]), "items[\(offset)].evidence"),
                                            claim: item["claim"].string, stale: stale, excerpt: item["excerpt"].string, truncated: truncated)
        }
        return ArchitectureEvidencePage(items: decoded, nextCursor: page["next_cursor"].string)
    }
}

/// Hands validated publications from the off-main loader to the coordinator without
/// re-encoding them through `JSONValue`.
public final class ArchitectureSnapshots: @unchecked Sendable {
    private let lock = NSLock()
    private var publications: [String: ArchitecturePublication] = [:]

    public init() {}

    public func store(_ publication: ArchitecturePublication, projectID: String) {
        lock.lock(); defer { lock.unlock() }
        publications[projectID] = publication
    }

    /// The stored publication for the project, if it is `publicationID`.
    public func publication(projectID: String, publicationID: String) -> ArchitecturePublication? {
        lock.lock(); defer { lock.unlock() }
        return publications[projectID].flatMap { $0.publicationID == publicationID ? $0 : nil }
    }

    public func retain(projectIDs: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        publications = publications.filter { projectIDs.contains($0.key) }
    }
}
