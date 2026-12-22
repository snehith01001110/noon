import Foundation

/// Workspace Cleanup's requests.
extension RuntimeClient {
    public func commitWorkspaceCleanup(request: JSONValue, externalWritersClosed: Bool, timeout: TimeInterval = 45) async throws -> JSONValue {
        let id = request["session_id"].string
        let response = try await self.request("session.workspace.cleanup.commit", params: .object(["request": request, "external_writers_closed": .bool(externalWritersClosed)]), timeout: timeout)
        guard response["version"] == .number(1), response["session_id"].string == id,
              let kind = response["kind"].string, ["removed", "completed", "needs_attention"].contains(kind),
              try JSONEncoder().encode(response).count <= 32 * 1024 else {
            throw RuntimeFailure("Noon didn’t understand the cleanup result. Check again before continuing.")
        }
        return response
    }
    /// With `targetRef` nil (full-trace runtimes), the runtime picks the branch.
    public func previewWorkspaceCleanup(sessionID: String, targetRef: String?, timeout: TimeInterval = 45) async throws -> WorkspaceCleanupPreview {
        var params: [String: JSONValue] = ["id": .string(sessionID)]
        if let targetRef { params["target_ref"] = .string(targetRef) }
        let response = try await request("session.workspace.cleanup.preview", params: .object(params), timeout: timeout)
        return try WorkspaceCleanupPreview(response: response, sessionID: sessionID, targetRef: targetRef)
    }
}
