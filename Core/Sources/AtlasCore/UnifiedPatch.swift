import Foundation

// FV3: which lines of the working-tree file a task's diff touched, for Changes'
// File mode. Pure; tolerant of whatever `session.diff` returns (cut-off patches,
// "\ No newline at end of file", binary and empty patches, and the "New file:"
// patch the runtime writes for an untracked file).

public enum UnifiedPatch {
    /// The new side's tinted lines (1-based): a `+` line that pairs with a `-` line
    /// of the same change run (no context line between them) is `modified`, any
    /// other `+` line `added`. Removals alone tint nothing: the lines are gone.
    ///
    /// Header lines before the first hunk (`diff --git`, `index`, `---`, `+++`)
    /// are skipped. Hunks start at their `@@ -a,b +c,d @@` header's `c`; their
    /// counts aren't trusted, so a patch cut off mid-hunk keeps what it has. The
    /// runtime's patch for an untracked file starts with "New file: <path>" and
    /// has no hunk header: every `+` line is added, from line 1.
    public static func highlights(_ patch: String) -> [Int: LineHighlight] {
        var result: [Int: LineHighlight] = [:]
        var inHunk = false
        var newLine = 0
        var pendingRemovals = 0
        var first = true
        let plus = UInt8(ascii: "+"), minus = UInt8(ascii: "-"), space = UInt8(ascii: " ")
        let backslash = UInt8(ascii: "\\"), at = UInt8(ascii: "@")
        for line in patch.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            defer { first = false }
            if first, line.starts(with: "New file: ".utf8) {
                inHunk = true; newLine = 1; pendingRemovals = 0
                continue
            }
            if line.count >= 2, line.first == at, line.dropFirst().first == at {
                if let start = newStart(line) { inHunk = true; newLine = start; pendingRemovals = 0 } else { inHunk = false }
                continue
            }
            guard inHunk else { continue }
            switch line.first {
            case plus:
                if newLine > 0 {
                    if pendingRemovals > 0 { result[newLine] = .modified; pendingRemovals -= 1 } else { result[newLine] = .added }
                }
                newLine += 1
            case minus:
                pendingRemovals += 1
            case space, nil:
                // A context line (an empty one is a context line whose space was trimmed).
                newLine += 1; pendingRemovals = 0
            case backslash:
                // "\ No newline at end of file": not a line of either side.
                continue
            default:
                // Anything else (another file's `diff --git`) ends the hunk.
                inHunk = false
            }
        }
        return result
    }

    /// `c` of a `@@ -a,b +c,d @@` header, or nil when the header doesn't parse.
    static func newStart(_ header: Substring.UTF8View) -> Int? {
        guard let plusIndex = header.firstIndex(of: UInt8(ascii: "+")) else { return nil }
        var value = 0
        var digits = 0
        for byte in header[header.index(after: plusIndex)...] {
            guard byte >= 0x30, byte <= 0x39 else { break }
            value = value &* 10 &+ Int(byte - 0x30); digits += 1
            if digits > 12 { return nil }
        }
        return digits > 0 ? value : nil
    }
}
