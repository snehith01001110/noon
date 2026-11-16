import AtlasCore
import Foundation

/// PL8: Changes' whole-change scroll reads each file whose bar is on screen every 3 s
/// (the first four ahead of the rest), while the selected task's Changes show in Diff
/// mode; a file scrolled away is read again when it comes back.
extension InspectionCoordinator {
    func schedulePatches(now: Date) {
        guard isPresented(), workspace.detailsVisible, reviews.previewMode == .diff, let id = selectedSessionID,
              let session = sessions.first(where: { $0.id == id }), session.state != .preparing,
              reviews.snapshot(sessionID: id).changes != nil else { return }
        for (index, fileID) in reviews.patches.shownFiles(id).enumerated() {
            schedule(.patch(sessionID: id, fileID: fileID), projectID: session.projectID,
                     priority: index < 4 ? .selected : .background, interval: 3, now: now)
        }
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
    }
}
