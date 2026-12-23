import Foundation

// ED3/ED4: what the editor draws around the text, worked out from the text alone:
// indentation, indent guides, the bracket matching the one at the caret, the lines
// enclosing the top of the screen, and the caret's line and column. Pure, over UTF-16
// text and where its lines start (`LineStartIndex.starts`); every scan is bounded, so a
// caret move or a scroll costs the same in a large file.

/// How a file is indented.
public enum EditorIndentation: Equatable, Sendable {
    case tabs
    case spaces(Int)

    /// Columns one level takes.
    public var columns: Int {
        switch self {
        case .tabs: EditorStructure.tabColumns
        case .spaces(let count): max(1, count)
        }
    }
    /// The status bar's words, as VS Code has them.
    public var title: String {
        switch self {
        case .tabs: "Tab Size: \(EditorStructure.tabColumns)"
        case .spaces(let count): "Spaces: \(count)"
        }
    }
}

public enum EditorStructure {
    /// Columns between tab stops.
    public static let tabColumns = 4
    /// Lines read to learn a file's indentation.
    static let indentationSample = 2_000
    /// Blank lines looked past for the ones around them.
    static let blankScan = 500
    /// Lines looked through, each way, for the ends of the caret's block.
    static let guideScan = 512
    /// Lines looked back for the ones enclosing a line.
    static let enclosingScan = 20_000
    /// UTF-16 units looked through for a matching bracket, each way.
    static let bracketScan = 200_000

    private static let tab: unichar = 9, space: unichar = 32

    // MARK: Indentation

    /// A line's indentation in columns; nil for a blank line. `line` is 1-based.
    public static func indent(ofLine line: Int, in text: NSString, starts: [Int]) -> Int? {
        guard let (columns, first) = lead(ofLine: line, in: text, starts: starts), first != nil else { return nil }
        return columns
    }

    /// The columns of a line's leading spaces and tabs, and the first character after them
    /// (nil on a blank line).
    private static func lead(ofLine line: Int, in text: NSString, starts: [Int]) -> (columns: Int, first: unichar?)? {
        guard line >= 1, line <= starts.count else { return nil }
        let end = line < starts.count ? starts[line] : text.length
        var columns = 0, at = starts[line - 1]
        while at < end {
            switch text.character(at: at) {
            case space: columns += 1
            case tab: columns += tabColumns - columns % tabColumns
            case 10, 13, 0x2028, 0x2029: return (columns, nil)
            case let other: return (columns, other)
            }
            at += 1
        }
        return (columns, nil)
    }

    /// How the file is indented: tabs when more of its indented lines start with one,
    /// else the commonest step between neighbouring lines; four spaces when nothing says.
    public static func indentation(of text: NSString, starts: [Int]) -> EditorIndentation {
        var tabbed = 0, spaced = 0, previous = 0
        var steps = [Int](repeating: 0, count: 9)
        for line in 1...max(1, min(starts.count, indentationSample)) {
            guard let (columns, first) = lead(ofLine: line, in: text, starts: starts), let first else { continue }
            let start = text.character(at: starts[line - 1])
            if start == tab { tabbed += 1 } else if start == space, columns > 1 { spaced += 1 }
            // A block comment's " * " lines sit one column in: not a step.
            if first == 42 { continue }
            let step = abs(columns - previous)
            if start != tab, (2...8).contains(step) { steps[step] += 1 }
            previous = columns
        }
        if tabbed > spaced { return .tabs }
        // In this order on a tie: a deep step is often two shallow ones.
        let best = [2, 4, 3, 8, 6, 5, 7].reduce((step: 4, count: 0)) { steps[$1] > $0.count ? ($1, steps[$1]) : $0 }
        return .spaces(best.step)
    }

    // MARK: Indent guides

    /// How many guides cross each line of `lines` (1-based). A blank line takes them from
    /// the lines around it, so a guide runs through a block's empty lines.
    public static func guideLevels(lines: ClosedRange<Int>, in text: NSString, starts: [Int], unit: Int) -> [Int] {
        let unit = max(1, unit)
        // The indents around a run of blank lines, looked up once for the run.
        var above: Int?, below: (line: Int, indent: Int?)?
        var levels: [Int] = []
        levels.reserveCapacity(lines.count)
        for line in lines {
            if let indent = indent(ofLine: line, in: text, starts: starts) {
                levels.append((indent + unit - 1) / unit)
                above = indent
                continue
            }
            if above == nil { above = neighbour(of: line, step: -1, in: text, starts: starts)?.indent }
            if below == nil || below!.line < line {
                let found = neighbour(of: line, step: 1, in: text, starts: starts)
                below = (found?.line ?? .max, found?.indent)
            }
            guard let a = above, let b = below?.indent else { levels.append(0); continue }
            levels.append(a == b ? (a + unit - 1) / unit : 1 + min(a, b) / unit)
        }
        return levels
    }

    private static func neighbour(of line: Int, step: Int, in text: NSString, starts: [Int]) -> (line: Int, indent: Int)? {
        var at = line + step, left = blankScan
        while at >= 1, at <= starts.count, left > 0 {
            if let indent = indent(ofLine: at, in: text, starts: starts) { return (at, indent) }
            at += step; left -= 1
        }
        return nil
    }

    /// The guide of the block holding the caret, among `levels` (of the lines from
    /// `firstLine`): its level (1 is the leftmost guide) and the lines it crosses. On a
    /// line that opens or closes a block, that block's.
    public static func activeGuide(caretLine: Int, levels: [Int], firstLine: Int) -> (level: Int, lines: ClosedRange<Int>)? {
        let index = caretLine - firstLine
        guard levels.indices.contains(index) else { return nil }
        let own = levels[index]
        var from = index, level = own
        if index + 1 < levels.count, levels[index + 1] > own { from = index + 1; level = own + 1 }
        else if index > 0, levels[index - 1] > own { from = index - 1; level = own + 1 }
        guard level > 0 else { return nil }
        var low = from, high = from
        while low > 0, levels[low - 1] >= level { low -= 1 }
        while high + 1 < levels.count, levels[high + 1] >= level { high += 1 }
        return (level, (firstLine + low)...(firstLine + high))
    }

    /// The caret's guide with the whole block it runs down, looked for in the lines around
    /// the caret: twice as many while the block goes on, up to `guideScan` each way.
    public static func activeGuide(caretLine: Int, in text: NSString, starts: [Int], unit: Int) -> (level: Int, lines: ClosedRange<Int>)? {
        guard caretLine >= 1, caretLine <= starts.count else { return nil }
        var reach = 64
        while true {
            let first = max(1, caretLine - reach), last = min(starts.count, caretLine + reach)
            let levels = guideLevels(lines: first...last, in: text, starts: starts, unit: unit)
            guard let found = activeGuide(caretLine: caretLine, levels: levels, firstLine: first) else { return nil }
            let goesOn = (found.lines.lowerBound == first && first > 1) || (found.lines.upperBound == last && last < starts.count)
            if !goesOn || reach >= guideScan { return found }
            reach *= 2
        }
    }

    // MARK: Brackets

    private static func bracket(_ unit: unichar) -> (partner: unichar, opens: Bool)? {
        switch unit {
        case 40: (41, true)     // ( )
        case 41: (40, false)
        case 91: (93, true)     // [ ]
        case 93: (91, false)
        case 123: (125, true)   // { }
        case 125: (123, false)
        default: nil
        }
    }

    /// The bracket at the caret (the one after it, else the one before) and its partner,
    /// as offsets in order. `excluded` gives the parts of a range that aren't code (strings
    /// and comments), sorted: brackets there neither match nor count.
    public static func matchingBrackets(at caret: Int, in text: NSString, excluded: (NSRange) -> [NSRange] = { _ in [] }) -> (Int, Int)? {
        for offset in [caret, caret - 1] where offset >= 0 && offset < text.length {
            guard let (partner, opens) = bracket(text.character(at: offset)),
                  !excluded(NSRange(location: offset, length: 1)).contains(where: { NSLocationInRange(offset, $0) }) else { continue }
            guard let found = partnerOffset(of: offset, partner: partner, forward: opens, in: text, excluded: excluded) else { return nil }
            return (min(offset, found), max(offset, found))
        }
        return nil
    }

    private static func partnerOffset(of offset: Int, partner: unichar, forward: Bool, in text: NSString,
                                      excluded: (NSRange) -> [NSRange]) -> Int? {
        let own = text.character(at: offset)
        let chunk = 4_096
        var depth = 1, scanned = 0
        var edge = forward ? offset + 1 : offset
        // Read through a pointer: this runs at every caret move.
        return withUnsafeTemporaryAllocation(of: unichar.self, capacity: chunk) { units in
            while scanned < bracketScan {
                let range = forward ? NSRange(location: edge, length: min(chunk, text.length - edge))
                    : NSRange(location: max(0, edge - chunk), length: min(chunk, edge))
                guard range.length > 0, let base = units.baseAddress else { return nil }
                text.getCharacters(base, range: range)
                // Only looked up when the chunk has a bracket of this kind.
                var skips: [NSRange]?
                var index = forward ? 0 : range.length - 1
                let step = forward ? 1 : -1
                while index >= 0, index < range.length {
                    let unit = base[index], at = range.location + index
                    index += step
                    if unit != own, unit != partner { continue }
                    let skipped = skips ?? excluded(range)
                    skips = skipped
                    if isInside(at, skipped) { continue }
                    depth += unit == own ? 1 : -1
                    if depth == 0 { return at }
                }
                scanned += range.length
                edge = forward ? NSMaxRange(range) : range.location
            }
            return nil
        }
    }

    private static func isInside(_ offset: Int, _ ranges: [NSRange]) -> Bool {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(ranges[middle]) <= offset { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].location <= offset
    }

    // MARK: Sticky scroll

    /// The lines a line sits inside, outermost first: each has less indentation than the
    /// next. A line that only ends a longer header (`) {`) stands for the line it began on.
    public static func enclosingLines(ofLine line: Int, in text: NSString, starts: [Int]) -> [Int] {
        guard line >= 1, line <= starts.count,
              var indent = indent(ofLine: line, in: text, starts: starts) ?? neighbour(of: line, step: 1, in: text, starts: starts)?.indent
        else { return [] }
        var found: [Int] = [], at = line - 1, left = enclosingScan
        // A `) {` seen at this indentation, waiting for the line its header began on.
        var ending: Int?
        while at >= 1, left > 0, indent > 0 || ending != nil {
            defer { at -= 1; left -= 1 }
            guard let (columns, first) = lead(ofLine: at, in: text, starts: starts), let first else { continue }
            let closes = first == 41 || first == 93
            if let waiting = ending {
                if columns > waiting || (columns == waiting && closes) { continue }
                ending = nil
                if columns == waiting { found.append(at); indent = columns; continue }
            }
            guard columns < indent else { continue }
            if closes { ending = columns; indent = columns } else { found.append(at); indent = columns }
        }
        return found.reversed()
    }

    /// The lines to pin over the text when `topLine` is the first one on screen: the ones
    /// enclosing the line just under them that have scrolled away, at most `limit`.
    public static func stickyLines(topLine: Int, in text: NSString, starts: [Int], limit: Int = 5) -> [Int] {
        var pinned: [Int] = []
        while pinned.count < limit {
            let under = topLine + pinned.count
            let enclosing = enclosingLines(ofLine: under, in: text, starts: starts).filter { $0 < under }
            guard enclosing.count > pinned.count else { return Array(enclosing.prefix(pinned.count)) }
            pinned = Array(enclosing.prefix(pinned.count + 1))
            // Its own line is still in view where it would be pinned.
            if pinned[pinned.count - 1] >= topLine + pinned.count - 1 { return Array(pinned.dropLast()) }
        }
        return pinned
    }

    // MARK: Line and column

    /// Whether the text ends in a line break, so that an empty line follows its last one:
    /// a place for the caret, numbered as editors do, though no line of the file.
    public static func endsWithEmptyLine(_ text: NSString) -> Bool {
        guard text.length > 0 else { return false }
        return [10, 13, 0x2028, 0x2029].contains(text.character(at: text.length - 1))
    }

    /// The 1-based line a caret is on and where that line starts, the empty one after a
    /// last line break included.
    public static func caretLine(at offset: Int, in text: NSString, lines: LineStartIndex) -> (line: Int, start: Int) {
        if offset >= text.length, endsWithEmptyLine(text) { return (lines.lineCount + 1, text.length) }
        let line = lines.lineNumber(atCharacter: max(0, offset))
        return (line, lines.starts[line - 1])
    }

    /// The 1-based column of an offset, as an editor's status bar counts it: a character
    /// each (an emoji's code point is one), a tab to its next stop. Past `limit` units into
    /// the line the units themselves are counted.
    public static func column(of offset: Int, lineStart: Int, in text: NSString, limit: Int = 10_000) -> Int {
        let end = min(offset, text.length)
        guard end - lineStart <= limit else { return end - lineStart + 1 }
        var column = 0, at = lineStart
        while at < end {
            let unit = text.character(at: at)
            if unit == tab { column += tabColumns - column % tabColumns } else if !UTF16.isTrailSurrogate(unit) { column += 1 }
            at += 1
        }
        return column + 1
    }
}
