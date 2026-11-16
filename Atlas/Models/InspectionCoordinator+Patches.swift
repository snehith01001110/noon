import AtlasCore
import Foundation

/// PL8: Changes' whole-change scroll reads each open file whose bar is on screen (the
/// first four in the scroll ahead of the rest), while the selected task's Changes show
/// in Diff mode: once, then again when its Changes entry (status, counts) changes, and
/// every 30 s for an edit that keeps them. An untracked file's entry has no counts, so
/// the first four on screen are read every 3 s (an agent writing a new file shows it
/// growing); the rest every 30 s, since each read runs the task's whole review. A
/// file scrolled away is read again when it comes back and its patch was dropped.
extension InspectionCoordinator {
    func schedulePatches(now: Date) {
        guard isPresented(), workspace.detailsVisible, reviews.previewMode == .diff, let id = selectedSessionID,
              let session = sessions.first(where: { $0.id == id }), session.state != .preparing,
              reviews.snapshot(sessionID: id).changes != nil else { return }
        let entries = Dictionary(reviews.snapshot(sessionID: id).changes?.files.map { ($0.id, $0) } ?? [], uniquingKeysWith: { a, _ in a })
        for (index, fileID) in reviews.patches.shownFiles(id).enumerated() {
            let section = reviews.patches.existing(ReviewFileKey(sessionID: id, fileID: fileID))
            let entry = entries[fileID]
            let read = section?.file != nil && section?.readFor != nil && section?.readFor == entry.map(Self.entrySignature)
            let untracked = entry?.status == "?"
            schedule(.patch(sessionID: id, fileID: fileID), projectID: session.projectID, priority: index < 4 ? .selected : .background,
                     interval: read ? (untracked && index < 4 ? 3 : 30) : (section?.error == nil ? 0 : 3), now: now)
        }
    }
    /// What a Changes entry says about its file's patch.
    static func entrySignature(_ file: ChangedFile) -> String {
        [file.status, file.headStatus ?? "", file.indexStatus ?? "", file.worktreeStatus ?? "",
         file.additions.map(String.init) ?? "", file.deletions.map(String.init) ?? "", file.binary ? "b" : ""].joined(separator: "|")
    }
    func patchWanted(_ key: InspectionKey) -> Bool {
        guard case .patch(let id, let fileID) = key else { return false }
        return reviews.patches.isShown(ReviewFileKey(sessionID: id, fileID: fileID))
    }
    func publishPatch(_ reply: InspectionReply, key: ReviewFileKey) throws {
        guard let parsed = reply.patch else { throw RuntimeFailure("Diff preview reply was not read.") }
        let (diff, file) = try parsed.get()
        guard diff.sessionID == key.sessionID, diff.fileID == key.fileID else {
            throw RuntimeFailure("Diff preview returned a different session or file identity.")
        }
        reviews.patches.publish(diff, file: file, key: key)
        // The entry it answers: one observed after the patch may describe a newer file,
        // so the patch carries no entry and is read again.
        let changes = reviews.snapshot(sessionID: key.sessionID).changes
        let entry = changes.flatMap { $0.observedAt <= diff.observedAt ? $0.files.first { $0.id == key.fileID } : nil }
        reviews.patches.existing(key)?.readFor = entry.map(Self.entrySignature)
    }
}
