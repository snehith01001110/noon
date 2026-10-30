import CryptoKit
import Foundation

// ED1: editing a document in Noon. The pure parts: where lines start (kept up to date
// from each edit, not recomputed), the file's byte form (BOM, line endings), and what
// a new read of the file means for a buffer the user may be editing.

/// The UTF-16 offset of each line's first character. A line starts after "\n", after
/// a "\r" not followed by "\n", and after U+2028/U+2029 (where the layout manager
/// breaks lines); a break at the very end starts no line. Line N (1-based) starts at
/// `starts[N - 1]`.
public struct LineStartIndex: Equatable, Sendable {
    public private(set) var starts: [Int] = [0]

    public init() {}
    public init(_ text: NSString) {
        starts = [0] + Self.starts(in: text, from: 1, through: text.length - 1)
    }
    public init(_ text: String) { self.init(text as NSString) }

    public var lineCount: Int { starts.count }

    /// After an edit of `text` (already edited): `editedRange` is where the new
    /// characters are, `changeInLength` how many more there are than before (the
    /// arguments of `NSTextStorage`'s processing). Only the starts inside the edit are
    /// found again; those after it shift.
    public mutating func update(in text: NSString, editedRange: NSRange, changeInLength delta: Int) {
        let location = editedRange.location, newLength = editedRange.length
        let oldLength = newLength - delta
        guard location >= 0, oldLength >= 0 else { self = LineStartIndex(text); return }
        // A start at p depends only on the characters at p - 1 and p: those at or
        // before the edit's start, and after its old end, keep their meaning.
        let low = Self.firstIndex(in: starts, atLeast: max(1, location))
        let high = Self.firstIndex(in: starts, atLeast: location + oldLength + 1)
        let fresh = Self.starts(in: text, from: location, through: location + newLength)
        var replacement = fresh
        replacement.reserveCapacity(fresh.count + starts.count - high)
        for index in high..<starts.count { replacement.append(starts[index] + delta) }
        starts.replaceSubrange(low..<starts.count, with: replacement)
    }

    /// The 1-based line holding a character.
    public func lineNumber(atCharacter index: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    private static func firstIndex(in starts: [Int], atLeast value: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// The line starts p with `lower <= p <= upper` and `0 < p < length`, read in chunks.
    static func starts(in text: NSString, from lower: Int, through upper: Int) -> [Int] {
        let count = text.length
        let first = max(1, lower), last = min(upper, count - 1)
        guard first <= last else { return [] }
        var result: [Int] = []
        let chunk = 64 * 1024
        var buffer = [UInt16](repeating: 0, count: chunk + 1)
        var position = first
        while position <= last {
            let end = min(last, position + chunk - 1)
            // Units position - 1 through end: each candidate and the one before it.
            let range = NSRange(location: position - 1, length: end - position + 2)
            buffer.withUnsafeMutableBufferPointer { text.getCharacters($0.baseAddress!, range: range) }
            for candidate in position...end {
                let previous = buffer[candidate - position], current = buffer[candidate - position + 1]
                if previous == 0x0A || previous == 0x2028 || previous == 0x2029 || (previous == 0x0D && current != 0x0A) {
                    result.append(candidate)
                }
            }
            position = end + 1
        }
        return result
    }
}

/// How a text file's bytes look beyond its characters: a UTF-8 byte order mark, and the
/// line break new lines get. The editor shows the text without the mark and saves it
/// back with it; existing line breaks are never changed (a CRLF file keeps its CRLFs,
/// and Return types CRLF in it).
public struct TextFileFormat: Equatable, Sendable {
    public enum LineEnding: String, Sendable {
        case lf = "\n", crlf = "\r\n", cr = "\r"
    }
    public var hasBOM: Bool
    public var lineEnding: LineEnding

    public init(hasBOM: Bool = false, lineEnding: LineEnding = .lf) {
        self.hasBOM = hasBOM; self.lineEnding = lineEnding
    }

    private static let bom = Unicode.Scalar(0xFEFF)!

    /// The format of a file read as `text` (the whole file decoded, mark included):
    /// its first line break decides the line ending; none means "\n".
    public static func detect(_ text: String) -> TextFileFormat {
        let units = text.utf16
        var ending = LineEnding.lf
        var index = units.startIndex
        // The first break within the first 64 Ki units; a longer first line is rare.
        var seen = 0
        while index != units.endIndex, seen < 64 * 1024 {
            let unit = units[index]
            if unit == 0x0A { break }
            if unit == 0x0D {
                let next = units.index(after: index)
                ending = next != units.endIndex && units[next] == 0x0A ? .crlf : .cr
                break
            }
            index = units.index(after: index); seen += 1
        }
        return TextFileFormat(hasBOM: text.unicodeScalars.first == bom, lineEnding: ending)
    }

    /// The text the editor shows: without a leading byte order mark.
    public static func displayText(_ text: String) -> String {
        guard text.unicodeScalars.first == bom else { return text }
        return String(text.unicodeScalars.dropFirst())
    }

    /// The bytes a save writes for the editor's text: UTF-8, the mark first when the
    /// file had one (not twice when the text already begins with it).
    public func bytes(of text: String) -> Data {
        var data = Data()
        if hasBOM, text.unicodeScalars.first != Self.bom { data.append(contentsOf: [0xEF, 0xBB, 0xBF]) }
        data.append(contentsOf: text.utf8)
        return data
    }

    /// Lowercase SHA-256 hex, as `files.read` and `files.write` report digests.
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// What a new read of an open document means for it (ED1). Polls never touch text the
/// user is editing: a different file on disk replaces a clean buffer, and only marks a
/// dirty one as changed on disk.
public enum DocumentReadDecision: Equatable, Sendable {
    /// Nothing new on disk (or nothing the buffer needs).
    case keep
    /// The file holds the content of a save whose outcome wasn't known: it landed.
    case adoptSave
    /// The buffer is clean: show the file as it is now.
    case replace
    /// The buffer has unsaved text and the file changed: keep the text, tell the user.
    case conflict
}

public enum DocumentSync {
    /// - Parameters:
    ///   - readDigest: the new read's digest (nil when it isn't the whole file as text).
    ///   - sameContent: the read equals the one the buffer came from (used when that one
    ///     had no digest: a read-only document).
    ///   - baseDigest: the digest of the content the buffer started from (or last saved).
    ///   - pendingDigest: the digest of a save sent whose outcome isn't known yet.
    public static func decide(readDigest: String?, sameContent: Bool, baseDigest: String?, isDirty: Bool,
                              pendingDigest: String?) -> DocumentReadDecision {
        if let readDigest, readDigest == pendingDigest { return .adoptSave }
        if let readDigest, readDigest == baseDigest { return .keep }
        if baseDigest == nil, readDigest == nil, sameContent { return .keep }
        return isDirty ? .conflict : .replace
    }
}
