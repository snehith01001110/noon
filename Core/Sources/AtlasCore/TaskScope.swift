import Foundation

/// Captured requested context. It is never observed membership or a permission boundary.
public struct TaskScope: Codable, Equatable, Sendable {
    public struct Area: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }
    public let projectID: String
    public let areas: [Area]
    enum CodingKeys: String, CodingKey { case projectID = "project_id", areas }
    public init(projectID: String, areas: [Area]) { self.projectID = projectID; self.areas = areas }
    public func validate(projectID: String) throws {
        guard self.projectID == projectID, (1...16).contains(areas.count), Set(areas.map(\.id)).count == areas.count else {
            throw RuntimeFailure("Choose up to 16 target areas in the selected project.")
        }
        for area in areas {
            let suffix = ["dir", "logical", "module-family"].compactMap { kind -> String? in
                let prefix = "\(kind):\(projectID):"
                return area.id.hasPrefix(prefix) ? String(area.id.dropFirst(prefix.count)) : nil
            }.first
            guard let suffix, !suffix.isEmpty, area.id.utf8.count <= 4096,
                  suffix.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 95].contains($0) }),
                  !area.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, area.name.utf8.count <= 256,
                  !area.name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                throw RuntimeFailure("That area isn’t in this project.")
            }
        }
        guard try JSONEncoder().encode(self).count <= 16 * 1024 else { throw RuntimeFailure("Requested scope is too large.") }
    }
    public var summary: String { "Requested: " + areas.map(\.name).joined(separator: ", ") }
    public func effectivePrompt(instructions: String) throws -> String {
        try validate(projectID: projectID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return instructions + "\n\nNoon requested areas (context only; file access is unrestricted):\n"
            + String(decoding: try encoder.encode(areas), as: UTF8.self)
    }
    /// The areas no system on the map carries (a source group keeps its area's key).
    /// Captured names stay as they were when a folder is renamed or removed.
    public func missingAreaIDs(in publication: ArchitecturePublication) -> Set<String> {
        let shown = Set(publication.entities.compactMap(\.legacyAreaKey))
        return Set(areas.map(\.id).filter { id in
            ArchitectureOverlaySession.areaKey(id, projectID: projectID).map { !shown.contains($0) } ?? true
        })
    }
}

public struct TaskCreationContext: Equatable, Sendable {
    public let projectID: String?
    /// A map entity selected when the task began (SM12): preselected as a system.
    public let entityID: String?
    public init(projectID: String?, entityID: String? = nil) {
        self.projectID = projectID; self.entityID = entityID
    }
    public static func resolve(selection: WorkspaceSelection, canvasScope: CanvasScope) -> Self {
        switch selection {
        // A file card (FC1) scopes a task to the folder it was shown in.
        case .entity(let project, let entity), .file(let project, let entity, _): return Self(projectID: project, entityID: entity)
        case .mapEdge(let project, _), .project(let project): return Self(projectID: project)
        default: break
        }
        if let project = canvasScope.only { return Self(projectID: project) }
        return Self(projectID: nil)
    }
}
