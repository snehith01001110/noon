import Foundation
import Darwin

/// The task service's diagnostics on disk (RG3): `<data>/Logs/runtime.log`,
/// each line stamped with the time it arrived, kept under `limit` bytes with
/// one previous copy, `runtime.log.1`. It never creates the data folder, so a
/// late line after Remove All Atlas Data can't bring it back, and a write that
/// fails is dropped: the log never affects the connection. Not thread-safe;
/// `RuntimeClient` uses it on its own queue.
public final class RuntimeLogFile {
    public static let defaultLimit = 4 * 1024 * 1024
    /// A line longer than this is written in pieces, so memory stays bounded.
    static let longestLine = 16 * 1024

    public let dataDirectory: URL
    public let limit: Int
    private let relativeName: String
    public var directory: URL { Self.directory(dataDirectory: dataDirectory).appendingPathComponent(relativeName).deletingLastPathComponent() }
    public var url: URL { directory.appendingPathComponent(URL(fileURLWithPath: relativeName).lastPathComponent) }
    public var previousURL: URL { url.appendingPathExtension("1") }
    private var descriptor: Int32 = -1
    private var partial = Data()
    /// The last 8 KiB of lines that aren't routine task-lifecycle lines, for a
    /// disconnect message: what the task service said before it ended.
    public private(set) var notable = Data()
    private let clock: () -> Date

    public static func directory(dataDirectory: URL) -> URL {
        dataDirectory.appendingPathComponent("Logs", isDirectory: true)
    }

    public init(dataDirectory: URL, relativeName: String = "runtime.log", limit: Int = RuntimeLogFile.defaultLimit, clock: @escaping () -> Date = Date.init) {
        let parts = relativeName.split(separator: "/", omittingEmptySubsequences: false)
        self.relativeName = !parts.isEmpty && parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
            && !relativeName.hasPrefix("/") ? relativeName : "runtime.log"
        self.dataDirectory = dataDirectory; self.limit = max(limit, 1024); self.clock = clock
    }
    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

    /// Atlas's own line, such as which version started the task service.
    public func note(_ text: String) { write(line: Data(("Noon: " + text).utf8)) }

    /// Bytes from the task service's standard error; a line is written once its
    /// newline arrives.
    public func append(_ data: Data) {
        partial.append(data)
        while let newline = partial.firstIndex(of: 10) {
            received(line: Data(partial[partial.startIndex..<newline]))
            partial.removeSubrange(partial.startIndex...newline)
        }
        while partial.count >= Self.longestLine {
            received(line: Data(partial.prefix(Self.longestLine)))
            partial.removeSubrange(partial.startIndex..<partial.startIndex + Self.longestLine)
        }
    }

    /// Writes what is left of an unfinished line (the task service ended).
    public func finish() {
        if !partial.isEmpty { received(line: partial); partial.removeAll() }
    }

    /// The runtime's own lines for each task (`session …`) and its start
    /// (`atlas-runtime <version> serving, …`) are routine.
    static func isRoutine(_ line: Data) -> Bool {
        line.starts(with: Data("session ".utf8))
            || (line.starts(with: Data("atlas-runtime ".utf8)) && line.range(of: Data(" serving, process ".utf8)) != nil)
    }

    private func received(line: Data) {
        write(line: line)
        guard !Self.isRoutine(line) else { return }
        notable.append(line); notable.append(10)
        if notable.count > 8192 { notable = Data(notable.suffix(8192)) }
    }

    private let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        return formatter
    }()

    private func write(line: Data) {
        var entry = Data((stamp.string(from: clock()) + " ").utf8)
        entry.append(line); entry.append(10)
        guard open() else { return }
        // Another client's log may have rotated the file (reconnecting
        // overlaps two), so its current size comes from the file itself.
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { close(); return }
        if info.st_size > 0, Int(info.st_size) + entry.count > limit { rotate(); guard open() else { return } }
        let written = entry.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        if written != entry.count { close() }
    }

    /// Opens (or reopens) the log inside an existing data folder, creating only
    /// `Logs` (0700) and the file (0600); never follows a symbolic link.
    private func open() -> Bool {
        if descriptor >= 0 {
            // Still the file at `runtime.log`? Rotated or deleted, open it again.
            var current = stat(), path = stat()
            if fstat(descriptor, &current) == 0, lstat(url.path, &path) == 0,
               current.st_ino == path.st_ino, current.st_dev == path.st_dev { return true }
            close()
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dataDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        let logs = Self.directory(dataDirectory: dataDirectory)
        if mkdir(logs.path, 0o700) != 0 && errno != EEXIST { return false }
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { return false }
        let fd = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { Darwin.close(fd); return false }
        descriptor = fd
        return true
    }

    private func close() {
        if descriptor >= 0 { Darwin.close(descriptor) }
        descriptor = -1
    }

    /// The current log becomes the previous copy; the one before is deleted.
    /// If that fails the current log is deleted instead, so it stays bounded.
    private func rotate() {
        close()
        if Darwin.rename(url.path, previousURL.path) != 0 { _ = unlink(url.path) }
    }
}
