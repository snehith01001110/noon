import Foundation

// Merges (GP2), Git writes in a task's workspace (GP1) and the project's repository
// (GP3): requests only, moved out of RuntimeClient.swift (SP2, N9's size limit).
extension RuntimeClient {
    /// Journals and starts a merge; returns at once. Repeating `requestID` returns the
    /// first attempt instead of merging again.
    public func startMerge(sessionID: String, targetRef: String, expectedSource: String, expectedTarget: String,
                           requestID: String, skipHooks: Bool) async throws -> IntegrationAttempt {
        try await request("session.integration.merge", params: .object([
            "id": .string(sessionID), "target_ref": .string(targetRef), "expected_source": .string(expectedSource),
            "expected_target": .string(expectedTarget), "request_id": .string(requestID), "skip_hooks": .bool(skipHooks),
        ]), timeout: 15).decode(IntegrationAttempt.self)
    }
    public func mergeStatus(requestID: String) async throws -> IntegrationAttempt {
        try await request("session.integration.status", params: .object(["request_id": .string(requestID)]), timeout: 10)
            .decode(IntegrationAttempt.self)
    }
    // MARK: Git writes in a task's workspace (GP1)

    /// Stages (`git add -A`) or unstages (`git reset`) up to 2,000 file IDs; split
    /// larger selections with `GitWriteLimits.batches`.
    public func stage(sessionID: String, fileIDs: [String], unstage: Bool,
                      timeout: TimeInterval) async throws -> GitWriteResult {
        try await request("session.git.stage", params: .object([
            "id": .string(sessionID), "paths": .array(fileIDs.map(JSONValue.string)), "unstage": .bool(unstage),
        ]), timeout: timeout).decode(GitWriteResult.self)
    }
    /// Restores tracked files from HEAD and deletes untracked ones, once confirmed.
    public func discard(sessionID: String, fileIDs: [String],
                        timeout: TimeInterval) async throws -> GitWriteResult {
        try await request("session.git.discard", params: .object([
            "id": .string(sessionID), "paths": .array(fileIDs.map(JSONValue.string)), "confirmed": .bool(true),
        ]), timeout: timeout).decode(GitWriteResult.self)
    }
    /// `git commit -m <message> [--no-verify]` of what is staged, with the user's hooks.
    public func commit(sessionID: String, message: String, skipHooks: Bool,
                       timeout: TimeInterval) async throws -> GitWriteResult {
        try await request("session.git.commit", params: .object([
            "id": .string(sessionID), "message": .string(message), "skip_hooks": .bool(skipHooks),
        ]), timeout: timeout).decode(GitWriteResult.self)
    }
    // MARK: The project's repository (GP3)

    /// The project checkout's status, on the inspection slots.
    public func repositoryStatus(projectID: String, timeout: TimeInterval = 25) async throws -> RepositoryStatus {
        try await request("project.repository.status", params: .object(["id": .string(projectID)]), timeout: timeout)
            .decode(RepositoryStatus.self)
    }
    /// Starts a fetch, pull, push or switch; returns once the runtime checked it can run.
    /// Push and switch are sent confirmed: the app asks first. `expected` (a pull or a
    /// push) is what the confirmation showed; a runtime without `repository_operations_v2`
    /// doesn't take it, and gets the request without it.
    public func repositoryOperate(projectID: String, operation: RepositoryOperationKind, branch: String? = nil,
                                  expected: RepositoryExpectation? = nil,
                                  timeout: TimeInterval = RepositoryLimits.operateTimeout) async throws -> RepositoryOperateReply {
        guard operation != .unknown else { throw RuntimeFailure("Unknown repository operation.") }
        var params: [String: JSONValue] = ["id": .string(projectID), "operation": .string(operation.rawValue)]
        if operation == .switch {
            guard let branch, !branch.isEmpty else { throw RuntimeFailure("Choose a branch to switch to.") }
            params["branch"] = .string(branch)
        }
        if operation == .push || operation == .switch { params["confirmed"] = .bool(true) }
        if let expected, operation == .pull || operation == .push, await supportsExactRepositoryOperations() {
            params.merge(expected.params) { current, _ in current }
        }
        return try RepositoryOperateReply(await request("project.repository.operate", params: .object(params), timeout: timeout))
    }
    /// The project's running or last operation, with its output; nil when none is known.
    public func repositoryOperation(projectID: String, timeout: TimeInterval = RepositoryLimits.operationTimeout) async throws -> RepositoryOperation? {
        let reply = try await request("project.repository.operation", params: .object(["id": .string(projectID)]), timeout: timeout)
        if reply == .null { return nil }
        return try reply.decode(RepositoryOperation.self)
    }
    /// Asks the running operation to stop; false when none runs or it is updating files.
    public func repositoryCancel(projectID: String, timeout: TimeInterval = RepositoryLimits.cancelTimeout) async throws -> Bool {
        let reply = try await request("project.repository.cancel", params: .object(["id": .string(projectID)]), timeout: timeout)
        return reply["cancelled"] == .bool(true)
    }
}
extension RuntimeClient {
    /// PL11: merges the project's branch into the task's, only at the commits shown
    /// (`session.git.update`); a conflict's reply lists its files (`paths`).
    public func updateWorkspace(sessionID: String, targetRef: String, expectedTarget: String,
                                expectedHead: String) async throws -> (result: GitWriteResult, conflicts: [String]) {
        let reply = try await request("session.git.update", params: .object([
            "id": .string(sessionID), "target_ref": .string(targetRef),
            "expected_target": .string(expectedTarget), "expected_head": .string(expectedHead)]), timeout: 180)
        let paths: [String]
        if case .array(let values) = reply["paths"] { paths = values.compactMap(\.string) } else { paths = [] }
        return (try reply.decode(GitWriteResult.self), paths)
    }
}

extension RuntimeClient: RepositoryOperating {
    public func operate(projectID: String, operation: RepositoryOperationKind, branch: String?,
                        expected: RepositoryExpectation?) async throws -> RepositoryOperateReply {
        try await repositoryOperate(projectID: projectID, operation: operation, branch: branch, expected: expected)
    }
    public func operation(projectID: String) async throws -> RepositoryOperation? {
        try await repositoryOperation(projectID: projectID)
    }
    public func cancel(projectID: String) async throws -> Bool {
        try await repositoryCancel(projectID: projectID)
    }
}
extension RuntimeClient: WorkspaceGitWriting {
    public func stage(sessionID: String, fileIDs: [String], unstage: Bool) async throws -> GitWriteResult {
        try await stage(sessionID: sessionID, fileIDs: fileIDs, unstage: unstage, timeout: GitWriteLimits.stageTimeout)
    }
    public func discard(sessionID: String, fileIDs: [String]) async throws -> GitWriteResult {
        try await discard(sessionID: sessionID, fileIDs: fileIDs, timeout: GitWriteLimits.stageTimeout)
    }
    public func commit(sessionID: String, message: String, skipHooks: Bool) async throws -> GitWriteResult {
        try await commit(sessionID: sessionID, message: message, skipHooks: skipHooks, timeout: GitWriteLimits.commitTimeout)
    }
}
