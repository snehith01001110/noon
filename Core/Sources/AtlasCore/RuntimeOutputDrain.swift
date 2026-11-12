import Foundation

/// Completion is marked by stdout's EOF item on the client's serial state queue,
/// following every previously read frame. Process exit alone cannot establish it.
final class RuntimeOutputDrain: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    func complete() { lock.withLock { ended = true } }
    func wait(seconds: TimeInterval) async -> Bool {
        guard seconds.isFinite, seconds >= 0 else { return false }
        let deadline = Date().addingTimeInterval(seconds)
        while !Task.isCancelled {
            if lock.withLock({ ended }) { return true }
            if Date() >= deadline { return false }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return false
    }
}
