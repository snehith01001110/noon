import AtlasCore
import Foundation
import SwiftUI

protocol WorkspaceRecoveryLoading: Sendable {
    func inspect(sessionID: String) async throws -> WorkspaceInspection
    func recover(sessionID: String, operation: WorkspaceRecoveryOperation) async throws -> WorkspaceRecoveryOutcome
}

extension WorkspaceRecoveryOperation {
    var recoveryActionTitle: String {
        switch self {
        case .inspect: "Inspect workspace"
        case .adopt: "Adopt workspace"
        case .reconcile: "Reconcile workspace"
        case .recordIncomplete: "Record incomplete workspace"
        }
    }
}

struct RuntimeWorkspaceRecoveryLoader: WorkspaceRecoveryLoading {
    let client: RuntimeClient
    func inspect(sessionID: String) async throws -> WorkspaceInspection {
        try await client.inspectWorkspace(sessionID: sessionID)
    }
    func recover(sessionID: String, operation: WorkspaceRecoveryOperation) async throws -> WorkspaceRecoveryOutcome {
        try await client.recoverWorkspace(sessionID: sessionID, operation: operation)
    }
}

struct WorkspaceRecoveryFingerprint: Equatable {
    let id: String, projectID: String, workspace: String, branch: String
    let baseCommit: String?
    let state: SessionState
    init?(_ session: SessionRecord) {
        guard !session.state.isActive, !session.isArchived, UUID(uuidString: session.id) != nil else { return nil }
        id = session.id; projectID = session.projectID; workspace = session.workspace
        branch = session.branch; baseCommit = session.baseCommit; state = session.state
    }
}

struct WorkspaceRecoverySnapshot {
    var inspection: WorkspaceInspection?
    var reportID: UUID?
    var error: String?
    var outcome: String?
    var busy = false
}

struct WorkspaceRecoveryConfirmation: Identifiable {
    let id: UUID
    let sessionID: String, title: String, workspace: String, branch: String
    let operation: WorkspaceRecoveryOperation
    fileprivate let fingerprint: WorkspaceRecoveryFingerprint
    fileprivate let connection: UUID
    fileprivate let reportID: UUID
    var actionTitle: String {
        operation.recoveryActionTitle
    }
    var explanation: String {
        switch operation {
        case .adopt: "Record ownership of this original workspace after checking its saved identity."
        case .reconcile: "Repair this workspace’s saved metadata after checking its original identity."
        case .recordIncomplete: "Record that workspace creation is incomplete. This does not complete creation or authorize cleanup."
        case .inspect: "Check the workspace again."
        }
    }
}

/// Explicit, app-owned advisory state. It never owns session lifecycle or cleanup.
/// Invalidating presentation does not release an admitted loader operation; the
/// client independently retains wire admission after a local deadline as well.
@MainActor
final class WorkspaceRecoveryModel: ObservableObject {
    @Published private(set) var snapshots: [String: WorkspaceRecoverySnapshot] = [:]
    @Published private(set) var confirmation: WorkspaceRecoveryConfirmation?
    @Published private(set) var available = false
    private var loader: (any WorkspaceRecoveryLoading)?
    private var capabilities = WorkspaceRecoveryCapabilities()
    private var connection = UUID()
    private var sessions: [String: SessionRecord] = [:]
    private var selectedSessionID: String?
    private var tokens: [String: UUID] = [:]
    private var inFlight: [UUID: String] = [:]
    private var recency: [String] = []
    var inFlightCount: Int { inFlight.count }

    func connect(loader: any WorkspaceRecoveryLoading, capabilities: WorkspaceRecoveryCapabilities) {
        disconnect()
        self.loader = loader; self.capabilities = capabilities
        available = capabilities.supports(.inspect)
    }

    func disconnect() {
        connection = UUID(); loader = nil; capabilities = WorkspaceRecoveryCapabilities()
        available = false; confirmation = nil; tokens.removeAll(); snapshots.removeAll(); recency.removeAll()
        // Old closures retain their two-loader admission until they actually return.
    }

    func update(sessions values: [SessionRecord]) {
        var current: [String: SessionRecord] = [:]
        for session in values where WorkspaceRecoveryFingerprint(session) != nil { current[session.id] = session }
        for id in Array(snapshots.keys) {
            if current[id].flatMap(WorkspaceRecoveryFingerprint.init) != sessions[id].flatMap(WorkspaceRecoveryFingerprint.init) {
                invalidate(id)
            }
        }
        sessions = current
        if let confirmation, !isCurrent(confirmation) { self.confirmation = nil }
    }

    func select(sessionID: String?) {
        guard selectedSessionID != sessionID else { return }
        if let old = selectedSessionID, tokens[old] != nil { invalidate(old) }
        selectedSessionID = sessionID; confirmation = nil
    }

    func snapshot(sessionID: String) -> WorkspaceRecoverySnapshot { snapshots[sessionID] ?? WorkspaceRecoverySnapshot() }
    func canPresent(sessionID: String) -> Bool { selectedSessionID == sessionID && sessions[sessionID] != nil && loader != nil }

    func suggestedAction(sessionID: String) -> WorkspaceRecoveryOperation? {
        guard available, selectedSessionID == sessionID, let session = sessions[sessionID],
              !snapshot(sessionID: sessionID).busy else { return nil }
        return snapshot(sessionID: sessionID).inspection?.suggestedAction(capabilities: capabilities, state: session.state)
    }

    func prepareConfirmation(sessionID: String) {
        guard let session = sessions[sessionID], let fingerprint = WorkspaceRecoveryFingerprint(session),
              let operation = suggestedAction(sessionID: sessionID),
              let reportID = snapshot(sessionID: sessionID).reportID else { return }
        confirmation = WorkspaceRecoveryConfirmation(id: UUID(), sessionID: sessionID, title: session.headline,
            workspace: session.workspace, branch: session.branch, operation: operation,
            fingerprint: fingerprint, connection: connection, reportID: reportID)
    }

    func cancelConfirmation() { confirmation = nil }

    func inspect(sessionID: String) async {
        guard let loader, let admission = admit(sessionID: sessionID) else { return }
        defer { finish(admission.token, sessionID: sessionID) }
        var record = snapshot(sessionID: sessionID)
        record.inspection = nil; record.reportID = nil; record.error = nil; record.busy = true
        snapshots[sessionID] = record
        if confirmation?.sessionID == sessionID { confirmation = nil }
        do {
            let report = try await loader.inspect(sessionID: sessionID)
            guard current(admission, sessionID: sessionID) else { return }
            guard report.sessionID == sessionID else { throw RuntimeFailure("Workspace inspection returned a different session.") }
            var result = snapshot(sessionID: sessionID)
            result.inspection = report; result.reportID = UUID(); result.error = nil
            snapshots[sessionID] = result
        } catch {
            guard current(admission, sessionID: sessionID) else { return }
            fail(sessionID, AtlasIssue(error.localizedDescription).message)
        }
    }

    func confirm(id: UUID) async {
        guard let captured = confirmation, captured.id == id, isCurrent(captured), let loader else { return }
        confirmation = nil
        // Every attempt revokes the previous advisory answer, even if admission,
        // response decoding or the operation itself fails.
        invalidate(captured.sessionID)
        guard let admission = admit(sessionID: captured.sessionID) else { return }
        var record = snapshot(sessionID: captured.sessionID); record.busy = true
        snapshots[captured.sessionID] = record
        var completed = false
        do {
            let outcome = try await loader.recover(sessionID: captured.sessionID, operation: captured.operation)
            if current(admission, sessionID: captured.sessionID) {
                guard outcome.sessionID == captured.sessionID, outcome.operation == captured.operation else {
                    throw RuntimeFailure("Workspace recovery returned a different session or action.")
                }
                var result = snapshot(sessionID: captured.sessionID)
                result.outcome = outcome.mutationPerformed ? "Workspace records updated. Files and history are kept."
                    : "Workspace records were already up to date. Files and history are kept."
                snapshots[captured.sessionID] = result; completed = true
            }
        } catch {
            if current(admission, sessionID: captured.sessionID) {
                fail(captured.sessionID, AtlasIssue(error.localizedDescription).message + " Refresh the inspection before another action.")
            }
        }
        let stillCurrent = current(admission, sessionID: captured.sessionID)
        finish(admission.token, sessionID: captured.sessionID)
        if completed && stillCurrent { await inspect(sessionID: captured.sessionID) }
    }

    private struct Admission {
        let token: UUID, connection: UUID
        let fingerprint: WorkspaceRecoveryFingerprint
    }

    private func admit(sessionID: String) -> Admission? {
        guard available, loader != nil, selectedSessionID == sessionID,
              let session = sessions[sessionID], let fingerprint = WorkspaceRecoveryFingerprint(session) else { return nil }
        guard !inFlight.values.contains(sessionID), inFlight.count < 2 else {
            fail(sessionID, "A workspace request is still pending. Refresh after it finishes."); return nil
        }
        touch(sessionID)
        let token = UUID(); tokens[sessionID] = token; inFlight[token] = sessionID
        return Admission(token: token, connection: connection, fingerprint: fingerprint)
    }

    private func current(_ admission: Admission, sessionID: String) -> Bool {
        !Task.isCancelled && admission.connection == connection && tokens[sessionID] == admission.token &&
            selectedSessionID == sessionID && sessions[sessionID].flatMap(WorkspaceRecoveryFingerprint.init) == admission.fingerprint
    }

    private func isCurrent(_ value: WorkspaceRecoveryConfirmation) -> Bool {
        value.connection == connection && selectedSessionID == value.sessionID &&
            sessions[value.sessionID].flatMap(WorkspaceRecoveryFingerprint.init) == value.fingerprint &&
            snapshot(sessionID: value.sessionID).reportID == value.reportID &&
            suggestedAction(sessionID: value.sessionID) == value.operation
    }

    private func finish(_ token: UUID, sessionID: String) {
        inFlight[token] = nil
        guard tokens[sessionID] == token else { return }
        tokens[sessionID] = nil
        if var record = snapshots[sessionID] { record.busy = false; snapshots[sessionID] = record }
    }

    private func invalidate(_ id: String) {
        tokens[id] = nil; snapshots[id] = nil; recency.removeAll { $0 == id }
        if confirmation?.sessionID == id { confirmation = nil }
    }

    private func touch(_ id: String) {
        recency.removeAll { $0 == id }
        if snapshots[id] == nil {
            while snapshots.count >= 16 {
                guard let evicted = recency.first(where: { !inFlight.values.contains($0) }) else { return }
                invalidate(evicted)
            }
            snapshots[id] = WorkspaceRecoverySnapshot()
        }
        recency.append(id)
    }

    private func fail(_ id: String, _ message: String) {
        touch(id)
        var record = snapshot(sessionID: id)
        record.error = String(message.unicodeScalars.prefix(2048))
        snapshots[id] = record
    }
}
