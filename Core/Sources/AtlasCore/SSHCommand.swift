import Foundation
import Darwin

public struct SSHCommand: Sendable {
    public let executable: URL
    public let arguments: [String]
    public let environment: [String: String]
    public var input: Data?
    public var progress: (@Sendable (Int) -> Void)?
    public var timeout: TimeInterval
    public init(executable: URL, arguments: [String], environment: [String: String], input: Data? = nil, timeout: TimeInterval = 60, progress: (@Sendable (Int) -> Void)? = nil) {
        self.executable = executable; self.arguments = arguments; self.environment = environment
        self.input = input; self.timeout = timeout; self.progress = progress
    }
}
public struct SSHCommandResult: Sendable {
    public let status: Int32
    public let output: Data
    public let error: Data
    public init(status: Int32, output: Data = Data(), error: Data = Data()) { self.status = status; self.output = output; self.error = error }
    public var text: String { String(decoding: output, as: UTF8.self) }
    public var diagnostic: String { String(decoding: error, as: UTF8.self) }
}

/// Finite control channels only (never authentication). Output is bounded and
/// drained concurrently with input. Cancellation terminates only this process.
public enum SSHCommands {
    public static func run(_ command: SSHCommand) async throws -> SSHCommandResult {
        let operation = SSHCommandOperation(command)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await operation.run()
        } onCancel: { operation.cancel() }
    }
}
private final class SSHCommandOperation: @unchecked Sendable {
    let command: SSHCommand
    let process = Process()
    let input = Pipe(), output = Pipe(), error = Pipe()
    let lock = NSLock()
    var cancelled = false, timedOut = false, finished = false
    var stdout = Data(), stderr = Data()
    var streamsFinished = false
    var continuation: CheckedContinuation<SSHCommandResult, any Error>?
    init(_ command: SSHCommand) { self.command = command }
    func run() async throws -> SSHCommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [self] in
                lock.lock()
                if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                process.executableURL = command.executable; process.arguments = command.arguments; process.environment = command.environment
                process.standardInput = input; process.standardOutput = output; process.standardError = error
                do { try process.run() } catch { lock.unlock(); complete(error: error); return }
                lock.unlock()
                _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? input.fileHandleForReading.close(); try? output.fileHandleForWriting.close(); try? error.fileHandleForWriting.close()
                let group = DispatchGroup()
                for (handle, diagnostic) in [(output.fileHandleForReading, false), (error.fileHandleForReading, true)] {
                    group.enter()
                    DispatchQueue.global(qos: .utility).async { [self] in
                        let fd = handle.fileDescriptor
                        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                        var buffer = [UInt8](repeating: 0, count: 8192)
                        while true {
                            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                            _ = poll(&event, 1, 100)
                            let n = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
                            if n > 0 {
                                lock.withLock {
                                    if diagnostic { stderr.append(contentsOf: buffer.prefix(n)); stderr = Data(stderr.suffix(65536)) }
                                    else if stdout.count < 1_048_576 { stdout.append(contentsOf: buffer.prefix(min(n, 1_048_576 - stdout.count))) }
                                }
                            } else if n < 0 && errno == EINTR { continue }
                            else if n < 0 && errno == EAGAIN {
                                if lock.withLock({ streamsFinished }) { break }
                            } else { break }
                        }
                        group.leave()
                    }
                }
                group.enter()
                DispatchQueue.global(qos: .utility).async { [self] in
                    defer { try? input.fileHandleForWriting.close(); group.leave() }
                    guard let bytes = command.input else { return }
                    let fd = input.fileHandleForWriting.fileDescriptor
                    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                    bytes.withUnsafeBytes { raw in
                        var offset = 0
                        while offset < raw.count, !lock.withLock({ streamsFinished || cancelled }) {
                            var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                            _ = poll(&event, 1, 100)
                            let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), min(65536, raw.count - offset))
                            if n > 0 { offset += n; command.progress?(offset) }
                            else if n < 0 && [EINTR, EAGAIN].contains(errno) { continue } else { break }
                        }
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + command.timeout) { [weak self] in self?.cancel(timeout: true) }
                process.waitUntilExit()
                // A ProxyCommand descendant can retain a pipe after ssh exits.
                // Stop all readers/writers after draining available bytes; never
                // wait for such an inherited descriptor to reach EOF.
                lock.withLock { streamsFinished = true }
                group.wait()
                try? output.fileHandleForReading.close(); try? error.fileHandleForReading.close()
                complete()
            }
        }
    }
    func cancel(timeout: Bool = false) {
        lock.withLock {
            guard !finished else { return }
            cancelled = true; timedOut = timeout
            if process.isRunning {
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { if !self.finished && self.process.isRunning { _ = kill(self.process.processIdentifier, SIGKILL) } }
                }
            }
        }
    }
    func complete(error: (any Error)? = nil) {
        let delivery: (CheckedContinuation<SSHCommandResult, any Error>?, Result<SSHCommandResult, any Error>) = lock.withLock {
            finished = true
            let result: Result<SSHCommandResult, any Error>
            if timedOut { result = .failure(RuntimeFailure("The SSH command timed out.")) }
            else if cancelled { result = .failure(CancellationError()) }
            else if let error { result = .failure(error) }
            else { result = .success(SSHCommandResult(status: process.terminationStatus, output: stdout, error: stderr)) }
            defer { self.continuation = nil }
            return (continuation, result)
        }
        delivery.0?.resume(with: delivery.1)
    }
}
