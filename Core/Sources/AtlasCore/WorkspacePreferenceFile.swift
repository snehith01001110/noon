import Darwin
import Foundation

/// Atomically replaces a presentation file without Foundation's external replacement directory.
/// The caller creates the application-data directory; this helper stages only alongside its target.
enum WorkspacePreferenceFile {
    static func write(_ bytes: Data, to destination: URL) throws {
        guard destination.isFileURL, !destination.path.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".atlas-preferences-\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var closed = false
        var committed = false
        defer {
            if !closed { try? handle.close() }
            if !committed { try? FileManager.default.removeItem(at: temporary) }
        }
        // Set the descriptor's mode before publishing, including under a restrictive caller umask.
        guard Darwin.fchmod(descriptor, 0o600) == 0 else { throw posixError() }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        closed = true
        guard Darwin.rename(temporary.path, destination.path) == 0 else { throw posixError() }
        committed = true
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

/// Runs preference saves off the main thread (PF6): each save writes and flushes
/// (fsync) a file, which can take hundreds of milliseconds while agents keep the
/// disk busy. Saves for one key run in order and only the newest pending one runs:
/// a later save replaces an earlier one that hasn't started.
public final class CoalescingWriter: @unchecked Sendable {
    private struct Save { let work: @Sendable () throws -> Void; let onError: @Sendable (any Error) -> Void }
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: [String: Save] = [:]
    private var closed = false

    public init(label: String = "dev.thenoonlight.atlas.preferences") {
        queue = DispatchQueue(label: label, qos: .utility)
    }

    public func enqueue(_ key: String, _ work: @escaping @Sendable () throws -> Void,
                        onError: @escaping @Sendable (any Error) -> Void = { _ in }) {
        let scheduled = lock.withLock {
            guard !closed else { return true }
            let scheduled = pending[key] != nil
            pending[key] = Save(work: work, onError: onError)
            return scheduled
        }
        guard !scheduled else { return }
        queue.async { [self] in
            guard let save = lock.withLock({ pending.removeValue(forKey: key) }) else { return }
            do { try save.work() } catch { save.onError(error) }
        }
    }

    /// Waits until every enqueued save has run.
    public func flush() { queue.sync {} }

    /// Refuses later saves, then waits for the ones already enqueued: after this no
    /// save can start (quitting; Remove All Atlas Data deletes the folder next).
    public func close() {
        lock.withLock { closed = true }
        flush()
    }
}
