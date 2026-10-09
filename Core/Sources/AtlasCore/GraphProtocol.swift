import Foundation

public enum GraphCoverage: String, Decodable, Sendable {
    case inventoryOnly = "inventory_only"
    case partial
    case completeForSupportedScope = "complete_for_supported_scope"
}
public enum GraphAreaKind: String, Decodable, Sendable { case directory, logical }
public enum GraphFileKind: String, Decodable, Sendable { case regular, symlink, submodule }
private func isCanonicalUserAreaID(_ id: String) -> Bool {
    let parts = id.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "logical", !parts[1].isEmpty,
          let uuid = UUID(uuidString: String(parts[2])) else { return false }
    return uuid.uuidString.lowercased() == parts[2]
}

public struct GraphDiagnostic: Decodable, Sendable, Equatable {
    public let code: String
    public let count: Int
    public let message: String
}
public struct GraphScopeIssue: Codable, Sendable, Equatable {
    public let code: String
    public let count: Int
    public let category: String
    public let message: String
}
public struct GraphLanguageCoverage: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let status: String
    public let supportedScope: String
    public let fileCount: Int
    public let nonregularCount: Int
    public let verifiedReferenceCount: Int
    public let diagnostics: [GraphScopeIssue]
    public var statusLabel: String { status == "partial" ? "Static subset" : status == "inventory_only" ? "Inventory only" : "Unknown coverage" }
    public var isLanguage: Bool { !["configuration", "documentation", "other"].contains(id) }
    enum CodingKeys: String, CodingKey {
        case id, name, status, diagnostics
        case supportedScope = "supported_scope", fileCount = "file_count", nonregularCount = "nonregular_count", verifiedReferenceCount = "verified_reference_count"
    }
}
public struct GraphObservedScope: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let path: String
    public let configurationFileIDs: [String]
    public let configurationSamplesTruncated: Bool
    public let languages: [GraphLanguageCoverage]
    enum CodingKeys: String, CodingKey {
        case id, path, languages
        case configurationFileIDs = "configuration_file_ids", configurationSamplesTruncated = "configuration_samples_truncated"
    }
}
public struct GraphScopeCoverage: Codable, Sendable, Equatable {
    public let version: Int
    public let settings: String?
    public let revision: String
    public let fileCount: Int
    public let omittedFileCount: Int
    public let truncated: Bool
    public let diagnosticAttributionIncomplete: Bool
    public let scopes: [GraphObservedScope]
    public var summaryLabel: String {
        if truncated { return "Coverage details limited" }
        let languages = Set(scopes.flatMap(\.languages).filter(\.isLanguage).map(\.id))
        let inventory = Set(scopes.flatMap(\.languages).filter { $0.isLanguage && $0.status == "inventory_only" }.map(\.id))
        if languages.isEmpty { return "File inventory" }
        return "\(languages.count) \(languages.count == 1 ? "language" : "languages")\(inventory.isEmpty ? " · static subsets" : " · \(inventory.count) inventory only")"
    }
    enum CodingKeys: String, CodingKey {
        case version, settings, revision, truncated, scopes
        case fileCount = "file_count", omittedFileCount = "omitted_file_count", diagnosticAttributionIncomplete = "diagnostic_attribution_incomplete"
    }
    func validates(projectID: String, revision: String, fileCount: Int) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard version == 1, self.revision == revision, self.fileCount == fileCount,
              fileCount >= 0, fileCount <= 50_000, omittedFileCount >= 0, omittedFileCount <= fileCount,
              scopes.count <= 256, Set(scopes.map(\.id)).count == scopes.count,
              !(!truncated && omittedFileCount > 0),
              let encoded = try? encoder.encode(self), encoded.count <= 65_536 else { return false }
        var counted = omittedFileCount
        for scope in scopes {
            guard scope.id.hasPrefix("coverage-scope:\(projectID):"), scope.path.utf8.count <= 65_536,
                  scope.configurationFileIDs.count <= 32,
                  Set(scope.configurationFileIDs).count == scope.configurationFileIDs.count,
                  scope.configurationFileIDs.allSatisfy({ $0.hasPrefix("file:\(projectID):") }),
                  scope.languages.count <= 32, !scope.languages.isEmpty,
                  Set(scope.languages.map(\.id)).count == scope.languages.count else { return false }
            for language in scope.languages {
                guard language.fileCount > 0, language.fileCount <= fileCount,
                      !language.id.isEmpty, !language.name.isEmpty,
                      ["partial", "inventory_only"].contains(language.status),
                      language.nonregularCount >= 0, language.nonregularCount <= language.fileCount,
                      language.verifiedReferenceCount >= 0, language.verifiedReferenceCount <= 150_000,
                      language.diagnostics.count <= 32,
                      Set(language.diagnostics.map(\.code)).count == language.diagnostics.count,
                      language.diagnostics.allSatisfy({ $0.count > 0 && !$0.code.isEmpty && ["limit", "unavailable", "unresolved", "unsupported"].contains($0.category) }) else { return false }
                guard counted <= fileCount - language.fileCount else { return false }
                counted += language.fileCount
            }
        }
        return counted == fileCount
    }
}
public enum GraphDeclaredRole: String, Codable, CaseIterable, Sendable {
    case application, service, module, storage
    case externalDependency = "external_dependency"
    public var label: String {
        switch self {
        case .application: "Application"
        case .service: "Service"
        case .module: "Module"
        case .storage: "Storage"
        case .externalDependency: "External dependency"
        }
    }
}
public struct GraphRoleDeclaration: Decodable, Sendable, Equatable {
    public let role: GraphDeclaredRole
    public let provenance: String
    public var provenanceLabel: String { "Declared by you" }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(GraphDeclaredRole.self, forKey: .role)
        provenance = try container.decode(String.self, forKey: .provenance)
        guard provenance == "user" else {
            throw DecodingError.dataCorruptedError(forKey: .provenance, in: container, debugDescription: "Unsupported role provenance")
        }
    }
    enum CodingKeys: String, CodingKey { case role, provenance }
}
public struct GraphArea: Decodable, Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let kind: GraphAreaKind
    public let fileCount: Int
    public let parentPath: String?
    public let origin: String?
    public let declaredRole: GraphRoleDeclaration?
    public var groupingLabel: String {
        switch (kind, origin) {
        case (.logical, "user"): "Named area"
        case (.logical, "python_module_family"): "Python module family"
        case (.directory, "python_package"): "Python package folder"
        case (.directory, "directory_fallback"): "Directory"
        default: "Source group"
        }
    }
    public var groupingDescription: String? {
        switch (kind, origin) {
        case (.logical, "user"): "Named area created by you; files follow explicit assignments."
        case (.logical, "python_module_family"): "Python modules grouped by their shared filename prefix."
        case (.directory, "python_package"): "Python package folder identified by __init__.py."
        case (.directory, "supabase_layout"): "Conventional Supabase source folder."
        case (.directory, "source_layout"): "Source folder grouped from inventoried paths and source-layout conventions."
        case (.directory, "directory_fallback"): "Files grouped by their directory in the source inventory."
        default: "Grouping basis unavailable."
        }
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(GraphAreaKind.self, forKey: .kind)
        fileCount = try c.decode(Int.self, forKey: .fileCount)
        parentPath = try c.decodeIfPresent(String.self, forKey: .parentPath)
        origin = try c.decodeIfPresent(String.self, forKey: .origin)
        declaredRole = try c.decodeIfPresent(GraphRoleDeclaration.self, forKey: .declaredRole)
        if declaredRole != nil && (kind != .logical || origin != "user" || !isCanonicalUserAreaID(id)) {
            throw DecodingError.dataCorruptedError(forKey: .declaredRole, in: c, debugDescription: "Role is not attached to a user-created area")
        }
    }
    enum CodingKeys: String, CodingKey { case id, name, kind, origin; case fileCount = "file_count", parentPath = "parent_path", declaredRole = "declared_role" }
}
public struct GraphFile: Decodable, Identifiable, Sendable, Equatable {
    /// Opaque, project-namespaced identity preserving original relative path bytes.
    public let id: String
    /// Display text only. Return `id` unchanged rather than reopening this lossy path.
    public let path: String
    public let kind: GraphFileKind
}
public struct GraphSourceLocation: Decodable, Sendable, Equatable {
    public let line: Int
    public let column: Int
}
public struct GraphEvidence: Decodable, Identifiable, Sendable, Equatable {
    public let id: String
    public let sourceFileID: String
    public let sourceLocation: GraphSourceLocation?
    public let importSpecifier: String
    public let targetFileID: String
    public let resolverKind: String
    public let targetLocation: GraphSourceLocation?
    public let moduleEvidenceFileID: String?
    public let targetModule: String?
    public let symbolUSR: String?
    public let configurationFileIDs: [String]?
    public let specifierSuffix: String?
    enum CodingKeys: String, CodingKey {
        case id
        case sourceFileID = "source_file_id", sourceLocation = "source_location"
        case importSpecifier = "import_specifier", targetFileID = "target_file_id", resolverKind = "resolver_kind"
        case targetLocation = "target_location", moduleEvidenceFileID = "module_evidence_file_id", targetModule = "target_module", symbolUSR = "symbol_usr"
        case configurationFileIDs = "configuration_file_ids", specifierSuffix = "specifier_suffix"
    }
}
public struct GraphEdge: Decodable, Identifiable, Sendable, Equatable {
    public let id: String
    public let sourceAreaID: String
    public let targetAreaID: String
    public let kind: String
    public let evidenceCount: Int
    public let evidenceSample: [GraphEvidence]
    enum CodingKeys: String, CodingKey {
        case id, kind
        case sourceAreaID = "source_area_id", targetAreaID = "target_area_id"
        case evidenceCount = "evidence_count", evidenceSample = "evidence_sample"
    }
}

public struct GraphIndexState: Decodable, Sendable {
    public let state: String
    public let error: String?
    public let cacheError: String?
    public let watching: Bool
    public let recoveredFromDisk: Bool
    enum CodingKeys: String, CodingKey {
        case state, error, watching
        case cacheError = "cache_error", recoveredFromDisk = "recovered_from_disk"
    }
}

public struct ProjectGraphSnapshot: Decodable, Sendable {
    public let schemaVersion: Int
    public let projectID: String
    public let revision: String
    public let observedAt: Int64
    public let headCommit: String
    public let coverage: GraphCoverage
    public let supportedScope: String
    public let diagnostics: [GraphDiagnostic]
    public let fileCount: Int
    public let areas: [GraphArea]
    public let edges: [GraphEdge]
    public let generation: String?
    public let configurationRevision: String?
    public let indexState: GraphIndexState?
    public let scopeCoverage: GraphScopeCoverage?
    enum CodingKeys: String, CodingKey {
        case revision, coverage, diagnostics, areas, edges, generation
        case configurationRevision = "configuration_revision", indexState = "index_state"
        case schemaVersion = "schema_version", projectID = "project_id", observedAt = "observed_at"
        case headCommit = "head_commit", supportedScope = "supported_scope", fileCount = "file_count"
        case scopeCoverage = "scope_coverage"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try decodeGraphVersion(c, key: .schemaVersion)
        projectID = try c.decode(String.self, forKey: .projectID)
        revision = try c.decode(String.self, forKey: .revision)
        observedAt = try c.decode(Int64.self, forKey: .observedAt)
        headCommit = try c.decode(String.self, forKey: .headCommit)
        coverage = try c.decode(GraphCoverage.self, forKey: .coverage)
        supportedScope = try c.decode(String.self, forKey: .supportedScope)
        diagnostics = try c.decode([GraphDiagnostic].self, forKey: .diagnostics)
        fileCount = try c.decode(Int.self, forKey: .fileCount)
        areas = try c.decode([GraphArea].self, forKey: .areas)
        edges = try c.decode([GraphEdge].self, forKey: .edges)
        generation = try c.decodeIfPresent(String.self, forKey: .generation)
        configurationRevision = try c.decodeIfPresent(String.self, forKey: .configurationRevision)
        indexState = try c.decodeIfPresent(GraphIndexState.self, forKey: .indexState)
        scopeCoverage = try c.decodeIfPresent(GraphScopeCoverage.self, forKey: .scopeCoverage)
        if let scopeCoverage, !scopeCoverage.validates(projectID: projectID, revision: revision, fileCount: fileCount) {
            throw DecodingError.dataCorruptedError(forKey: .scopeCoverage, in: c, debugDescription: "Scope coverage is unbounded or does not match this graph generation")
        }
        if schemaVersion == 2 && (generation != revision || indexState == nil || configurationRevision == nil) {
            throw DecodingError.dataCorruptedError(forKey: .generation, in: c, debugDescription: "Graph generation metadata is missing or inconsistent")
        }
    }
}
public struct GraphFilesPage: Decodable, Sendable {
    public let schemaVersion: Int
    public let projectID: String
    public let revision: String
    public let areaID: String
    public let files: [GraphFile]
    public let totalCount: Int
    public let nextCursor: String?
    enum CodingKeys: String, CodingKey {
        case revision, files
        case schemaVersion = "schema_version", projectID = "project_id", areaID = "area_id"
        case totalCount = "total_count", nextCursor = "next_cursor"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try decodeGraphVersion(c, key: .schemaVersion)
        projectID = try c.decode(String.self, forKey: .projectID)
        revision = try c.decode(String.self, forKey: .revision)
        areaID = try c.decode(String.self, forKey: .areaID)
        files = try c.decode([GraphFile].self, forKey: .files)
        totalCount = try c.decode(Int.self, forKey: .totalCount)
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}
public struct GraphEvidencePage: Decodable, Sendable {
    public let schemaVersion: Int
    public let projectID: String
    public let revision: String
    public let edgeID: String
    public let evidence: [GraphEvidence]
    public let totalCount: Int
    public let nextCursor: String?
    enum CodingKeys: String, CodingKey {
        case revision, evidence
        case schemaVersion = "schema_version", projectID = "project_id", edgeID = "edge_id"
        case totalCount = "total_count", nextCursor = "next_cursor"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try decodeGraphVersion(c, key: .schemaVersion)
        projectID = try c.decode(String.self, forKey: .projectID)
        revision = try c.decode(String.self, forKey: .revision)
        edgeID = try c.decode(String.self, forKey: .edgeID)
        evidence = try c.decode([GraphEvidence].self, forKey: .evidence)
        totalCount = try c.decode(Int.self, forKey: .totalCount)
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}
private func decodeGraphVersion<K: CodingKey>(_ c: KeyedDecodingContainer<K>, key: K) throws -> Int {
    let version = try c.decode(Int.self, forKey: key)
    guard version == 1 || version == 2 else {
        throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Unsupported graph schema version \(version)")
    }
    return version
}

public struct GraphConfiguration: Decodable, Sendable {
    public let revision: String
    public let areas: [String: String]
    public let memberships: [String: String]
    public let swiftSemantic: JSONValue?
    public let roles: [String: GraphDeclaredRole]
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decode(String.self, forKey: .revision)
        areas = try c.decode([String: String].self, forKey: .areas)
        memberships = try c.decode([String: String].self, forKey: .memberships)
        swiftSemantic = try c.decodeIfPresent(JSONValue.self, forKey: .swiftSemantic)
        roles = c.contains(.roles) ? try c.decode([String: GraphDeclaredRole].self, forKey: .roles) : [:]
        guard roles.count <= 500, roles.keys.allSatisfy({ areas[$0] != nil && isCanonicalUserAreaID($0) }) else {
            throw DecodingError.dataCorruptedError(forKey: .roles, in: c, debugDescription: "Invalid authoritative area roles")
        }
    }
    enum CodingKeys: String, CodingKey { case revision, areas, memberships, roles; case swiftSemantic = "swift_semantic" }
}
