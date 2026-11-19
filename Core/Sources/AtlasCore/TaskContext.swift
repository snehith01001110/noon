import Foundation

/// SM12: systems selected on the map, captured with a task as explicit context
/// (`architecture_task_context_v1`). Context only: never observed membership or a
/// permission boundary. The runtime checks a new capture against the publication
/// it names; a saved draft keeps it exactly as captured.
public struct ArchitectureTaskContext: Codable, Equatable, Sendable {
    public struct System: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let kind: String
        /// Owned paths as published (unpadded base64url; `""` is the root).
        public let paths: [String]
        public init(id: String, name: String, kind: String, paths: [String]) {
            self.id = id; self.name = name; self.kind = kind; self.paths = paths
        }
    }

    public static let capability = "architecture_task_context_v1"
    public static let maxSystems = 16

    public let projectID: String
    public let publicationID: String
    public let systems: [System]
    enum CodingKeys: String, CodingKey { case systems; case projectID = "project_id", publicationID = "publication_id" }

    public init(projectID: String, publicationID: String, systems: [System]) {
        self.projectID = projectID; self.publicationID = publicationID; self.systems = systems
    }

    /// The selected entities of `publication`, in selection order; nil when none
    /// of them is in it. At most 16.
    public static func capture(projectID: String, publication: ArchitecturePublication, entityIDs: [String]) -> ArchitectureTaskContext? {
        let entities = Dictionary(publication.entities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        let systems = entityIDs.compactMap { id -> System? in
            guard seen.insert(id).inserted, let entity = entities[id] else { return nil }
            return System(id: entity.id, name: entity.name, kind: entity.kind.rawValue, paths: entity.ownedPaths)
        }
        guard !systems.isEmpty, systems.count <= maxSystems else { return nil }
        return ArchitectureTaskContext(projectID: projectID, publicationID: publication.publicationID, systems: systems)
    }

    /// The systems carrying legacy target areas (`dir:<project>:<suffix>`), by their
    /// `legacy_area_key`, in area order, and how many areas have none.
    public static func entityIDs(forAreaIDs areas: [String], projectID: String,
                                 publication: ArchitecturePublication) -> (ids: [String], unmatched: Int) {
        var byKey = [String: String]()
        for entity in publication.entities { if let key = entity.legacyAreaKey { byKey[key] = byKey[key] ?? entity.id } }
        var ids: [String] = [], unmatched = 0
        for area in areas {
            guard let key = ArchitectureOverlaySession.areaKey(area, projectID: projectID), let id = byKey[key] else { unmatched += 1; continue }
            if !ids.contains(id) { ids.append(id) }
        }
        return (ids, unmatched)
    }

    /// The runtime's structural rules: 1–16 distinct systems of this project,
    /// well-formed identifiers, names and paths, at most 16 KiB.
    public func validate(projectID: String) throws {
        let hash = publicationID.hasPrefix("sha256:") ? String(publicationID.dropFirst(7)) : ""
        guard self.projectID == projectID, hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (1...Self.maxSystems).contains(systems.count), Set(systems.map(\.id)).count == systems.count else {
            throw RuntimeFailure("Choose up to 16 systems from the selected project’s map.")
        }
        for system in systems {
            let parts = system.id.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, system.id.utf8.count <= 4096,
                  let first = parts[0].utf8.first, (97...122).contains(first), parts[0].utf8.count <= 32,
                  parts[0].utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }),
                  parts[1].utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [95, 46, 58, 45].contains($0) }),
                  !system.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, system.name.utf8.count <= 256,
                  !system.name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
                  ArchitectureEntityKind(rawValue: system.kind) != nil, system.paths.count <= 256,
                  system.paths.allSatisfy({ (try? ArchitectureText.decodePath($0, allowRoot: true)) != nil }) else {
                throw RuntimeFailure("A selected system is no longer on the map. Select it again.")
            }
        }
        guard try JSONEncoder().encode(self).count <= 16 * 1024 else { throw RuntimeFailure("The selected systems are too large to save.") }
    }

    public var summary: String { "Systems: " + systems.map(\.name).joined(separator: ", ") }

    /// The labeled block the runtime appends, byte for byte (keys sorted, paths
    /// decoded, `.` for the root).
    public func block() throws -> String {
        struct Shown: Encodable { let kind: String; let name: String; let paths: [String] }
        let shown = systems.map { system in
            Shown(kind: system.kind, name: system.name, paths: system.paths.compactMap { path in
                (try? ArchitectureText.decodePath(path, allowRoot: true)).map { $0.isEmpty ? "." : String(decoding: $0, as: UTF8.self) }
            })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return "Noon selected systems (context only; file access is unrestricted):\n" + String(decoding: try encoder.encode(shown), as: UTF8.self)
    }

    /// The effective prompt the runtime builds: the literal instructions, the
    /// requested-scope block, then the selected-systems block, each when present.
    public static func effectivePrompt(instructions: String, scope: TaskScope?, context: ArchitectureTaskContext?) throws -> String? {
        guard scope != nil || context != nil else { return nil }
        var prompt = try scope?.effectivePrompt(instructions: instructions) ?? instructions
        if let context { prompt += "\n\n" + (try context.block()) }
        return prompt
    }
}

/// Task request parameters (SM12). Selected systems go only to a runtime that
/// accepts them: an older runtime refuses the field, so without the capability
/// the task carries no systems, and never a scope made from them.
public enum TaskRequest {
    public static func draft(id: String, projectID: String, title: String, provider: String, scope: TaskScope?,
                             context: ArchitectureTaskContext?, contextSupported: Bool) throws -> [String: JSONValue] {
        var params: [String: JSONValue] = ["id": .string(id), "project_id": .string(projectID), "title": .string(title),
                                           "provider": .string(provider), "requested_scope": try scope.map(JSONValue.encode) ?? .null]
        if let context, contextSupported { params["requested_context"] = try JSONValue.encode(context) }
        return params
    }
}
