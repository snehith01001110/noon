import AtlasCore
import Foundation
import SwiftUI

protocol SessionReviewLoading: Sendable {
    func changes(sessionID: String) async throws -> WorkspaceChanges
    func diff(sessionID: String, fileID: String) async throws -> FileDiff
}


struct SessionReviewSnapshot {
    var changes: WorkspaceChanges? {
        didSet {
            changedPaths = changes?.files.compactMap { ArchitectureOverlaySession.path(fileID: $0.id) } ?? []
            fileStatuses = FileStatuses(changes: changes)
        }
    }
    /// The Explorer's status letters, from this Changes result (FV2; WB2).
    private(set) var fileStatuses = FileStatuses.empty
    /// The changed files' raw paths, decoded once per new Changes result: the map
    /// reads them on every redraw (PF4).
    private(set) var changedPaths: [[UInt8]] = []
    var diff: FileDiff?
    /// The diff's tinted lines (FV3), parsed once per new diff.
    var diffHighlights: [Int: LineHighlight] = [:]
    var changesError: String?
    var diffError: String?
    var requestedFileID: String?
    var integration: IntegrationPreflight?
    var integrationError: String?
    var integrationChecking = false
    var changesCost = 0
    var diffCost = 0
    var integrationCost = 0
    /// The tinted lines of a Changes file, when its diff is the one loaded (FV3).
    func highlights(changesFileID: String) -> [Int: LineHighlight] {
        diff?.fileID == changesFileID ? diffHighlights : [:]
    }
    var estimatedCost: Int {
        changesCost + diffCost + integrationCost
            + ((changesError?.utf8.count ?? 0) + (diffError?.utf8.count ?? 0) + (integrationError?.utf8.count ?? 0)) * 3
    }
}

/// App-owned presentation data. Production fetching belongs to InspectionCoordinator.
/// Generation checks also reject late responses from transports that ignore cancellation.
@MainActor
final class SessionReviewModel: ObservableObject {
    @Published private(set) var snapshots: [String: SessionReviewSnapshot] = [:]
    /// Changes' Diff | File choice, for every task (FV3); the app remembers it
    /// (`ChangesPreviewMode.preferenceKey`), and File mode reads the file.
    @Published var previewMode: ChangesPreviewMode = .diff
    /// PL8: the files of Changes' whole-change scroll (observed per file, never published here).
    let patches = ChangesPatchModel()
    private var changesGeneration: [String: UUID] = [:]
    private var diffGeneration: [String: UUID] = [:]
    private var scrollPositions: [ReviewFileKey: CGPoint] = [:]
    private var scrollOrder: [ReviewFileKey] = []

    func snapshot(sessionID: String) -> SessionReviewSnapshot { snapshots[sessionID] ?? SessionReviewSnapshot() }
    func scrollPosition(for key: ReviewFileKey) -> CGPoint { scrollPositions[key] ?? .zero }
    func setScrollPosition(_ position: CGPoint, for key: ReviewFileKey) {
        guard position.x.isFinite, position.y.isFinite,
              key.sessionID.utf8.count <= 1024, key.fileID.utf8.count <= 16 * 1024 else { return }
        scrollPositions[key] = CGPoint(x: max(0, position.x), y: max(0, position.y))
        scrollOrder.removeAll { $0 == key }; scrollOrder.append(key)
        while scrollOrder.count > 256 { scrollPositions[scrollOrder.removeFirst()] = nil }
    }

    func publishChanges(_ value: WorkspaceChanges, sessionID: String, cost: Int = 0) throws {
        guard value.sessionID == sessionID else { throw RuntimeFailure("Changes came back for another task. Refresh to try again.") }
        var record = snapshot(sessionID: sessionID)
        // A poll that found nothing new publishes nothing, so the window doesn't redraw;
        // after a newer merge check, it publishes once so the check can see a moved branch.
        if record.changesError == nil, record.changes?.sameContent(as: value) == true,
           (record.integration?.observedAt ?? .min) < (record.changes?.observedAt ?? .min) { return }
        record.changes = value; record.changesError = nil; record.changesCost = cost
        snapshots[sessionID] = record
    }
    func failChanges(sessionID: String, error: any Error) {
        var record = snapshot(sessionID: sessionID)
        guard record.changesError != error.localizedDescription else { return }
        record.changesError = error.localizedDescription
        snapshots[sessionID] = record
    }
    func prepareDiff(sessionID: String, fileID: String) {
        var record = snapshot(sessionID: sessionID)
        guard record.requestedFileID != fileID else { return }
        record.requestedFileID = fileID; record.diffError = nil
        if record.diff?.fileID != fileID { record.diff = nil; record.diffCost = 0; record.diffHighlights = [:] }
        snapshots[sessionID] = record
    }
    /// `highlights` come parsed off the main actor (`InspectionReply`); without them
    /// they're parsed here, once for this diff.
    func publishDiff(_ value: FileDiff, sessionID: String, fileID: String, cost: Int = 0,
                     highlights: [Int: LineHighlight]? = nil) throws {
        guard value.sessionID == sessionID, value.fileID == fileID else {
            throw RuntimeFailure("Diff preview returned a different session or file identity.")
        }
        guard snapshot(sessionID: sessionID).requestedFileID == fileID else { return }
        var record = snapshot(sessionID: sessionID)
        if record.diffError == nil, record.diff?.sameContent(as: value) == true { return }
        record.diff = value; record.diffError = nil; record.diffCost = cost
        record.diffHighlights = highlights ?? (value.binary ? [:] : UnifiedPatch.highlights(value.patch))
        snapshots[sessionID] = record
    }
    func failDiff(sessionID: String, fileID: String, error: any Error) {
        guard snapshot(sessionID: sessionID).requestedFileID == fileID else { return }
        var record = snapshot(sessionID: sessionID)
        record.diffError = error.localizedDescription; snapshots[sessionID] = record
    }
    func publishIntegration(_ value: IntegrationPreflight, sessionID: String, cost: Int = 0) throws {
        guard value.sessionID == sessionID else { throw RuntimeFailure("The merge check came back for another task. Check again.") }
        var record = snapshot(sessionID: sessionID)
        record.integration = value; record.integrationError = nil; record.integrationCost = cost
        record.integrationChecking = false
        snapshots[sessionID] = record
    }
    /// A failed check clears the previous answer: it described commits that may have moved.
    func failIntegration(sessionID: String, error: any Error) {
        var record = snapshot(sessionID: sessionID)
        record.integration = nil; record.integrationCost = 0
        record.integrationError = error.localizedDescription; record.integrationChecking = false
        snapshots[sessionID] = record
    }
    func beginIntegration(sessionID: String) {
        var record = snapshot(sessionID: sessionID)
        record.integrationChecking = true; record.integrationError = nil
        snapshots[sessionID] = record
    }
    /// Drops a check after a merge attempt finished: it described the previous commits.
    func clearIntegration(sessionID: String) {
        guard var record = snapshots[sessionID] else { return }
        record.integration = nil; record.integrationError = nil; record.integrationCost = 0
        snapshots[sessionID] = record
    }
    func evictSnapshot(sessionID: String) { snapshots[sessionID] = nil }

    func refreshChanges(sessionID: String, loader: any SessionReviewLoading) async {
        let generation = UUID()
        changesGeneration[sessionID] = generation
        do {
            let value = try await loader.changes(sessionID: sessionID)
            guard !Task.isCancelled, changesGeneration[sessionID] == generation else { return }
            try publishChanges(value, sessionID: sessionID)
        } catch {
            guard !Task.isCancelled, changesGeneration[sessionID] == generation else { return }
            failChanges(sessionID: sessionID, error: error)
        }
    }

    func refreshDiff(sessionID: String, fileID: String, loader: any SessionReviewLoading) async {
        let generation = UUID()
        diffGeneration[sessionID] = generation
        prepareDiff(sessionID: sessionID, fileID: fileID)
        do {
            let value = try await loader.diff(sessionID: sessionID, fileID: fileID)
            guard !Task.isCancelled, diffGeneration[sessionID] == generation else { return }
            try publishDiff(value, sessionID: sessionID, fileID: fileID)
        } catch {
            guard !Task.isCancelled, diffGeneration[sessionID] == generation else { return }
            failDiff(sessionID: sessionID, fileID: fileID, error: error)
        }
    }

    func reconcile(sessionIDs: Set<String>) {
        guard snapshots.keys.contains(where: { !sessionIDs.contains($0) }) ||
                changesGeneration.keys.contains(where: { !sessionIDs.contains($0) }) ||
                diffGeneration.keys.contains(where: { !sessionIDs.contains($0) }) ||
                scrollPositions.keys.contains(where: { !sessionIDs.contains($0.sessionID) }) else { return }
        snapshots = snapshots.filter { sessionIDs.contains($0.key) }
        changesGeneration = changesGeneration.filter { sessionIDs.contains($0.key) }
        diffGeneration = diffGeneration.filter { sessionIDs.contains($0.key) }
        scrollPositions = scrollPositions.filter { sessionIDs.contains($0.key.sessionID) }
        scrollOrder = scrollOrder.filter { sessionIDs.contains($0.sessionID) }
        patches.reconcile(sessionIDs: sessionIDs)
    }
}
