import Foundation

/// KB3: what a list you type into shows (the command palette, the languages): every word
/// typed must be found; names that start with them come first.
public enum PickFilter {
    /// Lower is better; nil when it doesn't match.
    public static func score(_ query: String, in title: String) -> Int? {
        let query = query.lowercased(), title = title.lowercased()
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return 0 }
        if title.hasPrefix(query.trimmingCharacters(in: .whitespaces)) { return 0 }
        let starts = title.split { !$0.isLetter && !$0.isNumber }
        var score = 1
        for word in words {
            if starts.contains(where: { $0.hasPrefix(word) }) { continue }
            if title.contains(word) { score += 10; continue }
            // The words' first letters: "gtl" is Go to Line.
            if words.count == 1, isSubsequence(word, of: starts.compactMap(\.first)) { score += 5; continue }
            return nil
        }
        return score
    }
    private static func isSubsequence(_ word: Substring, of letters: [Character]) -> Bool {
        var rest = word[...]
        for letter in letters where rest.first == letter { rest = rest.dropFirst() }
        return rest.isEmpty
    }
    /// The rows that match, best first, otherwise in their own order.
    public static func matches<Row>(_ query: String, in rows: [Row], title: (Row) -> String) -> [Row] {
        rows.enumerated().compactMap { index, row in score(query, in: title(row)).map { (score: $0, index: index, row: row) } }
            .sorted { ($0.score, $0.index) < ($1.score, $1.index) }.map(\.row)
    }
}

/// KB3: "12" or "12:5", as typed in Go to Line.
public struct LineAndColumn: Equatable, Sendable {
    public let line: Int
    public let column: Int
    public init?(_ typed: String, lineCount: Int) {
        let parts = typed.split(whereSeparator: { ":, ".contains($0) }).map { Int($0) }
        guard let first = parts.first, var line = first, parts.count <= 2, parts.count == 1 || parts[1] != nil else { return nil }
        // From the end, as in VS Code: -1 is the last line.
        if line < 0 { line = lineCount + 1 + line }
        self.line = min(max(1, line), max(1, lineCount))
        // No line is as long: adding a line's start to it can't overflow.
        column = min(max(1, (parts.count > 1 ? parts[1] : nil) ?? 1), Int(Int32.max))
    }
}
