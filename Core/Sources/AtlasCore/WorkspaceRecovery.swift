import Foundation

/// These capabilities permit separate explicit requests. They never authorize cleanup.
public enum WorkspaceRecoveryOperation: String, CaseIterable, Hashable, Sendable {
    case inspect, reconcile, adopt, recordIncomplete
    public var method: String {
        switch self {
        case .inspect: "session.workspace.inspect"
        case .reconcile: "session.workspace.reconcile"
        case .adopt: "session.workspace.adopt"
        case .recordIncomplete: "session.workspace.record_incomplete"
        }
    }
    public var capability: String {
        switch self {
        case .inspect: "workspace_inspection_v1"
        case .reconcile: "workspace_reconciliation_v1"
        case .adopt: "workspace_legacy_adoption_v1"
        case .recordIncomplete: "workspace_incomplete_annotation_v1"
        }
    }
    init?(method: String) {
        guard let operation = Self.allCases.first(where: { $0.method == method }) else { return nil }
        self = operation
    }
}

public struct WorkspaceRecoveryCapabilities: Sendable, Equatable {
    private let operations: Set<WorkspaceRecoveryOperation>
    public init(advertised: Set<String> = []) {
        operations = Set(WorkspaceRecoveryOperation.allCases.filter { advertised.contains($0.capability) })
    }
    public func supports(_ operation: WorkspaceRecoveryOperation) -> Bool { operations.contains(operation) }
}

/// A bounded advisory observation of current evidence, never removal authority.
public struct WorkspaceInspection: Sendable, Equatable {
    public enum Kind: String, Sendable { case preparing, retained, materialized, incomplete, legacy, conflict, unavailable }
    public let sessionID: String
    public let kind: Kind
    public let reason: String
    public let message: String
    public let baseCommit: String?
    public let creationBaseCommit: String?
    public let owned: Bool
    public let filesystemIdentityVerified: Bool
    public let observedAt: Int64

    public init(response: JSONValue, sessionID: String) throws {
        try validateWorkspaceResponse(response, sessionID: sessionID)
        guard let kind = Kind(rawValue: response["kind"].string ?? ""),
              let reason = response["reason"].string, !reason.isEmpty, reason.utf8.count <= 128,
              let message = response["message"].string, message.unicodeScalars.count <= 2048,
              case .bool(let owned) = response["owned"],
              case .bool(let identity) = response["filesystem_identity_verified"],
              response["mutation_performed"] == .bool(false),
              case .number(let observed) = response["observed_at"], observed.isFinite,
              observed >= 0, observed < Double(Int64.max), observed.rounded(.towardZero) == observed else {
            throw RuntimeFailure("Unsupported workspace inspection. Files and history are retained.")
        }
        self.sessionID = sessionID; self.kind = kind; self.reason = reason; self.message = message
        self.owned = owned; filesystemIdentityVerified = identity; observedAt = Int64(observed)
        baseCommit = try workspaceCommit(response["base_commit"], required: false)
        creationBaseCommit = try workspaceCommit(response["creation_base_commit"], required: false)
    }

    /// Only known diagnostics can suggest a separately confirmed action. The
    /// runtime still validates all original evidence when that action executes.
    public func suggestedAction(capabilities: WorkspaceRecoveryCapabilities, state: SessionState) -> WorkspaceRecoveryOperation? {
        guard !state.isActive, capabilities.supports(.inspect) else { return nil }
        let action: WorkspaceRecoveryOperation?
        switch (kind, reason) {
        case (.legacy, "owner_missing") where !owned: action = .adopt
        case (.legacy, "worktree_binding_missing") where owned: action = .reconcile
        case (.materialized, "creation_unfinished") where owned: action = .reconcile
        case (.materialized, "baseline_unpersisted") where owned: action = .reconcile
        // Missing materialization returns early before the report sets `owned`.
        // The known kind/reason is advisory; the annotation method revalidates.
        case (.incomplete, "materialization_incomplete"): action = .recordIncomplete
        default: action = nil
        }
        guard let action, capabilities.supports(action) else { return nil }
        return action
    }
}

public struct WorkspaceRecoveryOutcome: Sendable, Equatable {
    public let sessionID: String
    public let operation: WorkspaceRecoveryOperation
    public let mutationPerformed: Bool
    public let baseCommit: String?
    public let reason: String?

    public init(response: JSONValue, sessionID: String, operation: WorkspaceRecoveryOperation) throws {
        try validateWorkspaceResponse(response, sessionID: sessionID)
        guard case .bool(let mutation) = response["mutation_performed"] else {
            throw RuntimeFailure("Unsupported workspace recovery result. Refresh the workspace inspection; files and history are retained.")
        }
        self.sessionID = sessionID; self.operation = operation; mutationPerformed = mutation
        switch operation {
        case .inspect:
            throw RuntimeFailure("Inspection requires an advisory workspace report.")
        case .reconcile, .adopt:
            guard response["kind"] == .string(operation == .reconcile ? "retained" : "adopted") else {
                throw RuntimeFailure("Unexpected workspace recovery result. Refresh the workspace inspection.")
            }
            baseCommit = try workspaceCommit(response["base_commit"], required: true); reason = nil
        case .recordIncomplete:
            guard response["kind"] == .string("incomplete"), response["annotation_recorded"] == .bool(true),
                  response["cleanup_authorized"] == .bool(false),
                  let reason = response["reason"].string,
                  ["checkout_missing", "git_registration_missing"].contains(reason) else {
                throw RuntimeFailure("Unsupported incomplete-workspace result. Files and history are retained; cleanup is unavailable.")
            }
            baseCommit = nil; self.reason = reason
        }
    }
}

private func validateWorkspaceResponse(_ response: JSONValue, sessionID: String) throws {
    guard UUID(uuidString: sessionID) != nil, case .object = response,
          response["version"] == .number(1), response["session_id"] == .string(sessionID),
          try JSONEncoder().encode(response).count <= 32 * 1024 else {
        throw RuntimeFailure("Unsupported or mismatched workspace response. Refresh the workspace inspection; files and history are retained.")
    }
}
private func workspaceCommit(_ value: JSONValue, required: Bool) throws -> String? {
    if value == .null, !required { return nil }
    guard let commit = value.string, [40, 64].contains(commit.utf8.count),
          commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
        throw RuntimeFailure("Unsupported workspace baseline. Files and history are retained.")
    }
    return commit
}
