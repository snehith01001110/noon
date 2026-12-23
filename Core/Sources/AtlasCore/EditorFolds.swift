import Foundation

// KB6: folding lines away, as VS Code does for a file it has no language server for: by
// indentation, and between "#region" and "#endregion". A fold is a part of the text, so it
// moves with the edits around it. Pure; the text view hides what these say.

/// Lines folded away under the line above them: from before that line's break to before
/// the last hidden line's own. Offsets are UTF-16.
public struct EditorFold: Hashable, Sendable {
    public let start: Int
    public let end: Int
    public init(start: Int, end: Int) { self.start = start; self.end = max(start, end) }
    public var range: NSRange { NSRange(location: start, length: end - start) }
    /// A cursor there would be inside it. Before it is the end of the line that stays.
    public func hides(_ offset: Int) -> Bool { offset > start && offset <= end }
}

/// A text's folds, some inside others.
public struct EditorFolds: Equatable, Sendable {
    /// In order; one inside another comes after it.
    public private(set) var all: [EditorFold] = []
    /// The text that is hidden, in order and apart: the outermost folds. An edit can leave
    /// one starting on the last line of another: they hide one part together.
    public private(set) var hidden: [NSRange] = []
    /// The text that was hidden or shown since `takeStale`: laid out as it was before.
    private var stale = IndexSet()
    /// Goes up when others are folded without an edit.
    public private(set) var changes = 0

    public init(_ folds: some Sequence<EditorFold> = []) { set(folds) }
    public static func == (one: EditorFolds, other: EditorFolds) -> Bool { one.all == other.all }

    private mutating func set(_ folds: some Sequence<EditorFold>) {
        all = folds.filter { $0.end > $0.start }.sorted { ($0.start, $1.end) < ($1.start, $0.end) }
        hidden = []
        var kept: [EditorFold] = []
        for fold in all {
            // One line has one fold.
            if let previous = kept.last, previous.start == fold.start { continue }
            kept.append(fold)
            if let last = hidden.last, fold.start <= NSMaxRange(last) {
                hidden[hidden.count - 1].length = max(last.length, fold.end - last.location)
            } else { hidden.append(fold.range) }
        }
        all = kept
    }
    public var isEmpty: Bool { all.isEmpty }

    /// The hidden text that a cursor at `offset` would be in.
    public func hiding(_ offset: Int) -> NSRange? {
        // The last one that starts before it.
        let index = Self.first(hidden) { $0.location >= offset } - 1
        guard index >= 0, offset <= NSMaxRange(hidden[index]) else { return nil }
        return hidden[index]
    }
    /// The hidden parts of a range, whole.
    public func hidden(in range: NSRange) -> ArraySlice<NSRange> {
        let from = Self.first(hidden) { NSMaxRange($0) > range.location }
        var to = from
        while to < hidden.count, hidden[to].location < NSMaxRange(range) { to += 1 }
        return hidden[from..<to]
    }
    private static func first(_ ranges: [NSRange], where matches: (NSRange) -> Bool) -> Int {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if matches(ranges[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// Other folds in the same text.
    public mutating func change(to next: EditorFolds) {
        let before = Set(hidden), after = Set(next.hidden)
        for range in before.symmetricDifference(after) { stale.insert(integersIn: range.location..<NSMaxRange(range)) }
        all = next.all; hidden = next.hidden; changes += 1
    }
    /// Opens those that hide any of these places; false when none does.
    @discardableResult public mutating func open(at offsets: [Int]) -> Bool {
        let inside = offsets.filter { hiding($0) != nil }
        guard !inside.isEmpty else { return false }
        change(to: EditorFolds(all.filter { fold in !inside.contains { fold.hides($0) } }))
        return true
    }
    /// What has to be laid out again, with all that is hidden together with it.
    public mutating func takeStale() -> [NSRange] {
        defer { stale = IndexSet() }
        var whole = stale
        for range in stale.rangeView {
            for range in hidden(in: NSRange(location: range.lowerBound, length: range.count)) { whole.insert(integersIn: range.location..<NSMaxRange(range)) }
        }
        return whole.rangeView.map { NSRange(location: $0.lowerBound, length: $0.count) }
    }
    public var isStale: Bool { !stale.isEmpty }

    /// The text of `range` became `length` units, with a line break among them or not;
    /// `joined`: one was among those that went. A fold moves with what is before it and
    /// takes in what changes inside it. An edit across its edge, or one that takes the
    /// line that stays, opens it: the lines aren't what they were.
    public mutating func edited(_ range: NSRange, length: Int, breaks: Bool, joined: Bool) {
        let from = range.location, to = NSMaxRange(range), delta = length - range.length
        if !stale.isEmpty {
            if to > from { stale.remove(integersIn: from..<to) }
            stale.shift(startingAt: to, by: delta)
        }
        guard !all.isEmpty else { return }
        set(all.compactMap { fold -> EditorFold? in
            if from > fold.end {
                // Up to the start of the next line, as inside it (below).
                if from <= fold.end + 2 { stale.insert(integersIn: fold.start..<fold.end + 1) }
                return fold
            }
            // A new line at the end of the one that stays would come between; a break that
            // went with all of that line leaves another above the fold.
            if to < fold.start || to == fold.start && !breaks && !joined { return EditorFold(start: fold.start + delta, end: fold.end + delta) }
            if from > fold.start, to <= fold.end {
                // The changed line alone laid out again would get a row of its own.
                stale.insert(integersIn: fold.start..<fold.end + delta + 1)
                return EditorFold(start: fold.start, end: fold.end + delta)
            }
            // Across an edge, or all of it. What is left of it shows.
            // So does the start of one that touched it.
            stale.insert(integersIn: min(from, fold.start)..<max(from + length, fold.end + delta) + 1)
            return nil
        })
    }
    /// After the changes of one edit, each by itself: lines moved past a fold leave it closed.
    /// `lines` are those of the text before.
    public func applying(_ changes: [(range: NSRange, text: String)], lines: LineStartIndex) -> EditorFolds {
        var folds = self
        for change in changes.reversed() {
            folds.edited(change.range, length: (change.text as NSString).length, breaks: change.text.contains { $0.isNewline }, joined: lines.isJoined(by: change.range))
        }
        return folds
    }
}

extension LineStartIndex {
    /// Whether a range has a line break in it.
    public func isJoined(by range: NSRange) -> Bool {
        range.length > 0 && lineNumber(atCharacter: range.location) < lineNumber(atCharacter: NSMaxRange(range))
    }
}

/// What a folding shortcut does, at the lines the selections start on.
public enum FoldCommand: Equatable, Sendable {
    /// The innermost lines that aren't folded yet.
    case fold
    case unfold, toggle
    /// With everything folded in them.
    case foldWithin, unfoldWithin
    case foldAll, unfoldAll
    /// Everything that deep (1: the outermost), but what the cursor is in.
    case level(Int)
}

extension KeyCommand {
    public var folding: FoldCommand? {
        switch self {
        case .fold: .fold
        case .unfold: .unfold
        case .toggleFold: .toggle
        case .foldWithin: .foldWithin
        case .unfoldWithin: .unfoldWithin
        case .foldAll: .foldAll
        case .unfoldAll: .unfoldAll
        case .foldLevel1: .level(1)
        case .foldLevel2: .level(2)
        case .foldLevel3: .level(3)
        case .foldLevel4: .level(4)
        case .foldLevel5: .level(5)
        case .foldLevel6: .level(6)
        case .foldLevel7: .level(7)
        default: nil
        }
    }
}

extension FileLanguage {
    /// Blocks have no closing line: the empty lines after one aren't its own.
    public var endsBlocksByIndentation: Bool { self == .python || self == .yaml || self == .markdown }
}

extension EditorText {
    /// The lines that fold, each with those under it: `lowerBound` stays, the others go.
    /// In order, one inside another after it. VS Code's algorithm (`computeRanges` in
    /// indentRangeProvider.ts), from the last line up.
    public func foldRegions(offSide: Bool = false) -> [ClosedRange<Int>] {
        struct Open { var indent: Int; var endAbove: Int; var line: Int }
        // The empty line after the last break stays.
        let count = length == 0 ? 0 : lineCount - (start(lineCount - 1) == length ? 1 : 0)
        var regions: [ClosedRange<Int>] = [], open = [Open(indent: -1, endAbove: count, line: count)]
        var units = [unichar](repeating: 0, count: Self.leadUnits)
        for line in stride(from: count - 1, through: 0, by: -1) {
            let lead = lead(line, &units)
            guard let indent = lead.indent else {
                if offSide { open[open.count - 1].endAbove = line }
                continue
            }
            if lead.marker == .end { open.append(Open(indent: -2, endAbove: line, line: line)); continue }
            if lead.marker == .start, let end = open.lastIndex(where: { $0.indent == -2 }) {
                open.removeSubrange((end + 1)...)
                regions.append(line...open[end].line)
                open[end] = Open(indent: indent, endAbove: line, line: line)
                continue
            }
            if open[open.count - 1].indent > indent {
                while open[open.count - 1].indent > indent { open.removeLast() }
                let last = open[open.count - 1].endAbove - 1
                if last > line { regions.append(line...last) }
            }
            if open[open.count - 1].indent == indent { open[open.count - 1].endAbove = line } else { open.append(Open(indent: indent, endAbove: line, line: line)) }
        }
        return regions.reversed()
    }

    private enum Marker { case start, end }
    /// Enough of a line for its indentation and a "#region": deeper ones are as deep as this.
    private static let leadUnits = 160
    /// A line's indentation in columns (nil: a blank line), and whether it is a "#region".
    private func lead(_ line: Int, _ units: inout [unichar]) -> (indent: Int?, marker: Marker?) {
        let from = start(line), count = min(contentEnd(line) - from, Self.leadUnits)
        guard count > 0 else { return (nil, nil) }
        text.getCharacters(&units, range: NSRange(location: from, length: count))
        var columns = 0, at = 0
        while at < count, units[at] == 0x20 || units[at] == 0x09 {
            columns += units[at] == 0x20 ? 1 : EditorStructure.tabColumns - columns % EditorStructure.tabColumns
            at += 1
        }
        guard at < count else { return (contentEnd(line) - from > count ? columns : nil, nil) }
        return (columns, Self.marker(units[at..<count]))
    }
    private static let openings = ["//", "/*", "<!--", "--", "#", ";"].map { Array($0.utf16) }
    private static let words = (region: Array("region".utf16), end: Array("end".utf16), pragma: Array("pragma ".utf16))
    /// "//#region", "# region", "<!-- #endregion", "#pragma region"…: a comment (or a "#")
    /// that begins with the word.
    private static func marker(_ line: ArraySlice<unichar>) -> Marker? {
        guard let opening = openings.first(where: { line.starts(with: $0) }) else { return nil }
        var rest = line.dropFirst(opening.count).drop { $0 == 0x20 || $0 == 0x09 }
        if opening.count > 1, rest.first == 0x23 { rest = rest.dropFirst() }
        else if opening != [0x23] { return nil }
        if rest.starts(with: words.pragma) { rest = rest.dropFirst(words.pragma.count) }
        let ends = rest.starts(with: words.end)
        if ends { rest = rest.dropFirst(words.end.count) }
        guard rest.starts(with: words.region) else { return nil }
        if let next = rest.dropFirst(words.region.count).first, next == 0x5F || (0x30...0x39).contains(next) || (0x41...0x5A).contains(next) || (0x61...0x7A).contains(next) { return nil }
        return ends ? .end : .start
    }

    public func fold(_ region: ClosedRange<Int>) -> EditorFold { EditorFold(start: contentEnd(region.lowerBound), end: contentEnd(region.upperBound)) }
    /// The line (from 0) that stays above a fold.
    public func line(above fold: EditorFold) -> Int { line(at: fold.start) }

    /// The folds after a shortcut. `regions` are this text's (`foldRegions`).
    public func folds(_ folds: EditorFolds, _ command: FoldCommand, at selections: [NSRange], regions: [ClosedRange<Int>]) -> EditorFolds {
        let lines = Set(selections.map { line(at: $0.location) })
        let folded = Set(folds.all.map { line(above: $0) })
        /// What each line is in, the innermost first.
        func around(_ line: Int) -> [ClosedRange<Int>] { regions.prefix { $0.lowerBound <= line }.filter { $0.contains(line) }.reversed() }
        func adding(_ regions: [ClosedRange<Int>]) -> EditorFolds { EditorFolds(folds.all + regions.filter { !folded.contains($0.lowerBound) }.map(fold)) }
        func opening(_ isOpened: (Int) -> Bool) -> EditorFolds { EditorFolds(folds.all.filter { !isOpened(line(above: $0)) }) }
        switch command {
        case .fold: return adding(lines.compactMap { around($0).first { !folded.contains($0.lowerBound) } })
        case .unfold: return opening(lines.contains)
        case .toggle:
            // One that is folded, or the innermost, changes to what it isn't.
            let heads = Set(lines.compactMap { folded.contains($0) ? $0 : around($0).first?.lowerBound })
            let next = opening(heads.contains)
            return EditorFolds(next.all + regions.filter { heads.contains($0.lowerBound) && !folded.contains($0.lowerBound) }.map(fold))
        case .foldWithin, .unfoldWithin:
            let whole = lines.compactMap { line -> ClosedRange<Int>? in
                around(line).first ?? folds.all.first { self.line(above: $0) == line }.map { line...self.line(at: $0.end) }
            }
            func isWithin(_ line: Int) -> Bool { whole.contains { $0.contains(line) } }
            return command == .foldWithin ? adding(regions.filter { isWithin($0.lowerBound) }) : opening(isWithin)
        case .foldAll: return adding(regions)
        case .unfoldAll: return EditorFolds()
        case .level(let level):
            var inside: [ClosedRange<Int>] = []
            return adding(regions.filter { region in
                while let last = inside.last, last.upperBound < region.lowerBound { inside.removeLast() }
                inside.append(region)
                return inside.count == level && !lines.contains(where: region.contains)
            })
        }
    }

    // MARK: Another text in its place

    /// What a file's folds are looked for by when it was read again: the line that stays,
    /// and how many like it come before.
    public struct FoldPlace: Equatable, Sendable {
        let line: String
        let nth: Int
    }
    public func places(of folds: EditorFolds) -> [FoldPlace] {
        guard !folds.isEmpty else { return [] }
        let heads = folds.all.map { line(above: $0) }
        let lines = Set(heads.map(content)), lengths = Set(lines.map { ($0 as NSString).length })
        var seen: [String: Int] = [:], places: [FoldPlace] = [], next = 0
        for line in 0...(heads.last ?? 0) {
            let isHead = next < heads.count && heads[next] == line
            guard isHead || lengths.contains(contentEnd(line) - start(line)) else { continue }
            let text = content(line)
            guard lines.contains(text) else { continue }
            if isHead { places.append(FoldPlace(line: text, nth: seen[text, default: 0])); next += 1 }
            seen[text, default: 0] += 1
        }
        return places
    }
    /// Folded where this text has those lines still, and something under them.
    public func folds(at places: [FoldPlace], regions: [ClosedRange<Int>]) -> EditorFolds {
        guard !places.isEmpty else { return EditorFolds() }
        let wanted = Dictionary(places.map { ($0.line, Set([$0.nth])) }, uniquingKeysWith: { $0.union($1) })
        let lengths = Set(wanted.keys.map { ($0 as NSString).length })
        var seen: [String: Int] = [:], found: [EditorFold] = [], next = 0
        for line in 0..<lineCount where lengths.contains(contentEnd(line) - start(line)) {
            let text = content(line)
            guard let nth = wanted[text] else { continue }
            defer { seen[text, default: 0] += 1 }
            while next < regions.count, regions[next].lowerBound < line { next += 1 }
            if nth.contains(seen[text, default: 0]), next < regions.count, regions[next].lowerBound == line { found.append(fold(regions[next])) }
        }
        return EditorFolds(found)
    }
    private func content(_ line: Int) -> String { string(start(line), contentEnd(line)) }
}
