import AtlasCore
import Foundation

@MainActor extension AtlasStore {
    // MARK: Merge (G13-B)

    /// Starts an explicit merge of the exact commits a clean check reported. The runtime
    /// re-checks them before writing; the request ID makes a lost reply safe to recover.
    func merge(check: IntegrationPreflight, skipHooks: Bool) {
        guard let connection = connection(forSession: check.sessionID), connection.ready, connection.mergeAvailable,
              let client = connection.client, check.canMerge, let source = check.sourceCommit,
              let target = check.targetCommit, let targetRef = check.targetRef,
              mergeAttempts[check.sessionID]?.state.isPending != true else { return }
        let sessionID = check.sessionID
        let requestID = UUID().uuidString.lowercased()
        mergeErrors[sessionID] = nil
        Task {
            do {
                publish(try await client.startMerge(sessionID: sessionID, targetRef: targetRef, expectedSource: source,
                                                    expectedTarget: target, requestID: requestID, skipHooks: skipHooks))
                track(requestID)
            } catch {
                // The attempt may have been journaled before the reply was lost; the same
                // request ID finds it rather than starting a second merge.
                if let attempt = try? await client.mergeStatus(requestID: requestID) {
                    publish(attempt); track(requestID)
                } else {
                    mergeErrors[sessionID] = error.localizedDescription
                }
            }
        }
    }
    /// Reads a finished attempt's detail and output, which snapshots omit.
    func loadMergeDetails(sessionID: String) {
        guard let attempt = mergeAttempts[sessionID], attempt.detail == nil, attempt.output == nil else { return }
        track(attempt.requestID)
    }
    func track(_ requestID: String) {
        guard mergePolls[requestID] == nil,
              let attempt = mergeAttempts.values.first(where: { $0.requestID == requestID }),
              let client = client(forSession: attempt.sessionID) else { return }
        mergePolls[requestID] = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled, failures < 5 {
                do {
                    let attempt = try await client.mergeStatus(requestID: requestID)
                    self?.publish(attempt)
                    if !attempt.state.isPending { break }
                    failures = 0
                } catch where RuntimeClient.isAwaitingReply(error) {
                    // A busy runtime answers late; keep tracking.
                } catch { failures += 1 }
                try? await Task.sleep(for: .milliseconds(500))
            }
            self?.mergePolls[requestID] = nil
        }
    }
    func publish(_ attempt: IntegrationAttempt) {
        let previous = mergeAttempts[attempt.sessionID]
        if let previous, previous.requestID != attempt.requestID, previous.createdAt > attempt.createdAt { return }
        mergeAttempts[attempt.sessionID] = attempt
        if attempt.state == .completed, !(integratedTargets[attempt.sessionID] ?? []).contains(attempt.targetName) {
            integratedTargets[attempt.sessionID, default: []].append(attempt.targetName)
        }
        if previous?.requestID == attempt.requestID, previous?.state.isPending == true, !attempt.state.isPending {
            // The old check described commits that may have moved; never offer it again.
            connection(forSession: attempt.sessionID)?.reviews.clearIntegration(sessionID: attempt.sessionID)
            connection(forSession: attempt.sessionID)?.inspections.refreshReview(sessionID: attempt.sessionID)
        }
    }
    func absorb(_ attempts: [IntegrationAttempt], integrated: [RuntimeSnapshot.IntegratedTarget]?) {
        var targets: [String: [String]] = [:]
        for pair in integrated ?? [] where !(targets[pair.sessionID] ?? []).contains(pair.targetName) {
            targets[pair.sessionID, default: []].append(pair.targetName)
        }
        var latest: [String: IntegrationAttempt] = [:]
        for attempt in attempts {
            if attempt.state == .completed, !(targets[attempt.sessionID] ?? []).contains(attempt.targetName) {
                targets[attempt.sessionID, default: []].append(attempt.targetName)
            }
            if latest[attempt.sessionID].map({ $0.createdAt < attempt.createdAt }) ?? true { latest[attempt.sessionID] = attempt }
        }
        if integratedTargets != targets { integratedTargets = targets }
        for (sessionID, attempt) in latest {
            let current = mergeAttempts[sessionID]
            // Keep detail/output from status reads for the same unchanged attempt.
            guard current?.requestID != attempt.requestID || current?.state != attempt.state else { continue }
            let changed = current?.requestID == attempt.requestID
            publish(attempt)
            if attempt.state.isPending || changed { track(attempt.requestID) }
        }
    }
}
