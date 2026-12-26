import CryptoKit
import Foundation

/// AT3: a file given to a new task, as the runtime keeps it on the task's record
/// (`attachments` of `session.start`, capability `task_attachments_v1`).
public struct TaskAttachment: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case image, file
        /// A newer host's kind is a file here: one word never loses a whole snapshot.
        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .file
        }
    }
    /// The name on disk (`TaskAttachments.storedName`).
    public let file: String
    /// The name the user knows.
    public let name: String
    public let kind: Kind
    public let size: Int64
    public let sha256: String
    public var id: String { file }

    public init(file: String, name: String, kind: Kind, size: Int64, sha256: String) {
        self.file = file; self.name = name; self.kind = kind; self.size = size; self.sha256 = sha256
    }
    /// Its bytes as one attachment of a task: `number` is its place in the list, from 1.
    public init(name: String, number: Int, kind: Kind, data: Data) {
        self.init(file: TaskAttachments.storedName(name, number: number), name: TaskAttachments.shownName(name), kind: kind,
                  size: Int64(data.count), sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    /// "error.log, 787 KB".
    public var line: String { "\(name), \(TaskAttachments.size(size))" }

    /// As the protocol names it, for `session.start` and (with a piece) `attachment.put`.
    public var fields: [String: JSONValue] {
        ["file": .string(file), "name": .string(name), "kind": .string(kind.rawValue), "size": .number(Double(size)), "sha256": .string(sha256)]
    }
}

/// AT3: what can be attached, how it is named and sent, and the words for each refusal.
public enum TaskAttachments {
    /// The runtime's limits (`Runtime/src/attachments.rs`).
    public static let countLimit = 10
    public static let fileLimit: Int64 = 20 * 1024 * 1024
    public static let totalLimit: Int64 = 50 * 1024 * 1024
    /// One piece of an upload: small enough that typing on a slow host isn't held up.
    public static let pieceBytes = 256 * 1024
    static let storedNameLimit = 64
    static let shownNameLimit = 255

    // MARK: Names

    /// `<number>-<letters, digits, dot, dash, underscore>`, at most 64 characters, keeping
    /// the extension; "file" when nothing of the name is left.
    public static func storedName(_ name: String, number: Int) -> String {
        func plain(_ text: Substring) -> String {
            var out = ""
            for scalar in String(text).decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(scalar.value) {
                let keep = scalar.isASCII && (scalar.properties.isAlphabetic || (48...57).contains(scalar.value) || scalar == "-" || scalar == "_" || scalar == ".")
                // One underscore for a run of what isn't kept.
                if keep { out.unicodeScalars.append(scalar) } else if out.last != "_" { out.append("_") }
            }
            return out
        }
        func isWord(_ character: Character) -> Bool { character.isASCII && (character.isLetter || character.isNumber) }
        let dot = name.lastIndex(of: ".").flatMap { $0 > name.startIndex ? $0 : nil }
        var ending = dot.map { plain(name[name.index(after: $0)...]) } ?? ""
        if ending.count > 16 || !ending.contains(where: isWord) { ending = "" }
        let base = ending.isEmpty ? name[...] : name[..<(dot ?? name.endIndex)]
        var stem = String(plain(base).drop { !isWord($0) })
        while stem.last == "_" || stem.last == "." { stem.removeLast() }
        if stem.isEmpty { stem = "file" }
        let prefix = "\(number)-", suffix = ending.isEmpty ? "" : ".\(ending)"
        return prefix + stem.prefix(storedNameLimit - prefix.count - suffix.count) + suffix
    }

    /// The name shown and told to the agent: at most 255 bytes, without control characters.
    public static func shownName(_ name: String) -> String {
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
            .trimmingCharacters(in: .whitespaces)
        guard clean.utf8.count > shownNameLimit else { return clean.isEmpty ? "file" : clean }
        let suffix = (clean as NSString).pathExtension
        let ending = suffix.isEmpty || suffix.utf8.count > 16 ? "…" : "….\(suffix)"
        var stem = ending == "…" ? clean : (clean as NSString).deletingPathExtension
        while stem.utf8.count + ending.utf8.count > shownNameLimit { stem.removeLast() }
        return stem + ending
    }

    /// PNG, JPEG, GIF or WebP by content, which is what both agents take as an image.
    public static func kind(_ start: Data) -> TaskAttachment.Kind {
        let bytes = [UInt8](start.prefix(12))
        let image = bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) || bytes.starts(with: [0xFF, 0xD8, 0xFF])
            || bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8))
            || (bytes.starts(with: Array("RIFF".utf8)) && bytes.count == 12 && Array(bytes[8...]) == Array("WEBP".utf8))
        return image ? .image : .file
    }

    public static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory) }

    // MARK: What was pasted or dropped

    public enum Offer: Equatable, Sendable {
        /// Files on this Mac: attach each.
        case files
        /// Text, pasted as before.
        case text
        /// A picture without a file.
        case picture
    }
    /// What a pasteboard means, from what it holds. Text wins over a picture (a copied
    /// spreadsheet cell carries both), except the lone address a copied web image comes with.
    public static func offer(hasFiles: Bool, text: String?, hasPicture: Bool) -> Offer {
        if hasFiles { return .files }
        if let text, !text.isEmpty, !(hasPicture && isOneURL(text)) { return .text }
        return hasPicture ? .picture : .text
    }
    public static func isOneURL(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.contains(where: \.isWhitespace) && text.range(of: "^(https?|data|blob|file):", options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Limits, in words

    /// Why one more file can't join those attached (their sizes); nil when it can.
    public static func problem(adding name: String, size: Int64, to attached: [Int64]) -> String? {
        if attached.count >= countLimit { return "A task can have up to \(countLimit) attachments. “\(shownName(name))” wasn’t attached." }
        if size > fileLimit { return "“\(shownName(name))” is larger than 20 MB, the most an attachment can be." }
        if attached.reduce(size, +) > totalLimit { return "Attachments can be up to 50 MB together. “\(shownName(name))” wasn’t attached." }
        return nil
    }
    public static let folders = "Attach files, not folders."
    public static func unreadable(_ name: String) -> String { "“\(shownName(name))” couldn’t be read." }
    public static func changed(_ name: String) -> String {
        "“\(shownName(name))” was moved, deleted or changed since you attached it. Remove it, or attach it again."
    }
    public static func tooLate(_ name: String) -> String { "“\(shownName(name))” came after the task was sent, so it wasn’t attached." }
    /// The project's computer can't take attachments; `host` is nil for this Mac.
    public static func unavailable(host: String?) -> String {
        host.map { "Noon’s helper on \($0) is older than this Noon and can’t take attachments yet." }
            ?? "This version of Noon can’t take attachments. Reinstall Noon."
    }
    /// AT4: the computer of a started task can't take more files.
    public static func laterUnavailable(host: String?) -> String {
        host.map { "Files can be added here once Noon’s helper on \($0) updates." }
            ?? "This version of Noon can’t add files to a task. Reinstall Noon."
    }
    /// AT4: a file dropped on the user's own terminal of another computer.
    public static func notOnHost(_ host: String) -> String { "Files on this Mac can’t be dropped in a terminal on \(host)." }
    /// AT4: files that never arrived, by name (three at most). The reason is in the words an
    /// alert would use: it would replace the client's own, and the names with them.
    public static func notAdded(_ names: [String], error: any Error) -> String {
        let late = (error as? RuntimeFailure)?.code == "local_timeout"
        let why = late ? "The task’s computer took too long to answer." : AtlasIssue(error.localizedDescription).message
        let shown = names.prefix(3).map { "“\(shownName($0))”" }.joined(separator: ", ")
        let all = names.count > 3 ? "\(shown) and \(names.count - 3) more" : shown
        return "\(all) \(names.count == 1 ? "wasn’t" : "weren’t") added: \(why)"
    }
    /// AT4: files saved for the task whose agent can't take their paths yet.
    public static func waiting(_ names: [String], why: String) -> String {
        "\(names.count == 1 ? "“\(shownName(names[0]))” is" : "\(names.count) files are") saved. \(why) Noon adds the path when it can."
    }
    /// AT4: a file that arrived but couldn't be named to the agent.
    public static func notPasted(_ name: String, path: String, why: String) -> String {
        "“\(shownName(name))” is saved for the task but not in its message: \(why) It’s at \(path)"
    }
    public static let notHere = "Attachments go with tasks started with Claude Code or Codex."

    // MARK: Sending

    /// The next piece of a file of `size` bytes once `received` have arrived.
    public static func piece(size: Int, received: Int) -> Range<Int> {
        let start = min(max(received, 0), size)
        return start..<min(start + pieceBytes, size)
    }

    /// The reply to one piece: how much of the file the runtime has.
    public struct Received: Decodable, Equatable, Sendable {
        public let received: Int
        public let done: Bool
        /// AT4: where a started task's agent finds the file, once it is done.
        public let path: String?
        public init(received: Int, done: Bool, path: String? = nil) { self.received = received; self.done = done; self.path = path }
    }
    /// A file read whole, ready to send.
    public struct Ready: Equatable, Sendable {
        public let attachment: TaskAttachment
        public let data: Data
        public init(attachment: TaskAttachment, data: Data) { self.attachment = attachment; self.data = data }
    }

    /// Sends each file one piece at a time, from where the runtime says it stopped
    /// before (the first reply of a repeated upload says so). `progress` is 0...1.
    /// Cancelling stops between pieces; what arrived is kept for the next attempt.
    /// Returns each file's last reply.
    @discardableResult public static func send(_ files: [Ready], progress: @Sendable (Double) async -> Void,
                            put: @Sendable (TaskAttachment, Int, Data) async throws -> Received) async throws -> [Received] {
        let total = max(files.reduce(0) { $0 + $1.data.count }, 1)
        var before = 0, replies: [Received] = []
        for file in files {
            var received = 0, stuck = 0
            while true {
                try Task.checkCancellation()
                let range = piece(size: file.data.count, received: received)
                let reply = try await put(file.attachment, received, Data(file.data.dropFirst(range.lowerBound).prefix(range.count)))
                if reply.done { replies.append(reply); break }
                // Each reply either moves on or is asked again once (an empty file's or a
                // repeated piece's first reply); a runtime that never moves isn't waited for.
                stuck = reply.received > received ? 0 : stuck + 1
                guard stuck < 3, (0...file.data.count).contains(reply.received) else {
                    throw RuntimeFailure("“\(file.attachment.name)” couldn’t be sent. Start the task again.")
                }
                received = reply.received
                await progress(Double(before + received) / Double(total))
            }
            before += file.data.count
            await progress(Double(before) / Double(total))
        }
        return replies
    }

    // MARK: Paths

    /// A path as a shell reads it, as Terminal writes a dropped file's: a backslash before
    /// everything but letters, digits and a few signs. Nil for one with a control character.
    public static func shellPath(_ path: String) -> String? {
        var out = ""
        for scalar in path.unicodeScalars {
            if scalar.properties.generalCategory == .control { return nil }
            if scalar.isASCII, !scalar.properties.isAlphabetic, !(48...57).contains(scalar.value), !"/._-+:@%,=".unicodeScalars.contains(scalar) {
                out.append("\\")
            }
            out.unicodeScalars.append(scalar)
        }
        return out.isEmpty ? nil : out
    }
}

extension RuntimeClient {
    /// One piece of a new task's file (`attachment.put`). A piece the runtime is still
    /// writing (an upload stopped a moment ago) is waited for. `started`: for a task that
    /// has started (AT4), whose last reply says where the file is.
    public func putAttachment(task: String, _ attachment: TaskAttachment, offset: Int, piece: Data,
                              started: Bool = false) async throws -> TaskAttachments.Received {
        var params = attachment.fields
        params["task"] = .string(task); params["offset"] = .number(Double(offset)); params["data"] = .string(piece.base64EncodedString())
        if started { params["started"] = .bool(true) }
        var tries = 0, unanswered = 0
        while true {
            do { return try await request("attachment.put", params: .object(params), timeout: 60, as: TaskAttachments.Received.self) }
            catch let failure as RuntimeFailure where (failure.code == "busy" || failure.code == "not_sent") && tries < 40 {
                tries += 1
                try await Task.sleep(for: .milliseconds(250))
            } catch let failure as RuntimeFailure where failure.code == "local_timeout" && unanswered < 2 {
                // Sent, its answer late: the same piece again only says how much is there.
                unanswered += 1
            }
        }
    }
}
