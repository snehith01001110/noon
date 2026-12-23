import Foundation

// KB6 with ED4: which lines are shown while some are folded away. What is drawn beside the
// text (the minimap) or for its lines (the guides) goes by these, not by the file's lines.

/// The lines that are shown, counted without the hidden ones. Lines and rows are from 1.
public struct EditorRows: Equatable, Sendable {
    private struct Hidden: Equatable, Sendable {
        let lines: ClosedRange<Int>
        /// Lines hidden above these.
        let before: Int
    }
    public let lineCount: Int
    /// In order and apart.
    private let hidden: [Hidden]
    public let count: Int

    public init(_ folds: EditorFolds, lines: LineStartIndex) {
        lineCount = lines.lineCount
        var found: [Hidden] = [], before = 0, last = 0
        for range in folds.hidden {
            // The line the hidden text starts on stays.
            let first = max(last, lines.lineNumber(atCharacter: range.location)) + 1, end = lines.lineNumber(atCharacter: NSMaxRange(range))
            guard end >= first else { continue }
            found.append(Hidden(lines: first...end, before: before))
            before += end - first + 1; last = end
        }
        hidden = found; count = max(1, lineCount - before)
    }

    /// How many of the hidden parts come before the first that `isBefore` is false for.
    private func index(where isBefore: (Hidden) -> Bool) -> Int {
        var low = 0, high = hidden.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(hidden[middle]) { low = middle + 1 } else { high = middle }
        }
        return low
    }
    /// A line's row; a hidden line has the row of the one that stays above it.
    public func row(ofLine line: Int) -> Int {
        guard let part = hidden.prefix(index { $0.lines.lowerBound <= line }).last else { return line }
        // In the part: the row above it. After it: as many fewer as are hidden up to there.
        return line <= part.lines.upperBound ? part.lines.lowerBound - 1 - part.before : line - part.before - part.lines.count
    }
    public func line(atRow row: Int) -> Int {
        guard let part = hidden.prefix(index { $0.lines.lowerBound - $0.before <= row }).last else { return row }
        return row + part.before + part.lines.count
    }
    /// The line itself, or the one that stays above it.
    public func shown(_ line: Int) -> Int { self.line(atRow: row(ofLine: line)) }
    /// The runs of shown lines among these.
    public func shown(in lines: ClosedRange<Int>) -> [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = [], next = lines.lowerBound
        for part in hidden.dropFirst(index { $0.lines.upperBound < lines.lowerBound }) {
            guard part.lines.lowerBound <= lines.upperBound else { break }
            if part.lines.lowerBound > next { runs.append(next...(part.lines.lowerBound - 1)) }
            next = part.lines.upperBound + 1
        }
        if next <= lines.upperBound { runs.append(next...lines.upperBound) }
        return runs
    }
}
