import Foundation

/// The real-runtime fixture's project configs while they include a FIFO, and its cleanup
/// however it ends (test_inspection_coordinator.swift).
final class BlockedConfigs {
    var originals: [URL: Data] = [:]

    /// Puts the configs back, ends the Gits still waiting on a FIFO and removes the folder.
    func end(removing root: URL) {
        for (config, original) in originals { try? original.write(to: config) }
        endBlockedGit(naming: root.lastPathComponent)
        try? FileManager.default.removeItem(at: root)
    }

    /// A task's workspace watcher doesn't wait for its Git when the task ends, and with the
    /// FIFO gone nothing would end it. Only a Git whose command names this run's own folder.
    private func endBlockedGit(naming folder: String) {
        let ps = Process(), output = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,command="]; ps.standardOutput = output
        guard (try? ps.run()) != nil else { return }
        let rows = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        for row in rows.split(separator: "\n") where row.contains(folder) {
            let fields = row.split(separator: " ", maxSplits: 2)
            guard fields.count == 3, fields[1].hasSuffix("/git"), let pid = pid_t(fields[0]) else { continue }
            kill(pid, SIGKILL)
            print("ended a Git left waiting on the fixture's FIFO: \(pid)")
        }
    }
}
