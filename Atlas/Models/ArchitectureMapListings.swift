import AtlasCore
import SwiftUI

// The map controller's per-project listings and load states (moved out of
// ArchitectureMapController.swift by UI10, the size ratchet).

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
    /// PL26: a new version's index builds beside the last complete one, shown meanwhile.
    case updating(done: Int, total: Int)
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
        case waiting, indexing, updating, reading, failed, readFailed, empty, noBase
        /// The word inside a frame still waiting for its tiles.
        var placeholder: String? {
            switch self {
            case .waiting, .indexing, .updating: "Indexing files…"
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
        case .updating: .updating
        case .reading: .reading
        case .failed: .failed
        case .readFailed: .readFailed
        case .empty: .empty
        case .noBase: .noBase
        }
    }

    /// Still on its way (a spinner beside the line).
    var busy: Bool { kind == .waiting || kind == .indexing || kind == .updating || kind == .reading }
    var warns: Bool { kind == .failed || kind == .readFailed }

    /// The header's line.
    var message: String {
        switch self {
        case .waiting: return "Waiting to index this project’s files…"
        case .indexing(let done, let total, let paused):
            let count = "\(done.formatted()) of \(Plural.count(total, "file"))"
            if paused { return "Indexing paused while a map is made" + (total > 0 ? ": \(count)" : "") }
            return total > 0 ? "Indexing \(count)…" : "Indexing files…"
        case .updating(let done, let total):
            return total > 0 ? "Updating for this version: \(done.formatted()) of \(Plural.count(total, "file"))" : "Updating for this version…"
        case .reading(let total): return total > 0 ? "Reading \(Plural.count(total, "file"))…" : "Reading files…"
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
        case .updating:
            return "This version of Noon reads files differently. The map shows the last complete index until the new one is whole, then changes over."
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
        // PL26: said even with the last index's tiles shown.
        if let status, status.updating == true, ["queued", "building", "paused"].contains(status.state) {
            return .updating(done: status.filesDone ?? 0, total: status.filesTotal ?? 0)
        }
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
    /// MZ7: the frames and systems in view when the camera last rested (the lines drawn are
    /// the heaviest with an end among them); nil before the first rest.
    var inView: Set<String>?
    var attempt = 0
    /// Failed reads in a row (the retry's backoff).
    var failures = 0
}

/// MZ8: a project's file lines: the file pointed at or selected, what was asked
/// for it, and the reply shown (for `shownFor`, at the tiles' revision).
struct WholeMapFileLineListing: Equatable {
    /// The file whose lines are wanted (nil: none).
    var path: String?
    var requested: WholeMapFileLinesRequest?
    var edges: WholeMapFileEdges?
    var shownFor: WholeMapFileLinesRequest?
    var attempt = 0
    /// The runtime can't answer (`unsupported`, a runtime without `map_file_edges_v1`): never asked again.
    var unsupported = false
    /// MZ8 review: the last replies (newest last, at most `keptMost`), so a file pointed at
    /// again (the selected one when a hover ends) is drawn at once, with no request.
    var kept: [WholeMapFileEdges] = []
    static let keptMost = 16
    /// Failed reads in a row (the retry's backoff).
    var failures = 0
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

/// One outline row: an entity (with its children and connections), or a connection.
struct ArchitectureOutlineRow: Identifiable, Hashable, Sendable {
    let id: String
    let entityID: String
    let title: String
    let detail: String
    let children: [ArchitectureOutlineRow]?
}
