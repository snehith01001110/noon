import AtlasCore
import Foundation
import SwiftUI

/// One folder's listing as the Explorer keeps it (WB2): whether it lists ignored entries
/// (a listing of the other kind is replaced, not shown as current) and its cache cost.
struct StoredFileListing {
    let listing: FileListing
    let includeIgnored: Bool
    let cost: Int
}

/// One Files root's data (FV2; project roots FV3): its folders' listings by folder ID
/// and the one open file. Fetching belongs to `InspectionCoordinator`, like `SessionReviewSnapshot`.
struct FilesSnapshot {
    var listings: [String: StoredFileListing] = [:]
    var listingErrors: [String: String] = [:]
    var requestedFileID: String?
    var content: FileContent?
    var contentError: String?
    var contentCost = 0

    /// Listings as the tree reads them.
    var loadedListings: [String: FileListing] { listings.mapValues(\.listing) }
    var rootPath: String? { listings[""]?.listing.rootPath ?? listings.values.first?.listing.rootPath }
    var estimatedCost: Int {
        listings.values.reduce(contentCost) { $0 + $1.cost }
            + (listingErrors.values.reduce(0) { $0 + $1.utf8.count } + (contentError?.utf8.count ?? 0)) * 3
    }
}

/// A file of a Files root: scroll memory and late-reply bookkeeping.
struct FilesKey: Hashable {
    let root: FilesRoot
    let id: String
}

/// One open document's file (WB1): its last read, or why it couldn't be read.
struct DocumentContent: Equatable {
    var content: FileContent?
    var error: String?
    var cost = 0
}

/// App-owned presentation data for the Explorer's sections (a task's, a project's; WB2) and Changes'
/// File mode, by root. Replies arrive in any order: one
/// observed before what is shown is dropped (a late reply from an older read), a
/// reply for a file no longer open is dropped, and an unchanged one publishes nothing,
/// so a poll doesn't redraw the window.
/// Where a document was left. A text by its line at the top and how far into it the view began:
/// heights are estimates until all that is above is laid out, so the same height is another
/// line in the next view.
struct ScrollPlace: Equatable {
    struct Line: Equatable { let number: Int, offset: CGFloat }
    var point = CGPoint.zero
    /// Not known while the view still scrolls: noted when it goes.
    var line: Line?
}

@MainActor
final class FilesModel: ObservableObject {
    @Published private(set) var snapshots: [FilesRoot: FilesSnapshot] = [:]
    /// "Show ignored files" (all tasks); the coordinator lists with `include_ignored` then.
    @Published var showsIgnored = false
    /// The newest observation accepted per folder and per open file. Not published:
    /// an unchanged poll updates it without a redraw.
    private var listingObserved: [FilesKey: Int64] = [:]
    private var fileObserved: [FilesKey: Int64] = [:]
    /// By group of the split editor (KB7), and the group whose place was noted last: a file
    /// shown in another for the first time starts there.
    private var scrollPlaces: [FilesKey: (groups: [Int: ScrollPlace], last: Int)] = [:]
    private var scrollOrder: [FilesKey] = []
    /// The document area's files (WB1), by root and file: the active one and the most
    /// recently active others (`retainDocuments`), apart from Changes' File mode's one open
    /// file per root. Replies follow the same rules as `publishFile`.
    @Published private(set) var documents: [FilesKey: DocumentContent] = [:]
    private var documentObserved: [FilesKey: Int64] = [:]

    func snapshot(_ root: FilesRoot) -> FilesSnapshot { snapshots[root] ?? FilesSnapshot() }
    func document(_ key: FilesKey) -> DocumentContent { documents[key] ?? DocumentContent() }
    var documentCost: Int { documents.values.reduce(0) { $0 + $1.cost + ($1.error?.utf8.count ?? 0) * 3 } }

    /// Keeps the content of these documents only (most recent first): a closed one, or
    /// one past the most recent few, is read again when it's activated.
    func retainDocuments(_ keys: [FilesKey]) {
        let kept = Set(keys)
        guard documents.keys.contains(where: { !kept.contains($0) }) || documentObserved.keys.contains(where: { !kept.contains($0) }) else { return }
        if documents.keys.contains(where: { !kept.contains($0) }) { documents = documents.filter { kept.contains($0.key) } }
        documentObserved = documentObserved.filter { kept.contains($0.key) }
    }
    /// Publishes a document's file (the caller checks it's still open). Returns false
    /// when dropped as older than the read shown. An unchanged read publishes nothing.
    @discardableResult
    func publishDocument(_ value: FileContent, key: FilesKey, cost: Int = 0) throws -> Bool {
        guard value.id == key.id else { throw RuntimeFailure("Couldn’t read this file. Try again.") }
        if let seen = documentObserved[key], value.observedAt < seen { return false }
        documentObserved[key] = value.observedAt
        let current = document(key)
        if current.error == nil, current.content?.sameContent(as: value) == true { return true }
        documents[key] = DocumentContent(content: value, error: nil, cost: cost)
        return true
    }
    func failDocument(key: FilesKey, error: any Error) {
        var record = document(key)
        guard record.error != error.localizedDescription else { return }
        record.error = error.localizedDescription
        documents[key] = record
    }

    func scrollPlace(for key: FilesKey, in group: Int = 0) -> ScrollPlace {
        scrollPlaces[key].flatMap { $0.groups[group] ?? $0.groups[$0.last] } ?? ScrollPlace()
    }
    func scrollPosition(for key: FilesKey) -> CGPoint { scrollPlace(for: key).point }
    func setScrollPosition(_ position: CGPoint, for key: FilesKey) { setScrollPlace(ScrollPlace(point: position), for: key) }
    func setScrollPlace(_ place: ScrollPlace, for key: FilesKey, in group: Int = 0) {
        guard place.point.x.isFinite, place.point.y.isFinite,
              key.root.description.utf8.count <= 1024, key.id.utf8.count <= 16 * 1024 else { return }
        var kept = scrollPlaces[key] ?? ([:], group)
        kept.groups[group] = ScrollPlace(point: CGPoint(x: max(0, place.point.x), y: max(0, place.point.y)), line: place.line)
        kept.last = group
        // Each split makes a new group: those long gone are forgotten.
        while kept.groups.count > 8, let oldest = kept.groups.keys.filter({ $0 != group }).min() { kept.groups[oldest] = nil }
        scrollPlaces[key] = kept
        scrollOrder.removeAll { $0 == key }; scrollOrder.append(key)
        while scrollOrder.count > 256 { scrollPlaces[scrollOrder.removeFirst()] = nil }
    }

    /// Publishes a folder's listing. Returns false when it was dropped as older than
    /// the listing already shown.
    @discardableResult
    func publishListing(_ value: FileListing, root: FilesRoot, dirID: String, includeIgnored: Bool, cost: Int = 0) throws -> Bool {
        guard value.dir == dirID else { throw RuntimeFailure("Couldn’t list this folder. Try again.") }
        let key = FilesKey(root: root, id: dirID)
        var record = snapshot(root)
        let current = record.listings[dirID]
        // Same kind of listing: an older observation is a late reply.
        if current?.includeIgnored == includeIgnored, let seen = listingObserved[key], value.observedAt < seen { return false }
        listingObserved[key] = value.observedAt
        if record.listingErrors[dirID] == nil, let current, current.includeIgnored == includeIgnored,
           current.listing.sameContent(as: value) { return true }
        record.listings[dirID] = StoredFileListing(listing: value, includeIgnored: includeIgnored, cost: cost)
        record.listingErrors[dirID] = nil
        snapshots[root] = record
        return true
    }
    func failListing(root: FilesRoot, dirID: String, error: any Error) {
        var record = snapshot(root)
        guard record.listingErrors[dirID] != error.localizedDescription else { return }
        record.listingErrors[dirID] = error.localizedDescription
        snapshots[root] = record
    }

    /// The file the tab shows now: replies for any other file are dropped.
    func prepareFile(root: FilesRoot, fileID: String?) {
        var record = snapshot(root)
        guard record.requestedFileID != fileID else { return }
        record.requestedFileID = fileID; record.contentError = nil
        if record.content?.id != fileID { record.content = nil; record.contentCost = 0 }
        snapshots[root] = record
    }
    /// Publishes the open file. Returns false when dropped: another file is open now,
    /// or a newer read of this one is already shown.
    @discardableResult
    func publishFile(_ value: FileContent, root: FilesRoot, fileID: String, cost: Int = 0) throws -> Bool {
        guard value.id == fileID else { throw RuntimeFailure("Couldn’t read this file. Try again.") }
        guard snapshot(root).requestedFileID == fileID else { return false }
        let key = FilesKey(root: root, id: fileID)
        if let seen = fileObserved[key], value.observedAt < seen { return false }
        fileObserved[key] = value.observedAt
        var record = snapshot(root)
        if record.contentError == nil, record.content?.sameContent(as: value) == true { return true }
        record.content = value; record.contentError = nil; record.contentCost = cost
        snapshots[root] = record
        return true
    }
    func failFile(root: FilesRoot, fileID: String, error: any Error) {
        guard snapshot(root).requestedFileID == fileID else { return }
        var record = snapshot(root)
        guard record.contentError != error.localizedDescription else { return }
        record.contentError = error.localizedDescription
        snapshots[root] = record
    }

    /// Drops collapsed folders' listings (they're read again when expanded).
    func retainListings(root: FilesRoot, dirIDs: Set<String>) {
        guard var record = snapshots[root],
              record.listings.keys.contains(where: { !dirIDs.contains($0) }) || record.listingErrors.keys.contains(where: { !dirIDs.contains($0) })
        else { return }
        record.listings = record.listings.filter { dirIDs.contains($0.key) }
        record.listingErrors = record.listingErrors.filter { dirIDs.contains($0.key) }
        snapshots[root] = record
        listingObserved = listingObserved.filter { $0.key.root != root || dirIDs.contains($0.key.id) }
    }

    func evictSnapshot(_ root: FilesRoot) {
        guard snapshots[root] != nil else { return }
        snapshots[root] = nil
        listingObserved = listingObserved.filter { $0.key.root != root }
        fileObserved = fileObserved.filter { $0.key.root != root }
    }

    /// Drops the data of tasks and projects that are gone.
    func reconcile(sessionIDs: Set<String>, projectIDs: Set<String>) {
        let kept: (FilesRoot) -> Bool = {
            switch $0 {
            case .session(let id): sessionIDs.contains(id)
            case .project(let id): projectIDs.contains(id)
            case .computer: true
            }
        }
        if documents.keys.contains(where: { !kept($0.root) }) { documents = documents.filter { kept($0.key.root) } }
        documentObserved = documentObserved.filter { kept($0.key.root) }
        guard snapshots.keys.contains(where: { !kept($0) }) || listingObserved.keys.contains(where: { !kept($0.root) }) ||
                fileObserved.keys.contains(where: { !kept($0.root) }) || scrollPlaces.keys.contains(where: { !kept($0.root) }) else { return }
        if snapshots.keys.contains(where: { !kept($0) }) { snapshots = snapshots.filter { kept($0.key) } }
        listingObserved = listingObserved.filter { kept($0.key.root) }
        fileObserved = fileObserved.filter { kept($0.key.root) }
        scrollPlaces = scrollPlaces.filter { kept($0.key.root) }
        scrollOrder = scrollOrder.filter { kept($0.root) }
    }
}
