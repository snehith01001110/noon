import Foundation

/// Files that newly appear in a task's change set, as touches: the fallback when no
/// write was observed (the workspace watcher reports every write, AM4; it may be
/// unavailable). The change set (Git, since the task's creation commit) has no per-file
/// times, so a file counts when it first appears, at the time it is noticed. Pure: the
/// app owns one ledger.
public struct AgentChangeLedger: Equatable, Sendable {
    /// Paths, not file IDs: staging a new file turns its ID `untracked:X` into `X`.
    private var seen: [String: Set<[UInt8]>] = [:]
    private var latest: [String: ArchitectureTouch] = [:]
    public init() {}

    /// Records a session's current change set (review file IDs). The first set seen for
    /// a session is where it starts and touches nothing, so reopening Atlas never
    /// lights up old work. Afterwards a file missing from the previous set becomes the
    /// session's newest change, at `now`; with several, the first by path bytes. A file
    /// that leaves the set (reverted) counts again if it returns. Returns whether the
    /// session's touch changed.
    @discardableResult
    public mutating func observe(sessionID: String, fileIDs: [String], now: Int64) -> Bool {
        let current = Set(fileIDs.compactMap(ArchitectureOverlaySession.path(fileID:)))
        guard let previous = seen[sessionID] else {
            seen[sessionID] = current
            return false
        }
        seen[sessionID] = current
        guard let path = current.subtracting(previous).min(by: { $0.lexicographicallyPrecedes($1) }) else { return false }
        latest[sessionID] = ArchitectureTouch(path: path, seq: 0, at: now, kind: .changed)
        return true
    }

    /// The session's newest change-set touch, if any file has appeared since it started.
    public func touch(sessionID: String) -> ArchitectureTouch? { latest[sessionID] }

    /// Forgets sessions no longer listed.
    public mutating func retain(sessionIDs: Set<String>) {
        seen = seen.filter { sessionIDs.contains($0.key) }
        latest = latest.filter { sessionIDs.contains($0.key) }
    }
}
