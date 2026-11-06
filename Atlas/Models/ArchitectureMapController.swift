import AtlasCore
import SwiftUI

/// One project's laid-out map on the canvas. The scene keeps its own canonical
/// coordinates; `sceneOrigin` places it in the world below the project header.
struct ArchitectureMapBlock: Equatable {
    /// Width of a block with no scene shown (collapsed, or not laid out yet).
    static let headerOnlyWidth = 360.0

    let projectID: String
    /// Nil when collapsed or not laid out yet: the block is its header alone.
    let laidOut: ArchitectureLaidOutScene?
    let frame: GraphRect
    var sceneOrigin: GraphPoint { GraphPoint(x: frame.minX, y: frame.minY + ArchitectureMapPacking.header) }

    func world(_ point: GraphPoint) -> GraphPoint { GraphPoint(x: point.x + sceneOrigin.x, y: point.y + sceneOrigin.y) }
    func world(_ rect: SceneRect) -> GraphRect {
        GraphRect(origin: world(GraphPoint(x: rect.x, y: rect.y)), size: GraphSize(width: rect.width, height: rect.height))
    }
}

/// LM8a: a project's code graph files for the whole map: the last complete set
/// (what the map is sized by), a read in progress, and what it was read for.
struct WholeMapFilesListing: Equatable {
    var shown: WholeMapFileSet?
    var reading: WholeMapFileSet?
    var requested: WholeMapFilesRequest?
    var attempt = 0
    /// The code graph status the last read started under: a new finished one reads again.
    var readFor: CodeGraphStatus?
    /// A read started since `readFor` changed; at most one per status.
    var read = false
    /// Reads started over because the base moved under their pages.
    var restarts = 0
    var failure: String?
    /// Failed reads in a row since the last set or status (the retry's backoff).
    var failures = 0
    /// N2 review: what the last finished read's first page said when it brought
    /// no set: `none` (no code graph) or `building` (a base under way).
    var answered: String?
}

/// N2: what a shown whole map is waiting for while it has no tiles (the code
/// graph's base queued, building or paused, its files being read or laid out),
/// or why it has none (the base failed, the files couldn't be read, the code
/// graph holds no files). A failed base is said with tiles shown too: they are
/// the last files indexed.
enum WholeMapLoad: Equatable, Sendable {
    case waiting
    case indexing(done: Int, total: Int, paused: Bool)
    case reading(total: Int)
    case failed(reason: String?, tilesShown: Bool)
    case readFailed(detail: String)
    case empty
    /// N2 review: the map shown has folders and packages only (a first map
    /// still making its connections, or one whose connections failed or were
    /// cancelled): the code graph is built from a complete map, so none comes
    /// until there is one.
    case noBase

    /// What the canvas needs (the word inside empty frames), without the
    /// numbers that move each second.
    enum Kind: Equatable, Sendable {
        case waiting, indexing, reading, failed, readFailed, empty, noBase
        /// The word inside a frame still waiting for its tiles.
        var placeholder: String? {
            switch self {
            case .waiting, .indexing: "Indexing files…"
            case .reading: "Reading files…"
            case .failed: "Files not indexed"
            case .readFailed: "Files not read"
            case .empty: "No files"
            case .noBase: "No files yet"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .waiting: .waiting
        case .indexing: .indexing
        case .reading: .reading
        case .failed: .failed
        case .readFailed: .readFailed
        case .empty: .empty
        case .noBase: .noBase
        }
    }

    /// Still on its way (a spinner beside the line).
    var busy: Bool { kind == .waiting || kind == .indexing || kind == .reading }
    var warns: Bool { kind == .failed || kind == .readFailed }

    /// The header's line.
    var message: String {
        switch self {
        case .waiting: return "Waiting to index this project’s files…"
        case .indexing(let done, let total, let paused):
            let count = "\(done.formatted()) of \(total.formatted()) files"
            if paused { return "Indexing paused while a map is made" + (total > 0 ? ": \(count)" : "") }
            return total > 0 ? "Indexing \(count)…" : "Indexing files…"
        case .reading(let total): return total > 0 ? "Reading \(total.formatted()) files…" : "Reading files…"
        case .failed(let reason, let tilesShown):
            return "Couldn’t index this project’s files: \(Self.describe(reason))."
                + (tilesShown ? " Showing the files last indexed." : "")
        case .readFailed: return "Couldn’t read this project’s files. Trying again…"
        case .empty: return "No files to show: Noon found none to index in this project."
        case .noBase: return "The files show once the project’s map is complete."
        }
    }

    /// The tooltip: what the line means and the full reason.
    var help: String {
        switch self {
        case .waiting, .indexing:
            return "Noon indexes each project’s files after its map is made, then shows them as tiles in their systems. "
                + "A large project takes a few minutes the first time; later updates are quicker."
        case .reading: return "The indexed files are being read and placed in their systems."
        case .failed(let reason, _): return "The code graph’s build failed: \(reason ?? "no reason given"). Help → Reveal Logs has more."
        case .readFailed(let detail): return detail
        case .empty: return "The whole map shows the files Noon indexes. Structure shows the systems and what their manifests declare."
        case .noBase:
            return "Noon indexes a project’s files from a complete map. This map has folders and packages only, "
                + "so its frames stay empty until the map is complete (the status line says why it isn’t)."
        }
    }

    static func describe(_ reason: String?) -> String {
        switch reason {
        case nil, "": "no reason was given"
        case "indexer_stopped": "the indexer stopped several times, and starts again when Noon reopens"
        case let reason?: String(reason.prefix(160))
        }
    }

    /// The whole map's state from the code graph's status (the last one known
    /// while the activity feed fails), its files' listing and whether tiles
    /// with files are drawn. A set read but not yet laid out still reads
    /// "Reading", so nothing flashes between the read and the tiles.
    /// `complete`: the map shown is a complete one (a code graph is built
    /// only from such a map; the structure tier alone gets none).
    static func of(status: CodeGraphStatus?, listing: WholeMapFilesListing?, tilesShown: Bool,
                   complete: Bool = true) -> WholeMapLoad? {
        if let status, status.state == "failed" { return .failed(reason: status.reason, tilesShown: tilesShown) }
        if tilesShown { return nil }
        let listing = listing ?? WholeMapFilesListing()
        let reading = listing.requested != nil || listing.reading != nil
        if let shown = listing.shown, !reading {
            if !shown.files.isEmpty { return .reading(total: shown.filesTotal) }
            // An empty set while a newer base builds: the build's progress.
            return status.flatMap(progress) ?? .empty
        }
        if let status, let progress = progress(status) { return progress }
        if !reading, let failure = listing.failure { return .readFailed(detail: failure) }
        if reading { return .reading(total: listing.reading?.filesTotal ?? status?.filesTotal ?? 0) }
        // Read already: what the read said when it brought no set (a stale
        // status's read can find a base under way).
        let answered = listing.read && (status == nil || listing.readFor == status?.filesKey) ? listing.answered : nil
        if answered == "building" { return .waiting }
        if let status, status.finished {
            // No code graph for a finished build: nothing to show; not read yet:
            // the read starts now.
            return answered == "none" ? .empty : .reading(total: status.filesTotal ?? 0)
        }
        // No status: the indexing hasn't begun, and won't without a complete map.
        return complete ? .waiting : .noBase
    }

    private static func progress(_ status: CodeGraphStatus) -> WholeMapLoad? {
        switch status.state {
        case "queued": .waiting
        case "building": .indexing(done: status.filesDone ?? 0, total: status.filesTotal ?? 0, paused: false)
        case "paused": .indexing(done: status.filesDone ?? 0, total: status.filesTotal ?? 0, paused: true)
        default: nil
        }
    }
}

/// N2: each whole map's load, with its numbers, for the header's line. Its own
/// object, observed only by that line, so progress (about once a second while a
/// base builds) never redraws the window.
@MainActor
final class WholeMapLoadModel: ObservableObject {
    @Published private(set) var loads: [String: WholeMapLoad] = [:]
    func set(_ projectID: String, _ load: WholeMapLoad?) {
        if loads[projectID] != load { loads[projectID] = load }
    }
}

/// MS6: a project's whole-map bundles: what was asked, and the summary of the
/// file set's revision.
struct WholeMapSummaryListing: Equatable {
    var requested: WholeMapEdgeSummaryRequest?
    var summary: WholeMapEdgeSummary?
    var attempt = 0
    /// Failed reads in a row (the retry's backoff).
    var failures = 0
}

/// LM8d: a project's file-to-file edges among its whole map's frames in view:
/// what was asked, and the edges answering the last request.
struct WholeMapEdgeListing: Equatable {
    var requested: WholeMapEdgesRequest?
    var edges: WholeMapEdges?
    /// The request `edges` answer.
    var shownFor: WholeMapEdgesRequest?
    var attempt = 0
    /// The last request failed: the next want asks again.
    var failed = false
}

/// LM9a: a project's task overlays for the whole map: what was asked, the last
/// answer, and the `overlays` count it answered.
struct WholeMapLiveListing: Equatable {
    var requested: WholeMapLiveRequest?
    /// The `overlays` count the request in flight was sent for.
    var requestedFor: Int?
    var live: WholeMapLive?
    var attempt = 0
    /// The count the last answer was read for, once one landed (LM9a review:
    /// never when it was only sent).
    var readFor: Int?
    var read = false
    /// Failed reads in a row (the retry's backoff).
    var failures = 0
}

/// LM9a: a tile a task changed: its file's change and the task.
struct LiveMark: Equatable, Sendable {
    let tile: Int
    let session: String
    let change: WholeMapLive.Change
}

/// One outline row: an entity (with its children and connections), or a connection.
struct ArchitectureOutlineRow: Identifiable, Hashable, Sendable {
    let id: String
    let entityID: String
    let title: String
    let detail: String
    let children: [ArchitectureOutlineRow]?
}

/// Map presentation per project (SM08): navigation, the current scene laid out off
/// the main actor, packing for the all-projects canvas, hit testing and Find. It
/// never touches sessions, providers or task scope; navigation is presentation only.
/// The map's layout fallbacks for the task service's log (P0.16): the first at
/// once, then at most one line a minute, with how many came between, so a
/// helper that keeps failing can't flood it.
final class LayoutFallbackLog: @unchecked Sendable {
    private let lock = NSLock()
    private var write: (@Sendable (String) -> Void)?
    private var last: Date?
    private var unlogged = 0

    func connect(_ write: @escaping @Sendable (String) -> Void) {
        lock.lock(); self.write = write; lock.unlock()
    }

    func report(_ error: any Error, now: Date = Date()) {
        lock.lock()
        guard let write else { lock.unlock(); return }
        if let last, now.timeIntervalSince(last) < 60 { unlogged += 1; lock.unlock(); return }
        let more = unlogged
        last = now; unlogged = 0
        lock.unlock()
        let reason = String(String(describing: error).prefix(300))
        write("Map layout used the basic engine: \(reason)" + (more > 0 ? " (\(more) more since the last line)" : ""))
    }
}

@MainActor
final class ArchitectureMapController: ObservableObject {
    @Published private(set) var navigation: [String: ArchitectureMapNavigation] = [:]
    /// The latest laid-out scene per project. A failed or pending layout keeps the
    /// previous one on screen.
    @Published private(set) var laidOut: [String: ArchitectureLaidOutScene] = [:] { didSet { overlayCache.removeAll() } }
    @Published private(set) var layoutErrors: [String: String] = [:]
    /// The current view's connections of each kind (SM20), whatever the lens shows.
    @Published private(set) var connectionCounts: [String: ArchitectureConnectionCounts] = [:]
    /// The current scene's outline per project, built with its layout off the main
    /// actor, and each row's entity (for selection).
    @Published private(set) var outlineRows: [String: [ArchitectureOutlineRow]] = [:]
    private(set) var outlineTargets: [String: [String: String]] = [:]
    private(set) var projections: [String: ArchitectureProjection] = [:] { didSet { overlayCache.removeAll() } }
    /// Path → owner per project, for the agent overlay (SM09).
    private(set) var ownership: [String: ArchitectureOwnershipIndex] = [:] { didSet { overlayCache.removeAll() } }
    /// FC1: an opened folder's file cards per project, laid out in its (grown) box,
    /// once its first page of files is in; and that listing (loading, failed, read).
    @Published private(set) var fileGrids: [String: ArchitectureFileGrid] = [:]
    @Published private(set) var folderFiles: [String: EntityFilesListing] = [:]
    /// The runtime lists a system's files (`architecture_files_v1`): only then does a
    /// folder with no systems inside open onto its files.
    @Published private(set) var folderFilesAvailable = false
    /// A folder's listing wants a page (`folderFileRequests`); the coordinator sends it.
    var onFolderFilesWant: (() -> Void)?
    /// LM8a: the whole map's files per project, the runtime's support for them
    /// (`whole_map_v1`), the code graph statuses, and the hook that sends a page.
    @Published private(set) var wholeFiles: [String: WholeMapFilesListing] = [:]
    @Published private(set) var wholeMapAvailable = false
    /// MS8: the level the user last chose for a project (nil: never chose; a
    /// project then opens on the whole map). Stored with the app's other
    /// preferences; the tests replace both.
    var storedLevel: (String) -> ArchitectureSceneLevel? = { id in
        (UserDefaults.standard.dictionary(forKey: "atlas.mapLevel.v1")?[id] as? String).flatMap(ArchitectureSceneLevel.init(rawValue:))
    }
    var storeLevel: (String, ArchitectureSceneLevel) -> Void = { id, level in
        var levels = UserDefaults.standard.dictionary(forKey: "atlas.mapLevel.v1") ?? [:]
        levels[id] = level.rawValue
        UserDefaults.standard.set(levels, forKey: "atlas.mapLevel.v1")
    }
    /// MS8: projects whose map opened before the runtime said it has a whole
    /// map: they switch to it once it does (unless the user chose meanwhile).
    private var awaitingWhole: Set<String> = []
    /// MS8 review: projects put on the whole map by default since the store last
    /// looked: their saved cameras (the card overview's) are dropped so the
    /// canvas fits the whole map.
    private var defaulted: Set<String> = []
    func takeDefaulted() -> Set<String> {
        defer { defaulted.removeAll() }
        return defaulted
    }
    /// MS8 review: whether a project is on the canvas (all of them in the all-
    /// projects view; one in a project's). Whole-map reads run only for those.
    var isShown: (String) -> Bool = { _ in true }
    /// The canvas's scope changed: projects coming into view start their reads.
    func shownChanged() {
        for id in navigation.keys.sorted() { updateWholeFiles(id); updateWholeLive(id); wantEdgeSummary(id); wantCommunities(id) }
    }
    private(set) var codeGraph: [String: CodeGraphStatus]?
    /// N2: the last statuses an activity page carried, so a page failing (or
    /// the indexer child recycled) never turns the whole map's line into an error.
    private var lastCodeGraph: [String: CodeGraphStatus] = [:]
    /// N2: each shown whole map's load: its line, with numbers, in its own
    /// object; its kind here, published only when it changes (the canvas's word
    /// inside frames waiting for tiles).
    let wholeLoadModel = WholeMapLoadModel()
    @Published private(set) var wholeLoadKinds: [String: WholeMapLoad.Kind] = [:]
    /// LM8b: each whole map's tiles, and the file set they index (the one the
    /// layout was sized by, which a newer read doesn't replace until relaid out).
    @Published private(set) var tiles: [String: WholeMapTiles] = [:]
    private(set) var tileFiles: [String: WholeMapFileSet] = [:]
    /// LM9a: each whole map's task overlays, the runtime's support for them, the
    /// tiles they mark (project → frame → marks), and the hook that sends a read.
    @Published private(set) var wholeLive: [String: WholeMapLiveListing] = [:]
    @Published private(set) var wholeLiveAvailable = false
    @Published private(set) var liveMarks: [String: [String: [LiveMark]]] = [:]
    /// CO4b: the tiles two tasks or more changed (project → frame → tiles), built
    /// with the marks; their frames are outlined in amber.
    @Published private(set) var sharedTiles: [String: [String: Set<Int>]] = [:]
    var onWholeLiveWant: (() -> Void)?
    /// Each tiles' path locator (built with the tiles, off the main actor).
    private(set) var tileLocators: [String: WholeMapPathLocator] = [:]
    /// LM8d: each whole map's edges among the frames in view, and the hook that sends a request.
    @Published private(set) var wholeEdges: [String: WholeMapEdgeListing] = [:]
    var onWholeEdgesWant: (() -> Void)?
    /// MS6: each whole map's bundles (the summary, and its frame pairs for the
    /// laid-out scene), and the hook that sends a request.
    private(set) var edgeSummaries: [String: WholeMapSummaryListing] = [:]
    /// MS7: each whole map's last packing order, kept by the next layout while
    /// it is about as good, so nothing jumps.
    private var wholeOrders: [String: WholeSceneLayout.Order] = [:]
    @Published private(set) var bundles: [String: WholeMapBundleSet] = [:]
    var onEdgeSummaryWant: (() -> Void)?
    /// MS10: the projects whose whole map is coloured by community (the user's
    /// choice, stored like the level), and each one's communities.
    @Published private(set) var communityLens: Set<String> = []
    @Published private(set) var communities: [String: WholeMapCommunities] = [:]
    private var communityAsked: [String: WholeMapCommunitiesRequest] = [:]
    private var communityAttempts: [String: Int] = [:]
    private var communityFailed: Set<String> = []
    private var communityFailures: [String: Int] = [:]
    private var communityRetries: [String: Task<Void, Never>] = [:]
    var storedLens: (String) -> Bool = { id in
        (UserDefaults.standard.dictionary(forKey: "atlas.mapCommunities.v1")?[id] as? Bool) ?? false
    }
    var storeLens: (String, Bool) -> Void = { id, on in
        var lenses = UserDefaults.standard.dictionary(forKey: "atlas.mapCommunities.v1") ?? [:]
        lenses[id] = on
        UserDefaults.standard.set(lenses, forKey: "atlas.mapCommunities.v1")
    }
    private var summaryRetries: [String: Task<Void, Never>] = [:]
    var onWholeFilesWant: (() -> Void)?
    /// LM8a review: how long after the n-th failed read in a row it is made again
    /// (2, 6, 18, 54 s, then each minute); the tests shorten it.
    var wholeRetryDelay: (Int) -> Duration = { n in .seconds(min(60, 2 * [1, 3, 9, 27, 81][min(n, 5) - 1])) }
    private var wholeRetries: [String: Task<Void, Never>] = [:]
    private var publicationIDs: [String: String] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var tokens: [String: Int] = [:]
    /// Relayouts started per project (the tests check a frame step starts none).
    private(set) var relayouts: [String: Int] = [:]
    private(set) var layouts: ArchitectureSceneLayouts

    init(layouts: ArchitectureSceneLayouts = ArchitectureSceneLayouts(engine: NativeSceneLayout(), store: nil)) {
        self.layouts = layouts
    }

    /// Where layout fallbacks are reported (P0.16): the store points it at the task
    /// service's log once connected.
    let fallbackLog = LayoutFallbackLog()

    /// The app's engine (ELK through the helper, native fallback, each fallback
    /// logged) and the presentation document under the data directory.
    func configure(dataDirectory: URL) {
        let log = fallbackLog
        layouts = ArchitectureSceneLayouts(engine: FallbackSceneLayout.embedded(onFallback: { log.report($0) }),
                                           store: ArchitectureGeometryStore(dataDirectory: dataDirectory))
        for id in projections.keys { relayout(id) }
    }

    func projection(_ projectID: String) -> ArchitectureProjection? { projections[projectID] }

    /// The systems of a project's overview, for the navigator (UI8), in the
    /// overview's context and lens; computed once per publication and view.
    private var overviewCache: [String: (key: String, cards: [ArchitectureCard])] = [:]
    func overviewSystems(_ projectID: String) -> [ArchitectureCard] {
        guard let projection = projections[projectID], let publication = publicationIDs[projectID] else { return [] }
        let home = navigation[projectID]?.stack.first ?? ArchitectureSceneRequest()
        let key = "\(publication)|\(home.contextID ?? "")|\(home.lens)"
        if let cached = overviewCache[projectID], cached.key == key { return cached.cards }
        let cards = projection.scene(ArchitectureSceneRequest(contextID: home.contextID, lens: home.lens)).cards
        overviewCache[projectID] = (key, cards)
        return cards
    }
    func request(_ projectID: String) -> ArchitectureSceneRequest? { navigation[projectID]?.current }

    /// New publications (by project): rebuilds changed projections, reconciles each
    /// project's path and lays out its current scene, the `visible` project's first
    /// (P0.16: the layout helper takes them in order). Projects without a
    /// publication keep nothing.
    func update(publications: [String: ArchitecturePublication], visible: String? = nil) {
        let ordered = publications.sorted { ($0.key == visible ? 0 : 1, $0.key) < ($1.key == visible ? 0 : 1, $1.key) }
        for (id, publication) in ordered where publicationIDs[id] != publication.publicationID {
            publicationIDs[id] = publication.publicationID
            let projection = ArchitectureProjection(publication)
            projections[id] = projection
            ownership[id] = ArchitectureOwnershipIndex(publication)
            let opened = navigation[id] == nil
            var path = navigation[id] ?? ArchitectureMapNavigation(overview: .initialOverview(publication))
            path.reconcile(with: projection)
            // MS8: a project opens on the whole map unless the user chose the
            // systems map for it.
            // MS10: the community colouring chosen for it before.
            if opened, storedLens(id) { communityLens.insert(id) }
            let stored = opened ? storedLevel(id) : nil
            if opened, stored ?? .whole == .whole {
                if wholeMapAvailable {
                    path.setLevel(.whole, opening: projection)
                    // The first time only: stored, so a later launch keeps its camera.
                    if stored == nil { defaulted.insert(id); storeLevel(id, .whole) }
                } else {
                    awaitingWhole.insert(id)
                }
            }
            navigation[id] = path
            relayout(id)
        }
    }

    private var prunedStoredGeometry = false

    /// Once per launch, from the runtime's authoritative project list: deletes
    /// geometry files of projects removed while Atlas was closed (CL4).
    func pruneStoredGeometry(keeping projectIDs: Set<String>) {
        guard !prunedStoredGeometry else { return }
        prunedStoredGeometry = true
        let layouts = self.layouts
        Task { await layouts.prune(keeping: projectIDs) }
    }

    /// Drops removed projects, including their cached geometry.
    func retain(projectIDs: Set<String>) {
        for id in Set(projections.keys).union(navigation.keys).subtracting(projectIDs) {
            tasks[id]?.cancel(); tasks[id] = nil
            tokens[id] = (tokens[id] ?? 0) &+ 1
            projections[id] = nil; ownership[id] = nil; publicationIDs[id] = nil; navigation[id] = nil; laidOut[id] = nil; layoutErrors[id] = nil
            awaitingWhole.remove(id)
            fileGrids[id] = nil; folderFiles[id] = nil; wholeFiles[id] = nil; tiles[id] = nil; tileFiles[id] = nil; wholeEdges[id] = nil
            wholeLoadModel.set(id, nil); wholeLoadKinds[id] = nil; lastCodeGraph[id] = nil
            wholeLive[id] = nil; liveMarks[id] = nil; sharedTiles[id] = nil; tileLocators[id] = nil
            wholeLiveRetries[id]?.cancel(); wholeLiveRetries[id] = nil; markTokens[id] = nil
            wholeRetries[id]?.cancel(); wholeRetries[id] = nil
            summaryRetries[id]?.cancel(); summaryRetries[id] = nil; edgeSummaries[id] = nil; bundles[id] = nil
            communityLens.remove(id); communities[id] = nil; communityAsked[id] = nil; communityAttempts[id] = nil; communityFailed.remove(id)
            communityFailures[id] = nil; communityRetries[id]?.cancel(); communityRetries[id] = nil; wholeOrders[id] = nil
            connectionCounts[id] = nil
            outlineRows[id] = nil; outlineTargets[id] = nil; overviewCache[id] = nil
            let layouts = self.layouts
            Task { await layouts.forget(projectID: id) }
        }
    }

    // MARK: Navigation

    /// Enters exactly this entity's focus scene (breadcrumbs, reveal); on the
    /// whole map, puts the camera on its frame instead (LM7b review).
    func enter(projectID: String, entityID: String) {
        if navigation[projectID]?.level == .whole { drill(projectID: projectID, entityID: entityID); return }
        navigate(projectID) { $0.enter(entityID) }
    }

    /// LM7b: the whole-map frame standing for an entity: its own frame, else its
    /// group, else that of its nearest ancestor with one.
    func frameNode(projectID: String, entityID: String) -> String? {
        guard let scene = laidOut[projectID]?.scene, !scene.frames.isEmpty else { return nil }
        func node(_ id: String) -> String? {
            scene.frames.first { $0.entityID == id && $0.role == .entity }?.nodeID
                ?? scene.frames.first { $0.entityID == id && $0.role == .group }?.nodeID
        }
        if let found = node(entityID) { return found }
        guard let projection = projections[projectID], let request = navigation[projectID]?.current else { return nil }
        return projection.ancestors(of: entityID, request: request).lazy.compactMap(node).first
    }

    /// LM7b: on the whole map, opening, entering or revealing an entity puts the
    /// camera on its frame; true when there was one.
    @discardableResult func drill(projectID: String, entityID: String) -> Bool {
        guard let node = frameNode(projectID: projectID, entityID: entityID) else { return false }
        enterFrame(projectID: projectID, nodeID: node)
        return true
    }

    /// Opens a card (double-click, Return, Open, the outline): an inside holding
    /// one card opens that card's inside instead (SM23). On the whole map, its frame.
    func open(projectID: String, entityID: String) {
        if navigation[projectID]?.level == .whole { drill(projectID: projectID, entityID: entityID); return }
        let target = projections[projectID].flatMap { projection in
            navigation[projectID].map { projection.enterTarget(entityID, request: $0.current) }
        } ?? entityID
        navigate(projectID) { $0.enter(target) }
    }
    func back(projectID: String) { navigate(projectID) { _ = $0.back() } }
    func home(projectID: String) { navigate(projectID) { $0.home() } }
    func setLens(projectID: String, _ lens: ArchitectureLens) { navigate(projectID) { $0.setLens(lens) } }
    func setContext(projectID: String, _ contextID: String?) {
        let projection = projections[projectID]
        navigate(projectID) { $0.setContext(contextID, opening: projection) }
    }
    /// LM7b: shows the whole map, or the systems map again (`chooseLevel` is the
    /// user's choice, remembered).
    /// MS8: the user's choice of level for a project: shown, and remembered.
    func chooseLevel(projectID: String, _ level: ArchitectureSceneLevel) {
        awaitingWhole.remove(projectID)
        storeLevel(projectID, level)
        setLevel(projectID: projectID, level)
    }

    func setLevel(projectID: String, _ level: ArchitectureSceneLevel) {
        let projection = projections[projectID]
        navigate(projectID) { $0.setLevel(level, opening: projection) }
    }
    /// LM7b: puts the camera on a frame of the whole map (its group, then it);
    /// the frame it is on already is aimed at again (a double-click after panning).
    func enterFrame(projectID: String, nodeID: String) {
        guard let frame = frame(projectID: projectID, nodeID: nodeID) else { return }
        let path = frame.groupNodeID.map { [$0, nodeID] } ?? [nodeID]
        if navigation[projectID]?.frames == path { stepFrame(projectID); return }
        navigate(projectID) { $0.enterFrame(path) }
    }

    /// LM7b review: a frame step the user took (a drill, Back, a breadcrumb, Home,
    /// the outline), for the canvas to aim the camera; a new map dropping a frame
    /// is none.
    struct FrameStep: Equatable { let projectID: String; let serial: Int }
    @Published private(set) var frameStep = FrameStep(projectID: "", serial: 0)
    private func stepFrame(_ projectID: String) { frameStep = FrameStep(projectID: projectID, serial: frameStep.serial + 1) }
    /// A frame of the project's whole scene.
    func frame(projectID: String, nodeID: String) -> ArchitectureFrame? {
        laidOut[projectID]?.scene.frames.first { $0.nodeID == nodeID }
    }
    /// The frame the camera is on, in the scene's coordinates.
    func currentFrame(projectID: String) -> (frame: ArchitectureFrame, rect: SceneRect)? {
        guard let node = navigation[projectID]?.currentFrame, let laidOut = laidOut[projectID],
              let frame = laidOut.scene.frames.first(where: { $0.nodeID == node }),
              let rect = laidOut.geometry.nodes.first(where: { $0.id == node })?.frame else { return nil }
        return (frame, rect)
    }

    private func navigate(_ projectID: String, _ change: (inout ArchitectureMapNavigation) -> Void) {
        guard var path = navigation[projectID] else { return }
        let before = path
        change(&path)
        guard path != before else { return }
        navigation[projectID] = path
        if path.level != before.level { updateWholeFiles(projectID); updateWholeLive(projectID) }
        // A frame step is a camera move on the same scene (LM7b).
        if path.current != before.current { relayout(projectID) } else if path.frames != before.frames { stepFrame(projectID) }
    }

    /// Projects and lays out the current scene off the main actor. Only the latest
    /// request per project is applied.
    private func relayout(_ projectID: String) {
        guard let projection = projections[projectID], let request = navigation[projectID]?.current else { return }
        // LM8a: the whole map is sized by the code graph's files once a set is in.
        let fileSet = request.level == .whole ? wholeFiles[projectID]?.shown : nil
        let fileCounts = fileSet?.counts
        // MS7: connected systems placed together. The last summary of any revision
        // weighs the layout (its pairs fold through this scene's frames), so a new
        // file set laid out before its own summary doesn't jump (MS7 review).
        let summary = edgeSummaries[projectID]?.summary
        let anchor = wholeOrders[projectID]
        tasks[projectID]?.cancel()
        relayouts[projectID, default: 0] += 1
        let token = (tokens[projectID] ?? 0) &+ 1
        tokens[projectID] = token
        let layouts = self.layouts
        tasks[projectID] = Task { [weak self] in
            var order: WholeSceneLayout.Order?
            let (result, rows, targets, counts, tiles, locator, packed) = await Task.detached(priority: .userInitiated) {
                () -> (Result<ArchitectureLaidOutScene, any Error>, [ArchitectureOutlineRow], [String: String], ArchitectureConnectionCounts,
                       WholeMapTiles?, WholeMapPathLocator?, WholeSceneLayout.Order?) in
                let scene = request.level == .whole ? projection.scene(request, fileCounts: fileCounts) : projection.scene(request)
                // LM7b: the whole map packs in under a millisecond: no helper, no cache.
                if request.level == .whole {
                    let counts = projection.connectionCounts(request, scene: scene)
                    let (rows, targets) = Self.wholeOutline(scene, projectID: projectID)
                    do {
                        let weights = summary?.frameWeights(frameByOwner: scene.frameByOwner) ?? [:]
                        let (geometry, order) = try WholeSceneLayout.layout(scene.input, weights: weights, anchor: anchor)
                        // LM8b: the files as tiles in the frames the set sized.
                        let tiles = fileSet.map { WholeMapTiles(scene: scene, geometry: geometry, files: $0) }
                        // LM9a: the tasks' changed paths find their tiles through it.
                        let locator = fileSet.map(WholeMapPathLocator.init)
                        return (.success(ArchitectureLaidOutScene(scene: scene, geometry: geometry)), rows, targets, counts, tiles, locator,
                                weights.isEmpty && anchor == nil ? nil : order)
                    } catch { return (.failure(error), rows, targets, counts, nil, nil, nil) }
                }
                let counts = projection.connectionCounts(request, scene: scene)
                let (rows, targets) = Self.outline(projection.outline(request, scene: scene), projection: projection, projectID: projectID)
                do {
                    var laidOut = try await layouts.layout(scene, projectID: projectID)
                    // An opened folder with only files inside: its box grows to hold their cards (FC1).
                    if let folder = ArchitectureFileGrid.folder(scene, projection: projection) {
                        laidOut = ArchitectureFileGrid.fitting(laidOut, fileCount: Int(clamping: folder.fileCount ?? 0))
                    }
                    return (.success(laidOut), rows, targets, counts, nil, nil, nil)
                }
                catch { return (.failure(error), rows, targets, counts, nil, nil, nil) }
            }.value
            order = packed
            guard let self, self.tokens[projectID] == token else { return }
            switch result {
            case .success(let scene):
                if let order { self.wholeOrders[projectID] = order }
                self.laidOut[projectID] = scene; self.layoutErrors[projectID] = nil
                if !scene.scene.frames.isEmpty {
                    self.navigation[projectID]?.keepFrames(Set(scene.scene.frames.map(\.nodeID)))
                }
                self.outlineRows[projectID] = rows; self.outlineTargets[projectID] = targets
                self.connectionCounts[projectID] = counts
                if self.tiles[projectID] != tiles { self.tiles[projectID] = tiles; self.tilesSerial &+= 1 }
                if tiles != nil { self.tileFiles[projectID] = fileSet } else { self.tileFiles[projectID] = nil }
                self.tileLocators[projectID] = tiles != nil ? locator : nil
                // N2: the tiles drawn end the whole map's "Reading" in the same pass.
                self.updateLoad(projectID)
                self.rebuildLiveMarks(projectID)
                // Edges are file indexes of one revision: another set (or none) drops them.
                if let listing = self.wholeEdges[projectID], tiles == nil || listing.shownFor.map({ $0.revision != fileSet?.revision }) == true {
                    self.wholeEdges[projectID] = nil
                }
                // MS6: the bundles follow the layout and the file set.
                self.rebuildBundles(projectID)
                self.wantEdgeSummary(projectID)
                self.wantCommunities(projectID)
                self.updateFolderFiles(projectID)
            case .failure(let error):
                self.layoutErrors[projectID] = String(describing: error).prefix(512).description
                self.updateLoad(projectID)
            }
        }
    }

    /// LM7b review: the whole map's outline (its keyboard and VoiceOver route):
    /// each group with its frames, and the entity each row selects.
    nonisolated static func wholeOutline(_ scene: ArchitectureScene, projectID: String)
        -> ([ArchitectureOutlineRow], [String: String]) {
        var targets = [String: String]()
        func detail(_ files: Int) -> String { files == 1 ? "1 file" : "\(files.formatted()) files" }
        let rows = scene.frames.filter { $0.role == .group }.map { group -> ArchitectureOutlineRow in
            let children = scene.frames.filter { $0.groupNodeID == group.nodeID }.map { frame -> ArchitectureOutlineRow in
                let id = "\(projectID)|frame|\(frame.nodeID)"
                targets[id] = frame.entityID
                return ArchitectureOutlineRow(id: id, entityID: frame.entityID, title: frame.title, detail: detail(frame.files), children: nil)
            }
            let id = "\(projectID)|frame|\(group.nodeID)"
            targets[id] = group.entityID
            return ArchitectureOutlineRow(id: id, entityID: group.entityID, title: group.title, detail: detail(group.files),
                                          children: children.isEmpty ? nil : children)
        }
        return (rows, targets)
    }

    /// Outline rows for a scene: each entity with its children and up to 50
    /// connections per entity, and every row's entity.
    nonisolated static func outline(_ outline: ArchitectureOutline, projection: ArchitectureProjection,
                                    projectID: String) -> ([ArchitectureOutlineRow], [String: String]) {
        var targets = [String: String]()
        func row(_ item: ArchitectureOutlineItem, depth: Int) -> ArchitectureOutlineRow {
            let connections = item.relations.prefix(50).map { relation -> ArchitectureOutlineRow in
                let id = "\(projectID)|r|\(item.entityID)|\(relation.relationID)|\(relation.outgoing)"
                targets[id] = relation.otherID
                return ArchitectureOutlineRow(id: id, entityID: relation.otherID,
                    title: "\(relation.outgoing ? "→" : "←") \(projection.entities[relation.otherID]?.name ?? relation.otherID)",
                    detail: relation.label, children: nil)
            }
            let children = depth < 12 ? item.children.map { row($0, depth: depth + 1) } : []
            let all = children + connections
            let id = "\(projectID)|e|\(item.entityID)"
            targets[id] = item.entityID
            return ArchitectureOutlineRow(id: id, entityID: item.entityID, title: item.name,
                                          detail: ArchitectureProjection.kindLabel(item.kind), children: all.isEmpty ? nil : all)
        }
        let rows = (outline.roots + outline.unplaced).map { row($0, depth: 0) }
        return (rows, targets)
    }

    /// The entity an outline row selects, in any project.
    func outlineTarget(_ rowID: String) -> (projectID: String, entityID: String)? {
        for (project, targets) in outlineTargets { if let entity = targets[rowID] { return (project, entity) } }
        return nil
    }

    // MARK: File cards (FC1)

    /// Whether a drawn card opens: it has parts, or it is a folder with files and no
    /// systems inside (its inside is its files) and the runtime can list them.
    func canOpen(_ card: ArchitectureCard, projectID: String) -> Bool {
        if !card.previews.isEmpty || !card.hidden.isEmpty { return true }
        guard folderFilesAvailable, card.kind == .sourceGroup, let entity = projections[projectID]?.entities[card.entityID] else { return false }
        return ArchitectureFileGrid.opensToFiles(entity)
    }
    /// The same for an entity the current scene draws as a card.
    func canOpen(projectID: String, entityID: String) -> Bool {
        if navigation[projectID]?.level == .whole { return frameNode(projectID: projectID, entityID: entityID) != nil }
        guard let card = laidOut[projectID]?.scene.cards.first(where: { $0.entityID == entityID }) else { return false }
        return canOpen(card, projectID: projectID)
    }

    /// The folder whose files a project's current scene shows, if it is one.
    func openFolder(_ projectID: String) -> ArchitectureEntity? {
        guard let scene = laidOut[projectID]?.scene, let projection = projections[projectID] else { return nil }
        return ArchitectureFileGrid.folder(scene, projection: projection)
    }

    /// The pages the opened folders want, for the coordinator to send.
    var folderFileRequests: [EntityFilesRequest] {
        folderFiles.keys.sorted().compactMap { folderFiles[$0]?.requested }
    }

    /// After a layout: an opened folder of files keeps its listing when it is the same
    /// folder of the same publication, otherwise asks for its first page (a new
    /// publication or opening it again reads it again; nothing is read by itself).
    /// Any other scene drops the listing and its cards.
    private func updateFolderFiles(_ projectID: String) {
        guard folderFilesAvailable, let folder = openFolder(projectID), let publication = publicationIDs[projectID] else {
            if folderFiles[projectID] != nil { folderFiles[projectID] = nil }
            if fileGrids[projectID] != nil { fileGrids[projectID] = nil }
            return
        }
        if let listing = folderFiles[projectID], listing.matches(projectID: projectID, publicationID: publication, entityID: folder.id) {
            rebuildFileGrid(projectID)
            return
        }
        folderFiles[projectID] = EntityFilesListing(projectID: projectID, publicationID: publication, entityID: folder.id)
        fileGrids[projectID] = nil
        onFolderFilesWant?()
    }

    /// The cards for the files read so far, in the folder's box. Built once per layout
    /// or reply, never per frame.
    private func rebuildFileGrid(_ projectID: String) {
        guard let listing = folderFiles[projectID], listing.pagesRead > 0, let folder = openFolder(projectID),
              let laidOut = laidOut[projectID], let group = laidOut.scene.group, let frame = laidOut.frames[group.nodeID] else {
            if fileGrids[projectID] != nil { fileGrids[projectID] = nil }
            return
        }
        let grid = ArchitectureFileGrid(frame: frame, files: ArchitectureFileGrid.files(listing.files),
                                        total: folder.fileCount.map { Int(clamping: $0) }, more: listing.nextCursor != nil)
        if fileGrids[projectID] != grid { fileGrids[projectID] = grid }
    }

    /// A page's reply: kept when it answers what a folder asked for; a late one is dropped.
    func applyFolderFiles(_ page: ArchitectureEntityFiles, for request: EntityFilesRequest) {
        guard var listing = folderFiles[request.projectID], listing.apply(page, for: request) else { return }
        folderFiles[request.projectID] = listing
        rebuildFileGrid(request.projectID)
    }
    func failFolderFiles(code: String?, detail: String, for request: EntityFilesRequest) {
        guard var listing = folderFiles[request.projectID], listing.fail(code: code, detail: detail, for: request) else { return }
        folderFiles[request.projectID] = listing
    }
    /// Try Again on a folder whose files couldn't be listed.
    func retryFolderFiles(_ projectID: String) {
        guard var listing = folderFiles[projectID], listing.retry() else { return }
        folderFiles[projectID] = listing
        onFolderFilesWant?()
    }
    /// The runtime's support arrived (or went): a folder already open reads its files.
    func setFolderFilesAvailable(_ available: Bool) {
        guard folderFilesAvailable != available else { return }
        folderFilesAvailable = available
        for id in laidOut.keys { updateFolderFiles(id) }
    }

    // MARK: The whole map's files (LM8a)

    /// The pages the whole map wants, for the coordinator to send.
    var wholeFileRequests: [WholeMapFilesRequest] { wholeFiles.keys.sorted().compactMap { wholeFiles[$0]?.requested } }

    /// The runtime's support arrived (or went): a whole map shown reads its files.
    func setWholeMapAvailable(_ available: Bool) {
        guard wholeMapAvailable != available else { return }
        wholeMapAvailable = available
        // MS8: maps that opened before it was known switch to the whole map once.
        if available {
            for id in awaitingWhole.sorted() where navigation[id]?.level != .whole {
                setLevel(projectID: id, .whole)
                if storedLevel(id) == nil { defaulted.insert(id); storeLevel(id, .whole) }
            }
            awaitingWhole.removeAll()
        }
        for id in navigation.keys.sorted() { updateWholeFiles(id) }
    }

    /// Each activity page's code graph statuses (nil: none came, or the page failed).
    func adoptCodeGraph(_ statuses: [String: CodeGraphStatus]?) {
        guard codeGraph != statuses else { return }
        codeGraph = statuses
        if let statuses { lastCodeGraph = statuses }
        for id in navigation.keys.sorted() { updateWholeFiles(id); updateWholeLive(id) }
    }

    /// N2: what the project's whole map says while it waits for its tiles.
    private func updateLoad(_ projectID: String) {
        var load: WholeMapLoad? = if wholeMapAvailable, let projection = projections[projectID], navigation[projectID]?.level == .whole,
            isShown(projectID) {
            WholeMapLoad.of(status: codeGraph == nil ? lastCodeGraph[projectID] : codeGraph?[projectID],
                            listing: wholeFiles[projectID], tilesShown: tileFiles[projectID].map { !$0.files.isEmpty } ?? false,
                            complete: projection.publication.tier == .full)
        } else { nil }
        // N2 review: a set read whose layout failed never becomes tiles: the
        // header says the layout failed, the frames nothing.
        if load?.kind == .reading, layoutErrors[projectID] != nil, wholeFiles[projectID]?.requested == nil { load = nil }
        wholeLoadModel.set(projectID, load)
        if wholeLoadKinds[projectID] != load?.kind { wholeLoadKinds[projectID] = load?.kind }
    }

    /// Reads a project's files while its whole map is shown: once, then again
    /// after each finished build of its code graph. While a build runs (or is
    /// queued or paused), the last set stays and nothing is read; with no status
    /// at all (an older page, a failed one) the files are read once.
    private func updateWholeFiles(_ projectID: String) {
        var listing = wholeFiles[projectID] ?? WholeMapFilesListing()
        defer { store(listing, projectID) }
        guard wholeMapAvailable, projections[projectID] != nil, navigation[projectID]?.level == .whole, isShown(projectID) else {
            // Not shown: a read in progress stops, and a read that stopped or failed
            // is made again on coming back; the last complete set is kept.
            wholeRetries[projectID]?.cancel(); wholeRetries[projectID] = nil
            if listing.requested != nil || listing.failure != nil {
                listing.requested = nil; listing.reading = nil; listing.readFor = nil; listing.read = false
            }
            return
        }
        guard listing.requested == nil else { return }
        // The base's status only: the tasks' overlays moving never reads the files again (LM9a).
        let status = codeGraph?[projectID]?.filesKey
        if let status {
            // Once per status; a build in progress (or queued, or paused) keeps the set.
            guard status != listing.readFor || !listing.read, status.finished || status.state == "failed" else { return }
            if status != listing.readFor { listing.failures = 0 }
            listing.failure = nil; listing.restarts = 0
        } else {
            // No status (an older page, or the activity feed failing): read once, and
            // a set already read stays until a status says the base changed.
            guard !listing.read else { return }
        }
        listing.readFor = status
        listing.read = true
        start(&listing, projectID)
    }

    private func start(_ listing: inout WholeMapFilesListing, _ projectID: String) {
        wholeRetries[projectID]?.cancel(); wholeRetries[projectID] = nil
        listing.attempt += 1
        listing.reading = nil
        listing.answered = nil
        listing.requested = WholeMapFilesRequest(projectID: projectID, cursor: nil, attempt: listing.attempt)
    }

    /// Keeps a listing, then lets the coordinator send a page it now asks for.
    private func store(_ listing: WholeMapFilesListing, _ projectID: String) {
        let asked = wholeFiles[projectID]?.requested
        if wholeFiles[projectID] != listing { wholeFiles[projectID] = listing }
        updateLoad(projectID)
        if let wanted = listing.requested, wanted != asked { onWholeFilesWant?() }
    }

    /// A page's reply: the next page is asked for until the set is complete, which
    /// then sizes the whole map. A reply nobody waits for is dropped; a base still
    /// building keeps the last set (its status will finish and read again).
    func applyWholeFiles(_ page: WholeMapFiles, for request: WholeMapFilesRequest) {
        guard var listing = wholeFiles[request.projectID], listing.requested == request else { return }
        var resize = false
        // Stored first: the relayout sizes the map from the stored set.
        defer {
            store(listing, request.projectID)
            if resize, navigation[request.projectID]?.level == .whole { relayout(request.projectID) }
            // A build that finished while this read ran is read next.
            if listing.requested == nil { updateWholeFiles(request.projectID) }
        }
        listing.requested = nil
        if page.status == "none" {
            resize = listing.shown != nil
            listing.shown = nil; listing.reading = nil; listing.answered = "none"
            return
        }
        guard page.status != "building" else { listing.reading = nil; listing.answered = "building"; return }
        if request.cursor == nil {
            listing.reading = WholeMapFileSet(page)
        } else if var reading = listing.reading, reading.append(page) {
            listing.reading = reading
        } else {
            listing.reading = nil
        }
        guard let reading = listing.reading else {
            // A page that doesn't continue the set: the base moved; read it again.
            restart(&listing, request.projectID)
            return
        }
        if reading.complete {
            resize = listing.shown != reading
            listing.shown = reading; listing.reading = nil; listing.restarts = 0; listing.failures = 0; listing.failure = nil
        } else if let cursor = reading.nextCursor {
            listing.requested = WholeMapFilesRequest(projectID: request.projectID, cursor: cursor, attempt: request.attempt)
        }
    }

    func failWholeFiles(code: String?, detail: String, for request: WholeMapFilesRequest) {
        guard var listing = wholeFiles[request.projectID], listing.requested == request else { return }
        defer {
            store(listing, request.projectID)
            if listing.requested == nil { updateWholeFiles(request.projectID) }
        }
        listing.requested = nil
        listing.reading = nil
        // A cursor the base moved past: start over (a few times a status at most).
        if code == "invalid_cursor" { restart(&listing, request.projectID); return }
        // Anything else (the runtime busy, a timeout, a reconnect): read again later.
        retryLater(&listing, request.projectID, detail)
    }

    private func restart(_ listing: inout WholeMapFilesListing, _ projectID: String) {
        guard listing.restarts < 3 else {
            retryLater(&listing, projectID, "The project’s files kept changing while they were read.")
            return
        }
        listing.restarts += 1
        start(&listing, projectID)
    }

    /// LM8a review: a failed read is made again after a backoff, under the same
    /// status (a quiet repository may not build again for a long time).
    private func retryLater(_ listing: inout WholeMapFilesListing, _ projectID: String, _ detail: String) {
        listing.failure = detail
        listing.failures += 1
        let delay = wholeRetryDelay(listing.failures)
        wholeRetries[projectID]?.cancel()
        wholeRetries[projectID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.wholeRetries[projectID] = nil
            guard var listing = self.wholeFiles[projectID], listing.failure != nil, listing.requested == nil else { return }
            listing.read = false
            self.wholeFiles[projectID] = listing
            self.updateWholeFiles(projectID)
        }
    }

    /// LM8b: a tile at least this many points on screen can be picked (smaller
    /// ones are drawn as their frame's fill; a click there selects the frame).
    static let pickableTile = 6.0

    /// The file tile under a world point, when tiles are big enough to pick.
    func tileHit(_ point: GraphPoint, in blocks: [ArchitectureMapBlock], scale: Double)
        -> (projectID: String, frame: String, file: Int)? {
        for block in blocks where block.frame.contains(point) {
            guard let tiles = tiles[block.projectID] else { continue }
            let x = point.x - block.sceneOrigin.x, y = point.y - block.sceneOrigin.y
            for frame in tiles.frames.values where frame.grid.side * scale >= Self.pickableTile {
                let c = frame.grid.content
                guard x >= c.x, y >= c.y, x < c.maxX, y < c.maxY, let tile = frame.grid.index(atX: x, y: y) else { continue }
                return (block.projectID, frame.nodeID, Int(frame.files[tile]))
            }
        }
        return nil
    }

    /// N3: where a tile's file is, as an agent standing on it says it: its
    /// system's frame title, or, in a frame that isn't one system's own, the
    /// system and what in it holds the file: "App › Views" for a folded child
    /// system ("+3 more"), "App › Models" for the file's folder ("Files in App").
    func tilePlace(projectID: String, frameNode: String, file: Int) -> String? {
        guard let set = tileFiles[projectID], file >= 0, file < set.files.count else { return nil }
        let frame = laidOut[projectID]?.frameByNode[frameNode]
        if let frame, frame.role == .entity { return frame.title }
        let entities = projections[projectID]?.entities
        let system = frame.flatMap { entities?[$0.entityID]?.name }
        let inside: String? = if frame?.role == .more {
            set.runs.last { $0.first <= file }?.owner.flatMap { entities?[$0]?.name }
        } else {
            set.folders[set.files[file].folder].split(separator: "/").last.map(String.init)
        }
        switch (system, inside) {
        case let (system?, inside?) where inside != system: return "\(system) › \(inside)"
        case let (system?, _): return system
        case let (nil, inside?): return inside
        default: return frame?.title ?? set.files[file].name
        }
    }

    /// A tile's file as a selection (its owner's entity, or the frame's).
    func selection(forTile hit: (projectID: String, frame: String, file: Int)) -> WorkspaceSelection? {
        guard let set = tileFiles[hit.projectID], hit.file < set.files.count else { return nil }
        let owner = set.runs.last { $0.first <= hit.file }?.owner
            ?? laidOut[hit.projectID]?.scene.frames.first { $0.nodeID == hit.frame }?.entityID ?? ""
        return .file(projectID: hit.projectID, entityID: owner, path: Array(set.path(of: hit.file).utf8))
    }

    // MARK: The tasks' overlays on the whole map (LM9a)

    var wholeLiveRequests: [WholeMapLiveRequest] { wholeLive.keys.sorted().compactMap { wholeLive[$0]?.requested } }

    func setWholeLiveAvailable(_ available: Bool) {
        guard wholeLiveAvailable != available else { return }
        wholeLiveAvailable = available
        for id in navigation.keys.sorted() { updateWholeLive(id) }
    }

    /// Reads a shown whole map's overlays: once, then whenever its code graph
    /// says an overlay changed (`overlays`), one read at a time.
    private func updateWholeLive(_ projectID: String) {
        var listing = wholeLive[projectID] ?? WholeMapLiveListing()
        let asked = listing.requested
        defer {
            if wholeLive[projectID] != listing { wholeLive[projectID] = listing }
            if let wanted = listing.requested, wanted != asked { onWholeLiveWant?() }
        }
        guard wholeLiveAvailable, wholeMapAvailable, projections[projectID] != nil, navigation[projectID]?.level == .whole,
              isShown(projectID) else {
            listing.requested = nil
            return
        }
        let count = codeGraph?[projectID]?.overlays
        guard listing.requested == nil, !listing.read || count != listing.readFor else { return }
        listing.requestedFor = count
        listing.attempt += 1
        listing.requested = WholeMapLiveRequest(projectID: projectID, attempt: listing.attempt)
    }

    func applyWholeLive(_ live: WholeMapLive, for request: WholeMapLiveRequest) {
        guard var listing = wholeLive[request.projectID], listing.requested == request else { return }
        listing.requested = nil
        listing.live = live
        // Read now: this answer stands for the count it was asked for.
        listing.read = true
        listing.readFor = listing.requestedFor
        listing.failures = 0
        wholeLive[request.projectID] = listing
        rebuildLiveMarks(request.projectID)
        // A change counted while this read ran is read next.
        updateWholeLive(request.projectID)
    }

    /// LM9a review: how long after the n-th failed read in a row it is made again.
    var wholeLiveRetryDelay: (Int) -> Duration = { n in .seconds(min(60, 2 * [1, 3, 9, 27, 81][min(n, 5) - 1])) }
    private var wholeLiveRetries: [String: Task<Void, Never>] = [:]

    /// A failure: read again after a backoff (a quiet project may not change
    /// for a long time), or when the overlays next change.
    func failWholeLive(for request: WholeMapLiveRequest) {
        guard var listing = wholeLive[request.projectID], listing.requested == request else { return }
        listing.requested = nil
        listing.failures += 1
        wholeLive[request.projectID] = listing
        let delay = wholeLiveRetryDelay(listing.failures)
        let projectID = request.projectID
        wholeLiveRetries[projectID]?.cancel()
        wholeLiveRetries[projectID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.wholeLiveRetries[projectID] = nil
            guard var listing = self.wholeLive[projectID], listing.requested == nil else { return }
            listing.read = false
            self.wholeLive[projectID] = listing
            self.updateWholeLive(projectID)
        }
    }

    /// The tiles the tasks changed, by frame: a changed or deleted file of the
    /// set the tiles index (an added file has no tile yet). Built off the main
    /// actor (up to 50,000 paths, LM9a review); a newer build wins.
    private var markTokens: [String: Int] = [:]
    /// Mark builds still running.
    private var marksPending = 0
    private func rebuildLiveMarks(_ projectID: String) {
        let token = (markTokens[projectID] ?? 0) &+ 1
        markTokens[projectID] = token
        guard let live = wholeLive[projectID]?.live, let tiles = tiles[projectID], let set = tileFiles[projectID],
              let locator = tileLocators[projectID] else {
            if liveMarks[projectID] != nil { liveMarks[projectID] = nil }
            if sharedTiles[projectID] != nil { sharedTiles[projectID] = nil }
            return
        }
        marksPending += 1
        Task { [weak self] in
            defer { self?.marksPending -= 1 }
            let (marks, shared) = await Task.detached(priority: .userInitiated) { () -> ([String: [LiveMark]], [String: Set<Int>]) in
                var marks: [String: [LiveMark]] = [:]
                for session in live.sessions {
                    for (path, change) in session.files where change != .added {
                        guard let file = locator.index(of: path, in: set), let place = tiles.tile(ofFile: file) else { continue }
                        marks[place.frame, default: []].append(LiveMark(tile: place.tile, session: session.session, change: change))
                    }
                }
                // CO4b: a tile two tasks marked is a file both changed.
                var shared: [String: Set<Int>] = [:]
                for (frame, list) in marks {
                    var first: [Int: String] = [:]
                    for mark in list {
                        if let other = first[mark.tile] {
                            if other != mark.session { shared[frame, default: []].insert(mark.tile) }
                        } else {
                            first[mark.tile] = mark.session
                        }
                    }
                }
                return (marks, shared)
            }.value
            guard let self, self.markTokens[projectID] == token else { return }
            let next: [String: [LiveMark]]? = marks.isEmpty ? nil : marks
            if self.liveMarks[projectID] != next { self.liveMarks[projectID] = next }
            let nextShared: [String: Set<Int>]? = shared.isEmpty ? nil : shared
            if self.sharedTiles[projectID] != nextShared { self.sharedTiles[projectID] = nextShared }
        }
    }

    /// Lets the tests wait for the marks being built.
    func settleMarks() async {
        for _ in 0..<200 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
            if marksPending == 0 { return }
        }
    }

    // MARK: The whole map's edges (LM8d)

    /// The requests for the frames in view, for the coordinator to send.
    var wholeEdgeRequests: [WholeMapEdgesRequest] { wholeEdges.keys.sorted().compactMap { wholeEdges[$0]?.requested } }

    /// The canvas's frames in view whose tiles are big enough to show edges, most
    /// visible first: the edges among their owners' files are asked for once (each
    /// side of `project.map.edges` takes 64 owners; frames past that wait). No
    /// frames, no edges.
    func wantEdges(projectID: String, frames: [String]) {
        var listing = wholeEdges[projectID] ?? WholeMapEdgeListing()
        let asked = listing.requested
        defer {
            if wholeEdges[projectID] != listing { wholeEdges[projectID] = listing }
            if let wanted = listing.requested, wanted != asked { onWholeEdgesWant?() }
        }
        guard let tiles = tiles[projectID], let set = tileFiles[projectID] else { listing = WholeMapEdgeListing(); return }
        var owners = Set<String>()
        for frame in frames {
            let more = Set(tiles.owners[frame] ?? []).subtracting(owners)
            guard owners.count + more.count <= 64 else { continue }
            owners.formUnion(more)
        }
        let wanted = owners.sorted()
        guard !wanted.isEmpty else {
            listing.requested = nil; listing.edges = nil; listing.shownFor = nil
            return
        }
        if let shown = listing.shownFor, shown.owners == wanted, shown.revision == set.revision, !listing.failed { listing.requested = nil; return }
        if let asking = listing.requested, asking.owners == wanted, asking.revision == set.revision { return }
        listing.attempt += 1
        listing.failed = false
        listing.requested = WholeMapEdgesRequest(projectID: projectID, revision: set.revision, owners: wanted, attempt: listing.attempt)
    }

    /// A reply: kept when it answers the request in flight, at the tiles' revision.
    func applyWholeEdges(_ edges: WholeMapEdges, for request: WholeMapEdgesRequest) {
        guard var listing = wholeEdges[request.projectID], listing.requested == request else { return }
        listing.requested = nil
        if edges.revision == request.revision, edges.revision == tileFiles[request.projectID]?.revision {
            listing.edges = edges
            listing.shownFor = request
        }
        wholeEdges[request.projectID] = listing
    }

    /// A failure: no edges for now; the next want (the camera resting) asks again.
    /// A moved base (`invalid_cursor`) waits for its files to be read again.
    func failWholeEdges(code: String?, for request: WholeMapEdgesRequest) {
        guard var listing = wholeEdges[request.projectID], listing.requested == request else { return }
        listing.requested = nil
        listing.failed = code != "invalid_cursor"
        wholeEdges[request.projectID] = listing
    }

    // MARK: The inspector's connections (MS9)

    /// The shown file set's edge summary, when it is current.
    func currentSummary(_ projectID: String) -> WholeMapEdgeSummary? {
        guard let summary = edgeSummaries[projectID]?.summary, summary.revision == tileFiles[projectID]?.revision else { return nil }
        return summary
    }
    /// The code graph revision of the shown file set (a file's edges are read at it).
    func wholeRevision(_ projectID: String) -> Int? { tileFiles[projectID]?.revision }

    /// MS9: how a count of connections reads ("1 import", "at least 12 imports").
    static func connectionText(_ count: Int, _ one: String, _ many: String, atLeast: Bool) -> String {
        (atLeast ? "at least " : "") + "\(count.formatted()) " + (count == 1 ? one : many)
    }

    // MARK: The whole map's communities (MS10)

    var communityRequests: [WholeMapCommunitiesRequest] { communityAsked.keys.sorted().compactMap { communityAsked[$0] } }

    /// Whether a project's whole map is coloured by community (stored per project).
    func colouredByCommunity(_ projectID: String) -> Bool {
        communityLens.contains(projectID)
    }

    /// The user's choice: shown, remembered, and the communities asked for.
    func setCommunityLens(projectID: String, _ on: Bool) {
        storeLens(projectID, on)
        if on { communityLens.insert(projectID); communityFailed.remove(projectID) } else { communityLens.remove(projectID) }
        wantCommunities(projectID)
    }

    /// Asks for the communities of the shown file set's revision while the lens is on.
    func wantCommunities(_ projectID: String) {
        guard isShown(projectID), colouredByCommunity(projectID), !communityFailed.contains(projectID),
              let revision = tileFiles[projectID]?.revision else { return }
        if communities[projectID]?.revision == revision || communityAsked[projectID]?.revision == revision { return }
        let attempt = (communityAttempts[projectID] ?? 0) + 1
        communityAttempts[projectID] = attempt
        communityAsked[projectID] = WholeMapCommunitiesRequest(projectID: projectID, revision: revision, attempt: attempt)
        onEdgeSummaryWant?()
    }

    func applyCommunities(_ found: WholeMapCommunities, for request: WholeMapCommunitiesRequest) {
        guard communityAsked[request.projectID] == request else { return }
        communityAsked[request.projectID] = nil
        communityFailures[request.projectID] = nil
        if found.revision == tileFiles[request.projectID]?.revision, communities[request.projectID] != found {
            communities[request.projectID] = found
        }
        wantCommunities(request.projectID)
    }

    /// A failure is retried with backoff, as the edge summary's (MS10 review); a
    /// runtime without the method isn't asked again until the lens is chosen
    /// again; a moved base waits for its files.
    func failCommunities(code: String?, for request: WholeMapCommunitiesRequest) {
        let projectID = request.projectID
        guard communityAsked[projectID] == request else { return }
        communityAsked[projectID] = nil
        if code == "invalid_cursor" { return }
        if code == "unsupported" { communityFailed.insert(projectID); return }
        let failures = (communityFailures[projectID] ?? 0) + 1
        communityFailures[projectID] = failures
        communityRetries[projectID]?.cancel()
        communityRetries[projectID] = Task { [weak self] in
            try? await Task.sleep(for: self?.wholeRetryDelay(failures) ?? .seconds(1))
            guard !Task.isCancelled else { return }
            self?.communityRetries[projectID] = nil
            self?.wantCommunities(projectID)
        }
    }

    /// N3: a community's name in the legend: its largest system by the files
    /// the whole map holds, among those with a frame (its title, distinct by
    /// path); the first such on a tie; else how many systems it has.
    func communityName(projectID: String, _ community: WholeMapCommunities.Community) -> String {
        let frames = laidOut[projectID]?.scene.frames.filter { $0.role == .entity || $0.role == .group } ?? []
        let titles = Dictionary(frames.map { ($0.entityID, $0.title) }, uniquingKeysWith: { a, _ in a })
        let counts = tileFiles[projectID]?.counts ?? wholeFiles[projectID]?.shown?.counts ?? [:]
        var best: (owner: String, files: Int)?
        for owner in community.owners where titles[owner] != nil {
            let files = counts[owner] ?? 0
            if best.map({ files > $0.files }) ?? true { best = (owner, files) }
        }
        let count = community.owners.count
        return best.flatMap { titles[$0.owner] } ?? (count == 1 ? "1 system" : "\(count) systems")
    }

    /// MS10: a community's colour, by rank (12 hues, then again).
    static func communityColor(_ rank: Int) -> Color {
        let hues: [Double] = [0.58, 0.08, 0.33, 0.92, 0.15, 0.48, 0.75, 0.0, 0.25, 0.65, 0.4, 0.83]
        return Color(hue: hues[rank % hues.count], saturation: 0.55, brightness: 0.85)
    }

    // MARK: The whole map's bundles (MS6)

    var wholeEdgeSummaryRequests: [WholeMapEdgeSummaryRequest] {
        edgeSummaries.keys.sorted().compactMap { edgeSummaries[$0]?.requested }
    }

    /// Asks for the bundles of the shown file set's revision, once (a failure
    /// asks again after the backoff).
    func wantEdgeSummary(_ projectID: String) {
        guard isShown(projectID), let revision = tileFiles[projectID]?.revision else { return }
        var listing = edgeSummaries[projectID] ?? WholeMapSummaryListing()
        if listing.summary?.revision == revision || listing.requested?.revision == revision || summaryRetries[projectID] != nil { return }
        listing.attempt += 1
        listing.requested = WholeMapEdgeSummaryRequest(projectID: projectID, revision: revision, attempt: listing.attempt)
        edgeSummaries[projectID] = listing
        onEdgeSummaryWant?()
    }

    func applyEdgeSummary(_ summary: WholeMapEdgeSummary, for request: WholeMapEdgeSummaryRequest) {
        guard var listing = edgeSummaries[request.projectID], listing.requested == request else { return }
        listing.requested = nil
        listing.failures = 0
        let fresh = listing.summary != summary
        if summary.revision == tileFiles[request.projectID]?.revision { listing.summary = summary }
        edgeSummaries[request.projectID] = listing
        rebuildBundles(request.projectID)
        // MS7: the whole map laid out again with its connections.
        if fresh, navigation[request.projectID]?.level == .whole { relayout(request.projectID) }
        wantEdgeSummary(request.projectID)
    }

    /// A failure: asked again after the backoff; a moved base (`invalid_cursor`)
    /// waits for its files to be read again.
    func failEdgeSummary(code: String?, for request: WholeMapEdgeSummaryRequest) {
        guard var listing = edgeSummaries[request.projectID], listing.requested == request else { return }
        listing.requested = nil
        edgeSummaries[request.projectID] = listing
        // A runtime without the method is never asked again (MS6 review).
        guard code != "invalid_cursor", code != "unsupported" else { return }
        listing.failures += 1
        edgeSummaries[request.projectID] = listing
        let delay = wholeRetryDelay(listing.failures)
        let projectID = request.projectID
        summaryRetries[projectID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.summaryRetries[projectID] = nil
            self?.wantEdgeSummary(projectID)
        }
    }

    /// The summary folded into the laid-out scene's frame pairs (only when either changes).
    private func rebuildBundles(_ projectID: String) {
        guard let summary = edgeSummaries[projectID]?.summary, summary.revision == tileFiles[projectID]?.revision,
              let scene = laidOut[projectID]?.scene, !scene.frames.isEmpty else {
            if bundles[projectID] != nil { bundles[projectID] = nil }
            return
        }
        let next = WholeMapBundleSet(summary, frameByOwner: scene.frameByOwner)
        if bundles[projectID] != next { bundles[projectID] = next }
    }

    /// LM8c: what a tile's hover label says: its name, its folder, and its
    /// language, lines and size when known.
    func tileDetails(projectID: String, file: Int) -> (name: String, folder: String, detail: String)? {
        guard let set = tileFiles[projectID], file >= 0, file < set.files.count else { return nil }
        let entry = set.files[file]
        var parts: [String] = []
        if let language = entry.language { parts.append(set.languages[language]) }
        if let lines = entry.lines { parts.append(lines == 1 ? "1 line" : "\(lines.formatted()) lines") }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
        let folder = set.folders[entry.folder]
        return (entry.name, folder.isEmpty ? "The repository’s top folder" : folder, parts.joined(separator: " · "))
    }

    /// The tile of the selected file, if the project's whole map draws it. The
    /// canvas asks every redraw: the answer is kept until the file or tiles change.
    func selectedTile(projectID: String, path: [UInt8]) -> (frame: String, tile: Int)? {
        guard let set = tileFiles[projectID], let tiles = tiles[projectID] else { return nil }
        let key = TileLookup.Key(projectID: projectID, path: path, serial: tilesSerial)
        if let lookup = tileLookup, lookup.key == key { return lookup.tile }
        let tile = set.index(ofPath: String(decoding: path, as: UTF8.self)).flatMap { tiles.tile(ofFile: $0) }
        tileLookup = TileLookup(key: key, tile: tile)
        return tile
    }
    private struct TileLookup {
        /// `serial` moves with every new set of tiles (LM8b review: a relayout can move
        /// owners between frames under the same revision).
        struct Key: Equatable { let projectID: String; let path: [UInt8]; let serial: Int }
        let key: Key
        let tile: (frame: String, tile: Int)?
    }
    private var tileLookup: TileLookup?
    /// Moves with every new set of tiles (the hover label checks it too).
    private(set) var tilesSerial = 0

    /// What a world point falls on among file cards.
    func fileHit(_ point: GraphPoint, in blocks: [ArchitectureMapBlock]) -> (projectID: String, entityID: String, hit: ArchitectureFileGrid.Hit)? {
        for block in blocks where block.frame.contains(point) {
            guard let grid = fileGrids[block.projectID], let entity = block.laidOut?.scene.group?.entityID else { continue }
            let local = GraphPoint(x: point.x - block.sceneOrigin.x, y: point.y - block.sceneOrigin.y)
            if let hit = grid.hit(local) { return (block.projectID, entity, hit) }
        }
        return nil
    }
    /// A file card selects its file; the overflow card selects the folder (its inspector
    /// lists every file).
    func selection(forFile hit: (projectID: String, entityID: String, hit: ArchitectureFileGrid.Hit)) -> WorkspaceSelection {
        switch hit.hit {
        case .file(let file): .file(projectID: hit.projectID, entityID: hit.entityID, path: file.rawPath)
        case .overflow: .entity(projectID: hit.projectID, entityID: hit.entityID)
        }
    }

    /// Waits for pending layouts (tests and first frames).
    func settle() async {
        for task in tasks.values { await task.value }
    }

    // MARK: Canvas

    /// Every project in canvas order, stacked as the all-projects canvas packs
    /// groups. A collapsed or not-yet-laid-out project is its header alone, so its
    /// status and actions stay visible. A project scope shows its block alone.
    func blocks(order: [String], collapsed: Set<String> = []) -> [ArchitectureMapBlock] {
        let shown = order.map { id in (id, collapsed.contains(id) ? nil : laidOut[id]) }
        let frames = ArchitectureMapPacking.pack(shown.map { id, scene in
            (id, scene.map { GraphSize(width: max($0.geometry.width, ArchitectureMapBlock.headerOnlyWidth), height: $0.geometry.height) }
                ?? GraphSize(width: ArchitectureMapBlock.headerOnlyWidth, height: 0))
        })
        return shown.compactMap { id, scene in frames[id].map { ArchitectureMapBlock(projectID: id, laidOut: scene, frame: $0) } }
    }

    /// What a world point falls on.
    func hit(_ point: GraphPoint, in blocks: [ArchitectureMapBlock], tolerance: Double) -> (projectID: String, hit: ArchitectureSceneHit)? {
        for block in blocks where block.frame.contains(point) {
            guard let laidOut = block.laidOut else { continue }
            let local = GraphPoint(x: point.x - block.sceneOrigin.x, y: point.y - block.sceneOrigin.y)
            if let hit = ArchitectureSceneHitTesting.hit(laidOut, at: local, tolerance: tolerance) { return (block.projectID, hit) }
        }
        return nil
    }

    /// The selection a hit stands for: a card or port selects its entity, an edge its
    /// scene edge, a focus group the focused entity.
    func selection(for hit: ArchitectureSceneHit, projectID: String) -> WorkspaceSelection? {
        guard let scene = laidOut[projectID]?.scene else { return nil }
        // The whole map: a frame selects the entity it stands for (LM7b).
        if !scene.frames.isEmpty {
            switch hit {
            case .card(let node), .group(let node):
                return scene.frames.first { $0.nodeID == node }.map { .entity(projectID: projectID, entityID: $0.entityID) }
            default: return nil
            }
        }
        switch hit {
        case .card(let node): return scene.cards.first { $0.nodeID == node }.map { .entity(projectID: projectID, entityID: $0.entityID) }
        case .port(let node): return scene.ports.first { $0.nodeID == node }.map { .entity(projectID: projectID, entityID: $0.entityID) }
        case .group(let node): return scene.group.flatMap { $0.nodeID == node ? .entity(projectID: projectID, entityID: $0.entityID) : nil }
        case .edge(let id): return .mapEdge(projectID: projectID, edgeID: id)
        }
    }

    /// The agent overlay of a project's current scene: changed and observed files on
    /// the drawn systems that own them, and each session's anchor (SM09).
    func overlay(projectID: String, sessions: [ArchitectureOverlaySession], now: Int64) -> ArchitectureOverlay? {
        guard let laidOut = laidOut[projectID], let projection = projections[projectID], let ownership = ownership[projectID] else { return nil }
        // The canvas asks on every redraw, several times a second with busy agents;
        // the overlay changes only with the sessions' files or a touch's liveness (PF4).
        if let cached = overlayCache[projectID], cached.span.contains(now), cached.sessions == sessions { return cached.overlay }
        let overlay = ArchitectureOverlay.build(laidOut, projection: projection, ownership: ownership, sessions: sessions, now: now)
        overlayCache[projectID] = (sessions, ArchitectureOverlay.validity(sessions: sessions, now: now), overlay)
        return overlay
    }
    /// The last overlay per project, its inputs and the span of `now` it holds for.
    /// Not published: filling it during a redraw must not start another. Cleared
    /// whenever a project's scene, projection or ownership changes.
    private var overlayCache: [String: (sessions: [ArchitectureOverlaySession], span: Range<Int64>, overlay: ArchitectureOverlay)] = [:]

    /// Find across projects, in project order.
    func find(_ query: String, order: [String], limit: Int = 200) -> [(projectID: String, result: ArchitectureFindResult)] {
        var results: [(String, ArchitectureFindResult)] = []
        for id in order {
            guard let projection = projections[id] else { continue }
            results += ArchitectureFind.search(query, in: projection, limit: limit).map { (id, $0) }
            if results.count >= limit { break }
        }
        return Array(results.prefix(limit))
    }

    /// A selection made by moving through the outline: the canvas doesn't reveal it,
    /// so arrowing through the list never changes the scene (or the list).
    var quietSelection: String?

    /// Brings a selected entity into view: when the current scene doesn't draw it,
    /// enters the focus scene of the nearest drawn ancestor that contains it.
    /// Returns whether it entered a focus scene.
    @discardableResult func reveal(projectID: String, entityID: String) -> Bool {
        // The whole map draws every system at once: a selection only highlights (LM7b).
        if navigation[projectID]?.level == .whole { return false }
        guard let projection = projections[projectID], let request = navigation[projectID]?.current else { return false }
        let scene = laidOut[projectID]?.scene ?? projection.scene(request)
        let drawn = Set(scene.cards.map(\.entityID) + scene.ports.map(\.entityID) + [scene.group?.entityID].compactMap { $0 })
        if drawn.contains(entityID) { return false }
        for ancestor in projection.ancestors(of: entityID, request: request) where projection.entities[ancestor] != nil {
            if drawn.contains(ancestor) || ancestor == request.focus {
                if ancestor != request.focus { enter(projectID: projectID, entityID: ancestor); return true }
                return false
            }
        }
        // Inside another system's focus scene, a system of the overview (picked in the
        // navigator or Find) brings the overview back.
        if request.focus != nil, overviewSystems(projectID).contains(where: { $0.entityID == entityID }) {
            home(projectID: projectID); return true
        }
        return false
    }
}
