import Foundation

// Systems-map fact model `architecture_map_v1` (SM03). The contract is docs/PROTOCOL.md
// ("Architecture map v1"). This decoder repeats the stages, visiting order and codes of
// Runtime/src/architecture/, and both are checked against the shared vectors in
// Runtime/fixtures/architecture/vectors/. All comparisons are on UTF-8 bytes.

public enum ArchitectureErrorCode: String, Sendable, CaseIterable {
    case malformedJSON = "malformed_json"
    case tooLarge = "too_large"
    case unknownField = "unknown_field"
    case duplicateField = "duplicate_field"
    case missingField = "missing_field"
    case invalidValue = "invalid_value"
    case unsupportedSchema = "unsupported_schema"
    case tooMany = "too_many"
    case invalidIdentifier = "invalid_identifier"
    case invalidPath = "invalid_path"
    case invalidText = "invalid_text"
    case unredactedCredential = "unredacted_credential"
    case legacyArea = "legacy_area"
    case duplicateIdentifier = "duplicate_identifier"
    case notCanonical = "not_canonical"
    case mixedVersions = "mixed_versions"
    case danglingReference = "dangling_reference"
    case missingEvidence = "missing_evidence"
    case missingContext = "missing_context"
    case contextMismatch = "context_mismatch"
    case containmentCycle = "containment_cycle"
    case multipleContainers = "multiple_containers"
    case ownershipContainment = "ownership_containment"
    case repositoryEntity = "repository_entity"
    case incompatibleConditions = "incompatible_conditions"
    case tierViolation = "tier_violation"
    case derivedIDMismatch = "derived_id_mismatch"
    case hashMismatch = "hash_mismatch"
}

public struct ArchitectureError: Error, Equatable, Sendable, CustomStringConvertible {
    public let code: ArchitectureErrorCode
    public let message: String

    init(_ code: ArchitectureErrorCode, _ message: String) {
        self.code = code
        self.message = message.utf8.count > 512 ? String(message.prefix(500)) + "..." : message
    }

    public var description: String { "\(code.rawValue): \(message)" }
}

extension ArchitectureError: LocalizedError {
    /// P0.6: what the app shows (through `AtlasIssue`) when a publication fails
    /// to decode or validate, with the code and detail kept for the log.
    public var errorDescription: String? { "Noon can’t read this project’s map (\(description))." }
}

public enum ArchitectureTier: String, Sendable { case structure, full }

/// EN2: an enumeration a version 2 document may extend: one of the values
/// this version knows (its static members), or one a newer schema added,
/// kept as written (`isKnown` false). Rules about specific values leave
/// unknown ones alone.
public protocol ArchitectureOpenValue: RawRepresentable, Hashable, Sendable where RawValue == String {
    init(unknown rawValue: String)
    static var knownValues: Set<String> { get }
}

extension ArchitectureOpenValue {
    public var isKnown: Bool { Self.knownValues.contains(rawValue) }
    /// A value as words (`awaits_health` is "awaits health"), for one the app
    /// has no name for.
    public var spokenName: String { rawValue.replacingOccurrences(of: "_", with: " ") }
}

public struct ArchitectureEntityKind: ArchitectureOpenValue {
    public let rawValue: String
    public init?(rawValue: String) {
        guard Self.knownValues.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    public init(unknown rawValue: String) { self.rawValue = rawValue }
    private init(known rawValue: String) { self.rawValue = rawValue }
    public static let repository = ArchitectureEntityKind(known: "repository")
    public static let application = ArchitectureEntityKind(known: "application")
    public static let library = ArchitectureEntityKind(known: "library")
    public static let component = ArchitectureEntityKind(known: "component")
    public static let interface = ArchitectureEntityKind(known: "interface")
    public static let setting = ArchitectureEntityKind(known: "setting")
    public static let datastore = ArchitectureEntityKind(known: "datastore")
    public static let channel = ArchitectureEntityKind(known: "channel")
    public static let ingress = ArchitectureEntityKind(known: "ingress")
    public static let sourceGroup = ArchitectureEntityKind(known: "source_group")
    public static let externalEndpoint = ArchitectureEntityKind(known: "external_endpoint")
    public static let buildStep = ArchitectureEntityKind(known: "build_step")
    public static let all: [ArchitectureEntityKind] = [.repository, .application, .library, .component, .interface, .setting, .datastore, .channel, .ingress, .sourceGroup, .externalEndpoint, .buildStep]
    public static let knownValues: Set<String> = Set(all.map(\.rawValue))
}

public struct ArchitectureFamily: ArchitectureOpenValue {
    public let rawValue: String
    public init?(rawValue: String) {
        guard Self.knownValues.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    public init(unknown rawValue: String) { self.rawValue = rawValue }
    private init(known rawValue: String) { self.rawValue = rawValue }
    public static let contains = ArchitectureFamily(known: "contains")
    public static let builds = ArchitectureFamily(known: "builds")
    public static let packages = ArchitectureFamily(known: "packages")
    public static let imports = ArchitectureFamily(known: "imports")
    public static let references = ArchitectureFamily(known: "references")
    public static let registers = ArchitectureFamily(known: "registers")
    public static let serves = ArchitectureFamily(known: "serves")
    public static let routes = ArchitectureFamily(known: "routes")
    public static let calls = ArchitectureFamily(known: "calls")
    public static let reads = ArchitectureFamily(known: "reads")
    public static let writes = ArchitectureFamily(known: "writes")
    public static let publishes = ArchitectureFamily(known: "publishes")
    public static let receives = ArchitectureFamily(known: "receives")
    public static let launches = ArchitectureFamily(known: "launches")
    public static let binds = ArchitectureFamily(known: "binds")
    public static let configuredEndpoint = ArchitectureFamily(known: "configured_endpoint")
    public static let startsAfter = ArchitectureFamily(known: "starts_after")
    public static let all: [ArchitectureFamily] = [.contains, .builds, .packages, .imports, .references, .registers, .serves, .routes, .calls, .reads, .writes, .publishes, .receives, .launches, .binds, .configuredEndpoint, .startsAfter]
    public static let knownValues: Set<String> = Set(all.map(\.rawValue))
}

public struct ArchitectureConditionKind: ArchitectureOpenValue {
    public let rawValue: String
    public init?(rawValue: String) {
        guard Self.knownValues.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    public init(unknown rawValue: String) { self.rawValue = rawValue }
    private init(known rawValue: String) { self.rawValue = rawValue }
    public static let expression = ArchitectureConditionKind(known: "expression")
    public static let environmentEquals = ArchitectureConditionKind(known: "environment_equals")
    public static let profileActive = ArchitectureConditionKind(known: "profile_active")
    public static let featureEnabled = ArchitectureConditionKind(known: "feature_enabled")
    public static let targetMatches = ArchitectureConditionKind(known: "target_matches")
    public static let buildScope = ArchitectureConditionKind(known: "build_scope")
    public static let all: [ArchitectureConditionKind] = [.expression, .environmentEquals, .profileActive, .featureEnabled, .targetMatches, .buildScope]
    public static let knownValues: Set<String> = Set(all.map(\.rawValue))
}

public struct ArchitectureContextKind: ArchitectureOpenValue {
    public let rawValue: String
    public init?(rawValue: String) {
        guard Self.knownValues.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    public init(unknown rawValue: String) { self.rawValue = rawValue }
    private init(known rawValue: String) { self.rawValue = rawValue }
    public static let compose = ArchitectureContextKind(known: "compose")
    public static let kubernetes = ArchitectureContextKind(known: "kubernetes")
    public static let kustomize = ArchitectureContextKind(known: "kustomize")
    public static let skaffold = ArchitectureContextKind(known: "skaffold")
    public static let cargo = ArchitectureContextKind(known: "cargo")
    public static let swiftpm = ArchitectureContextKind(known: "swiftpm")
    public static let xcode = ArchitectureContextKind(known: "xcode")
    public static let npm = ArchitectureContextKind(known: "npm")
    public static let python = ArchitectureContextKind(known: "python")
    public static let go = ArchitectureContextKind(known: "go")
    public static let dockerfile = ArchitectureContextKind(known: "dockerfile")
    public static let traefik = ArchitectureContextKind(known: "traefik")
    public static let cloudflare = ArchitectureContextKind(known: "cloudflare")
    public static let supabase = ArchitectureContextKind(known: "supabase")
    public static let all: [ArchitectureContextKind] = [.compose, .kubernetes, .kustomize, .skaffold, .cargo, .swiftpm, .xcode, .npm, .python, .go, .dockerfile, .traefik, .cloudflare, .supabase]
    public static let knownValues: Set<String> = Set(all.map(\.rawValue))
}

public struct ArchitectureCoverageStatus: ArchitectureOpenValue {
    public let rawValue: String
    public init?(rawValue: String) {
        guard Self.knownValues.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    public init(unknown rawValue: String) { self.rawValue = rawValue }
    private init(known rawValue: String) { self.rawValue = rawValue }
    public static let supported = ArchitectureCoverageStatus(known: "supported")
    public static let partial = ArchitectureCoverageStatus(known: "partial")
    public static let unsupported = ArchitectureCoverageStatus(known: "unsupported")
    public static let excluded = ArchitectureCoverageStatus(known: "excluded")
    public static let all: [ArchitectureCoverageStatus] = [.supported, .partial, .unsupported, .excluded]
    public static let knownValues: Set<String> = Set(all.map(\.rawValue))
}

public struct ArchitectureBasisKind: ArchitectureOpenValue {
    public let rawValue: String
    public init?(rawValue: String) {
        guard Self.knownValues.contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    public init(unknown rawValue: String) { self.rawValue = rawValue }
    private init(known rawValue: String) { self.rawValue = rawValue }
    public static let package = ArchitectureBasisKind(known: "package")
    public static let imageRepository = ArchitectureBasisKind(known: "image_repository")
    public static let all: [ArchitectureBasisKind] = [.package, .imageRepository]
    public static let knownValues: Set<String> = Set(all.map(\.rawValue))
}

public struct ArchitectureVersioned: Equatable, Sendable {
    public let id: String
    public let version: UInt64
}

public struct ArchitectureProofStep: Equatable, Sendable {
    public let evidenceID: String
    public let claim: String?
}

public struct ArchitectureTechnology: Equatable, Sendable {
    public let id: String
    public let label: String
    public let basisKind: ArchitectureBasisKind
    public let basisKey: String
}

public struct ArchitectureEntity: Equatable, Sendable {
    public let id: String
    public let kind: ArchitectureEntityKind
    public let name: String
    public let adapter: String
    /// Canonical unpadded base64url of raw path bytes; `""` is the repository root.
    public let ownedPaths: [String]
    public let proof: [ArchitectureProofStep]
    public let evidenceCount: UInt64
    public let contextID: String?
    public let detail: String?
    public let reference: String?
    public let technology: ArchitectureTechnology?
    public let unresolved: String?
    public let legacyAreaKey: String?
    /// Only on `source_group`, both or neither (SM19): the regular files under its
    /// owned paths, and those that are source code or declarations.
    public var fileCount: UInt64? = nil
    public var sourceFileCount: UInt64? = nil
}

public struct ArchitectureCondition: Equatable, Sendable {
    public let kind: ArchitectureConditionKind
    public let subject: String
    public let value: String?
    public let negated: Bool
}

public struct ArchitectureRelation: Equatable, Sendable {
    public let id: String
    public let family: ArchitectureFamily
    public let source: String
    public let target: String
    public let adapter: String
    public let proof: [ArchitectureProofStep]
    public let evidenceCount: UInt64
    public let contextID: String?
    public let label: String?
    public let `protocol`: String?
    public let conditions: [ArchitectureCondition]
}

public struct ArchitectureEvidence: Equatable, Sendable {
    public let id: String
    public let path: String
    public let digest: String
    public let start: UInt64
    public let end: UInt64
    public let lineStart: UInt64
    public let lineEnd: UInt64
}

public struct ArchitectureContext: Equatable, Sendable {
    public let id: String
    public let kind: ArchitectureContextKind
    public let name: String
    public let adapter: String
    public let inputs: [String]
    public let isDefault: Bool
    public let profiles: [String]
    public let parentID: String?
    public let instantiatedBy: String?
}

public struct ArchitectureNote: Equatable, Sendable {
    public let code: String
    public let message: String
    public let path: String?
    public let subjectID: String?
    public let evidenceIDs: [String]
}

public struct ArchitectureCoverage: Equatable, Sendable {
    public let id: String
    public let entityID: String
    public let adapter: String
    public let status: ArchitectureCoverageStatus
    public let declarations: UInt64
    public let relations: UInt64
    public let notes: [ArchitectureNote]
    public let omittedNotes: UInt64
}

public struct ArchitectureOccurrence: Equatable, Sendable {
    public let id: String
    public let entityID: String
    public let contextID: String
    public let parentEntityID: String?
}

public struct ArchitecturePublication: Equatable, Sendable {
    public static let schema = "atlas.architecture-publication"
    public static let schemaVersion: UInt64 = 1
    /// EN2: the newest version this reader accepts. A version 2 document may
    /// carry fields and enumeration values it doesn't know: they're kept (in
    /// `extended`, its tree) and counted in its hashes.
    public static let maxSchemaVersion: UInt64 = 2

    public let schema: String
    public let schemaVersion: UInt64
    public let projectID: String
    public let generation: UInt64
    public let tier: ArchitectureTier
    public let profile: ArchitectureVersioned
    public let inputFingerprint: String
    public let semanticRevision: String
    public let publicationID: String
    public let adapters: [ArchitectureVersioned]
    public let entities: [ArchitectureEntity]
    public let relations: [ArchitectureRelation]
    public let evidence: [ArchitectureEvidence]
    public let contexts: [ArchitectureContext]
    public let coverage: [ArchitectureCoverage]
    public let occurrences: [ArchitectureOccurrence]
    /// EN2: a version 2 document's own tree (fields and values this reader
    /// doesn't know included): its hashes and canonical bytes come from it.
    var extended: ArchitectureJSON? = nil

    /// Decodes and fully validates one whole publication document.
    public static func decode(_ data: Data) throws -> ArchitecturePublication {
        if data.count > ArchitectureLimits.bytes { throw ArchitectureError(.tooLarge, "publication is larger than 64 MiB") }
        let document = try ArchitectureJSON.parse(data)
        try ArchitectureDecoder.envelope(document)
        var publication = try ArchitectureDecoder.publication(document)
        // EN2: a version 2 document keeps its tree (its unknown fields).
        if publication.schemaVersion >= 2 { publication.extended = document }
        try ArchitectureValidator.validate(publication)
        return publication
    }

    /// Canonical bytes.
    public func canonicalJSON() -> Data { Data(ArchitectureCanonical.publication(self).bytes) }

    /// The owner of a file (raw path bytes): longest owned path, then declared kinds
    /// over `source_group` over `repository`, then the byte-smallest ID.
    public func owner(of file: [UInt8]) -> ArchitectureEntity? {
        func rank(_ kind: ArchitectureEntityKind) -> Int { kind == .repository ? 0 : kind == .sourceGroup ? 1 : 2 }
        var best: (length: Int, rank: Int, entity: ArchitectureEntity)?
        for entity in entities {
            for path in entity.ownedPaths {
                guard let raw = try? ArchitectureText.decodePath(path, allowRoot: true), ArchitectureText.owns(raw, file) else { continue }
                let candidate = (length: raw.count, rank: rank(entity.kind), entity: entity)
                if let current = best {
                    let better = (candidate.length, candidate.rank) > (current.length, current.rank)
                        || ((candidate.length, candidate.rank) == (current.length, current.rank)
                            && ArchitectureBytes.less(entity.id, current.entity.id))
                    if !better { continue }
                }
                best = candidate
            }
        }
        return best?.entity
    }
}

enum ArchitectureLimits {
    static let bytes = 64 * 1024 * 1024
    static let entities = 50_000
    static let relations = 100_000
    static let evidence = 100_000
    static let contexts = 1_000
    static let coverage = 10_000
    static let occurrences = 100_000
    static let ownedPaths = 256
    static let totalOwnedPaths = 100_000
    static let proof = 64
    static let conditions = 16
    static let notes = 64
    static let noteEvidence = 16
    static let adapters = 64
    static let inputs = 64
    static let profiles = 16
    static let recordBytes = 256 * 1024
}

// MARK: - Stages 3–4: envelope and typed walk

enum ArchitectureDecoder {
    static func envelope(_ document: ArchitectureJSON) throws {
        guard case .object(let map) = document else { throw ArchitectureError(.invalidValue, "publication is not an object") }
        switch map[Array("schema".utf8)] {
        case nil: throw ArchitectureError(.missingField, "missing schema")
        case .string(let schema)? where ArchitectureBytes.equal(schema, ArchitecturePublication.schema): break
        default: throw ArchitectureError(.unsupportedSchema, "unsupported schema")
        }
        switch map[Array("schema_version".utf8)] {
        case nil: throw ArchitectureError(.missingField, "missing schema_version")
        case .integer(let version)? where (ArchitecturePublication.schemaVersion...ArchitecturePublication.maxSchemaVersion).contains(version): break
        default: throw ArchitectureError(.unsupportedSchema, "unsupported schema_version")
        }
    }

    /// EN2: what the walk of a version 2 document keeps: its objects' unknown
    /// fields (in its tree) and its enumerations' unknown values, at most
    /// `maxUnknownValues` distinct ones.
    final class Openness: @unchecked Sendable {
        let open: Bool
        var unknown: Set<String> = []
        init(open: Bool) { self.open = open }
    }
    @TaskLocal static var openness = Openness(open: false)
    static let maxUnknownValues = 256

    /// A lowercase identifier, at most 64 bytes: how a newer schema's values
    /// and every version 2 key are spelled.
    static func unknownSpelling(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, bytes.count <= 64, (0x61...0x7A).contains(first) else { return false }
        return bytes.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == UInt8(ascii: "_") }
    }

    /// A value a newer schema added, counted against the document's limit.
    static func unknownValue(_ text: String) -> Bool {
        guard unknownSpelling(text) else { return false }
        let state = openness
        state.unknown.insert(text)
        return state.unknown.count <= maxUnknownValues
    }

    struct Object {
        let map: [[UInt8]: ArchitectureJSON]
        let at: String

        init(_ value: ArchitectureJSON, allowed: [String], at: String) throws {
            guard case .object(let map) = value else { throw ArchitectureError(.invalidValue, "\(at) is not an object") }
            let allowedKeys = Set(allowed.map { Array($0.utf8) })
            if !ArchitectureDecoder.openness.open, let unknown = map.keys.filter({ !allowedKeys.contains($0) }).min(by: ArchitectureBytes.less) {
                throw ArchitectureError(.unknownField, "\(at) has unknown field \(ArchitectureText.clip(String(decoding: unknown, as: UTF8.self)))")
            }
            self.map = map
            self.at = at
        }

        func path(_ key: String) -> String { "\(at).\(key)" }

        func optional(_ key: String) -> ArchitectureJSON? { map[Array(key.utf8)] }

        func required(_ key: String) throws -> ArchitectureJSON {
            guard let value = optional(key) else { throw ArchitectureError(.missingField, "missing \(path(key))") }
            return value
        }

        func string(_ key: String) throws -> String { try ArchitectureDecoder.string(required(key), path(key)) }

        func optionalString(_ key: String) throws -> String? {
            try optional(key).map { try ArchitectureDecoder.string($0, path(key)) }
        }

        func integer(_ key: String) throws -> UInt64 {
            guard case .integer(let value) = try required(key) else { throw ArchitectureError(.invalidValue, "\(path(key)) is not an integer") }
            return value
        }

        func optionalInteger(_ key: String) throws -> UInt64? { optional(key) == nil ? nil : try integer(key) }

        func boolean(_ key: String) throws -> Bool {
            guard case .bool(let value) = try required(key) else { throw ArchitectureError(.invalidValue, "\(path(key)) is not a boolean") }
            return value
        }

        func enumeration<E: RawRepresentable>(_ key: String) throws -> E where E.RawValue == String {
            let text = try string(key)
            // Raw values are ASCII, so `String` equality is byte equality here.
            guard text.utf8.allSatisfy({ $0 < 0x80 }), let value = E(rawValue: text) else {
                throw ArchitectureError(.invalidValue, "\(path(key)) has unknown value \(ArchitectureText.clip(text))")
            }
            return value
        }

        /// EN2: an open enumeration: a known value, or (version 2) one spelled
        /// like a value.
        func openEnumeration<E: ArchitectureOpenValue>(_ key: String) throws -> E {
            let text = try string(key)
            if text.utf8.allSatisfy({ $0 < 0x80 }), let value = E(rawValue: text) { return value }
            if ArchitectureDecoder.openness.open, ArchitectureDecoder.unknownValue(text) { return E(unknown: text) }
            throw ArchitectureError(.invalidValue, "\(path(key)) has unknown value \(ArchitectureText.clip(text))")
        }

        func array<T>(_ key: String, limit: Int, _ element: (ArchitectureJSON, String) throws -> T) throws -> [T] {
            let at = path(key)
            guard case .array(let items) = try required(key) else { throw ArchitectureError(.invalidValue, "\(at) is not an array") }
            var out: [T] = []
            for (index, item) in items.enumerated() {
                if index == limit { throw ArchitectureError(.tooMany, "\(at) has more than \(limit) elements") }
                out.append(try element(item, "\(at)[\(index)]"))
            }
            return out
        }

        func strings(_ key: String, limit: Int) throws -> [String] {
            try array(key, limit: limit) { try ArchitectureDecoder.string($0, $1) }
        }
    }

    static func string(_ value: ArchitectureJSON, _ at: String) throws -> String {
        guard case .string(let text) = value else { throw ArchitectureError(.invalidValue, "\(at) is not a string") }
        return text
    }

    static func publication(_ document: ArchitectureJSON) throws -> ArchitecturePublication {
        var version = ArchitecturePublication.schemaVersion
        if case .object(let map) = document, case .integer(let v)? = map[Array("schema_version".utf8)] { version = v }
        if version >= 2 { try extendedChecks(document) }
        return try $openness.withValue(Openness(open: version >= 2)) { try walk(document) }
    }

    /// EN2 review: what a version 2 tree must be before the walk (Rust's
    /// `extended_checks`, in its order): every object key a lowercase
    /// identifier (so keys Swift would merge as Unicode-equivalent can't
    /// occur), then each record, unknown fields included, at most 256 KiB.
    static func extendedChecks(_ document: ArchitectureJSON) throws {
        func identifier(_ key: [UInt8]) -> Bool {
            guard let first = key.first, key.count <= 64, (0x61...0x7A).contains(first) else { return false }
            return key.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == UInt8(ascii: "_") }
        }
        func keys(_ value: ArchitectureJSON) throws {
            switch value {
            case .object(let map):
                for (key, child) in map {
                    if !identifier(key) {
                        throw ArchitectureError(.unknownField, "publication has field \(ArchitectureText.clip(String(decoding: key, as: UTF8.self))) that isn't a lowercase identifier")
                    }
                    try keys(child)
                }
            case .array(let items): for item in items { try keys(item) }
            default: break
            }
        }
        try keys(document)
        guard case .object(let map) = document else { return }
        for name in ArchitecturePublication.collections {
            guard case .array(let items)? = map[Array(name.utf8)] else { continue }
            for (index, item) in items.enumerated() where ArchitectureCanonical.raw(item).bytes.count > ArchitectureLimits.recordBytes {
                throw ArchitectureError(.tooLarge, "\(name)[\(index)] is larger than 256 KiB")
            }
        }
        // EN2's second review: the header the runtime serves, bounded like a record.
        let collections = Set(ArchitecturePublication.collections.map { Array($0.utf8) })
        let header = map.filter { !collections.contains($0.key) }
        if ArchitectureCanonical.raw(.object(header)).bytes.count > ArchitectureLimits.recordBytes {
            throw ArchitectureError(.tooLarge, "the publication without its records is larger than 256 KiB")
        }
    }

    private static func walk(_ document: ArchitectureJSON) throws -> ArchitecturePublication {
        let o = try Object(document, allowed: [
            "schema", "schema_version", "project_id", "generation", "tier", "profile", "input_fingerprint", "semantic_revision",
            "publication_id", "adapters", "entities", "relations", "evidence", "contexts", "coverage", "occurrences",
        ], at: "publication")
        let publication = ArchitecturePublication(
            schema: try o.string("schema"),
            schemaVersion: try o.integer("schema_version"),
            projectID: try o.string("project_id"),
            generation: try o.integer("generation"),
            tier: try o.enumeration("tier"),
            profile: try versioned(o.required("profile"), o.path("profile")),
            inputFingerprint: try o.string("input_fingerprint"),
            semanticRevision: try o.string("semantic_revision"),
            publicationID: try o.string("publication_id"),
            adapters: try o.array("adapters", limit: ArchitectureLimits.adapters, versioned),
            entities: try o.array("entities", limit: ArchitectureLimits.entities, entity),
            relations: try o.array("relations", limit: ArchitectureLimits.relations, relation),
            evidence: try o.array("evidence", limit: ArchitectureLimits.evidence, evidence),
            contexts: try o.array("contexts", limit: ArchitectureLimits.contexts, context),
            coverage: try o.array("coverage", limit: ArchitectureLimits.coverage, coverage),
            occurrences: try o.array("occurrences", limit: ArchitectureLimits.occurrences, occurrence))
        if publication.entities.reduce(0, { $0 + $1.ownedPaths.count }) > ArchitectureLimits.totalOwnedPaths {
            throw ArchitectureError(.tooMany, "more than \(ArchitectureLimits.totalOwnedPaths) owned paths")
        }
        return publication
    }

    static func versioned(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureVersioned {
        let o = try Object(value, allowed: ["id", "version"], at: at)
        return ArchitectureVersioned(id: try o.string("id"), version: try o.integer("version"))
    }

    static func proofStep(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureProofStep {
        let o = try Object(value, allowed: ["evidence_id", "claim"], at: at)
        return ArchitectureProofStep(evidenceID: try o.string("evidence_id"), claim: try o.optionalString("claim"))
    }

    static func entity(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureEntity {
        let o = try Object(value, allowed: [
            "id", "kind", "name", "adapter", "owned_paths", "proof", "evidence_count", "context_id", "detail", "reference",
            "technology", "unresolved", "legacy_area_key", "file_count", "source_file_count",
        ], at: at)
        return ArchitectureEntity(
            id: try o.string("id"),
            kind: try o.openEnumeration("kind"),
            name: try o.string("name"),
            adapter: try o.string("adapter"),
            ownedPaths: try o.strings("owned_paths", limit: ArchitectureLimits.ownedPaths),
            proof: try o.array("proof", limit: ArchitectureLimits.proof, proofStep),
            evidenceCount: try o.integer("evidence_count"),
            contextID: try o.optionalString("context_id"),
            detail: try o.optionalString("detail"),
            reference: try o.optionalString("reference"),
            technology: try o.optional("technology").map { try technology($0, o.path("technology")) },
            unresolved: try o.optionalString("unresolved"),
            legacyAreaKey: try o.optionalString("legacy_area_key"),
            fileCount: try o.optionalInteger("file_count"),
            sourceFileCount: try o.optionalInteger("source_file_count"))
    }

    static func technology(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureTechnology {
        let o = try Object(value, allowed: ["id", "label", "basis"], at: at)
        let id = try o.string("id")
        let label = try o.string("label")
        let basis = try Object(o.required("basis"), allowed: ["kind", "key"], at: o.path("basis"))
        return ArchitectureTechnology(id: id, label: label, basisKind: try basis.openEnumeration("kind"), basisKey: try basis.string("key"))
    }

    static func condition(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureCondition {
        let o = try Object(value, allowed: ["kind", "subject", "value", "negated"], at: at)
        return ArchitectureCondition(
            kind: try o.openEnumeration("kind"), subject: try o.string("subject"), value: try o.optionalString("value"),
            negated: try o.boolean("negated"))
    }

    static func relation(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureRelation {
        let o = try Object(value, allowed: [
            "id", "family", "source", "target", "adapter", "proof", "evidence_count", "context_id", "label", "protocol", "conditions",
        ], at: at)
        return ArchitectureRelation(
            id: try o.string("id"),
            family: try o.openEnumeration("family"),
            source: try o.string("source"),
            target: try o.string("target"),
            adapter: try o.string("adapter"),
            proof: try o.array("proof", limit: ArchitectureLimits.proof, proofStep),
            evidenceCount: try o.integer("evidence_count"),
            contextID: try o.optionalString("context_id"),
            label: try o.optionalString("label"),
            protocol: try o.optionalString("protocol"),
            conditions: try o.array("conditions", limit: ArchitectureLimits.conditions, condition))
    }

    static func evidence(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureEvidence {
        let o = try Object(value, allowed: ["id", "path", "digest", "start", "end", "line_start", "line_end"], at: at)
        return ArchitectureEvidence(
            id: try o.string("id"), path: try o.string("path"), digest: try o.string("digest"), start: try o.integer("start"),
            end: try o.integer("end"), lineStart: try o.integer("line_start"), lineEnd: try o.integer("line_end"))
    }

    static func context(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureContext {
        let o = try Object(value, allowed: [
            "id", "kind", "name", "adapter", "inputs", "is_default", "profiles", "parent_id", "instantiated_by",
        ], at: at)
        return ArchitectureContext(
            id: try o.string("id"),
            kind: try o.openEnumeration("kind"),
            name: try o.string("name"),
            adapter: try o.string("adapter"),
            inputs: try o.strings("inputs", limit: ArchitectureLimits.inputs),
            isDefault: try o.boolean("is_default"),
            profiles: try o.strings("profiles", limit: ArchitectureLimits.profiles),
            parentID: try o.optionalString("parent_id"),
            instantiatedBy: try o.optionalString("instantiated_by"))
    }

    static func note(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureNote {
        let o = try Object(value, allowed: ["code", "message", "path", "subject_id", "evidence_ids"], at: at)
        return ArchitectureNote(
            code: try o.string("code"), message: try o.string("message"), path: try o.optionalString("path"),
            subjectID: try o.optionalString("subject_id"), evidenceIDs: try o.strings("evidence_ids", limit: ArchitectureLimits.noteEvidence))
    }

    static func coverage(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureCoverage {
        let o = try Object(value, allowed: [
            "id", "entity_id", "adapter", "status", "declarations", "relations", "notes", "omitted_notes",
        ], at: at)
        return ArchitectureCoverage(
            id: try o.string("id"),
            entityID: try o.string("entity_id"),
            adapter: try o.string("adapter"),
            status: try o.openEnumeration("status"),
            declarations: try o.integer("declarations"),
            relations: try o.integer("relations"),
            notes: try o.array("notes", limit: ArchitectureLimits.notes, note),
            omittedNotes: try o.integer("omitted_notes"))
    }

    static func occurrence(_ value: ArchitectureJSON, _ at: String) throws -> ArchitectureOccurrence {
        let o = try Object(value, allowed: ["id", "entity_id", "context_id", "parent_entity_id"], at: at)
        return ArchitectureOccurrence(
            id: try o.string("id"), entityID: try o.string("entity_id"), contextID: try o.string("context_id"),
            parentEntityID: try o.optionalString("parent_entity_id"))
    }
}

// MARK: - Field grammar helpers

enum ArchitectureText {
    static let reservedAdapters = ["relation", "evidence", "coverage", "occurrence"]
    static let redacted = Array("<redacted>".utf8)

    static func clip(_ value: String) -> String {
        guard value.utf8.count > 64 else { return value }
        var out = ""
        for character in value {
            if out.utf8.count + String(character).utf8.count > 64 { break }
            out.append(character)
        }
        return out + "…"
    }

    static func isForbidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069: return true
        default: return false
        }
    }

    static func checkText(_ value: String, min: Int, max: Int, _ field: String) throws {
        let bytes = Array(value.utf8)
        if bytes.count < min || bytes.count > max { throw ArchitectureError(.invalidText, "\(field) must be \(min)-\(max) bytes") }
        if value.unicodeScalars.contains(where: isForbidden) { throw ArchitectureError(.invalidText, "\(field) contains a forbidden character") }
        if bytes.first == 0x20 || bytes.last == 0x20 { throw ArchitectureError(.invalidText, "\(field) starts or ends with a space") }
        try checkRedaction(bytes, field)
    }

    static func grammar(_ value: String, max: Int, first: (UInt8) -> Bool, rest: (UInt8) -> Bool) -> Bool {
        let bytes = Array(value.utf8)
        return !bytes.isEmpty && bytes.count <= max && first(bytes[0]) && bytes.dropFirst().allSatisfy(rest)
    }

    static func lower(_ b: UInt8) -> Bool { (0x61...0x7A).contains(b) }
    static func digit(_ b: UInt8) -> Bool { (0x30...0x39).contains(b) }
    static func alpha(_ b: UInt8) -> Bool { lower(b) || (0x41...0x5A).contains(b) }
    static func alnum(_ b: UInt8) -> Bool { alpha(b) || digit(b) }
    static func among(_ b: UInt8, _ set: String) -> Bool { set.utf8.contains(b) }

    static func isAdapterID(_ value: String) -> Bool {
        grammar(value, max: 32, first: lower) { lower($0) || digit($0) || $0 == UInt8(ascii: "_") }
    }

    static func isNoteCode(_ value: String) -> Bool {
        grammar(value, max: 64, first: lower) { lower($0) || digit($0) || $0 == UInt8(ascii: "_") }
    }

    static func isProfileName(_ value: String) -> Bool {
        grammar(value, max: 64, first: alnum) { alnum($0) || among($0, "_.-") }
    }

    static func isEnvironmentName(_ value: String) -> Bool {
        grammar(value, max: 128, first: { alpha($0) || $0 == UInt8(ascii: "_") }) { alnum($0) || $0 == UInt8(ascii: "_") }
    }

    static func isTechnologyID(_ value: String) -> Bool {
        grammar(value, max: 64, first: { lower($0) || digit($0) }) { lower($0) || digit($0) || among($0, "_.-") }
    }

    static func isProtocol(_ value: String) -> Bool {
        grammar(value, max: 32, first: lower) { lower($0) || digit($0) || among($0, "+.-") }
    }

    static func isLegacyAreaKey(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        for prefix in ["dir:", "module-family:"] where bytes.starts(with: Array(prefix.utf8)) {
            let suffix = String(decoding: bytes.dropFirst(prefix.utf8.count), as: UTF8.self)
            let part: (UInt8) -> Bool = { alnum($0) || among($0, "_-") }
            return grammar(suffix, max: 4_000, first: part, rest: part)
        }
        return false
    }

    static func isHex64(_ value: some Collection<UInt8>) -> Bool {
        value.count == 64 && value.allSatisfy { digit($0) || (0x61...0x66).contains($0) }
    }

    static func isDigest(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.starts(with: Array("sha256:".utf8)) && isHex64(bytes.dropFirst(7))
    }

    static func isUUID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == 36 && bytes.enumerated().allSatisfy { index, byte in
            [8, 13, 18, 23].contains(index) ? byte == UInt8(ascii: "-") : digit(byte) || (0x61...0x66).contains(byte)
        }
    }

    static func checkRecordID(_ id: String, adapter: String?, _ field: String) throws {
        let bytes = Array(id.utf8)
        var valid = false
        if bytes.count <= 4_096, let colon = bytes.firstIndex(of: UInt8(ascii: ":")) {
            let prefix = String(decoding: bytes[..<colon], as: UTF8.self)
            let local = bytes[(colon + 1)...]
            valid = isAdapterID(prefix) && !reservedAdapters.contains(prefix) && !local.isEmpty
                && local.allSatisfy { alnum($0) || among($0, "_.:-") }
                && (adapter.map { ArchitectureBytes.equal($0, prefix) } ?? true)
        }
        if !valid { throw ArchitectureError(.invalidIdentifier, "\(field) \(clip(id)) is not an adapter key") }
    }

    static func checkDerivedID(_ id: String, kind: String, _ field: String) throws {
        let bytes = Array(id.utf8)
        let prefix = Array((kind + ":").utf8)
        guard bytes.starts(with: prefix), isHex64(bytes.dropFirst(prefix.count)) else {
            throw ArchitectureError(.invalidIdentifier, "\(field) \(clip(id)) is not a \(kind) identifier")
        }
    }

    static func decodePath(_ encoded: String, allowRoot: Bool) throws -> [UInt8] {
        if encoded.isEmpty {
            if allowRoot { return [] }
            throw ArchitectureError(.invalidPath, "the repository root is not allowed here")
        }
        let invalid = ArchitectureError(.invalidPath, "path \(clip(encoded)) is not a canonical repository path")
        guard let raw = ArchitectureBytes.decodeBase64URL(encoded), !raw.isEmpty, raw.count <= 4_096, !raw.contains(0),
              raw.first != UInt8(ascii: "/") else { throw invalid }
        let parts = raw.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        let git = Array(".git".utf8)
        for part in parts {
            let lowered = part.map { (0x41...0x5A).contains($0) ? $0 + 32 : $0 }
            if part.isEmpty || Array(part) == [0x2E] || Array(part) == [0x2E, 0x2E] || lowered == git { throw invalid }
        }
        return raw
    }

    static func owns(_ owned: [UInt8], _ file: [UInt8]) -> Bool {
        owned.isEmpty || file == owned || (file.count > owned.count && file.starts(with: owned) && file[owned.count] == UInt8(ascii: "/"))
    }

    // Redaction scanners; byte-for-byte ports of Runtime/src/architecture/text.rs.

    static let credentialKeys = ["password", "passwd", "secret", "token", "api_key", "apikey", "private_key", "credential"]
    static let sensitiveParameters: Set<String> = [
        "password", "passwd", "pwd", "secret", "token", "key", "apikey", "api_key", "access_token", "client_secret", "sig",
        "signature", "x-amz-signature", "x-amz-credential", "x-amz-security-token",
    ]

    static func asciiLowered(_ bytes: some Sequence<UInt8>) -> [UInt8] { bytes.map { (0x41...0x5A).contains($0) ? $0 + 32 : $0 } }

    static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard needle.count <= haystack.count else { return false }
        return (0...(haystack.count - needle.count)).contains { Array(haystack[$0..<$0 + needle.count]) == needle }
    }

    static func isSensitiveKey(_ key: some Sequence<UInt8>) -> Bool {
        let lowered = asciiLowered(key)
        return credentialKeys.contains { contains(lowered, Array($0.utf8)) }
    }

    static func percentDecode(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let bytes = Array(bytes)
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%"), i + 2 < bytes.count,
               let high = ArchitectureJSON.hexValue(bytes[i + 1]), let low = ArchitectureJSON.hexValue(bytes[i + 2]) {
                out.append(UInt8(high * 16 + low))
                i += 3
                continue
            }
            out.append(bytes[i])
            i += 1
        }
        return out
    }

    static func isSensitiveParameter(_ name: ArraySlice<UInt8>) -> Bool {
        let decoded = asciiLowered(percentDecode(name))
        // Rust requires the decoded name to be valid UTF-8 before comparing.
        guard String(decoding: decoded, as: UTF8.self).utf8.elementsEqual(decoded) else { return false }
        let name = String(decoding: decoded, as: UTF8.self)
        return sensitiveParameters.contains(name) || ["_token", "_secret", "_key", "password"].contains { decoded.reversed().starts(with: $0.utf8.reversed()) }
    }

    static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }

    /// Index after the closing brace of the `${…}` span at `at`, or `nil` when unclosed.
    static func interpolationEnd(_ bytes: ArraySlice<UInt8>, _ at: Int) -> Int? {
        var depth = 1
        var i = at + 2
        while i < bytes.endIndex {
            if bytes[i] == UInt8(ascii: "{") {
                depth += 1
            } else if bytes[i] == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { return i + 1 }
            }
            i += 1
        }
        return nil
    }

    static func skipInterpolation(_ bytes: [UInt8], _ at: Int) -> Int {
        interpolationEnd(bytes[...], at) ?? bytes.count
    }

    static func hasUserinfo(_ bytes: [UInt8]) -> Bool {
        var search = 0
        let marker = Array("://".utf8)
        while search + 3 <= bytes.count {
            guard let found = (search...(bytes.count - 3)).first(where: { Array(bytes[$0..<$0 + 3]) == marker }) else { return false }
            var i = found + 3
            while i < bytes.count {
                let b = bytes[i]
                if b == UInt8(ascii: "$"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "{") {
                    i = skipInterpolation(bytes, i)
                } else if b == UInt8(ascii: "/") || b == UInt8(ascii: "?") || b == UInt8(ascii: "#") || isSpace(b) {
                    break
                } else if b == UInt8(ascii: "@") {
                    return true
                } else {
                    i += 1
                }
            }
            search = i
            if search >= bytes.count { break }
        }
        return false
    }

    static func hasSensitiveParameter(_ bytes: [UInt8]) -> Bool {
        let delimiters: Set<UInt8> = [UInt8(ascii: "?"), UInt8(ascii: "&"), UInt8(ascii: "#"), UInt8(ascii: ";")]
        for (i, b) in bytes.enumerated() where delimiters.contains(b) {
            let nameStart = i + 1
            var j = nameStart
            while j < bytes.count, bytes[j] != UInt8(ascii: "="), !delimiters.contains(bytes[j]), !isSpace(bytes[j]) { j += 1 }
            guard j < bytes.count, bytes[j] == UInt8(ascii: "="), j > nameStart, isSensitiveParameter(bytes[nameStart..<j]) else { continue }
            var k = j + 1
            while k < bytes.count, bytes[k] != UInt8(ascii: "&"), bytes[k] != UInt8(ascii: "#"), bytes[k] != UInt8(ascii: ";"), !isSpace(bytes[k]) {
                k += 1
            }
            if k > j + 1 { return true }
        }
        return false
    }

    static func isKeyByte(_ b: UInt8) -> Bool { alnum(b) || among(b, "_-.") }

    static func hasCredentialField(_ bytes: [UInt8]) -> Bool {
        let quotes: Set<UInt8> = [UInt8(ascii: "\""), UInt8(ascii: "'")]
        var i = 0
        while i < bytes.count {
            guard isKeyByte(bytes[i]) else {
                i += 1
                continue
            }
            let keyStart = i
            while i < bytes.count, isKeyByte(bytes[i]) { i += 1 }
            guard isSensitiveKey(bytes[keyStart..<i]) else { continue }
            var j = i
            if j < bytes.count, quotes.contains(bytes[j]) { j += 1 }
            while j < bytes.count, bytes[j] == 0x20 { j += 1 }
            guard j < bytes.count, bytes[j] == UInt8(ascii: "=") || bytes[j] == UInt8(ascii: ":") else { continue }
            j += 1
            while j < bytes.count, bytes[j] == 0x20 { j += 1 }
            let valueStart: Int, valueEnd: Int, resume: Int
            if j < bytes.count, quotes.contains(bytes[j]) {
                let quote = bytes[j]
                valueStart = j + 1
                valueEnd = bytes[valueStart...].firstIndex(of: quote) ?? bytes.count
                resume = min(valueEnd + 1, bytes.count)
            } else {
                var k = j
                while k < bytes.count {
                    if bytes[k] == UInt8(ascii: "$"), k + 1 < bytes.count, bytes[k + 1] == UInt8(ascii: "{") {
                        k = skipInterpolation(bytes, k)
                    } else if isSpace(bytes[k]) || bytes[k] == UInt8(ascii: ",") || bytes[k] == UInt8(ascii: ";") || bytes[k] == UInt8(ascii: "&") {
                        break
                    } else {
                        k += 1
                    }
                }
                valueStart = j
                valueEnd = k
                resume = k
            }
            if isCredentialValue(Array(bytes[valueStart..<valueEnd])) { return true }
            i = max(resume, i)
        }
        return false
    }

    /// Mirrors Rust `credential_literal`: safe values are empty, exactly `<redacted>`,
    /// or one closed `${NAME}`, `${NAME:?message}` or `${NAME?message}`; a default or
    /// alternate literal is checked in turn; any other `${…}` form is a credential.
    static func isCredentialValue(_ value: [UInt8]) -> Bool {
        if value.isEmpty || value == redacted { return false }
        guard value.starts(with: Array("${".utf8)), interpolationEnd(value[...], 0) == value.count else { return true }
        let innerEnd = value.count - 1
        var i = 2
        while i < innerEnd, alnum(value[i]) || value[i] == UInt8(ascii: "_") { i += 1 }
        if i == 2 { return true }
        let rest = Array(value[i..<innerEnd])
        if rest.isEmpty || rest.starts(with: Array(":?".utf8)) || rest.starts(with: Array("?".utf8)) { return false }
        guard let op = [":-", ":=", ":+", "-", "=", "+"].first(where: { rest.starts(with: Array($0.utf8)) }) else { return true }
        return isCredentialValue(Array(value[(i + op.utf8.count)..<innerEnd]))
    }

    static func checkRedaction(_ bytes: [UInt8], _ field: String) throws {
        if hasUserinfo(bytes) || hasSensitiveParameter(bytes) || hasCredentialField(bytes) {
            throw ArchitectureError(.unredactedCredential, "\(field) contains an unredacted credential")
        }
    }
}
