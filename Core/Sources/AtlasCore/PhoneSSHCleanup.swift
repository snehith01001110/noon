import Foundation

// PH10: Noon for iPhone no longer uses SSH (docs/PHONE_ANYWHERE_SPRINT.md). A Noon from
// PH1–PH7 gave each phone a line in `~/.ssh/authorized_keys`, ending in
// `noon-iphone:<id>`, whose forced command joined the phone's key to its socket in that
// build's data folder. At each start Noon removes the lines that lead to its own data
// folder (not another build's) and keeps every other line byte for byte.

public enum PhoneSSHCleanup {
    /// The tag that ended each phone's line.
    public static let tag = "noon-iphone:"

    /// `~/.ssh/authorized_keys` of the user Noon runs as.
    public static func defaultFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".ssh", isDirectory: true).appendingPathComponent("authorized_keys")
    }

    /// Removes the phones' lines that lead to a socket in `socketFolder`; returns their
    /// phone IDs. Nothing is written when there are none. A file that isn't UTF-8 text is
    /// left alone (an error).
    @discardableResult
    public static func removeLines(from file: URL, socketFolder: String) throws -> [String] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        guard let text = String(data: data, encoding: .utf8) else {
            throw PhoneSocketServer.Failure("\(file.path) isn't text Noon can edit safely; nothing was changed.")
        }
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        let endsWithNewline = text.hasSuffix("\n")
        if endsWithNewline { lines.removeLast() }
        var removed: [String] = []
        lines.removeAll { line in
            guard let id = phoneID(of: line),
                  line.contains("'\(PhoneSocketServer.path(folder: socketFolder, phoneID: id))'") else { return false }
            removed.append(id)
            return true
        }
        guard !removed.isEmpty else { return [] }
        var out = lines.joined(separator: "\n")
        if endsWithNewline && !lines.isEmpty { out += "\n" }
        try write(out, to: file)
        return removed
    }

    /// A line's phone, when Noon wrote it: it starts with Noon's `restrict,command="`
    /// and its last word is `noon-iphone:<id>` (6–32 letters and digits).
    static func phoneID(of line: String) -> String? {
        guard line.hasPrefix("restrict,command=\""), let last = line.split(separator: " ").last,
              last.hasPrefix(tag) else { return nil }
        let id = String(last.dropFirst(tag.count))
        guard (6...32).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return id
    }

    /// Written beside the file (through a symlink, beside its target) and renamed over
    /// it, so sshd never reads half a file; mode 0600.
    private static func write(_ text: String, to file: URL) throws {
        let target = file.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(target.lastPathComponent).noon-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw PhoneSocketServer.Failure("Noon couldn't write in \(folder.path).")
        }
        if rename(temporary.path, target.path) != 0 {
            let reason = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw PhoneSocketServer.Failure("Noon couldn't update \(target.path): \(reason).")
        }
    }
}
