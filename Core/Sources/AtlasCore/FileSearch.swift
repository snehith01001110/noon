import Foundation

// FF1: Find in Files. What the Search sidebar asks the runtime (`files.search`), its
// reply, and the pure parts of showing it: where a match is in its preview, and in
// the file once it is open.

/// What to search for: the text and VS Code's three switches, and which files.
public struct FileSearchOptions: Equatable, Sendable {
    public var text = ""
    public var regex = false
    public var caseSensitive = false
    public var wholeWord = false
    /// Comma-separated globs (`*.ts, src`); empty: every file.
    public var include = ""
    public var exclude = ""
    public init(text: String = "", regex: Bool = false, caseSensitive: Bool = false, wholeWord: Bool = false,
                include: String = "", exclude: String = "") {
        self.text = text; self.regex = regex; self.caseSensitive = caseSensitive; self.wholeWord = wholeWord
        self.include = include; self.exclude = exclude
    }
    /// The runtime takes 1–1,024 bytes without NUL.
    public var isSearchable: Bool { !text.isEmpty && text.utf8.count <= 1_024 && !text.utf8.contains(0) }
    public func params(root: FilesRoot, limit: Int) -> JSONValue {
        .object(["root": root.param, "query": .string(text), "regex": .bool(regex), "case_sensitive": .bool(caseSensitive),
                 "whole_word": .bool(wholeWord), "include": .string(include), "exclude": .string(exclude),
                 "limit": .number(Double(limit))])
    }
}

/// A `files.search` reply: files in path order, each with its matching lines.
public struct FileSearchResult: Decodable, Equatable, Sendable {
    public struct Line: Decodable, Equatable, Sendable, Identifiable {
        /// 1-based, counting "\n" line ends.
        public let line: Int
        /// The line's byte where `preview` starts.
        public let previewStart: Int
        public let preview: String
        /// The matches, as bytes of the whole line.
        public let ranges: [[Int]]
        public var id: Int { line }
        enum CodingKeys: String, CodingKey { case line, preview, ranges; case previewStart = "preview_start" }
        public init(line: Int, previewStart: Int, preview: String, ranges: [[Int]]) {
            self.line = line; self.previewStart = previewStart; self.preview = preview; self.ranges = ranges
        }
        /// The first match's bytes in the line, for opening the file at it.
        public var firstMatch: Range<Int>? {
            ranges.first.flatMap { $0.count == 2 && $0[0] <= $0[1] ? $0[0]..<$0[1] : nil }
        }
        /// The matches inside the preview, as UTF-16 ranges of `preview`.
        public var previewMatches: [NSRange] {
            ranges.compactMap { pair in
                guard pair.count == 2 else { return nil }
                let start = pair[0] - previewStart, end = pair[1] - previewStart
                let length = preview.utf8.count
                guard end > 0, start < length, start < end else { return nil }
                let lower = FileSearchLocation.utf16Offset(ofByte: max(0, start), in: Substring(preview))
                let upper = FileSearchLocation.utf16Offset(ofByte: min(length, end), in: Substring(preview))
                return upper > lower ? NSRange(location: lower, length: upper - lower) : nil
            }
        }
    }
    public struct File: Decodable, Equatable, Sendable, Identifiable {
        /// The path's id (`files.read` opens it).
        public let id: String
        public let path: String
        public let lines: [Line]
        /// Every matching line found in it; more than `lines` when the limit cut it.
        public let lineCount: Int
        enum CodingKeys: String, CodingKey { case id, path, lines; case lineCount = "line_count" }
        public init(id: String, path: String, lines: [Line], lineCount: Int) {
            self.id = id; self.path = path; self.lines = lines; self.lineCount = lineCount
        }
    }
    public struct Skipped: Decodable, Equatable, Sendable {
        public let binary: Int
        public let tooLarge: Int
        public let unreadable: Int
        enum CodingKeys: String, CodingKey { case binary, unreadable; case tooLarge = "too_large" }
    }
    /// Why a search ended early; a later runtime's reason reads as `other`.
    public enum Stop: String, Sendable { case limit, time, files, size, other }

    public let rootPath: String
    public let files: [File]
    /// Files and lines with matches among those searched (at least what `files` shows).
    public let fileCount: Int
    public let lineCount: Int
    public let searched: Int
    public let skipped: Skipped
    public let stopped: Stop?
    public let observedAt: Int64

    enum CodingKeys: String, CodingKey {
        case files, searched, skipped, stopped
        case rootPath = "root_path", fileCount = "file_count", lineCount = "line_count", observedAt = "observed_at"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rootPath = try c.decode(String.self, forKey: .rootPath)
        files = try c.decode([File].self, forKey: .files)
        fileCount = try c.decode(Int.self, forKey: .fileCount)
        lineCount = try c.decode(Int.self, forKey: .lineCount)
        searched = try c.decode(Int.self, forKey: .searched)
        skipped = try c.decode(Skipped.self, forKey: .skipped)
        stopped = try c.decodeIfPresent(String.self, forKey: .stopped).map { Stop(rawValue: $0) ?? .other }
        observedAt = try c.decodeIfPresent(Int64.self, forKey: .observedAt) ?? 0
    }
    /// The lines shown, in all files.
    public var shownLines: Int { files.reduce(0) { $0 + $1.lines.count } }
}

/// A search result's place in an open file: its line (counted by "\n", as the
/// runtime counts) and its bytes in that line, as a UTF-16 range of the text.
public enum FileSearchLocation {
    /// The range of `bytes` on 1-based `line` of `text`, clamped to the line (a file
    /// that changed since the search still opens on its line); nil past the end.
    public static func range(in text: NSString, line: Int, bytes: Range<Int>) -> NSRange? {
        guard line >= 1 else { return nil }
        var start = 0
        for _ in 1..<line {
            let newline = text.range(of: "\n", options: .literal, range: NSRange(location: start, length: text.length - start))
            guard newline.location != NSNotFound else { return nil }
            start = newline.location + 1
        }
        let rest = NSRange(location: start, length: text.length - start)
        let next = text.range(of: "\n", options: .literal, range: rest)
        var end = next.location == NSNotFound ? text.length : next.location
        if end > start, text.character(at: end - 1) == 0x0D { end -= 1 }
        let lineText = Substring(text.substring(with: NSRange(location: start, length: end - start)))
        let lower = utf16Offset(ofByte: bytes.lowerBound, in: lineText)
        let upper = utf16Offset(ofByte: bytes.upperBound, in: lineText)
        return NSRange(location: start + lower, length: max(0, upper - lower))
    }

    /// The UTF-16 offset of the character holding UTF-8 byte `byte` of `text` (the end
    /// when past it): bytes inside a character round down to its start.
    public static func utf16Offset(ofByte byte: Int, in text: Substring) -> Int {
        var bytes = 0, units = 0
        for scalar in text.unicodeScalars {
            let width = scalar.utf8.count
            if bytes + width > byte { break }
            bytes += width
            units += scalar.utf16.count
        }
        return units
    }
}

public extension RuntimeClient {
    /// FF1: the lines of `root`'s files that match. A newer search stops this one (it
    /// fails); `busy` means an older one is still stopping. Check `files_search_v1`.
    func searchFiles(root: FilesRoot, options: FileSearchOptions, limit: Int) async throws -> FileSearchResult {
        try await request("files.search", params: options.params(root: root, limit: limit), timeout: 30, as: FileSearchResult.self)
    }
    /// Stops every running search (the query was cleared or the sidebar closed).
    func cancelFileSearches() async throws {
        _ = try await request("files.search.cancel")
    }
}
