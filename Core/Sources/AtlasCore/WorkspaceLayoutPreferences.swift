import Foundation

/// Presentation-only preferences. No sessions, baselines, provider settings or source paths are stored here.
public struct WorkspaceLayoutPreferences: Equatable, Sendable {
    public var focus: CanvasScope
    public var viewports: [CanvasScope: WorkspaceViewport]
    public var layout: GraphLayout
    public init(focus: CanvasScope = .allProjects, viewports: [CanvasScope: WorkspaceViewport] = [:], layout: GraphLayout = GraphLayout()) {
        self.focus = focus; self.viewports = viewports; self.layout = layout
    }
    public func restoring(into state: WorkspaceState) -> WorkspaceState {
        var result = state
        result.canvasScope = focus; result.viewportByScope = viewports
        return result
    }
    static func validPosition(_ point: GraphPoint) -> Bool {
        point.isFinite && abs(point.x) <= 1_000_000_000 && abs(point.y) <= 1_000_000_000
    }
}

public enum WorkspaceLayoutStorageError: Error, LocalizedError {
    case invalidPreferences
    public var errorDescription: String? { "Saved graph layout is invalid or unsupported. Automatic placement is in use; Reset Layout can replace the saved data." }
}

/// The caller supplies Atlas's resolved application-data directory, including any isolated fixture override.
public struct WorkspaceLayoutStorage: Sendable {
    public let fileURL: URL
    private static let byteLimit = 16 * 1024 * 1024
    private struct Placement: Codable { let id: GraphNodeID; let point: GraphPoint }
    private struct Viewport: Codable { let projectID: String?; let value: WorkspaceViewport }
    private struct Document: Codable {
        let schemaVersion: Int
        let focusedProjectID: String?
        let placements: [Placement]
        let viewports: [Viewport]
    }
    public init(dataDirectory: URL) { fileURL = dataDirectory.appendingPathComponent("graph-layout-v1.json") }

    public func load() throws -> WorkspaceLayoutPreferences {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return WorkspaceLayoutPreferences() }
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= Self.byteLimit else {
            throw WorkspaceLayoutStorageError.invalidPreferences
        }
        let bytes = try Data(contentsOf: fileURL)
        guard bytes.count <= Self.byteLimit else { throw WorkspaceLayoutStorageError.invalidPreferences }
        let document: Document
        do { document = try JSONDecoder().decode(Document.self, from: bytes) }
        catch { throw WorkspaceLayoutStorageError.invalidPreferences }
        guard document.schemaVersion == 1, document.placements.count <= 100_000,
              document.viewports.count <= 10_000, document.focusedProjectID.map(Self.validID) ?? true else {
            throw WorkspaceLayoutStorageError.invalidPreferences
        }
        var positions: [GraphNodeID: GraphPoint] = [:]
        for placement in document.placements {
            guard Self.validID(placement.id.projectID), Self.validID(placement.id.areaID),
                  WorkspaceLayoutPreferences.validPosition(placement.point), positions[placement.id] == nil else {
                throw WorkspaceLayoutStorageError.invalidPreferences
            }
            positions[placement.id] = placement.point
        }
        var viewports: [CanvasScope: WorkspaceViewport] = [:]
        for viewport in document.viewports {
            let scope = viewport.projectID.map(CanvasScope.project) ?? .allProjects
            guard viewport.projectID.map(Self.validID) ?? true, Self.validViewport(viewport.value), viewports[scope] == nil else {
                throw WorkspaceLayoutStorageError.invalidPreferences
            }
            viewports[scope] = viewport.value
        }
        return WorkspaceLayoutPreferences(focus: document.focusedProjectID.map(CanvasScope.project) ?? .allProjects,
                                          viewports: viewports, layout: GraphLayout(positions: positions))
    }

    public func save(_ preferences: WorkspaceLayoutPreferences) throws {
        let focusedProjectID: String?
        if case .project(let id) = preferences.focus { focusedProjectID = id } else { focusedProjectID = nil }
        guard preferences.layout.positions.count <= 100_000, preferences.viewports.count <= 10_000,
              focusedProjectID.map(Self.validID) ?? true else { throw WorkspaceLayoutStorageError.invalidPreferences }
        let placements = try preferences.layout.positions.keys.sorted().map { id in
            let point = preferences.layout.positions[id]!
            guard Self.validID(id.projectID), Self.validID(id.areaID), WorkspaceLayoutPreferences.validPosition(point) else {
                throw WorkspaceLayoutStorageError.invalidPreferences
            }
            return Placement(id: id, point: point)
        }
        let viewports = try preferences.viewports.map { scope, value in
            let projectID: String?
            if case .project(let id) = scope { projectID = id } else { projectID = nil }
            guard projectID.map(Self.validID) ?? true, Self.validViewport(value) else { throw WorkspaceLayoutStorageError.invalidPreferences }
            return Viewport(projectID: projectID, value: value)
        }.sorted { ($0.projectID ?? "") < ($1.projectID ?? "") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Document(schemaVersion: 1, focusedProjectID: focusedProjectID, placements: placements, viewports: viewports))
        guard bytes.count <= Self.byteLimit else { throw WorkspaceLayoutStorageError.invalidPreferences }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try bytes.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private static func validID(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= 16_384 }
    private static func validViewport(_ viewport: WorkspaceViewport) -> Bool {
        WorkspaceLayoutPreferences.validPosition(GraphPoint(x: viewport.x, y: viewport.y)) &&
            viewport.scale.isFinite && WorkspaceViewport.scaleRange.contains(viewport.scale)
    }
}
