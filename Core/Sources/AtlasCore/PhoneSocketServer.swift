import Darwin
import Foundation

// PH1, PH8: the Unix socket a paired phone's connections arrive on: the gateway
// (`noon-phone-gateway`) joins each phone's stream to its own socket, so the socket says
// which phone it is. Like the runtime's `control.sock` (PROTOCOL.md, "Connections"):
// mode 0600 in the 0700 data folder, a peer of another user id refused.

public final class PhoneSocketServer: @unchecked Sendable {
    public struct Failure: Error, LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Each phone's socket in Noon's data folder, `phone-<id>.sock`.
    public static func path(folder: String, phoneID: String) -> String {
        (folder.hasSuffix("/") ? folder : folder + "/") + "phone-\(phoneID).sock"
    }

    public let path: String
    private let queue: DispatchQueue
    private var descriptor: Int32 = -1
    private var source: DispatchSourceRead?
    private var inode: ino_t = 0
    /// Connection IDs are unique across every server in the process (one per phone).
    private static let idLock = NSLock()
    nonisolated(unsafe) private static var lastID = 0
    static func nextConnectionID() -> Int { idLock.withLock { lastID += 1; return lastID } }
    /// Called on the server's queue for each accepted connection.
    public var onConnect: @Sendable (PhoneSocketConnection) -> Void = { _ in }

    public init(path: String, queue: DispatchQueue = DispatchQueue(label: "dev.thenoonlight.atlas.phone")) {
        self.path = path; self.queue = queue
    }

    public func start() throws {
        try queue.sync {
            guard descriptor < 0 else { return }
            // Only a socket left by an earlier Noon is removed; one data folder has one app.
            var status = stat()
            if lstat(path, &status) == 0 {
                guard status.st_mode & S_IFMT == S_IFSOCK else {
                    throw Failure("Something that isn't Noon's socket is at \(path).")
                }
                unlink(path)
            }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Self.failure("make the phone socket") }
            do {
                try Self.withAddress(path) { address, length in
                    guard bind(fd, address, length) == 0 else { throw Self.failure("open the phone socket") }
                }
            } catch { close(fd); throw error }
            chmod(path, 0o600)
            inode = fileInode ?? 0
            guard listen(fd, 8) == 0 else { let error = Self.failure("listen on the phone socket"); close(fd); unlink(path); throw error }
            Self.setNonBlocking(fd)
            descriptor = fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptPending() }
            source.setCancelHandler { close(fd) }
            self.source = source
            source.resume()
        }
    }

    /// PH21: accepting, with a socket still where the gateway looks for it. Another one
    /// there is another Noon's on this folder: two never take it from each other in turns.
    public var isServed: Bool { queue.sync { descriptor >= 0 && fileInode != nil } }

    private var fileInode: ino_t? {
        var status = stat()
        return lstat(path, &status) == 0 ? status.st_ino : nil
    }

    /// Stops accepting and removes the socket; open connections stay until they close.
    public func stop() {
        queue.sync {
            guard descriptor >= 0 else { return }
            source?.cancel(); source = nil; descriptor = -1
            if fileInode == inode { unlink(path) }
        }
    }

    private func acceptPending() {
        while true {
            let fd = accept(descriptor, nil, nil)
            guard fd >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
                close(fd)
                NSLog("Noon: refused a phone socket connection from user id %d", Int32(bitPattern: uid))
                continue
            }
            Self.setNonBlocking(fd)
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            onConnect(PhoneSocketConnection(id: Self.nextConnectionID(), descriptor: fd, queue: queue))
        }
    }

    /// The socket address for `path`, for bind() or connect(). PH17: macOS takes at most
    /// 103 bytes there, which a long home folder's name passes ("/Users/<over 21
    /// characters>/Library/Application Support/…"). Such a path is reached through a link
    /// to its folder, in a private folder (0700) made in /tmp and removed right after; the
    /// socket itself is still made at `path`.
    static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        var address = sockaddr_un()
        let limit = MemoryLayout.size(ofValue: address.sun_path) - 1
        guard path.utf8.count > limit else {
            fill(&address, path)
            return try withRebound(&address, body)
        }
        let file = path as NSString
        var template = Array("/tmp/noon.XXXXXX".utf8CString)
        guard mkdtemp(&template) != nil else { throw failure("make a folder for the phone socket's path") }
        let folder = String(cString: template), link = folder + "/d"
        defer { unlink(link); rmdir(folder) }
        guard symlink(file.deletingLastPathComponent, link) == 0 else { throw failure("link the phone socket's folder") }
        let short = link + "/" + file.lastPathComponent
        guard short.utf8.count <= limit else { throw Failure("The phone socket's name is too long: \(file.lastPathComponent)") }
        fill(&address, short)
        try withRebound(&address, body)
    }

    private static func fill(_ address: inout sockaddr_un, _ path: String) {
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            let bytes = Array(path.utf8)
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
    }

    private static func withRebound(_ address: inout sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        try withUnsafePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    static func failure(_ what: String) -> Failure {
        Failure("Noon couldn't \(what): \(String(cString: strerror(errno))).")
    }
}

/// One phone's connection: lines in, bytes out, on the server's queue.
public final class PhoneSocketConnection: @unchecked Sendable {
    public let id: Int
    private let descriptor: Int32
    private let queue: DispatchQueue
    private var reader: DispatchSourceRead?
    private var writer: DispatchSourceWrite?
    private var writerRunning = false
    private var outgoing = Data()
    private var lines = PhoneLineBuffer()
    private var closed = false
    /// `closeAfterSending()` was called: close once everything queued is written.
    private var closing = false
    /// How long `closeAfterSending()` waits for a phone that doesn't read.
    public static let closeAfterSendingLimit: DispatchTimeInterval = .seconds(2)
    /// More unsent than this and the phone isn't reading: the connection closes. Output
    /// waits for room (`drained`), so only a phone that is gone gets here.
    public static let outgoingLimit = 4 << 20
    /// PH19: this little unsent is room for more output.
    public static let roomBelow = 32 << 10
    private var roomWaiters: [CheckedContinuation<Void, Never>] = []
    public var onLine: @Sendable (Data) -> Void = { _ in }
    public var onClose: @Sendable () -> Void = {}

    init(id: Int, descriptor: Int32, queue: DispatchQueue) {
        self.id = id; self.descriptor = descriptor; self.queue = queue
    }

    /// Starts reading; set `onLine` and `onClose` first.
    public func start() {
        queue.async { [self] in
            guard !closed, reader == nil else { return }
            let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            reader.setEventHandler { [weak self] in self?.readAvailable() }
            self.reader = reader
            let writer = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
            writer.setEventHandler { [weak self] in self?.flush() }
            self.writer = writer
            reader.resume()
        }
    }

    public func send(_ data: Data) {
        queue.async { [self] in
            guard !closed else { return }
            outgoing.append(data)
            if outgoing.count > Self.outgoingLimit { finish(); return }
            flush()
        }
    }

    /// PH19: returns once little is left to write, or the connection closed.
    public func drained() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if closed || outgoing.count < Self.roomBelow { continuation.resume() } else { roomWaiters.append(continuation) }
            }
        }
    }

    private func wakeRoomWaiters() {
        let waiters = roomWaiters
        roomWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    public func close() { queue.async { [self] in finish() } }

    /// Closes once what was sent before is written (PH12: the `bye` as Noon quits, a
    /// refusal's words), or after `closeAfterSendingLimit` if the phone isn't reading.
    /// The connection keeps itself until then, so the caller may let go of it at once
    /// (the sources hold it only weakly: freed, it would never write or close).
    public func closeAfterSending() {
        queue.async { [self] in
            guard !closed else { return }
            if outgoing.isEmpty { finish(); return }
            closing = true
            queue.asyncAfter(deadline: .now() + Self.closeAfterSendingLimit) { [self] in finish() }
        }
    }

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while !closed {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                do {
                    for line in try lines.append(Data(buffer[0..<count])) where !closed { onLine(line) }
                } catch { finish(); return }
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                finish(); return
            } else if errno == EAGAIN { return }
        }
    }

    private func flush() {
        while !outgoing.isEmpty && !closed {
            let written = outgoing.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            if written > 0 { outgoing.removeSubrange(0..<written); continue }
            if written < 0 && errno == EINTR { continue }
            if written < 0 && errno == EAGAIN { break }
            finish(); return
        }
        outgoing = Data(outgoing)
        if outgoing.count < Self.roomBelow { wakeRoomWaiters() }
        if outgoing.isEmpty, closing { finish(); return }
        // Wait for room only while bytes are left.
        if outgoing.isEmpty, writerRunning { writer?.suspend(); writerRunning = false }
        else if !outgoing.isEmpty, !writerRunning, let writer { writer.resume(); writerRunning = true }
    }

    private func finish() {
        guard !closed else { return }
        release()
        onClose()
    }

    /// Let go of while open (PH19): closed like any other. libdispatch traps when a
    /// suspended source, as the writer mostly is, is freed.
    deinit { if !closed { release() } }

    private func release() {
        closed = true
        outgoing = Data()
        wakeRoomWaiters()
        // libdispatch needs the descriptor open until every source on it has finished
        // cancelling: it closes after the last cancel handler, so its number can't be
        // reused by a new connection while an old source is still registered.
        let fd = descriptor
        let sources: [DispatchSourceProtocol] = [reader, writer].compactMap { $0 }
        if sources.isEmpty {
            Darwin.close(fd)
        } else {
            let remaining = CancelCount(sources.count)
            for source in sources { source.setCancelHandler { if remaining.done() { Darwin.close(fd) } } }
            if let writer, !writerRunning { writer.resume() }
            for source in sources { source.cancel() }
        }
        reader = nil; writer = nil
    }
}

/// Counts cancel handlers down to the last one.
private final class CancelCount: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    init(_ count: Int) { left = count }
    func done() -> Bool { lock.withLock { left -= 1; return left == 0 } }
}
