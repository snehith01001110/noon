import Foundation

// PH1: a paired phone's line in `~/.ssh/authorized_keys`. Its key may do one thing:
// join the SSH channel to Noon's phone socket. Noon writes only lines it tagged
// (`noon-iphone:<id>`), and keeps every other line byte for byte.

public enum PhoneAuthorizedKeys {
    public struct Failure: Error, LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// The default file: `~/.ssh/authorized_keys` of the user Noon runs as.
    public static func defaultFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".ssh", isDirectory: true).appendingPathComponent("authorized_keys")
    }

    /// Each phone's socket: which socket a connection arrives on says which phone's
    /// key opened it, so the forced command is one plain program, whatever the
    /// user's login shell is.
    public static func socketPath(folder: String, phoneID: String) -> String {
        (folder.hasSuffix("/") ? folder : folder + "/") + "phone-\(phoneID).sock"
    }

    /// `restrict` turns off forwarding, agents and terminals; the forced command
    /// replaces whatever the phone asks to run, and joins the channel to the phone's
    /// own socket. It ends when that socket closes (Noon quit, the phone removed).
    public static func line(publicKey: String, phoneID: String, socketPath: String) throws -> String {
        guard isValidID(phoneID) else { throw Failure("That phone's name in Noon isn't valid.") }
        guard !socketPath.isEmpty, !socketPath.contains(where: { "'\"\\\n\r$`".contains($0) }) else {
            throw Failure("Noon's data folder has a character an SSH key's command can't hold: \(socketPath)")
        }
        // The key comes from the phone: rebuilt from its 32 raw bytes, never copied, so
        // nothing it carries (a newline, a tab) can reach the file.
        guard let raw = SSHPublicKeyText.ed25519Raw(publicKey) else { throw Failure("The phone's key isn't an Ed25519 key.") }
        return "restrict,command=\"/usr/bin/nc -U '\(socketPath)'\" \(SSHPublicKeyText.ed25519(raw)) \(PhoneProtocol.keyTag)\(phoneID)"
    }

    /// Letters and digits, 6 to 32 of them.
    public static func isValidID(_ id: String) -> Bool {
        (6...32).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The phones the file holds a line for, in its order; with `socketFolder`, only
    /// lines that lead to a socket there (one Noon build's, not another's).
    public static func phoneIDs(in file: URL, socketFolder: String? = nil) throws -> [String] {
        try read(file).lines.compactMap { line in
            guard let id = tag(of: line) else { return nil }
            if let socketFolder, !line.contains("'\(socketPath(folder: socketFolder, phoneID: id))'") { return nil }
            return id
        }
    }

    /// Adds `line`, replacing any line the same phone had.
    public static func add(_ line: String, phoneID: String, to file: URL) throws {
        // One line, and one of Noon's: never a second line or a key without its command.
        guard tag(of: line) == phoneID, !line.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            throw Failure("That isn't a line Noon writes.")
        }
        var contents = try read(file)
        contents.lines.removeAll { tag(of: $0) == phoneID }
        contents.lines.append(line)
        contents.endsWithNewline = true
        try write(contents, to: file)
    }

    /// Removes the phone's line; true when there was one.
    @discardableResult
    public static func remove(phoneID: String, from file: URL) throws -> Bool {
        var contents = try read(file)
        let before = contents.lines.count
        contents.lines.removeAll { tag(of: $0) == phoneID }
        guard contents.lines.count != before else { return false }
        try write(contents, to: file)
        return true
    }

    /// A line's phone, when Noon wrote it: its last word is `noon-iphone:<id>`.
    static func tag(of line: String) -> String? {
        guard line.hasPrefix("restrict,command=\""), let last = line.split(separator: " ").last,
              last.hasPrefix(PhoneProtocol.keyTag) else { return nil }
        let id = String(last.dropFirst(PhoneProtocol.keyTag.count))
        return isValidID(id) ? id : nil
    }

    private struct Contents { var lines: [String]; var endsWithNewline: Bool }

    private static func read(_ file: URL) throws -> Contents {
        guard FileManager.default.fileExists(atPath: file.path) else { return Contents(lines: [], endsWithNewline: true) }
        let data = try Data(contentsOf: file)
        guard let text = String(data: data, encoding: .utf8) else {
            throw Failure("\(file.path) isn't text Noon can edit safely; nothing was changed.")
        }
        if text.isEmpty { return Contents(lines: [], endsWithNewline: true) }
        var lines = text.components(separatedBy: "\n")
        let endsWithNewline = text.hasSuffix("\n")
        if endsWithNewline { lines.removeLast() }
        return Contents(lines: lines, endsWithNewline: endsWithNewline)
    }

    /// Written beside the file (through a symlink, beside its target) and renamed over
    /// it, so sshd never reads half a file; mode 0600, and `~/.ssh` 0700 if Noon makes it.
    private static func write(_ contents: Contents, to file: URL) throws {
        let target = file.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var text = contents.lines.joined(separator: "\n")
        if contents.endsWithNewline && !contents.lines.isEmpty { text += "\n" }
        let temporary = folder.appendingPathComponent(".\(target.lastPathComponent).noon-\(UUID().uuidString)")
        guard manager.createFile(atPath: temporary.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw Failure("Noon couldn't write in \(folder.path).")
        }
        if rename(temporary.path, target.path) != 0 {
            let reason = String(cString: strerror(errno))
            try? manager.removeItem(at: temporary)
            throw Failure("Noon couldn't update \(target.path): \(reason).")
        }
    }
}

/// An Ed25519 key's public half as `authorized_keys` and `known_hosts` write it.
public enum SSHPublicKeyText {
    public static func ed25519(_ raw: Data) -> String {
        func field(_ bytes: Data) -> Data {
            var length = UInt32(bytes.count).bigEndian
            return Data(bytes: &length, count: 4) + bytes
        }
        let blob = field(Data("ssh-ed25519".utf8)) + field(raw)
        return "ssh-ed25519 " + blob.base64EncodedString()
    }

    /// The 32 raw bytes of `ssh-ed25519 <base64>` (a comment after it is allowed), or nil
    /// unless it is exactly that: the name field, then a 32-byte key, nothing more.
    public static func ed25519Raw(_ text: String) -> Data? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.count <= 3, parts[0] == "ssh-ed25519",
              let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let name = Data("ssh-ed25519".utf8)
        let expected = 4 + name.count + 4 + 32
        guard blob.count == expected else { return nil }
        let bytes = [UInt8](blob)
        func length(at i: Int) -> Int { bytes[i..<i + 4].reduce(0) { $0 << 8 | Int($1) } }
        guard length(at: 0) == name.count, Data(bytes[4..<4 + name.count]) == name,
              length(at: 4 + name.count) == 32 else { return nil }
        let raw = Data(bytes[(8 + name.count)...])
        return ed25519(raw) == "ssh-ed25519 " + String(parts[1]) ? raw : nil
    }
}
