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
