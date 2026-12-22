import AtlasCore
import Foundation

/// Storage management stays separate from the chat list. Removed tasks and
/// projects keep their workspaces until they are cleaned up here (CL2).
/// Workspace Cleanup and Remove All Noon Data share it.
@MainActor
final class WorkspaceCleanupModel: ObservableObject {
    @Published private(set) var items: [WorkspaceCleanupItem] = []
    @Published private(set) var working = false
    @Published private(set) var progress: String?
    @Published var notice: String?
    /// Whether the runtime can delete a cleaned-up task's history (CL5).
    @Published private(set) var canDeleteHistory = false
    /// Whether the runtime can finish an interrupted cleanup (CL8).
    @Published private(set) var canFinish = false
    private var generation = UUID()
    private var loading: Task<Void, Never>?
    /// Why a task's workspace must be kept although it could be cleaned: Noon holds
    /// unsaved text for files in it (ED1). Set by the window.
    var refusal: (String) -> String? = { _ in nil }

    /// Whether any workspace is still being checked.
    var checking: Bool { items.contains { $0.state == .checking } }
    /// What one Free confirmation would clean, as shown when it opens.
    var cleanable: [WorkspaceCleanupItem] {
        items.filter { if case .resumable = $0.state { true } else { $0.isReady } }
    }

    /// Cleaned-up tasks whose record and history could be deleted for good.
    var deletable: [String] {
        items.compactMap { if case .removed = $0.state { $0.id } else { nil } }
    }

    var summary: WorkspaceCleanupSummary { WorkspaceCleanupSummary(items) }
    func item(_ id: String?) -> WorkspaceCleanupItem? { items.first { $0.id == id } }

    /// Lists every stored workspace and checks each finished one in turn.
    func load(sessions: [SessionRecord], client: RuntimeClient?) {
        let token = UUID(); generation = token
        notice = nil
        items = sessions.sorted { $0.createdAt > $1.createdAt }.map {
            WorkspaceCleanupItem(id: $0.id, state: $0.state.isActive ? .running : .checking)
        }
        guard let client else { notice = "Noon isn’t connected. Reopen this window when it is."; return }
        loading?.cancel()
        loading = Task {
            canDeleteHistory = await client.supportsTaskDeletion()
            canFinish = await client.supportsCleanupFinish()
            guard await client.supportsFullWorkspaceCleanup() else {
                notice = "This version of Noon can’t clean up workspaces. Reinstall Noon."; return
            }
            for id in items.filter({ $0.state == .checking }).map(\.id) {
                // Paused while Free (or another action here) runs: it holds one of the
                // runtime's two inspection slots for as long as it takes.
                guard await waitWhileWorking(token) else { return }
                // A workspace checked again meanwhile (Check Again) isn't checked twice.
                guard item(id)?.state == .checking else { continue }
                await check(id, target: nil, client: client)
            }
        }
    }

    /// Waits until no action of this window runs; false once the window stops loading.
    private func waitWhileWorking(_ token: UUID) async -> Bool {
        while working {
            guard generation == token, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return generation == token && !Task.isCancelled
    }

    /// Stops checking when the window closes; nothing is left using the runtime.
    func stop() {
        loading?.cancel(); loading = nil; generation = UUID()
    }

    /// Checks one workspace, against `target` or the branch Noon finds.
    func check(_ id: String, target: String?, client: RuntimeClient) async {
        if let reason = refusal(id) { set(id, .attention(reason)); return }
        // Only a check begun while no action runs (the opening checks) waits out an
        // action that starts meanwhile; one an action runs itself (Check Older Tasks,
        // Finish) has nothing of this window to wait for, so it keeps its 10 s.
        let pausing = !working
        set(id, .checking)
        do {
            let status = try await retrying(pausing: pausing) { try await client.request("session.workspace.cleanup.status", params: .object(["id": .string(id)])) }
            if let state = WorkspaceCleanupItem.state(fromStatus: status) { set(id, state); return }
            let preview = try await retrying(pausing: pausing) { try await client.previewWorkspaceCleanup(sessionID: id, targetRef: target) }
            update(id) { $0.bytes = preview.workspaceBytes ?? $0.bytes }
            if preview.eligible { set(id, .ready(preview)); return }
            // A task from an older Noon has no recorded ownership yet.
            if preview.kind == .unavailable,
               let inspection = try? await retrying(pausing: pausing, { try await client.inspectWorkspace(sessionID: id) }),
               let action = inspection.suggestedAction(capabilities: await client.workspaceRecoveryCapabilities(), state: .stopped),
               [.adopt, .reconcile].contains(action) {
                set(id, .needsSetup(action)); return
            }
            set(id, .kept(preview))
        } catch {
            set(id, .failed(error.localizedDescription))
        }
    }

    /// Records ownership of older tasks (metadata only), then checks them.
    /// `selected` is what the confirmation showed; anything else is left alone.
    func setUpOlder(_ selected: [WorkspaceCleanupItem], client: RuntimeClient) async {
        working = true; notice = nil; defer { working = false; progress = nil }
        let pending = selected.compactMap { chosen -> (String, WorkspaceRecoveryOperation)? in
            guard item(chosen.id)?.state == chosen.state, case .needsSetup(let action) = chosen.state else { return nil }
            return (chosen.id, action)
        }
        for (index, (id, action)) in pending.enumerated() {
            progress = "Checking older task \(index + 1) of \(pending.count)…"
            do {
                _ = try await retrying { try await client.recoverWorkspace(sessionID: id, operation: action) }
                await check(id, target: nil, client: client)
            } catch { set(id, .failed(error.localizedDescription)) }
        }
    }

    /// Cleans exactly the workspaces the confirmation showed (`selected`: all
    /// ready ones, or one), skipping any whose state has changed since; one
    /// request at a time. The notice says what was freed and what wasn't.
    func cleanAll(_ selected: [WorkspaceCleanupItem], client: RuntimeClient) async {
        working = true; notice = nil; defer { working = false; progress = nil }
        let pending = selected.filter { item($0.id)?.state == $0.state }
        var freed: UInt64 = 0, cleaned = 0, failed = 0
        // Once one cleanup waited its whole patience for a slot, the rest don't each wait again.
        var patience = Self.actionPatience
        for (index, item) in pending.enumerated() {
            progress = pending.count == 1 ? "Cleaning up…" : "Cleaning up \(index + 1) of \(pending.count)…"
            if let reason = refusal(item.id) { set(item.id, .attention(reason)); failed += 1; continue }
            let request: JSONValue
            switch item.state {
            case .ready(let preview):
                guard let value = try? workspaceCleanupRequest(preview) else { set(item.id, .failed("Check this workspace again.")); failed += 1; continue }
                request = value
            case .resumable(let original, _), .requested(let original, _): request = original
            default: continue
            }
            set(item.id, .cleaning)
            do {
                let result = try await retrying(limit: patience) {
                    try await client.commitWorkspaceCleanup(request: request, externalWritersClosed: true,
                                                            timeout: WorkspaceCleanupFormat.commitTimeout)
                }
                switch result["kind"].string {
                case "removed", "completed":
                    cleaned += 1
                    if case .number(let bytes) = result["removed_file_bytes"], bytes > 0 { freed += UInt64(bytes) }
                    set(item.id, .removed(result["message"].string ?? "Workspace removed."))
                default:
                    failed += 1
                    set(item.id, .interrupted(result["message"].string ?? "Cleanup didn’t finish. The remaining files are kept."))
                }
            } catch {
                failed += 1
                if let refusal = error as? RuntimeFailure, refusal.safeToRepeat { patience = .seconds(10) }
                set(item.id, .failed(error.localizedDescription))
            }
        }
        notice = WorkspaceCleanupText.outcome(cleaned: cleaned, freed: freed, failed: failed)
    }

    /// CL8: finishes a cleanup interrupted while deleting. The runtime puts
    /// the workspace back (then it is checked again) or, if its folder is
    /// gone, forgets its Git registration and merged branch. Nothing is deleted.
    func finishInterrupted(_ id: String, client: RuntimeClient) async {
        working = true; notice = nil; defer { working = false; progress = nil }
        progress = "Finishing cleanup…"
        set(id, .cleaning)
        do {
            let result = try await retrying(limit: Self.actionPatience) {
                try await client.finishInterruptedCleanup(sessionID: id, timeout: WorkspaceCleanupFormat.commitTimeout)
            }
            switch result["kind"].string {
            case "readmitted":
                notice = "The workspace is restored from its last commit."
                await check(id, target: nil, client: client)
            default: set(id, .removed(result["message"].string ?? "Workspace removed."))
            }
        } catch {
            // Nothing changes on a refusal; an interrupted finish can be finished again.
            if let status = try? await client.request("session.workspace.cleanup.status", params: .object(["id": .string(id)])),
               case .interrupted? = WorkspaceCleanupItem.state(fromStatus: status) {
                set(id, .interrupted(AtlasIssue(error.localizedDescription).message))
            } else {
                set(id, .failed(error.localizedDescription))
            }
        }
    }

    /// A task deleted from here (WL4) is gone from the list too.
    func forget(_ id: String) { items.removeAll { $0.id == id } }

    /// Deletes cleaned-up tasks' records and history for good (CL5).
    func deleteHistory(_ ids: [String], client: RuntimeClient) async {
        working = true; notice = nil; defer { working = false; progress = nil }
        var deleted = 0
        for (index, id) in ids.enumerated() {
            progress = "Deleting history \(index + 1) of \(ids.count)…"
            do {
                _ = try await client.request("session.delete", params: .object(["id": .string(id)]))
                items.removeAll { $0.id == id }; deleted += 1
            } catch { set(id, .failed(error.localizedDescription)) }
        }
        if deleted > 0 { notice = "Deleted the history of \(Plural.count(deleted, "task"))." }
    }

    private func set(_ id: String, _ state: WorkspaceCleanupItem.State) { update(id) { $0.state = state } }
    private func update(_ id: String, _ change: (inout WorkspaceCleanupItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
    /// How long a confirmed cleanup or finish waits for an inspection slot: most holders
    /// (a check, Changes, the map) finish within the runtime's 30 s read deadline; a fetch,
    /// a push or a cleanup started elsewhere can take longer, and then the Free says so.
    static let actionPatience: Duration = .seconds(60)

    /// The runtime runs at most two inspections at once (workspace checks and cleanups,
    /// Changes, the map), so it refuses more as busy; only refusals made before anything
    /// happened are repeated, for up to `limit`. With `pausing` (a check begun before
    /// this window's action), the time that action runs (a cleanup can take minutes)
    /// doesn't count, up to the longest one can take.
    private func retrying<T>(limit: Duration = .seconds(10), pausing: Bool = false,
                             _ operation: () async throws -> T) async throws -> T {
        let step: Duration = .milliseconds(500)
        var counted: Duration = .zero, paused: Duration = .zero
        while true {
            do { return try await operation() }
            catch let error as RuntimeFailure where error.safeToRepeat && counted < limit {
                if pausing && working && paused < .seconds(WorkspaceCleanupFormat.commitTimeout) { paused += step } else { counted += step }
                try await Task.sleep(for: step)
            }
        }
    }
}
