import Foundation

/// KB4: the brackets of a text's code up to the cursor, those in strings and comments left
/// out as well as that can be told without a grammar: where a name defined above it still
/// means something, and the parentheses before each body around it.
struct SourceBrackets {
    private let text: NSString
    /// Every `{`, `}`, `(` and `)`, in order.
    private var marks: [(offset: Int, unit: unichar)] = []
    /// The parentheses before each `{` still open at the end, the innermost first. For a body
    /// only: not an `if`'s or a loop's.
    private(set) var headers: [ClosedRange<Int>] = []
    /// For each mark, how many `{` are open after it; and the least from there to the end.
    private var depths: [Int] = [], least: [Int] = []
    /// For each mark, whether `(` is the innermost one open after it.
    private var inside: [Bool] = []

    private static let conditions: Set<String> = ["if", "while", "for", "foreach", "switch", "match", "elseif", "with", "lock", "using", "fixed", "return", "do", "else", "sizeof", "typeof"]

    init(_ text: NSString, _ range: NSRange, _ patterns: SourcePatterns) {
        self.text = text
        scan(text, range, patterns)
        // `groups`: the parentheses closed in it that nothing has ended yet.
        var open: [(unit: unichar, offset: Int, header: [ClosedRange<Int>], groups: [ClosedRange<Int>])] = [(0, range.location, [], [])]
        var braces = 0
        for (offset, unit) in marks {
            func ended(since at: Int) -> Bool {
                let between = text.substring(with: NSRange(location: at, length: min(400, max(0, offset - at))))
                // A line's end too, unless what follows still belongs to it.
                return between.contains(";") || between.range(of: #"\n\s*(?!\s|->|:|\{|=>|const\b|noexcept\b|override\b|async\b|$)"#, options: .regularExpression) != nil
            }
            switch unit {
            case 0x28: open.append((unit, offset, [], []))
            case 0x29:
                guard open.count > 1, open[open.count - 1].unit == 0x28 else { break }
                let from = open.removeLast().offset
                if let last = open[open.count - 1].groups.last, ended(since: last.upperBound) { open[open.count - 1].groups = [] }
                if !Self.conditions.contains(Self.word(before: from, in: text)) { open[open.count - 1].groups.append(from...offset) }
            case 0x7B:
                braces += 1
                var groups = open[open.count - 1].groups
                if let last = groups.last, ended(since: last.upperBound + 1) { groups = [] }
                open[open.count - 1].groups = []
                open.append((unit, offset, groups, []))
            default:
                braces -= 1
                // Parentheses left open in it are a mistake, or in a string not told apart.
                while open.count > 1, open[open.count - 1].unit == 0x28 { open.removeLast() }
                if open.count > 1 { open.removeLast() }
                open[open.count - 1].groups = []
            }
            depths.append(braces); inside.append(open[open.count - 1].unit == 0x28)
        }
        // For a body, its own group and any before it on the line (a result's, a receiver's).
        headers = open.reversed().flatMap { $0.header.reversed() }
        least = depths
        for index in least.indices.dropLast().reversed() { least[index] = min(least[index], least[index + 1]) }
    }

    private func index(after offset: Int) -> Int {
        var low = 0, high = marks.count
        while low < high { let middle = (low + high) / 2; if marks[middle].offset < offset { low = middle + 1 } else { high = middle } }
        return low
    }
    /// Whether what is defined at a place means something at the end: no `{ … }` it is in was
    /// closed since.
    func reaches(from offset: Int) -> Bool {
        var next = index(after: offset)
        while next < marks.count {
            let depth = next > 0 ? depths[next - 1] : 0
            guard least[next] < depth else { return true }
            // Taken apart, `const { name } = value`: from after its braces.
            guard let end = depths[next...].firstIndex(where: { $0 < depth }) else { return true }
            let after = marks[end].offset + 1, rest = text.substring(with: NSRange(location: after, length: min(40, text.length - after)))
            guard rest.range(of: #"^\s*(?::[^=;{}()]*)?(?:=(?![=>])|of\b)"#, options: .regularExpression) != nil else { return false }
            next = end + 1
        }
        return true
    }
    func isInParentheses(_ offset: Int) -> Bool {
        let next = index(after: offset)
        return next > 0 && inside[next - 1]
    }
    private static func word(before offset: Int, in text: NSString) -> String {
        var high = offset
        while high > 0, [0x20, 0x09].contains(text.character(at: high - 1)) { high -= 1 }
        var low = high
        while low > 0, high - low < 20, (0x61...0x7A).contains(text.character(at: low - 1)) { low -= 1 }
        return text.substring(with: NSRange(location: low, length: high - low))
    }

    private mutating func scan(_ text: NSString, _ range: NSRange, _ patterns: SourcePatterns) {
        var units = [unichar](repeating: 0, count: range.length)
        text.getCharacters(&units, range: range)
        let end = units.count
        func at(_ index: Int) -> unichar { index < end ? units[index] : 0 }
        let hash = [.python, .ruby, .shell, .php, .graphQL].contains(patterns), slashes = ![.python, .ruby, .shell, .lua, .graphQL].contains(patterns)
        let quoted = [.script, .python, .ruby, .php, .dart, .shell, .lua].contains(patterns)
        var index = 0
        /// To the end of the line, or of what `close` ends.
        func skipLine() { while index < end, units[index] != 0x0A { index += 1 } }
        while index < end {
            let unit = units[index]
            switch unit {
            case 0x28, 0x29, 0x7B, 0x7D: marks.append((range.location + index, unit)); index += 1
            case 0x2F where slashes && at(index + 1) == 0x2F: skipLine()
            case 0x2F where slashes && at(index + 1) == 0x2A:
                index += 2
                while index < end, !(units[index] == 0x2A && at(index + 1) == 0x2F) { index += 1 }
                index += 2
            // `#` begins a word: `${#name}` and `$#` are no comments.
            case 0x23 where hash && (index == 0 || [0x20, 0x09, 0x0A].contains(units[index - 1])): skipLine()
            case 0x2D where patterns == .lua && at(index + 1) == 0x2D: skipLine()
            case 0x22, 0x27, 0x60:
                if unit == 0x27, !quoted {
                    // A character; not Rust's lifetime or C++'s digits.
                    if at(index + 1) == 0x5C { index += 2; while index < end, units[index] != 0x27, units[index] != 0x0A { index += 1 }; index += 1 }
                    else { index += at(index + 2) == 0x27 ? 3 : 1 }
                    continue
                }
                if unit == 0x60, patterns != .script, patterns != .go { index += 1; continue }
                let isTriple = unit != 0x60 && at(index + 1) == unit && at(index + 2) == unit
                index += isTriple ? 3 : 1
                while index < end {
                    if units[index] == 0x5C, !(unit == 0x60 && patterns == .go) { index += 2; continue }
                    if units[index] == unit, !isTriple || (at(index + 1) == unit && at(index + 2) == unit) { index += isTriple ? 3 : 1; break }
                    // One that isn't closed ends with its line.
                    if units[index] == 0x0A, !isTriple, unit != 0x60, patterns != .shell, patterns != .php { break }
                    index += 1
                }
            default: index += 1
            }
        }
    }
}
