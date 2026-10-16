import Foundation

/// Current advisory evidence only; no value of this type authorizes removal.
public struct WorkspaceCleanupPreview: Sendable, Equatable {
    public enum Kind: String, Sendable { case ready, refused, unavailable }
    /// An ignored file or folder, or a settings file, removed with the workspace.
    public struct Disposable: Sendable, Equatable {
        public let path: String
        public let bytes: UInt64
        public let entries: UInt64
        /// Finder's or an agent's settings file rather than Git-ignored output.
        public let isSettings: Bool
    }
    public let sessionID: String
    public let workspace: String
    public let branch: String
    public let baseCommit: String?
    public let workspaceHead: String?
    public let targetRef: String
    public let targetCommit: String?
    public let kind: Kind
    public let reason: String
    public let message: String
    public let observedAt: Int64
    /// How the runtime chose the target: requested, merged_into, checked_out or default.
    public let targetSource: String
    /// The workspace's size on disk, when measured (CL1 runtimes).
    public let workspaceBytes: UInt64?
    public let disposable: [Disposable]
    public let disposableOmitted: Int
    public let disposableBytes: UInt64
    public var eligible: Bool { kind == .ready }

    /// With `targetRef` nil, the runtime chooses the target and reports it.
    public init(response: JSONValue, sessionID: String, targetRef requested: String?) throws {
        let targetRef = requested ?? response["target_ref"].string ?? ""
        func count(_ value: JSONValue) -> UInt64? {
            guard case .number(let n) = value, n.isFinite, n >= 0, n < 9.0e15, n.rounded(.towardZero) == n else { return nil }
            return UInt64(n)
        }
        func commit(_ value: JSONValue) throws -> String? {
            if value == .null { return nil }
            guard let oid = value.string, [40, 64].contains(oid.utf8.count),
                  oid.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw RuntimeFailure("Unsupported cleanup preview commit; files are retained.")
            }
            return oid
        }
        guard UUID(uuidString: sessionID) != nil, validCleanupTarget(targetRef) || requested == nil && previewKind(response) != .ready, case .object = response,
              try JSONEncoder().encode(response).count <= 32 * 1024,
              response["version"] == .number(1), response["session_id"] == .string(sessionID),
              requested == nil || response["target_ref"] == .string(targetRef),
              response["mutation_performed"] == .bool(false), response["cleanup_authorized"] == .bool(false),
              let kind = Kind(rawValue: response["kind"].string ?? ""),
              response["eligible"] == .bool(kind == .ready),
              let workspace = response["workspace"].string, workspace.hasPrefix("/"), workspace.utf8.count <= 4096,
              workspace.hasSuffix("/workspaces/" + sessionID),
              !workspace.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let branch = response["branch"].string, branch == "atlas/" + sessionID,
              let reason = response["reason"].string, !reason.isEmpty, reason.utf8.count <= 128,
              let message = response["message"].string, message.unicodeScalars.count <= 2048,
              case .number(let observed) = response["observed_at"], observed.isFinite, observed >= 0,
              observed < Double(Int64.max), observed.rounded(.towardZero) == observed else {
            throw RuntimeFailure("Unsupported or mismatched cleanup preview; files and history are retained.")
        }
        let base = try commit(response["base_commit"])
        let head = try commit(response["workspace_head"])
        let target = try commit(response["target_commit"])
        guard kind != .ready || (reason == "clean_integrated_owned" && base != nil && head != nil && target != nil) else {
            throw RuntimeFailure("Cleanup preview lacks exact commit evidence; files are retained.")
        }
        self.sessionID = sessionID; self.workspace = workspace; self.branch = branch
        self.baseCommit = base; self.workspaceHead = head; self.targetCommit = target
        self.targetRef = targetRef; self.kind = kind; self.reason = reason; self.message = message
        self.observedAt = Int64(observed)
        // CL1 fields; absent from older runtimes.
        targetSource = response["target_source"].string ?? (requested == nil ? "unresolved" : "requested")
        workspaceBytes = count(response["workspace_bytes"])
        var listed: [Disposable] = []
        if case .array(let entries) = response["disposable"] {
            for entry in entries.prefix(64) {
                guard let path = entry["path"].string, !path.isEmpty, path.utf8.count <= 4096, !path.hasPrefix("/"),
                      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                      let bytes = count(entry["bytes"]), let entries = count(entry["entries"]) else {
                    throw RuntimeFailure("Unsupported cleanup preview listing; files are retained.")
                }
                listed.append(Disposable(path: path, bytes: bytes, entries: entries, isSettings: entry["kind"] == .string("litter")))
            }
        }
        disposable = listed
        disposableOmitted = count(response["disposable_omitted"]).map { Int(clamping: $0) } ?? 0
        disposableBytes = count(response["disposable_bytes"]) ?? 0
    }
}

private func previewKind(_ response: JSONValue) -> WorkspaceCleanupPreview.Kind? {
    WorkspaceCleanupPreview.Kind(rawValue: response["kind"].string ?? "")
}

/// Exact local branch refs only; Git performs its own validation as well.
func validCleanupTarget(_ ref: String) -> Bool {
    guard ref.hasPrefix("refs/heads/"), ref.utf8.count <= 255, !ref.hasSuffix("/"),
          !ref.contains(".."), !ref.contains("//"), !ref.contains("@{"),
          !ref.utf8.contains(where: { $0 <= 32 || $0 == 127 }),
          !ref.contains(where: { "~^:?*[\\".contains($0) }) else { return false }
    let parts = ref.split(separator: "/")
    return parts.count >= 3 && !parts.contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".") || $0.hasSuffix(".lock") })
}

/// Explicit confirmation bound to the observed original session/path/commits.
/// Runtime revalidates all evidence; a preview is never deletion authority.
/// Version 2 (CL1) also removes ignored files and the task's Git bookkeeping.
public func workspaceCleanupRequest(_ preview: WorkspaceCleanupPreview, version: Int = 2, requestID: UUID = UUID()) throws -> JSONValue {
    guard preview.eligible, [1, 2].contains(version), validCleanupTarget(preview.targetRef), let base = preview.baseCommit,
          let head = preview.workspaceHead,
          let target = preview.targetCommit else { throw RuntimeFailure("Refresh cleanup eligibility before confirming.") }
    return .object(["version": .number(Double(version)), "request_id": .string(requestID.uuidString.lowercased()),
                    "confirmed": .bool(true), "session_id": .string(preview.sessionID),
                    "workspace": .string(preview.workspace), "branch": .string(preview.branch),
                    "base_commit": .string(base), "expected_head": .string(head),
                    "target_ref": .string(preview.targetRef), "expected_target": .string(target)])
}

func cleanupCommitSession(_ params: JSONValue) -> String? {
    guard case .object(let fields) = params, Set(fields.keys) == ["request", "external_writers_closed"],
          fields["external_writers_closed"] == .bool(true), case .object(let request) = fields["request"],
          Set(request.keys) == ["version", "request_id", "confirmed", "session_id", "workspace", "branch", "base_commit", "expected_head", "target_ref", "expected_target"],
          request["version"] == .number(1) || request["version"] == .number(2), request["confirmed"] == .bool(true),
          let id = request["session_id"]?.string, UUID(uuidString: id) != nil,
          let requestID = request["request_id"]?.string, UUID(uuidString: requestID) != nil,
          let path = request["workspace"]?.string, path.hasPrefix("/"), path.utf8.count <= 4096,
          path.hasSuffix("/workspaces/" + id), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
          request["branch"] == .string("atlas/" + id),
          let target = request["target_ref"]?.string, validCleanupTarget(target) else { return nil }
    for key in ["base_commit", "expected_head", "expected_target"] {
        guard let oid = request[key]?.string, [40,64].contains(oid.utf8.count),
              oid.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    }
    return id
}
