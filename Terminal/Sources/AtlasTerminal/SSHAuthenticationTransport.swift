import Foundation
import Darwin
import AtlasCore
import SwiftTerm

/// A dedicated authentication PTY. It never uses the runtime terminal's
/// diagnostics/performance/output journal paths. Its consumer is the host sheet.
@MainActor public final class SSHAuthenticationTransport: SSHMasterTerminal, @preconcurrency LocalProcessDelegate {
    private var process: LocalProcess?
    private var onOutput: (@Sendable (Data) -> Void)?
    private var onExit: (@Sendable (Int32?) -> Void)?
    private var columns = 80, rows = 24
    public init() {}
    public func start(executable: URL, arguments: [String], environment: [String: String],
                      output: @escaping @Sendable (Data) -> Void, exited: @escaping @Sendable (Int32?) -> Void) throws {
        guard process == nil else { throw RuntimeFailure("The SSH terminal is already running.") }
        onOutput = output; onExit = exited
        let child = LocalProcess(delegate: self, dispatchQueue: .main, deliverExitAfterOutput: true)
        process = child
        var env = environment; env["TERM"] = "xterm-256color"
        // Authentication must stay on this PTY, even in a Finder environment
        // carrying an askpass helper or DISPLAY from some unrelated application.
        env["SSH_ASKPASS_REQUIRE"] = "never"; env.removeValue(forKey: "SSH_ASKPASS")
        child.startProcess(executable: executable.path, args: arguments, environment: env.map { "\($0.key)=\($0.value)" })
        guard child.running else { process = nil; throw RuntimeFailure("Couldn't start the SSH terminal.") }
    }
    public func send(_ data: Data) { process?.send(data: ArraySlice(data)) }
    public func resize(columns: Int, rows: Int) {
        self.columns = max(1, min(columns, 1000)); self.rows = max(1, min(rows, 1000))
        if let process, process.childfd >= 0 {
            var size = getWindowSize()
            _ = ioctl(process.childfd, TIOCSWINSZ, &size)
        }
    }
    public func terminate() {
        let pid = process?.shellPid ?? 0
        process?.terminate(); process = nil; onOutput = nil; onExit = nil
        // LocalProcess cancels its exit monitor on terminate. Reap this owned
        // forkpty child ourselves, escalating only if it ignores termination.
        if pid > 0 {
            Task.detached {
                var status: Int32 = 0
                for _ in 0..<100 {
                    let result = waitpid(pid, &status, WNOHANG)
                    if result == pid || (result < 0 && errno == ECHILD) { return }
                    usleep(10_000)
                }
                _ = kill(pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            }
        }
    }
    public func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        guard source === process else { return }
        process = nil; let handler = onExit; onOutput = nil; onExit = nil
        handler?(exitCode)
    }
    public func dataReceived(slice: ArraySlice<UInt8>) { onOutput?(Data(slice)) }
    public func getWindowSize() -> winsize { winsize(ws_row: UInt16(rows), ws_col: UInt16(columns), ws_xpixel: 0, ws_ypixel: 0) }
}
