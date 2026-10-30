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
                throw RuntimeFailure("Invalid or foreign requested area.")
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
    /// Exact IDs only. Captured names remain historical when grouping is renamed or removed.
    public func missingAreaIDs(in graph: ProjectGraphSnapshot?) -> Set<String> {
        guard let graph, graph.projectID == projectID else { return Set(areas.map(\.id)) }
        return Set(areas.map(\.id)).subtracting(graph.areas.map(\.id))
    }
}

public struct TaskCreationContext: Equatable, Sendable {
    public let projectID: String?
    public let areaID: String?
    /// A map entity selected when the task began (SM12): preselected as a system.
    public let entityID: String?
    public init(projectID: String?, areaID: String? = nil, entityID: String? = nil) {
        self.projectID = projectID; self.areaID = areaID; self.entityID = entityID
    }
    public static func resolve(selection: WorkspaceSelection, canvasScope: CanvasScope) -> Self {
        if case .area(let project, let area) = selection, area != "workspace-only" {
            return Self(projectID: project, areaID: area)
        }
        switch selection {
        // A file card (FC1) scopes a task to the folder it was shown in.
        case .entity(let project, let entity), .file(let project, let entity, _): return Self(projectID: project, entityID: entity)
        case .mapEdge(let project, _), .project(let project): return Self(projectID: project)
        default: break
        }
        if case .project(let project) = canvasScope { return Self(projectID: project) }
        return Self(projectID: nil)
    }
}
