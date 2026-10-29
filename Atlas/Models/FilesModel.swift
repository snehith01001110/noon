import AtlasCore
import Foundation
import SwiftUI

/// One folder's listing as the Files tab keeps it: whether it lists ignored entries
/// (a listing of the other kind is replaced, not shown as current) and its cache cost.
struct StoredFileListing {
    let listing: FileListing
    let includeIgnored: Bool
    let cost: Int
}

/// A task's Files tab data (FV2): its folders' listings by folder ID and the one open
/// file. Fetching belongs to `InspectionCoordinator`, like `SessionReviewSnapshot`.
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

/// App-owned presentation data for the Files tab. Replies arrive in any order: one
/// observed before what is shown is dropped (a late reply from an older read), a
/// reply for a file no longer open is dropped, and an unchanged one publishes nothing,
/// so a poll doesn't redraw the window.
@MainActor
final class FilesModel: ObservableObject {
    @Published private(set) var snapshots: [String: FilesSnapshot] = [:]
    /// "Show ignored files" (all tasks); the coordinator lists with `include_ignored` then.
    @Published var showsIgnored = false
    /// The newest observation accepted per folder and per open file. Not published:
    /// an unchanged poll updates it without a redraw.
    private var listingObserved: [ReviewFileKey: Int64] = [:]
    private var fileObserved: [ReviewFileKey: Int64] = [:]
    private var scrollPositions: [ReviewFileKey: CGPoint] = [:]
    private var scrollOrder: [ReviewFileKey] = []

    func snapshot(sessionID: String) -> FilesSnapshot { snapshots[sessionID] ?? FilesSnapshot() }

    func scrollPosition(for key: ReviewFileKey) -> CGPoint { scrollPositions[key] ?? .zero }
    func setScrollPosition(_ position: CGPoint, for key: ReviewFileKey) {
        guard position.x.isFinite, position.y.isFinite,
              key.sessionID.utf8.count <= 1024, key.fileID.utf8.count <= 16 * 1024 else { return }
        scrollPositions[key] = CGPoint(x: max(0, position.x), y: max(0, position.y))
        scrollOrder.removeAll { $0 == key }; scrollOrder.append(key)
        while scrollOrder.count > 256 { scrollPositions[scrollOrder.removeFirst()] = nil }
    }

    /// Publishes a folder's listing. Returns false when it was dropped as older than
    /// the listing already shown.
    @discardableResult
    func publishListing(_ value: FileListing, sessionID: String, dirID: String, includeIgnored: Bool, cost: Int = 0) throws -> Bool {
        guard value.dir == dirID else { throw RuntimeFailure("File listing returned a different folder.") }
        let key = ReviewFileKey(sessionID: sessionID, fileID: dirID)
        var record = snapshot(sessionID: sessionID)
        let current = record.listings[dirID]
        // Same kind of listing: an older observation is a late reply.
        if current?.includeIgnored == includeIgnored, let seen = listingObserved[key], value.observedAt < seen { return false }
        listingObserved[key] = value.observedAt
        if record.listingErrors[dirID] == nil, let current, current.includeIgnored == includeIgnored,
           current.listing.sameContent(as: value) { return true }
        record.listings[dirID] = StoredFileListing(listing: value, includeIgnored: includeIgnored, cost: cost)
        record.listingErrors[dirID] = nil
        snapshots[sessionID] = record
        return true
    }
    func failListing(sessionID: String, dirID: String, error: any Error) {
        var record = snapshot(sessionID: sessionID)
        guard record.listingErrors[dirID] != error.localizedDescription else { return }
        record.listingErrors[dirID] = error.localizedDescription
        snapshots[sessionID] = record
    }

    /// The file the tab shows now: replies for any other file are dropped.
    func prepareFile(sessionID: String, fileID: String?) {
        var record = snapshot(sessionID: sessionID)
        guard record.requestedFileID != fileID else { return }
        record.requestedFileID = fileID; record.contentError = nil
        if record.content?.id != fileID { record.content = nil; record.contentCost = 0 }
        snapshots[sessionID] = record
    }
    /// Publishes the open file. Returns false when dropped: another file is open now,
    /// or a newer read of this one is already shown.
    @discardableResult
    func publishFile(_ value: FileContent, sessionID: String, fileID: String, cost: Int = 0) throws -> Bool {
        guard value.id == fileID else { throw RuntimeFailure("File read returned a different file.") }
        guard snapshot(sessionID: sessionID).requestedFileID == fileID else { return false }
        let key = ReviewFileKey(sessionID: sessionID, fileID: fileID)
        if let seen = fileObserved[key], value.observedAt < seen { return false }
        fileObserved[key] = value.observedAt
        var record = snapshot(sessionID: sessionID)
        if record.contentError == nil, record.content?.sameContent(as: value) == true { return true }
        record.content = value; record.contentError = nil; record.contentCost = cost
        snapshots[sessionID] = record
        return true
    }
    func failFile(sessionID: String, fileID: String, error: any Error) {
        guard snapshot(sessionID: sessionID).requestedFileID == fileID else { return }
        var record = snapshot(sessionID: sessionID)
        guard record.contentError != error.localizedDescription else { return }
        record.contentError = error.localizedDescription
        snapshots[sessionID] = record
    }

    /// Drops collapsed folders' listings (they're read again when expanded).
    func retainListings(sessionID: String, dirIDs: Set<String>) {
        guard var record = snapshots[sessionID],
              record.listings.keys.contains(where: { !dirIDs.contains($0) }) || record.listingErrors.keys.contains(where: { !dirIDs.contains($0) })
        else { return }
        record.listings = record.listings.filter { dirIDs.contains($0.key) }
        record.listingErrors = record.listingErrors.filter { dirIDs.contains($0.key) }
        snapshots[sessionID] = record
        listingObserved = listingObserved.filter { $0.key.sessionID != sessionID || dirIDs.contains($0.key.fileID) }
    }

    func evictSnapshot(sessionID: String) {
        guard snapshots[sessionID] != nil else { return }
        snapshots[sessionID] = nil
        listingObserved = listingObserved.filter { $0.key.sessionID != sessionID }
        fileObserved = fileObserved.filter { $0.key.sessionID != sessionID }
    }

    func reconcile(sessionIDs: Set<String>) {
        guard snapshots.keys.contains(where: { !sessionIDs.contains($0) }) ||
                listingObserved.keys.contains(where: { !sessionIDs.contains($0.sessionID) }) ||
                fileObserved.keys.contains(where: { !sessionIDs.contains($0.sessionID) }) ||
                scrollPositions.keys.contains(where: { !sessionIDs.contains($0.sessionID) }) else { return }
        if snapshots.keys.contains(where: { !sessionIDs.contains($0) }) {
            snapshots = snapshots.filter { sessionIDs.contains($0.key) }
        }
        listingObserved = listingObserved.filter { sessionIDs.contains($0.key.sessionID) }
        fileObserved = fileObserved.filter { sessionIDs.contains($0.key.sessionID) }
        scrollPositions = scrollPositions.filter { sessionIDs.contains($0.key.sessionID) }
        scrollOrder = scrollOrder.filter { sessionIDs.contains($0.sessionID) }
    }
}
