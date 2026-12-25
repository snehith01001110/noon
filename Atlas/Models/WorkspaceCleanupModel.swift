import AtlasCore
import Foundation

/// NL6: deleting finished tasks, from Workspace Cleanup, from a project's removal and from
/// Remove All Noon Data: what each holds is read first, one question names it all, and
/// each then goes with its work, its copies and its history (`session.discard`).
@MainActor
final class WorkspaceCleanupModel: ObservableObject {
    struct Chosen: Equatable, Sendable {
        let id: String, title: String
        var bytes: UInt64 = 0
        /// Its copies in other projects.
        var copies: [String] = []
        init(id: String, title: String, bytes: UInt64 = 0, copies: [String] = []) {
            self.id = id; self.title = title; self.bytes = bytes; self.copies = copies
        }
    }
    struct Outcome {
        var deleted: [String] = []
        var bytes: UInt64 = 0
        var failed: [(title: String, why: String)] = []
        var notes: [String] = []
    }

    /// "Checking 2 of 4…" while it works; nil when idle.
    @Published private(set) var progress: String?
    @Published var notice: String?
    var working: Bool { progress != nil }
    /// Why a task must be kept: Noon holds unsaved text for files in it (ED1).
    var refusal: (String) -> String? = { _ in nil }

    /// What each holds, read now; those that can't be read, or are kept, are in `failed`.
    func losses(_ chosen: [Chosen], client: (Chosen) -> RuntimeClient?, stopped: () -> Bool = { false }) async -> (found: [(Chosen, TaskLoss)], failed: [(title: String, why: String)]) {
        defer { progress = nil }
        var found: [(Chosen, TaskLoss)] = [], failed: [(title: String, why: String)] = []
        for (index, task) in chosen.enumerated() {
            if stopped() { break }
            progress = chosen.count == 1 ? "Checking what it holds…" : "Checking \(index + 1) of \(chosen.count)…"
            if let why = ([task.id] + task.copies).lazy.compactMap(refusal).first { failed.append((task.title, why)); continue }
            guard let client = client(task) else { failed.append((task.title, "Its computer isn’t connected.")); continue }
            do { found.append((task, try await client.previewTaskRemoval(sessionID: task.id))) }
            catch { failed.append((task.title, error.localizedDescription)) }
        }
        return (found, failed)
    }

    /// Deletes exactly what was confirmed: a task that changed since is refused by the runtime.
    func delete(_ confirmed: [(Chosen, TaskLoss)], client: (Chosen) -> RuntimeClient?) async -> Outcome {
        defer { progress = nil }
        var outcome = Outcome()
        for (index, (task, loss)) in confirmed.enumerated() {
            progress = confirmed.count == 1 ? "Deleting…" : "Deleting \(index + 1) of \(confirmed.count)…"
            // Typed while the question was open.
            if let why = loss.workspaces.lazy.compactMap({ self.refusal($0.sessionID) }).first { outcome.failed.append((task.title, why)); continue }
            guard let client = client(task) else { outcome.failed.append((task.title, "Its computer isn’t connected.")); continue }
            do {
                let notes = try await client.removeTask(sessionID: task.id, confirmed: loss)
                outcome.notes.append(contentsOf: notes.map { "\(task.title) — \($0)" })
                outcome.deleted.append(task.id); outcome.bytes += task.bytes
            } catch { outcome.failed.append((task.title, error.localizedDescription)) }
        }
        return outcome
    }

    /// The window's Delete and Delete All: one question for all of them.
    @discardableResult
    func run(_ chosen: [Chosen], client: (Chosen) -> RuntimeClient?, confirm: ([(Chosen, TaskLoss)]) async -> Bool) async -> [String] {
        guard !working, !chosen.isEmpty else { return [] }
        notice = nil
        let (found, unread) = await losses(chosen, client: client)
        guard !found.isEmpty else { notice = FinishedTasksText.outcome(deleted: 0, bytes: 0, failed: unread); return [] }
        guard await confirm(found) else { return [] }
        let outcome = await delete(found, client: client)
        notice = FinishedTasksText.outcome(deleted: outcome.deleted.count, bytes: outcome.bytes, failed: unread + outcome.failed)
        return outcome.deleted
    }
}
