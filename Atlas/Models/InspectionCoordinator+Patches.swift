import AtlasCore
import Foundation

/// PL8, GH2: a task's diff tab (a changed file opened from Changes) reads its file while
/// the tab shows in the center: once, then again when its Changes entry (status, counts)
/// changes, and every 30 s for an edit that keeps them; the task's Changes are read every
/// 3 s meanwhile, even when another task is selected. An untracked file's entry has no
/// counts, so it is read every 3 s (an agent writing a new file shows it growing). A
/// patch dropped from the cache is read again when its tab comes back.
extension InspectionCoordinator {
    func schedulePatches(now: Date) {
        guard isPresented(), documentAreaVisible, case .changes(let id, _) = workspace.workbench.active,
              let session = sessions.first(where: { $0.id == id }), session.state != .preparing else { return }
        schedule(.changes(id), projectID: session.projectID, priority: .selected, interval: 3, now: now)
        guard reviews.snapshot(sessionID: id).changes != nil else { return }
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
        guard let parsed = reply.patch else { throw RuntimeFailure("Couldn’t load this diff. Try again.") }
        let (diff, file) = try parsed.get()
        guard diff.sessionID == key.sessionID, diff.fileID == key.fileID else {
            throw RuntimeFailure("Couldn’t load this diff. Try again.")
        }
        reviews.patches.publish(diff, file: file, key: key)
        // The entry it answers: one observed after the patch may describe a newer file,
        // so the patch carries no entry and is read again.
        let changes = reviews.snapshot(sessionID: key.sessionID).changes
        let entry = changes.flatMap { $0.observedAt <= diff.observedAt ? $0.files.first { $0.id == key.fileID } : nil }
        reviews.patches.existing(key)?.readFor = entry.map(Self.entrySignature)
    }
}
