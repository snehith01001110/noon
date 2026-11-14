import Foundation

/// Presentation-only preferences. No sessions, baselines, provider settings or source paths are stored here.
public struct WorkspaceLayoutPreferences: Equatable, Sendable {
    public var focus: CanvasScope
    public var viewports: [CanvasScope: WorkspaceViewport]
    /// XP3: each saved camera's row width; kept only beside a camera.
    public var packWidths: [CanvasScope: Double]
    public var layout: GraphLayout
    public init(focus: CanvasScope = .allProjects, viewports: [CanvasScope: WorkspaceViewport] = [:],
                packWidths: [CanvasScope: Double] = [:], layout: GraphLayout = GraphLayout()) {
        self.focus = focus; self.viewports = viewports; self.packWidths = packWidths; self.layout = layout
    }
    public func restoring(into state: WorkspaceState) -> WorkspaceState {
        var result = state
        result.canvasScope = focus; result.viewportByScope = viewports; result.packWidthByScope = packWidths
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
    /// MZ10 review: a camera past builds before MZ10's 400 % is saved at 400 % in `value`
    /// (which they read) with its real zoom in `zoom` (which they ignore).
    private struct Viewport: Codable { let projectID: String?; let value: WorkspaceViewport; var packWidth: Double? = nil; var zoom: Double? = nil }
    private static let olderMostScale = 4.0
    private static func older(_ viewport: WorkspaceViewport) -> (value: WorkspaceViewport, zoom: Double?) {
        viewport.scale > olderMostScale ? (WorkspaceViewport(x: viewport.x, y: viewport.y, scale: olderMostScale), viewport.scale) : (viewport, nil)
    }
    private static func newer(_ value: WorkspaceViewport, zoom: Double?) -> WorkspaceViewport {
        guard let zoom, zoom.isFinite, WorkspaceViewport.scaleRange.contains(zoom) else { return value }
        return WorkspaceViewport(x: value.x, y: value.y, scale: zoom)
    }
    /// XP1: a set of shown projects is saved in `shownProjectIDs` with its camera in
    /// `shownViewport`, never in `viewports` (a second viewport without a project makes
    /// builds before XP1 reject the whole file). Those builds ignore both keys and open
    /// All projects.
    private struct Document: Codable {
        let schemaVersion: Int
        let focusedProjectID: String?
        let placements: [Placement]
        let viewports: [Viewport]
        var shownProjectIDs: [String]? = nil
        var shownViewport: WorkspaceViewport? = nil
        var shownPackWidth: Double? = nil
        var shownZoom: Double? = nil
    }
    private static let shownLimit = 1_000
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
              document.viewports.count <= 10_000, document.focusedProjectID.map(Self.validID) ?? true,
              document.shownProjectIDs.map(Self.validShown) ?? true, document.shownViewport.map(Self.validViewport) ?? true,
              document.shownPackWidth.map(Self.validWidth) ?? true, document.viewports.allSatisfy({ $0.packWidth.map(Self.validWidth) ?? true }) else {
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
        var viewports: [CanvasScope: WorkspaceViewport] = [:], packWidths: [CanvasScope: Double] = [:]
        for viewport in document.viewports {
            let scope = viewport.projectID.map(CanvasScope.project) ?? .allProjects
            guard viewport.projectID.map(Self.validID) ?? true, Self.validViewport(viewport.value), viewports[scope] == nil else {
                throw WorkspaceLayoutStorageError.invalidPreferences
            }
            viewports[scope] = Self.newer(viewport.value, zoom: viewport.zoom)
            if let width = viewport.packWidth { packWidths[scope] = width }
        }
        // The single project wins when both are present.
        var focus = document.focusedProjectID.map(CanvasScope.project) ?? .allProjects
        if document.focusedProjectID == nil, let shown = document.shownProjectIDs {
            focus = .projects(Set(shown))
            if let camera = document.shownViewport {
                viewports[focus] = Self.newer(camera, zoom: document.shownZoom)
                if let width = document.shownPackWidth { packWidths[focus] = width }
            }
        }
        return WorkspaceLayoutPreferences(focus: focus, viewports: viewports, packWidths: packWidths, layout: GraphLayout(positions: positions))
    }

    public func save(_ preferences: WorkspaceLayoutPreferences) throws {
        let focusedProjectID = preferences.focus.only
        var shownProjectIDs: [String]?
        if case .projects(let ids) = preferences.focus { shownProjectIDs = ids.sorted() }
        guard preferences.layout.positions.count <= 100_000, preferences.viewports.count <= 10_000,
              focusedProjectID.map(Self.validID) ?? true, shownProjectIDs.map(Self.validShown) ?? true else {
            throw WorkspaceLayoutStorageError.invalidPreferences
        }
        let placements = try preferences.layout.positions.keys.sorted().map { id in
            let point = preferences.layout.positions[id]!
            guard Self.validID(id.projectID), Self.validID(id.areaID), WorkspaceLayoutPreferences.validPosition(point) else {
                throw WorkspaceLayoutStorageError.invalidPreferences
            }
            return Placement(id: id, point: point)
        }
        var shownViewport: WorkspaceViewport?, shownPackWidth: Double?, shownZoom: Double?
        let viewports = try preferences.viewports.compactMap { scope, value -> Viewport? in
            let projectID: String?
            switch scope {
            case .project(let id): projectID = id
            case .allProjects: projectID = nil
            case .projects:
                // Only the saved set's camera is kept, outside `viewports`.
                if scope == preferences.focus {
                    guard Self.validViewport(value) else { throw WorkspaceLayoutStorageError.invalidPreferences }
                    (shownViewport, shownZoom) = Self.older(value)
                    shownPackWidth = preferences.packWidths[scope].flatMap { Self.validWidth($0) ? $0 : nil }
                }
                return nil
            }
            guard projectID.map(Self.validID) ?? true, Self.validViewport(value) else { throw WorkspaceLayoutStorageError.invalidPreferences }
            let saved = Self.older(value)
            return Viewport(projectID: projectID, value: saved.value, packWidth: preferences.packWidths[scope].flatMap { Self.validWidth($0) ? $0 : nil },
                            zoom: saved.zoom)
        }.sorted { ($0.projectID ?? "") < ($1.projectID ?? "") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(Document(schemaVersion: 1, focusedProjectID: focusedProjectID, placements: placements,
                                                viewports: viewports, shownProjectIDs: shownProjectIDs, shownViewport: shownViewport,
                                                shownPackWidth: shownPackWidth, shownZoom: shownZoom))
        guard bytes.count <= Self.byteLimit else { throw WorkspaceLayoutStorageError.invalidPreferences }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try WorkspacePreferenceFile.write(bytes, to: fileURL)
    }

    private static func validID(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= 16_384 }
    private static func validWidth(_ width: Double) -> Bool { width.isFinite && width >= 0 && width <= 1_000_000_000 }
    private static func validShown(_ ids: [String]) -> Bool {
        (2...shownLimit).contains(ids.count) && Set(ids).count == ids.count && ids.allSatisfy(validID)
    }
    private static func validViewport(_ viewport: WorkspaceViewport) -> Bool {
        WorkspaceLayoutPreferences.validPosition(GraphPoint(x: viewport.x, y: viewport.y)) &&
            viewport.scale.isFinite && WorkspaceViewport.scaleRange.contains(viewport.scale)
    }
}
