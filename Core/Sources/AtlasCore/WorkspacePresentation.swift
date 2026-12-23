import Foundation

/// The sidebar's tabs: Projects, Tasks (`agents`), and the Explorer's files (WB2).
/// Saved by name, so the presentation file's keys are unchanged.
public enum WorkspaceNavigatorTab: String, Codable, Sendable { case projects, agents, explorer, search }
public enum WorkspaceFocusMode: Equatable, Sendable {
    case workspace, map, details
    /// KB3: Zen Mode: only the documents, the window's bars and panels put away.
    case zen
}

/// Ordinary presentation preferences contain no selected identities or process state.
public struct WorkspacePresentationPreferences: Equatable, Sendable {
    public static let navigatorWidthRange = 200.0...400.0
    public static let detailWidthRange = 340.0...1600.0
    public var navigatorVisible = true
    public var detailsVisible = true
    public var navigatorTab = WorkspaceNavigatorTab.projects
    public var navigatorWidth = 256.0
    public var detailWidth = 440.0
    public var relationshipCategories = Set(GraphRelationshipCategory.allCases)
    public var selectedAreaOnly = false
    public init() {}

    public var isValid: Bool {
        navigatorWidth.isFinite && Self.navigatorWidthRange.contains(navigatorWidth) &&
            detailWidth.isFinite && Self.detailWidthRange.contains(detailWidth)
    }

    /// Import only recognized old values; invalid global defaults do not poison private storage.
    public static func migrating(navigatorVisible: Bool?, navigatorTab: String?, detailWidth: Double?) -> Self {
        var result = Self()
        if let navigatorVisible { result.navigatorVisible = navigatorVisible }
        if let navigatorTab, let tab = WorkspaceNavigatorTab(rawValue: navigatorTab) { result.navigatorTab = tab }
        if let detailWidth, detailWidth.isFinite, Self.detailWidthRange.contains(detailWidth) { result.detailWidth = detailWidth }
        return result
    }
}

/// Focus is transient. The ordinary arrangement remains the single restoration snapshot.
public struct WorkspacePaneState: Equatable, Sendable {
    public var preferences: WorkspacePresentationPreferences
    public private(set) var focusMode = WorkspaceFocusMode.workspace
    public init(preferences: WorkspacePresentationPreferences = .init()) { self.preferences = preferences }
    public var navigatorVisible: Bool { focusMode == .workspace && preferences.navigatorVisible }
    public func detailsVisible(hasSelection: Bool) -> Bool {
        hasSelection && (focusMode == .details || (focusMode == .workspace && preferences.detailsVisible))
    }
    public func mapVisible(hasSelection: Bool) -> Bool { focusMode != .details || !hasSelection }
    public mutating func focusMap() { focusMode = .map }
    public mutating func focusDocuments() { focusMode = .zen }
    public mutating func focusDetails(hasSelection: Bool) { if hasSelection { focusMode = .details } }
    public mutating func restore() { focusMode = .workspace }
    /// PL18: the sidebar as shown. In a narrow window (`WorkspacePaneWidths.isNarrow`)
    /// it closes itself while the map and the details are both shown.
    public func navigatorShown(narrow: Bool, hasSelection: Bool) -> Bool {
        navigatorVisible && !(narrow && detailsVisible(hasSelection: hasSelection) && mapVisible(hasSelection: hasSelection))
    }
    /// Shows the sidebar (leaving a focus mode); in a narrow window it makes room by
    /// hiding the details, which would otherwise close it again.
    public mutating func showNavigator(narrow: Bool, hasSelection: Bool) {
        restore(); preferences.navigatorVisible = true
        if narrow && hasSelection { preferences.detailsVisible = false }
    }
    public mutating func toggleNavigator(narrow: Bool = false, hasSelection: Bool = true) {
        if navigatorShown(narrow: narrow, hasSelection: hasSelection) { restore(); preferences.navigatorVisible = false }
        else { showNavigator(narrow: narrow, hasSelection: hasSelection) }
    }
    public mutating func toggleDetails(hasSelection: Bool) {
        guard hasSelection else { return }
        let visible = !detailsVisible(hasSelection: true)
        restore(); preferences.detailsVisible = visible
    }
    public mutating func hideDetails() { restore(); preferences.detailsVisible = false }
    public mutating func revealDetails() {
        if focusMode == .details { return }
        if focusMode == .map || focusMode == .zen { restore() }
        preferences.detailsVisible = true
    }
    public mutating func reconcile(hasSelection: Bool) {
        if !hasSelection && focusMode == .details { restore() }
    }
}

/// Preferred sizes are never changed by a window clamp. At supported widths the map keeps 300 points.
/// PL18: below the width the sidebar needs beside the map and the details, it closes itself
/// (`navigatorFits` false, its width 0) without changing the saved arrangement.
public struct WorkspacePaneWidths: Equatable, Sendable {
    public let navigator: Double
    public let details: Double
    public let map: Double
    /// The sidebar's narrowest width fits beside the map's 300 points and the details' narrowest.
    public let navigatorFits: Bool
    public static let divider = 6.0
    public static let minimumMap = 300.0
    /// Narrower than the sidebar, the map and the details at their narrowest (852 points).
    public static func isNarrow(_ available: Double) -> Bool {
        available < 2 * divider + WorkspacePresentationPreferences.navigatorWidthRange.lowerBound + minimumMap
            + WorkspacePresentationPreferences.detailWidthRange.lowerBound
    }
    public init(available: Double, state: WorkspacePaneState, hasSelection: Bool) {
        let total = available.isFinite ? max(0, available) : 0
        let showDetails = state.detailsVisible(hasSelection: hasSelection)
        if !state.mapVisible(hasSelection: hasSelection) {
            navigator = 0; details = total; map = 0; navigatorFits = true
            return
        }
        let detailNeed = showDetails ? Self.divider + WorkspacePresentationPreferences.detailWidthRange.lowerBound : 0
        navigatorFits = total - Self.divider - detailNeed - Self.minimumMap >= WorkspacePresentationPreferences.navigatorWidthRange.lowerBound
        let showNavigator = state.navigatorVisible && navigatorFits
        let separators = (showNavigator ? Self.divider : 0) + (showDetails ? Self.divider : 0)
        let content = max(0, total - separators)
        let minimumDetail = showDetails ? WorkspacePresentationPreferences.detailWidthRange.lowerBound : 0
        let rail = showNavigator ? min(max(200, state.preferences.navigatorWidth), 400, max(0, content - minimumDetail - 300)) : 0
        let detail = showDetails ? min(max(340, state.preferences.detailWidth), 1600, max(0, content - rail - 300)) : 0
        navigator = rail; details = detail; map = max(0, content - rail - detail)
    }
}

public enum WorkspacePresentationStorageError: Error, LocalizedError {
    case invalidPreferences
    public var errorDescription: String? { "Noon couldn’t read your saved layout, so it’s using the default." }
}

/// Separate from graph-layout-v1 so older layout readers retain their original geometry contract.
public struct WorkspacePresentationStorage: Sendable {
    public let fileURL: URL
    private static let byteLimit = 32 * 1024
    private struct Document: Codable {
        let schemaVersion: Int
        let navigatorVisible: Bool
        let detailsVisible: Bool
        let navigatorTab: WorkspaceNavigatorTab
        let navigatorWidth: Double
        let detailWidth: Double
        let relationshipCategories: [String]
        let selectedAreaOnly: Bool
    }
    public init(dataDirectory: URL) { fileURL = dataDirectory.appendingPathComponent("workspace-presentation-v1.json") }
    public func load() throws -> WorkspacePresentationPreferences {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .init() }
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= Self.byteLimit else { throw WorkspacePresentationStorageError.invalidPreferences }
        let bytes = try Data(contentsOf: fileURL)
        guard bytes.count <= Self.byteLimit else { throw WorkspacePresentationStorageError.invalidPreferences }
        let document: Document
        do { document = try JSONDecoder().decode(Document.self, from: bytes) }
        catch { throw WorkspacePresentationStorageError.invalidPreferences }
        guard document.schemaVersion == 1 else { throw WorkspacePresentationStorageError.invalidPreferences }
        let categories = document.relationshipCategories.compactMap(GraphRelationshipCategory.init(rawValue:))
        guard categories.count == document.relationshipCategories.count,
              Set(categories).count == categories.count else { throw WorkspacePresentationStorageError.invalidPreferences }
        var preferences = WorkspacePresentationPreferences()
        preferences.navigatorVisible = document.navigatorVisible; preferences.detailsVisible = document.detailsVisible
        preferences.navigatorTab = document.navigatorTab; preferences.navigatorWidth = document.navigatorWidth
        preferences.detailWidth = document.detailWidth; preferences.relationshipCategories = Set(categories)
        preferences.selectedAreaOnly = document.selectedAreaOnly
        guard preferences.isValid else { throw WorkspacePresentationStorageError.invalidPreferences }
        return preferences
    }
    public func save(_ preferences: WorkspacePresentationPreferences) throws {
        guard preferences.isValid else { throw WorkspacePresentationStorageError.invalidPreferences }
        let document = Document(schemaVersion: 1, navigatorVisible: preferences.navigatorVisible,
                                // FF1: Search reopens as Explorer, a tab every Noon reads (an older
                                // one would refuse the whole layout over an unknown tab).
                                detailsVisible: preferences.detailsVisible,
                                navigatorTab: preferences.navigatorTab == .search ? .explorer : preferences.navigatorTab,
                                navigatorWidth: preferences.navigatorWidth, detailWidth: preferences.detailWidth,
                                relationshipCategories: preferences.relationshipCategories.map(\.rawValue).sorted(),
                                selectedAreaOnly: preferences.selectedAreaOnly)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(document)
        guard bytes.count <= Self.byteLimit else { throw WorkspacePresentationStorageError.invalidPreferences }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try WorkspacePreferenceFile.write(bytes, to: fileURL)
    }
}

/// A project as the map's scope controls see it (XP2): its computer is nil for this Mac.
public struct MapScopeProject: Equatable, Sendable {
    public let id: String
    public let name: String
    public let computer: HostID?
    public init(id: String, name: String, computer: HostID?) { self.id = id; self.name = name; self.computer = computer }
}

/// What the map shows, for its controls (XP1, XP2): the toolbar's title, a computer's
/// projects, and whether the map shows exactly them. `projects` is in sidebar order.
public enum MapScopePresentation {
    public static func projectIDs(onComputer computer: HostID?, in projects: [MapScopeProject]) -> [String] {
        projects.filter { $0.computer == computer }.map(\.id)
    }

    /// The scope that shows one computer's projects only; nil when it has none.
    public static func scope(showingComputer computer: HostID?, in projects: [MapScopeProject]) -> CanvasScope? {
        let ids = projectIDs(onComputer: computer, in: projects)
        return ids.isEmpty ? nil : .showing(Set(ids), of: projects.map(\.id))
    }

    /// The map shows exactly this computer's projects (and it has some).
    public static func showsOnly(computer: HostID?, scope: CanvasScope, in projects: [MapScopeProject]) -> Bool {
        guard let computerScope = Self.scope(showingComputer: computer, in: projects) else { return false }
        return computerScope == scope
    }

    /// "All projects"; the project's name; the computer's name ("This Mac" or the
    /// host's alias) when the map shows exactly that computer's two or more projects;
    /// else "N projects".
    public static func title(scope: CanvasScope, projects: [MapScopeProject], computers: [HostID: String]) -> String {
        switch scope {
        case .allProjects: return MapScopeText.allProjects
        case .project(let id): return projects.first { $0.id == id }?.name ?? MapScopeText.allProjects
        case .projects:
            let shown = projects.filter { scope.shows($0.id) }
            if shown.isEmpty { return MapScopeText.allProjects }
            if shown.count == 1 { return shown[0].name }
            let computer = shown[0].computer
            if shown.allSatisfy({ $0.computer == computer }), projects.filter({ $0.computer == computer }).count == shown.count {
                if let computer { if let alias = computers[computer] { return alias } }
                else { return MapScopeText.thisMac }
            }
            return MapScopeText.count(shown.count)
        }
    }
}
