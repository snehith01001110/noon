import Foundation

/// PL8: one file's patch, as `session.diff` returns it (Git's `diff --patch`, or the
/// runtime's "New file: <path>" form for an untracked file), parsed once into what
/// Changes draws: its hunks, each line with its old and new numbers, the words that
/// changed inside a changed line, and its syntax colours (spans the runtime computed on
/// the patch, `diff_highlights_v1`). Tested on patches real Git prints
/// (`scripts/make_patch_corpus.sh`).
public struct PatchFile: Equatable, Sendable {
    public var oldPath: String?
    public var newPath: String?
    public var isNew = false
    public var isDeleted = false
    public var isBinary = false
    /// "rename from" / "rename to" (Noon asks Git with `--no-renames`, so only seen
    /// in patches made otherwise).
    public var isRename = false
    public var oldMode: String?
    public var newMode: String?
    public var hunks: [PatchHunk] = []
    public var added = 0
    public var removed = 0
    /// The patch was cut (the runtime's 256 KiB limit): the last hunk may be partial.
    public var truncated = false
    public init() {}

    /// Lines between the end of the previous hunk (or the file's start) and `hunk`'s
    /// first line, on the new side: unchanged lines Git left out. Nil when none.
    public func gap(before index: Int) -> PatchGap? {
        guard hunks.indices.contains(index), !hunks[index].header.isEmpty else { return nil }
        let hunk = hunks[index]
        // A side with no lines (`+c,0`) names the line before where it would be.
        let firstNew = hunk.newCount == 0 ? hunk.newStart + 1 : hunk.newStart
        let firstOld = hunk.oldCount == 0 ? hunk.oldStart + 1 : hunk.oldStart
        var previousEnd = 0
        if index > 0 {
            let previous = hunks[index - 1]
            previousEnd = previous.newCount == 0 ? previous.newStart : previous.newStart + previous.newCount - 1
        }
        let count = firstNew - (previousEnd + 1)
        return count > 0 ? PatchGap(hunk: index, newStart: previousEnd + 1, count: count, oldStart: firstOld - count) : nil
    }
    public var lineCount: Int { hunks.reduce(0) { $0 + $1.lines.count } }

    /// A changed mode, said as Git says it ("100644 → 100755").
    public var modeChange: String? {
        guard let oldMode, let newMode, oldMode != newMode else { return nil }
        return "\(oldMode) → \(newMode)"
    }

    public static func parse(_ patch: String, spans: [HighlightSpan] = [], truncated: Bool = false) -> PatchFile {
        var file = PatchFile()
        file.truncated = truncated
        var hunk: PatchHunk?
        var oldLine = 0, newLine = 0
        var offset = 0
        var first = true
        var syntax = SpanCursor(spans)
        func close() {
            if var done = hunk {
                WordMarks.mark(&done.lines)
                file.hunks.append(done)
            }
            hunk = nil
        }
        // Split on the byte: "\r\n" is one Character, so a String split on "\n" misses it.
        for bytes in patch.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            let raw = Substring(bytes)
            let lineOffset = offset
            offset += bytes.count + 1
            defer { first = false }
            if first, raw.hasPrefix("New file: ") {
                file.isNew = true; file.newPath = String(raw.dropFirst("New file: ".count))
                hunk = PatchHunk(header: "", oldStart: 0, oldCount: 0, newStart: 1, newCount: 0, section: "")
                newLine = 1
                continue
            }
            if raw.hasPrefix("@@") {
                close()
                if let header = PatchHunk.header(String(raw)) {
                    hunk = header; oldLine = header.oldStart; newLine = header.newStart
                }
                continue
            }
            if var current = hunk {
                let kind: PatchLine.Kind?
                switch raw.first {
                case "+": kind = .added
                case "-": kind = .removed
                case " ": kind = .context
                case "\\":
                    // "\ No newline at end of file" belongs to the line before it.
                    if !current.lines.isEmpty { current.lines[current.lines.count - 1].noNewline = true }
                    hunk = current
                    continue
                default:
                    // An empty line inside a hunk: a context line whose space was trimmed
                    // (some tools do); at the very end, the patch's final newline.
                    kind = raw.isEmpty && lineOffset + 1 < patch.utf8.count ? .context : nil
                }
                if let kind {
                    var text = raw.isEmpty ? Substring("") : raw.dropFirst()
                    let crlf = text.hasSuffix("\r")
                    if crlf { text = text.dropLast() }
                    let start = lineOffset + (raw.isEmpty ? 0 : 1)
                    var line = PatchLine(kind: kind, old: kind == .added ? nil : oldLine, new: kind == .removed ? nil : newLine,
                                         text: String(text), crlf: crlf)
                    line.syntax = syntax.spans(from: start, length: text.utf8.count)
                    if kind != .added { oldLine += 1 }
                    if kind != .removed { newLine += 1 }
                    if kind == .added { file.added += 1 } else if kind == .removed { file.removed += 1 }
                    current.lines.append(line)
                    hunk = current
                    continue
                }
                close()
            }
            // Headers.
            let line = String(raw)
            if line.hasPrefix("diff --git ") {
                close()
            } else if line.hasPrefix("--- ") {
                let path = String(line.dropFirst(4))
                file.oldPath = path == "/dev/null" ? nil : Self.strip(path, "a/")
            } else if line.hasPrefix("+++ ") {
                let path = String(line.dropFirst(4))
                file.newPath = path == "/dev/null" ? nil : Self.strip(path, "b/")
            } else if line.hasPrefix("new file mode ") {
                file.isNew = true; file.newMode = String(line.dropFirst("new file mode ".count))
            } else if line.hasPrefix("deleted file mode ") {
                file.isDeleted = true; file.oldMode = String(line.dropFirst("deleted file mode ".count))
            } else if line.hasPrefix("old mode ") {
                file.oldMode = String(line.dropFirst("old mode ".count))
            } else if line.hasPrefix("new mode ") {
                file.newMode = String(line.dropFirst("new mode ".count))
            } else if line.hasPrefix("rename from ") {
                file.isRename = true; file.oldPath = String(line.dropFirst("rename from ".count))
            } else if line.hasPrefix("rename to ") {
                file.isRename = true; file.newPath = String(line.dropFirst("rename to ".count))
            } else if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
                file.isBinary = true
            }
        }
        close()
        // An untracked file's hunk counts are its lines.
        if file.isNew, file.hunks.count == 1, file.hunks[0].header.isEmpty {
            file.hunks[0].newCount = file.hunks[0].lines.count
        }
        return file
    }

    private static func strip(_ path: String, _ prefix: String) -> String {
        path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

/// One `@@ -a,b +c,d @@ section` hunk.
public struct PatchHunk: Equatable, Sendable {
    public var header: String
    public var oldStart: Int, oldCount: Int, newStart: Int, newCount: Int
    /// The function or section Git names after the header, if any.
    public var section: String
    public var lines: [PatchLine] = []

    /// The parsed header; nil when it isn't one.
    static func header(_ line: String) -> PatchHunk? {
        let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@",
              let old = range(parts[1], "-"), let new = range(parts[2], "+") else { return nil }
        let section = parts.count > 4 ? String(parts[4]) : ""
        return PatchHunk(header: line, oldStart: old.start, oldCount: old.count, newStart: new.start, newCount: new.count, section: section)
    }
    private static func range(_ text: Substring, _ sign: Character) -> (start: Int, count: Int)? {
        guard text.first == sign else { return nil }
        let numbers = text.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
        guard let start = Int(numbers[0]) else { return nil }
        if numbers.count == 1 { return (start, 1) }
        guard numbers.count == 2, let count = Int(numbers[1]) else { return nil }
        return (start, count)
    }
}

/// One line of a hunk.
public struct PatchLine: Equatable, Sendable {
    public enum Kind: Sendable { case context, added, removed }
    public var kind: Kind
    public var old: Int?
    public var new: Int?
    /// The line's text, without its prefix and line ending.
    public var text: String
    /// It ended in CR LF.
    public var crlf = false
    /// Git printed "\ No newline at end of file" after it.
    public var noNewline = false
    /// Changed words inside a changed line (UTF-8 offsets into `text`).
    public var marks: [Range<Int>] = []
    /// Syntax colours (UTF-8 offsets into `text`).
    public var syntax: [PatchSyntax] = []
    public init(kind: Kind, old: Int?, new: Int?, text: String, crlf: Bool = false) {
        self.kind = kind; self.old = old; self.new = new; self.text = text; self.crlf = crlf
    }
}

public struct PatchSyntax: Equatable, Sendable {
    public var range: Range<Int>
    public var kind: HighlightClass
}

/// Unchanged lines Git left out before a hunk (new-side numbers).
public struct PatchGap: Equatable, Sendable {
    public var hunk: Int
    public var newStart: Int
    public var count: Int
    public var oldStart: Int
}

/// The patch's spans handed out line by line, in order.
private struct SpanCursor {
    let all: [HighlightSpan]
    var index = 0
    init(_ spans: [HighlightSpan]) { all = spans }
    mutating func spans(from start: Int, length: Int) -> [PatchSyntax] {
        guard !all.isEmpty else { return [] }
        let end = start + length
        while index < all.count, all[index].end <= start { index += 1 }
        var result: [PatchSyntax] = []
        var at = index
        while at < all.count, all[at].start < end {
            let from = max(all[at].start, start) - start, to = min(all[at].end, end) - start
            if from < to { result.append(PatchSyntax(range: from..<to, kind: all[at].kind)) }
            at += 1
        }
        return result
    }
}

/// PL8: the changed words inside changed lines. Each run of removed lines followed by
/// added lines pairs them in order; a pair's tokens (words, spaces, single symbols) are
/// compared, and those not shared are marked. Skipped past 2,000 characters a line or
/// 200 lines a run; a pair sharing no word is left unmarked (two different lines).
public enum WordMarks {
    public static let lineLimit = 2_000
    public static let runLimit = 200

    static func mark(_ lines: inout [PatchLine]) {
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .removed else { index += 1; continue }
            let removedStart = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let addedStart = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            let removed = addedStart - removedStart, added = index - addedStart
            guard added > 0, removed <= runLimit, added <= runLimit else { continue }
            for pair in 0..<min(removed, added) {
                let old = removedStart + pair, new = addedStart + pair
                guard lines[old].text.count <= lineLimit, lines[new].text.count <= lineLimit else { continue }
                let (a, b) = marks(lines[old].text, lines[new].text)
                lines[old].marks = a; lines[new].marks = b
            }
        }
    }

    /// The changed parts of `old` and `new` (UTF-8 offsets).
    public static func marks(_ old: String, _ new: String) -> ([Range<Int>], [Range<Int>]) {
        let a = tokens(old), b = tokens(new)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix].text == b[prefix].text { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix].text == b[b.count - 1 - suffix].text { suffix += 1 }
        let aMiddle = Array(a[prefix..<(a.count - suffix)]), bMiddle = Array(b[prefix..<(b.count - suffix)])
        var keptA = Set<Int>(), keptB = Set<Int>()
        if aMiddle.count * bMiddle.count <= 40_000 {
            (keptA, keptB) = common(aMiddle, bMiddle)
        }
        let shared = (a[..<prefix] + a[(a.count - suffix)...]).contains { !$0.isSpace }
            || keptA.contains { !aMiddle[$0].isSpace }
        guard shared else { return ([], []) }
        func ranges(_ middle: [Token], kept: Set<Int>) -> [Range<Int>] {
            var result: [Range<Int>] = []
            for (index, token) in middle.enumerated() where !kept.contains(index) {
                if let last = result.last, last.upperBound == token.range.lowerBound {
                    result[result.count - 1] = last.lowerBound..<token.range.upperBound
                } else {
                    result.append(token.range)
                }
            }
            return result
        }
        return (ranges(aMiddle, kept: keptA), ranges(bMiddle, kept: keptB))
    }

    struct Token {
        var text: Substring
        var range: Range<Int>
        var isSpace: Bool
    }

    static func tokens(_ line: String) -> [Token] {
        var result: [Token] = []
        var index = line.startIndex
        var offset = 0
        func kind(_ c: Character) -> Int { c.isWhitespace ? 0 : (c.isLetter || c.isNumber || c == "_") ? 1 : 2 }
        while index < line.endIndex {
            let start = index, startOffset = offset
            let first = line[index], k = kind(first)
            index = line.index(after: index); offset += first.utf8.count
            if k != 2 {
                while index < line.endIndex, kind(line[index]) == k {
                    offset += line[index].utf8.count; index = line.index(after: index)
                }
            }
            result.append(Token(text: line[start..<index], range: startOffset..<offset, isSpace: k == 0))
        }
        return result
    }

    /// The indices of `a` and `b` in their longest common subsequence.
    private static func common(_ a: [Token], _ b: [Token]) -> (Set<Int>, Set<Int>) {
        guard !a.isEmpty, !b.isEmpty else { return ([], []) }
        let n = a.count, m = b.count
        var table = [Int](repeating: 0, count: (n + 1) * (m + 1))
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i * (m + 1) + j] = a[i].text == b[j].text
                    ? table[(i + 1) * (m + 1) + j + 1] + 1
                    : max(table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1])
            }
        }
        var keptA = Set<Int>(), keptB = Set<Int>()
        var i = 0, j = 0
        while i < n, j < m {
            if a[i].text == b[j].text { keptA.insert(i); keptB.insert(j); i += 1; j += 1 }
            else if table[(i + 1) * (m + 1) + j] >= table[i * (m + 1) + j + 1] { i += 1 }
            else { j += 1 }
        }
        return (keptA, keptB)
    }
}

/// PL9: one row of a side-by-side diff: the old side's line on the left, the new
/// side's on the right. A context line is on both; a run of removed lines pairs in
/// order with the added lines that follow it (the same pairing as `WordMarks`), and
/// what one side has more of faces nothing.
public struct PatchPair: Equatable, Sendable {
    public var left: PatchLine?
    public var right: PatchLine?
    public init(left: PatchLine?, right: PatchLine?) { self.left = left; self.right = right }
}

extension PatchHunk {
    public var pairs: [PatchPair] {
        var result: [PatchPair] = []
        result.reserveCapacity(lines.count)
        var index = 0
        while index < lines.count {
            switch lines[index].kind {
            case .context:
                result.append(PatchPair(left: lines[index], right: lines[index])); index += 1
            case .removed, .added:
                var removed: [PatchLine] = [], added: [PatchLine] = []
                while index < lines.count, lines[index].kind == .removed { removed.append(lines[index]); index += 1 }
                while index < lines.count, lines[index].kind == .added { added.append(lines[index]); index += 1 }
                for row in 0..<max(removed.count, added.count) {
                    result.append(PatchPair(left: row < removed.count ? removed[row] : nil, right: row < added.count ? added[row] : nil))
                }
            }
        }
        return result
    }
}
