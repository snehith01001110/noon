import Foundation

// FV2: the Explorer's and documents' data (the Files tab's until WB2). Replies of the runtime's `files.list` and `files.read`
// (FV1, docs/PROTOCOL.md "Files (FV1)"), the folder tree built from them, and the
// editors a file can be opened in.

/// What a Files listing browses: a task's workspace or a project's checkout (FV3), or
/// (TL2) what holds a file outside both: its computer, by its host's id ("" for this
/// Mac). The runtime's `root` parameter (`{"session": id}`, `{"project": id}` or
/// `"computer"`).
public enum FilesRoot: Hashable, Sendable, CustomStringConvertible {
    case session(String)
    case project(String)
    /// Only opened files have it (`files.locate`): nothing lists, searches or writes it,
    /// and its file IDs are relative to "/".
    case computer(String)

    /// Files here are only read.
    public var isReadOnly: Bool { if case .computer = self { return true }; return false }
    public var sessionID: String? { if case .session(let id) = self { return id }; return nil }
    public var projectID: String? { if case .project(let id) = self { return id }; return nil }
    /// The runtime's `root` parameter.
    public var param: JSONValue {
        switch self {
        case .session(let id): .object(["session": .string(id)])
        case .project(let id): .object(["project": .string(id)])
        case .computer: .string("computer")
        }
    }
    public var description: String {
        switch self {
        case .session(let id): "session:\(id)"
        case .project(let id): "project:\(id)"
        case .computer(let id): "computer:\(id)"
        }
    }
    /// The root `description` names, or nil for anything else (an empty or overlong
    /// ID, another kind). Saved state (`workbench-v1.json`) keys roots this way; a
    /// computer is never saved, because an older Noon would refuse the whole file.
    public init?(storageKey: String) {
        guard storageKey.utf8.count <= 512, !storageKey.utf8.contains(0) else { return nil }
        if storageKey.hasPrefix("session:") {
            let id = String(storageKey.dropFirst("session:".count))
            guard !id.isEmpty else { return nil }
            self = .session(id)
        } else if storageKey.hasPrefix("project:") {
            let id = String(storageKey.dropFirst("project:".count))
            guard !id.isEmpty else { return nil }
            self = .project(id)
        } else { return nil }
    }
}

/// Encoded as its `description` ("session:<id>", "project:<id>"): one stable string.
extension FilesRoot: Codable {
    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let root = FilesRoot(storageKey: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a files root"))
        }
        self = root
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Changes' preview of the selected file (FV3): its diff, or the working-tree file
/// with the diff's lines tinted. One choice for the app, remembered.
public enum ChangesPreviewMode: String, Sendable {
    case diff, file
    public static let preferenceKey = "atlas.changesPreviewMode"
}

/// One child of a listed folder. `id` is the standard base64 of its raw
/// repository-relative path, the same encoding as a `ChangedFile` ID without the
/// `untracked:` prefix.
public struct FileEntry: Decodable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case file, dir, symlink, other
    }
    public let id: String
    public let name: String
    public let path: String
    public let kind: Kind
    /// Bytes; nil for a folder and for a tracked file deleted from the working tree.
    public let size: Int64?
    public let tracked: Bool
    public let ignored: Bool
    /// The two letters `git status --short` prints, for a file the task's review lists;
    /// "M" for a folder holding one. Absent for project roots.
    public let status: String?

    public var isDirectory: Bool { kind == .dir }

    enum CodingKeys: String, CodingKey { case id, name, path, kind, size, tracked, ignored, status }
    public init(id: String, name: String, path: String, kind: Kind, size: Int64? = nil,
                tracked: Bool = true, ignored: Bool = false, status: String? = nil) {
        self.id = id; self.name = name; self.path = path; self.kind = kind; self.size = size
        self.tracked = tracked; self.ignored = ignored; self.status = status
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        path = try c.decode(String.self, forKey: .path)
        // A kind added by a later runtime reads as "other": shown, never opened as text.
        kind = Kind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .other
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        tracked = try c.decodeIfPresent(Bool.self, forKey: .tracked) ?? false
        ignored = try c.decodeIfPresent(Bool.self, forKey: .ignored) ?? false
        let status = try c.decodeIfPresent(String.self, forKey: .status)
        self.status = status?.trimmingCharacters(in: .whitespaces).isEmpty == false ? status : nil
    }
}

/// One folder's children (`files.list`).
public struct FileListing: Decodable, Equatable, Sendable {
    public let rootPath: String
    public let dir: String
    public let entries: [FileEntry]
    public let truncated: Bool
    public let observedAt: Int64

    enum CodingKeys: String, CodingKey {
        case dir, entries, truncated
        case rootPath = "root_path", observedAt = "observed_at"
    }
    public init(rootPath: String, dir: String, entries: [FileEntry], truncated: Bool = false, observedAt: Int64 = 0) {
        self.rootPath = rootPath; self.dir = dir; self.entries = entries; self.truncated = truncated; self.observedAt = observedAt
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rootPath = try c.decode(String.self, forKey: .rootPath)
        dir = try c.decode(String.self, forKey: .dir)
        entries = try c.decode([FileEntry].self, forKey: .entries)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        observedAt = try c.decodeIfPresent(Int64.self, forKey: .observedAt) ?? 0
    }
    /// Everything but the observation time: a poll that found nothing new.
    public func sameContent(as other: FileListing) -> Bool {
        rootPath == other.rootPath && dir == other.dir && entries == other.entries && truncated == other.truncated
    }
}

/// What a file was when read or written (ED0): its identity, size, times and
/// mode (`stamp` of `files.read` and `files.write`). Two equal stamps mean the
/// file is very likely unchanged; the digest decides.
public struct FileStamp: Codable, Equatable, Hashable, Sendable {
    public let dev: UInt64
    public let ino: UInt64
    public let size: UInt64
    /// Seconds and nanoseconds since the epoch.
    public let mtime: [Int64]
    public let ctime: [Int64]
    public let mode: UInt32

    public init(dev: UInt64, ino: UInt64, size: UInt64, mtime: [Int64], ctime: [Int64], mode: UInt32) {
        self.dev = dev; self.ino = ino; self.size = size; self.mtime = mtime; self.ctime = ctime; self.mode = mode
    }
    enum CodingKeys: String, CodingKey { case dev, ino, size, mtime, ctime, mode }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dev = try c.decode(UInt64.self, forKey: .dev)
        ino = try c.decode(UInt64.self, forKey: .ino)
        size = try c.decode(UInt64.self, forKey: .size)
        mtime = try c.decode([Int64].self, forKey: .mtime)
        ctime = try c.decode([Int64].self, forKey: .ctime)
        mode = try c.decode(UInt32.self, forKey: .mode)
        guard mtime.count == 2, ctime.count == 2 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A time is [seconds, nanoseconds]"))
        }
    }
}

/// The digests of `files.read` and `files.write`: lowercase SHA-256 hex.
public enum FileDigest {
    public static func isValid(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// One file (`files.read`). Text carries `content`, an image `base64`, a link its
/// `target`; other kinds carry none.
public struct FileContent: Decodable, Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case text, binary, image, symlink, dir, other
        case tooLarge = "too_large"
    }
    public let id: String
    public let path: String
    public let size: Int64?
    public let kind: Kind
    /// Text cut at 2 MiB (or at the reply's budget).
    public let truncated: Bool
    /// Invalid UTF-8 replaced with U+FFFD.
    public let lossy: Bool
    public let observedAt: Int64
    public let content: String?
    public let lineCount: Int?
    public let base64: String?
    public let target: String?
    /// SHA-256 of the file's bytes (ED0), only when `content` (or `base64`) is
    /// exactly the whole file: nil when truncated, lossy, another kind, or from
    /// an older runtime. A save sends it as `expected_digest`.
    public let digest: String?
    /// The file (or link, folder) when read (ED0); nil from an older runtime.
    public let stamp: FileStamp?
    /// HL0, only for a read with `highlight`: the text's language ("swift",
    /// "typescript", …), nil when its extension names none.
    public let language: String?
    /// HL0: syntax spans, byte offsets into `content`'s UTF-8; nil when not asked,
    /// no language, or from an older runtime.
    public let highlights: [HighlightSpan]?
    /// HL0: the spans don't cover the whole text (over 512 KiB, cut or lossy text,
    /// past the runtime's time budget or its 100,000 spans).
    public let highlightsTruncated: Bool

    enum CodingKeys: String, CodingKey {
        case id, path, size, kind, truncated, lossy, content, base64, target, digest, stamp, language, highlights
        case observedAt = "observed_at", lineCount = "line_count", highlightsTruncated = "highlights_truncated"
    }
    public init(id: String, path: String, size: Int64?, kind: Kind, truncated: Bool = false, lossy: Bool = false,
                observedAt: Int64 = 0, content: String? = nil, lineCount: Int? = nil, base64: String? = nil, target: String? = nil,
                digest: String? = nil, stamp: FileStamp? = nil, language: String? = nil, highlights: [HighlightSpan]? = nil,
                highlightsTruncated: Bool = false) {
        self.id = id; self.path = path; self.size = size; self.kind = kind; self.truncated = truncated; self.lossy = lossy
        self.observedAt = observedAt; self.content = content; self.lineCount = lineCount; self.base64 = base64; self.target = target
        self.digest = digest; self.stamp = stamp
        self.language = language; self.highlights = highlights; self.highlightsTruncated = highlightsTruncated
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        kind = Kind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .other
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        lossy = try c.decodeIfPresent(Bool.self, forKey: .lossy) ?? false
        observedAt = try c.decodeIfPresent(Int64.self, forKey: .observedAt) ?? 0
        content = try c.decodeIfPresent(String.self, forKey: .content)
        lineCount = try c.decodeIfPresent(Int.self, forKey: .lineCount)
        base64 = try c.decodeIfPresent(String.self, forKey: .base64)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        // A digest that isn't one is no digest: a save can't use it.
        digest = try c.decodeIfPresent(String.self, forKey: .digest).flatMap { FileDigest.isValid($0) ? $0 : nil }
        stamp = try? c.decodeIfPresent(FileStamp.self, forKey: .stamp)
        language = try? c.decodeIfPresent(String.self, forKey: .language)
        // Malformed spans are no spans: the text shows uncoloured.
        highlights = (try? c.decodeIfPresent(HighlightSpans.self, forKey: .highlights))?.spans
        highlightsTruncated = (try? c.decodeIfPresent(Bool.self, forKey: .highlightsTruncated)) ?? false
    }
    /// Everything but the observation time and stamp: a poll that found nothing new.
    /// Spans aren't compared: the same content has the same spans, and a poll
    /// without `highlight` must not read as new content.
    public func sameContent(as other: FileContent) -> Bool {
        id == other.id && path == other.path && size == other.size && kind == other.kind && truncated == other.truncated
            && lossy == other.lossy && lineCount == other.lineCount && target == other.target
            && content == other.content && base64 == other.base64 && digest == other.digest
    }
}

/// HL0: what a syntax span is drawn as (docs/PROTOCOL.md "Highlighting (HL0)"). The
/// declaration order is the wire code (0–13): never reorder.
public enum HighlightClass: String, Sendable, Equatable, CaseIterable {
    case keyword, string, comment, number, function, type, constant, property, punctuation
    case `operator`, tag, attribute, variable, embedded
}

/// HL0: one syntax span, `[start, end)` byte offsets into the text's UTF-8.
public struct HighlightSpan: Equatable, Hashable, Sendable {
    public let start: Int
    public let end: Int
    public let kind: HighlightClass
    public init(start: Int, end: Int, kind: HighlightClass) { self.start = start; self.end = end; self.kind = kind }
}

/// The wire form: base64 of packed little-endian records `(u32 start, u32 end, u8 class)`,
/// the class a `HighlightClass` code (its declaration order). Decoded by whoever decodes
/// the reply (`FileContent`, `HighlightResult`), never on the runtime client's queue, which
/// only frames the line and parses the envelope (one string). Fails closed: a span with an
/// unknown class code, an empty or reversed range, or one not after the previous span is
/// skipped; a trailing partial record is ignored; a value that isn't base64 is no spans.
struct HighlightSpans: Decodable {
    static let recordBytes = 9
    let spans: [HighlightSpan]
    init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let packed = Data(base64Encoded: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Spans aren't base64"))
        }
        spans = Self.unpack(packed)
    }
    static func unpack(_ packed: Data) -> [HighlightSpan] {
        let classes = HighlightClass.allCases
        return packed.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [HighlightSpan] in
            let count = bytes.count / recordBytes
            var spans: [HighlightSpan] = []
            spans.reserveCapacity(count)
            var previousEnd = 0
            func u32(_ at: Int) -> Int {
                Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
            }
            for record in 0..<count {
                let at = record * recordBytes
                let start = u32(at), end = u32(at + 4), code = Int(bytes[at + 8])
                guard code < classes.count, start >= previousEnd, end > start else { continue }
                spans.append(HighlightSpan(start: start, end: end, kind: classes[code]))
                previousEnd = end
            }
            return spans
        }
    }
}

/// The reply of `files.highlight` (HL0): spans for text the app holds.
public struct HighlightResult: Decodable, Equatable, Sendable {
    public let language: String
    public let highlights: [HighlightSpan]
    public let highlightsTruncated: Bool

    enum CodingKeys: String, CodingKey {
        case language, highlights
        case highlightsTruncated = "highlights_truncated"
    }
    public init(language: String, highlights: [HighlightSpan], highlightsTruncated: Bool) {
        self.language = language; self.highlights = highlights; self.highlightsTruncated = highlightsTruncated
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = try c.decode(String.self, forKey: .language)
        highlights = (try? c.decode(HighlightSpans.self, forKey: .highlights))?.spans ?? []
        highlightsTruncated = (try? c.decodeIfPresent(Bool.self, forKey: .highlightsTruncated)) ?? false
    }
}

/// HL0's bounds, as the runtime applies them.
public enum HighlightLimits {
    /// Text past this many UTF-8 bytes gets no spans.
    public static let contentBytes = 512 * 1024
    /// The languages `files.highlight` takes.
    public static let languages: Set<String> = ["javascript", "typescript", "tsx", "html", "css", "swift", "python", "go", "rust"]
}

extension RuntimeClient {
    /// One `files.read` with HL0's spans when `highlight` (check
    /// `supportsReadHighlights()` first: an older runtime refuses the parameter).
    public func readFile(root: FilesRoot, fileID: String, highlight: Bool, timeout: TimeInterval = 15) async throws -> FileContent {
        var params: [String: JSONValue] = ["root": root.param, "id": .string(fileID)]
        if highlight { params["highlight"] = .bool(true) }
        return try await request("files.read", params: .object(params), timeout: timeout).decode(FileContent.self)
    }
    /// Spans for `content` (an edited buffer) in `language` (`FileContent.language`), on
    /// the inspection lane. Check `supportsFilesHighlight()` first. Content over 512 KiB
    /// is never sent: it gets no spans, as from the runtime.
    public func highlight(language: String, content: String, timeout: TimeInterval = 15) async throws -> HighlightResult {
        guard HighlightLimits.languages.contains(language) else {
            throw RuntimeFailure("Noon can’t highlight \(language) text.", code: "not_sent")
        }
        guard content.utf8.count <= HighlightLimits.contentBytes else {
            return HighlightResult(language: language, highlights: [], highlightsTruncated: true)
        }
        return try await request("files.highlight", params: .object(["language": .string(language), "content": .string(content)]),
                                 timeout: timeout).decode(HighlightResult.self)
    }
}

/// One Go to File match (`files.find`, WB0). `id` opens it with `files.read`.
public struct FileFindMatch: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let path: String
    public let kind: FileEntry.Kind
    /// Higher is better; replies list matches best first.
    public let score: Int

    enum CodingKeys: String, CodingKey { case id, path, kind, score }
    public init(id: String, path: String, kind: FileEntry.Kind = .file, score: Int) {
        self.id = id; self.path = path; self.kind = kind; self.score = score
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        kind = FileEntry.Kind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .other
        score = try c.decode(Int.self, forKey: .score)
    }
}

/// A `files.find` reply: the best matches of the paths scanned. `truncated` means the
/// scan stopped (250,000 paths or 10 s) before every path was seen.
public struct FileFindResult: Decodable, Equatable, Sendable {
    public let rootPath: String
    public let matches: [FileFindMatch]
    public let scanned: Int
    /// Paths that matched, of which `matches` holds the best; nil from a runtime
    /// that doesn't say.
    public let matched: Int?
    public let truncated: Bool
    public let observedAt: Int64

    enum CodingKeys: String, CodingKey {
        case matches, scanned, matched, truncated
        case rootPath = "root_path", observedAt = "observed_at"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rootPath = try c.decode(String.self, forKey: .rootPath)
        matches = try c.decode([FileFindMatch].self, forKey: .matches)
        scanned = try c.decode(Int.self, forKey: .scanned)
        matched = try c.decodeIfPresent(Int.self, forKey: .matched)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        observedAt = try c.decodeIfPresent(Int64.self, forKey: .observedAt) ?? 0
    }
}

extension RuntimeClient {
    /// Go to File (WB0): the paths of `root` best matching `query` (1–256 bytes) as a
    /// subsequence. Check `supportsFilesFind()` first.
    public func findFiles(root: FilesRoot, query: String, limit: Int = 20, timeout: TimeInterval = 15) async throws -> FileFindResult {
        try await request("files.find", params: .object(["root": root.param, "query": .string(query), "limit": .number(Double(limit))]),
                          timeout: timeout).decode(FileFindResult.self)
    }
}

/// The reply of `files.write` (ED0, capability `files_write_v1`): `written` with the
/// new file's digest, stamp and size, or `refused` (nothing changed) with a reason.
/// A result or reason this app doesn't know reads as `unknown`, never as written; a
/// `written` reply without a valid digest and stamp is `unknown` too.
public struct FileWriteResult: Decodable, Equatable, Sendable {
    public enum Outcome: String, Sendable { case written, refused, unknown }
    public enum Reason: String, Sendable {
        case pathInvalid = "path_invalid", agentWorking = "agent_working", merging
        case repositoryOperating = "repository_operating", workspaceUnavailable = "workspace_unavailable"
        case readOnly = "read_only", inTheWay = "in_the_way", caseConflict = "case_conflict"
        case changedOnDisk = "changed_on_disk", unknown
    }
    public var outcome: Outcome
    public var reason: Reason?
    public var detail: String?
    /// Written: the new content's digest. Changed on disk: what the file holds now
    /// (absent when it is gone or can't be hashed); Overwrite resends it.
    public var digest: String?
    public var stamp: FileStamp?
    public var size: Int64?
    public var observedAt: Int64?

    public var succeeded: Bool { outcome == .written }

    enum CodingKeys: String, CodingKey {
        case result, reason, detail, digest, stamp, size
        case observedAt = "observed_at"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outcome = Outcome(rawValue: try c.decode(String.self, forKey: .result)) ?? .unknown
        reason = try c.decodeIfPresent(String.self, forKey: .reason).map { Reason(rawValue: $0) ?? .unknown }
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        digest = try c.decodeIfPresent(String.self, forKey: .digest).flatMap { FileDigest.isValid($0) ? $0 : nil }
        stamp = try? c.decodeIfPresent(FileStamp.self, forKey: .stamp)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        observedAt = try c.decodeIfPresent(Int64.self, forKey: .observedAt)
        switch outcome {
        case .written:
            // A save claimed without what was saved is not a save.
            if digest == nil || stamp == nil || size == nil || reason != nil { outcome = .unknown }
        case .refused:
            if reason == nil || reason == .unknown { outcome = .unknown }
        case .unknown:
            break
        }
    }
    public init(outcome: Outcome, reason: Reason? = nil, detail: String? = nil, digest: String? = nil,
                stamp: FileStamp? = nil, size: Int64? = nil, observedAt: Int64? = nil) {
        self.outcome = outcome; self.reason = reason; self.detail = detail; self.digest = digest
        self.stamp = stamp; self.size = size; self.observedAt = observedAt
    }
}

/// The runtime's limits for saves (ED0).
public enum FileWriteLimits {
    /// The most bytes one save holds, and the largest file it replaces.
    public static let contentBytes = 2 * 1024 * 1024
    /// The runtime stops a save after 20 s; the app waits a little longer, so a
    /// reply on its way is never reported as lost.
    public static let timeout: TimeInterval = 30
    /// A file created by a save: 0o644, or 0o755 for an executable one.
    public static let modes: Set<Int> = [0o644, 0o755]
}

extension RuntimeClient {
    /// Saves `data` as the file `fileID` of `root` (ED0): `expectedDigest` is the
    /// digest of the content the user started from (`FileContent.digest`), or nil to
    /// create a file that must not exist (with `mode`, 0o644 by default). Check
    /// `supportsFilesWrite()` first. One save per file at a time; a save past its
    /// local timeout keeps its slot until the runtime answers.
    public func writeFile(root: FilesRoot, fileID: String, data: Data, expectedDigest: String?, mode: Int? = nil,
                          timeout: TimeInterval = FileWriteLimits.timeout) async throws -> FileWriteResult {
        guard data.count <= FileWriteLimits.contentBytes else {
            throw RuntimeFailure("Noon saves files up to 2 MiB.", code: "not_sent")
        }
        if let expectedDigest, !FileDigest.isValid(expectedDigest) {
            throw RuntimeFailure("This file can’t be saved because it wasn’t fully loaded.", code: "not_sent")
        }
        if let mode {
            guard expectedDigest == nil, FileWriteLimits.modes.contains(mode) else {
                throw RuntimeFailure("A mode applies only to a new file, 0o644 or 0o755.", code: "not_sent")
            }
        }
        var params: [String: JSONValue] = [
            "root": root.param, "id": .string(fileID), "base64": .string(data.base64EncodedString()),
            "expected_digest": .string(expectedDigest ?? ""),
        ]
        if let mode { params["mode"] = .number(Double(mode)) }
        return try await request("files.write", params: .object(params), timeout: timeout).decode(FileWriteResult.self)
    }
}

/// What the editor (ED1) needs from the runtime: saving a file, and reading it once
/// outside the polls (to learn whether a save whose reply was lost landed, or for
/// Reload). `RuntimeClient` provides both; fixtures pass fakes.
public protocol DocumentFileIO: Sendable {
    func writeFile(root: FilesRoot, fileID: String, data: Data, expectedDigest: String?, mode: Int?,
                   timeout: TimeInterval) async throws -> FileWriteResult
    func readFile(root: FilesRoot, fileID: String) async throws -> FileContent
    /// PV2: the whole file's bytes, up to 64 MiB; `progress` gets the bytes so far and the size.
    func fileBytes(root: FilesRoot, fileID: String, progress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes
}

extension DocumentFileIO {
    public func fileBytes(root: FilesRoot, fileID: String, progress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes {
        throw RuntimeFailure(FileBytes.unavailable, code: "unavailable")
    }
}

extension RuntimeClient: DocumentFileIO {
    /// One `files.read` (on the inspection path, like the polls).
    public func readFile(root: FilesRoot, fileID: String) async throws -> FileContent {
        try await request("files.read", params: .object(["root": root.param, "id": .string(fileID)]), timeout: 15)
            .decode(FileContent.self)
    }
}

/// A tint on one line of a viewed file (1-based line numbers): a line the task added,
/// or one it changed. FV3 derives them from the file's diff.
public enum LineHighlight: String, Sendable, Equatable {
    case added, modified
}

/// The `git status --short` letters of a task's changed files, and "M" on every
/// folder above one, by Files ID: what the Explorer shows beside its rows. Built
/// once per Changes result (the one the app polls for the selected task), so
/// listing folders never runs a review of its own.
public struct FileStatuses: Equatable, Sendable {
    public private(set) var byID: [String: String] = [:]
    public static let empty = FileStatuses()
    public init() { }

    /// Like the runtime's statuses: a file only committed on the task's branch has no
    /// letters, and a tracked change wins over an untracked file at the same path.
    public init(changes: WorkspaceChanges?) {
        guard let changes else { return }
        var files: [String: String] = [:]
        var folders: Set<String> = []
        for file in changes.files {
            let letters = file.shortStatus
            guard !letters.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let untracked = file.id.hasPrefix("untracked:")
            let encoded = untracked ? String(file.id.dropFirst("untracked:".count)) : file.id
            guard let raw = FilesNavigation.rawPath(fileID: encoded) else { continue }
            let id = FilesNavigation.fileID(rawPath: raw)
            if untracked { if files[id] == nil { files[id] = letters } } else { files[id] = letters }
            for (index, byte) in raw.enumerated() where byte == UInt8(ascii: "/") && index > 0 {
                folders.insert(FilesNavigation.fileID(rawPath: Array(raw[..<index])))
            }
        }
        for folder in folders where files[folder] == nil { files[folder] = "M" }
        byID = files
    }

    public func status(of entry: FileEntry) -> String? { byID[entry.id] ?? entry.status }
}

/// One visible row of an Explorer section's tree.
public struct FileTreeRow: Identifiable, Equatable, Sendable {
    public let entry: FileEntry
    /// The entry's `git status --short` letters, from the task's Changes.
    public var status: String? = nil
    public let depth: Int
    /// A folder whose children are shown below it.
    public let expanded: Bool
    /// A filtered row shows its whole path.
    public let showsPath: Bool
    public var id: String { entry.id }
}

public enum FileTree {
    /// The rows to draw: the root listing ("") with each expanded, loaded folder's
    /// children under it. With a filter, every loaded entry whose name contains it
    /// (ignoring case), by path, flat.
    public static func rows(listings: [String: FileListing], expanded: Set<String>, filter: String = "",
                            statuses: FileStatuses = .empty) -> [FileTreeRow] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            var seen: Set<String> = []
            var matches: [FileEntry] = []
            for listing in listings.values {
                for entry in listing.entries where entry.name.localizedCaseInsensitiveContains(query) && seen.insert(entry.id).inserted {
                    matches.append(entry)
                }
            }
            return matches.sorted { $0.path == $1.path ? $0.id < $1.id : $0.path < $1.path }
                .map { FileTreeRow(entry: $0, status: statuses.status(of: $0), depth: 0, expanded: false, showsPath: true) }
        }
        var rows: [FileTreeRow] = []
        func append(_ dir: String, depth: Int) {
            guard depth < 64, let listing = listings[dir] else { return }
            for entry in listing.entries {
                let open = entry.isDirectory && expanded.contains(entry.id)
                rows.append(FileTreeRow(entry: entry, status: statuses.status(of: entry), depth: depth, expanded: open, showsPath: false))
                if open { append(entry.id, depth: depth + 1) }
            }
        }
        append("", depth: 0)
        return rows
    }

    /// The loaded entry with this ID, from any listing.
    public static func entry(_ id: String, in listings: [String: FileListing]) -> FileEntry? {
        let parent = FilesNavigation.parentDirIDs(of: id).last ?? ""
        if let found = listings[parent]?.entries.first(where: { $0.id == id }) { return found }
        for listing in listings.values { if let found = listing.entries.first(where: { $0.id == id }) { return found } }
        return nil
    }
}

public enum FilesNavigation {
    /// The raw repository-relative path an ID names, or nil when it isn't a valid one.
    public static func rawPath(fileID: String) -> [UInt8]? {
        guard !fileID.isEmpty, let data = Data(base64Encoded: fileID), !data.isEmpty else { return nil }
        let bytes = Array(data)
        guard bytes.first != UInt8(ascii: "/"), !bytes.contains(0) else { return nil }
        return bytes
    }
    public static func fileID(rawPath: [UInt8]) -> String { Data(rawPath).base64EncodedString() }

    /// The folder IDs above a file, outermost first, without the root (""): what to
    /// expand so the file's row shows.
    public static func parentDirIDs(of fileID: String) -> [String] {
        guard let raw = rawPath(fileID: fileID) else { return [] }
        var result: [String] = []
        for (index, byte) in raw.enumerated() where byte == UInt8(ascii: "/") && index > 0 {
            result.append(Self.fileID(rawPath: Array(raw[..<index])))
        }
        return result
    }

    /// The Files ID of a Changes file ID: the same base64 without `untracked:`.
    public static func fileID(changesID: String) -> String {
        changesID.hasPrefix("untracked:") ? String(changesID.dropFirst("untracked:".count)) : changesID
    }

    /// Whether a changed file is still in the working tree, so Changes can show it
    /// as a file: not deleted there (or deleted and staged, with nothing new there).
    public static func existsInWorkingTree(_ file: ChangedFile) -> Bool {
        if file.status == "D" || file.worktreeStatus == "D" { return false }
        if file.indexStatus == "D", file.worktreeStatus == nil { return false }
        return true
    }

    /// The Changes tab's ID for a file, when the task's review lists it: the same
    /// base64, prefixed `untracked:` for an untracked file.
    public static func changesFileID(for fileID: String, in changes: WorkspaceChanges?) -> String? {
        guard let changes else { return nil }
        return changes.files.first { $0.id == fileID || $0.id == "untracked:" + fileID }?.id
    }

    /// The file's location on disk: the listing's root folder joined with the raw path
    /// (bytes, so a name that isn't UTF-8 still resolves).
    public static func url(rootPath: String, fileID: String) -> URL? {
        guard !rootPath.isEmpty, let raw = rawPath(fileID: fileID) else { return nil }
        var bytes = Array(rootPath.utf8)
        if bytes.last != UInt8(ascii: "/") { bytes.append(UInt8(ascii: "/")) }
        bytes.append(contentsOf: raw)
        let path = bytes.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) {
                FileManager.default.string(withFileSystemRepresentation: $0.baseAddress!, length: $0.count)
            }
        }
        return URL(fileURLWithPath: path, isDirectory: false)
    }
}

/// An editor a file can be opened in.
public struct EditorOption: Identifiable, Equatable, Sendable {
    /// The bundle identifier, or `EditorLauncher.defaultAppID` for the file's default app.
    public let id: String
    public let name: String
    /// The application's location; nil for the default app.
    public let applicationURL: URL?
    public var isDefaultApp: Bool { id == EditorLauncher.defaultAppID }
}

/// Which installed editors "Open in" offers: the known ones found by bundle identifier,
/// in a fixed order, with the remembered choice first, and the file's default app last
/// (first when it was the remembered choice). Looking applications up is injected, so
/// this is pure logic; the app passes `NSWorkspace.urlForApplication(withBundleIdentifier:)`.
public struct EditorLauncher {
    public static let preferenceKey = "atlas.preferredEditor"
    public static let defaultAppID = "default"
    public static let known: [(bundleID: String, name: String)] = [
        ("com.microsoft.VSCode", "Visual Studio Code"),
        ("com.todesktop.230313mzl4w4u92", "Cursor"),
        ("dev.zed.Zed", "Zed"),
        ("com.apple.dt.Xcode", "Xcode"),
        ("com.sublimetext.4", "Sublime Text"),
        ("com.barebones.bbedit", "BBEdit"),
        ("com.panic.Nova", "Nova"),
        ("com.apple.TextEdit", "TextEdit"),
    ]
    public static let defaultApp = EditorOption(id: defaultAppID, name: "Default App", applicationURL: nil)

    private let lookup: (String) -> URL?
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard, lookup: @escaping (String) -> URL?) {
        self.defaults = defaults; self.lookup = lookup
    }

    public var remembered: String? { defaults.string(forKey: Self.preferenceKey) }

    public func candidates() -> [EditorOption] {
        var found = Self.known.compactMap { app in
            lookup(app.bundleID).map { EditorOption(id: app.bundleID, name: app.name, applicationURL: $0) }
        }
        found.append(Self.defaultApp)
        if let remembered, let index = found.firstIndex(where: { $0.id == remembered }) {
            found.insert(found.remove(at: index), at: 0)
        }
        return found
    }

    /// What the button opens with: the remembered editor when installed, else the first found.
    public var primary: EditorOption { candidates().first ?? Self.defaultApp }

    public func remember(_ option: EditorOption) { defaults.set(option.id, forKey: Self.preferenceKey) }

    /// The command-line arguments that open `path` at a 1-based `line` in an editor
    /// (ED1), for the editors whose command-line tool takes one; nil for the others,
    /// which open the file plainly. VS Code and Cursor `-g path:line`, Zed and Sublime
    /// Text `path:line`, Xcode (`xed`) `-l line path`.
    public static func arguments(for bundleID: String, path: String, line: Int) -> [String]? {
        guard line >= 1 else { return nil }
        switch bundleID {
        case "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92": return ["-g", "\(path):\(line)"]
        case "dev.zed.Zed", "com.sublimetext.4": return ["\(path):\(line)"]
        case "com.apple.dt.Xcode": return ["-l", String(line), path]
        default: return nil
        }
    }

    /// The editor's command-line tool, inside the application (or Xcode's `xed`), which
    /// talks to a running copy of the editor; nil for an editor that has none Noon uses.
    public static func commandLineTool(for bundleID: String, applicationURL: URL) -> URL? {
        switch bundleID {
        case "com.microsoft.VSCode": applicationURL.appendingPathComponent("Contents/Resources/app/bin/code")
        case "com.todesktop.230313mzl4w4u92": applicationURL.appendingPathComponent("Contents/Resources/app/bin/cursor")
        case "dev.zed.Zed": applicationURL.appendingPathComponent("Contents/MacOS/cli")
        case "com.sublimetext.4": applicationURL.appendingPathComponent("Contents/SharedSupport/bin/subl")
        case "com.apple.dt.Xcode": URL(fileURLWithPath: "/usr/bin/xed")
        default: nil
        }
    }

    /// How "Open in" opens a file at a line: the editor's tool with its arguments when
    /// it has one (and it is executable), else the plain open (at the file's start).
    public enum Invocation: Equatable, Sendable {
        case open
        case command(executable: URL, arguments: [String])
    }
    public static func invocation(for option: EditorOption, path: String, line: Int?,
                                  isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Invocation {
        guard let line, let application = option.applicationURL,
              let arguments = arguments(for: option.id, path: path, line: line),
              let tool = commandLineTool(for: option.id, applicationURL: application), isExecutable(tool.path) else { return .open }
        return .command(executable: tool, arguments: arguments)
    }
}
