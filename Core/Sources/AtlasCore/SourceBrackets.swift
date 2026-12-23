import Foundation

/// KB4: the brackets of a text's code up to the cursor, those in strings and comments left
/// out as well as that can be told without a grammar: the bodies around the cursor, and
/// whether a name defined above it still means something there.
struct SourceBrackets {
    /// A `{ … }` around the end of the text read.
    struct Body {
        /// Its `{`.
        let start: Int
        /// The parentheses before it, the nearest first (a result's or a receiver's have a
        /// pair of their own). For a function's body: not an `if`'s or a loop's.
        let header: [ClosedRange<Int>]
        /// A class's or the like: what is defined in it are members.
        let isType: Bool
    }
    private let text: NSString
    private let patterns: SourcePatterns
    /// Every `{`, `}`, `(` and `)`, in order.
    private var marks: [(offset: Int, unit: unichar)] = []
    /// The bodies still open at the end, the innermost first.
    private(set) var bodies: [Body] = []
    /// For each mark, how many `{` are open after it; and the least from there to the end.
    private var depths: [Int] = [], least: [Int] = []
    /// For each mark, whether `(` is the innermost one open after it.
    private var inside: [Bool] = []

    private static let conditions: Set<String> = ["if", "while", "for", "foreach", "switch", "match", "elseif", "with", "lock", "using", "fixed", "return", "do", "else", "sizeof", "typeof"]

    init(_ text: NSString, _ range: NSRange, _ patterns: SourcePatterns) {
        self.text = text; self.patterns = patterns
        var marks: [(offset: Int, unit: unichar)] = []
        Self.scan(text, range, patterns) { offset, unit in if [0x28, 0x29, 0x7B, 0x7D].contains(unit) { marks.append((offset, unit)) } }
        self.marks = marks
        // `groups`: the parentheses closed in it since its last body, the last few.
        var open: [(unit: unichar, offset: Int, header: ArraySlice<ClosedRange<Int>>, groups: ArraySlice<ClosedRange<Int>>, after: Int)] = [(0, range.location, [], [], range.location)]
        var braces = 0, last = range.location
        for (offset, unit) in marks {
            switch unit {
            case 0x28: open.append((unit, offset, [], [], last))
            case 0x29:
                guard open.count > 1, open[open.count - 1].unit == 0x28 else { break }
                let from = open.removeLast().offset
                if !Self.conditions.contains(Self.word(before: from, in: text)) { open[open.count - 1].groups.append(from...offset) }
            case 0x7B:
                braces += 1
                let groups = open[open.count - 1].groups.suffix(4)
                open[open.count - 1].groups = []
                open.append((unit, offset, groups, [], last)); last = offset + 1
            default:
                braces -= 1; last = offset + 1
                // Parentheses left open in it are a mistake, or in a string not told apart.
                while open.count > 1, open[open.count - 1].unit == 0x28 { open.removeLast() }
                if open.count > 1 { open.removeLast() }
                open[open.count - 1].groups = []
            }
            depths.append(braces); inside.append(open[open.count - 1].unit == 0x28)
        }
        bodies = open.reversed().filter { $0.unit == 0x7B }.map { body in
            var header: [ClosedRange<Int>] = [], end = body.offset
            for group in body.header.reversed() {
                guard !ended(from: group.upperBound + 1, to: end) else { break }
                header.append(group); end = group.lowerBound
            }
            // `for a in read(b) {` has its call's there, in a language without any of its own.
            if [.swift, .rust, .go].contains(patterns) { header = Array(header.prefix((header.firstIndex { isFunction(before: $0.lowerBound) } ?? -1) + 1)) }
            // From the last brace before it.
            let from = max(body.after, body.offset - 2_000)
            return Body(start: body.offset, header: header, isType: patterns.isType(text.substring(with: NSRange(location: from, length: max(0, body.offset - from)))))
        }
        least = depths
        for index in least.indices.dropLast().reversed() { least[index] = min(least[index], least[index + 1]) }
    }

    private func isFunction(before offset: Int) -> Bool {
        let from = max(0, offset - 300)
        return text.substring(with: NSRange(location: from, length: offset - from)).range(of: #"\b(?:func|fn|init|subscript)\b[^(){};\n]*$"#, options: .regularExpression) != nil
    }
    /// Whether something ends between a function's parentheses and its body: `;`, or a line
    /// that what follows doesn't belong to.
    private func ended(from: Int, to: Int) -> Bool {
        guard to > from else { return false }
        guard to - from < 400 else { return true }
        let between = text.substring(with: NSRange(location: from, length: to - from))
        if between.range(of: #"^\s*(?:->[^\n]*)?\s*where\b"#, options: .regularExpression) != nil { return between.contains(";") }
        return between.contains(";") || between.range(of: #"\n\s*(?!\s|->|:|\{|=>|const\b|noexcept\b|override\b|async\b|throws\b|rethrows\b|$)"#, options: .regularExpression) != nil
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
    /// Whether the cursor is in the body of a function written in place, `item => …`, that
    /// begins at a place: its `{ … }`, or as far as the expression goes.
    func isInBody(from start: Int, cursor: Int) -> Bool {
        var at = start
        while at < cursor, let blank = Unicode.Scalar(text.character(at: at)), CharacterSet.whitespacesAndNewlines.contains(blank) { at += 1 }
        guard at < cursor else { return true }
        if text.character(at: at) == 0x7B { return bodies.contains { $0.start == at } }
        guard cursor - at < 20_000 else { return false }
        // An argument's lines are all its own.
        let isArgument = isInParentheses(start)
        var depth = 0, isOver = false
        Self.scan(text, NSRange(location: at, length: cursor - at), patterns) { offset, unit in
            switch unit {
            case 0x28, 0x5B, 0x7B: depth += 1
            case 0x29, 0x5D, 0x7D: depth -= 1; if depth < 0 { isOver = true }
            case 0x2C, 0x3B: if depth <= 0 { isOver = true }
            default: if depth <= 0, !isArgument, !goesOn(at: offset) { isOver = true }
            }
        }
        return !isOver
    }
    /// Whether an expression goes on after a line's end.
    private func goesOn(at lineEnd: Int) -> Bool {
        let blank: Set<unichar> = [0x20, 0x09, 0x0A, 0x0D], operators = Set("=>?:&|+-*/%<.".utf16)
        var low = lineEnd - 1, high = lineEnd
        while low >= 0, blank.contains(text.character(at: low)) { low -= 1 }
        while high < text.length, blank.contains(text.character(at: high)) { high += 1 }
        return (low >= 0 && operators.contains(text.character(at: low))) || (high < text.length && operators.contains(text.character(at: high)))
    }
    private static func word(before offset: Int, in text: NSString) -> String {
        var high = offset
        while high > 0, [0x20, 0x09].contains(text.character(at: high - 1)) { high -= 1 }
        var low = high
        while low > 0, high - low < 20, (0x61...0x7A).contains(text.character(at: low - 1)) { low -= 1 }
        return text.substring(with: NSRange(location: low, length: high - low))
    }

    /// Goes through a text's code: each bracket, comma, semicolon and line's end that isn't in
    /// a string, a comment or a regular expression.
    static func scan(_ text: NSString, _ range: NSRange, _ patterns: SourcePatterns, _ visit: (_ offset: Int, _ unit: unichar) -> Void) {
        var units = [unichar](repeating: 0, count: range.length)
        text.getCharacters(&units, range: range)
        let end = units.count
        func at(_ index: Int) -> unichar { index < end ? units[index] : 0 }
        let hash = [.python, .ruby, .shell, .php, .graphQL].contains(patterns), slashes = ![.python, .ruby, .shell, .lua, .graphQL].contains(patterns)
        let quoted = [.script, .python, .ruby, .php, .dart, .shell, .lua].contains(patterns), literals = patterns == .script || patterns == .swift
        var index = 0
        /// To the end of the line.
        func skipLine() { while index < end, units[index] != 0x0A { index += 1 } }
        while index < end {
            let unit = units[index]
            switch unit {
            case 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x2C, 0x3B, 0x0A: visit(range.location + index, unit); index += 1
            case 0x2F where slashes && at(index + 1) == 0x2F: skipLine()
            case 0x2F where slashes && at(index + 1) == 0x2A:
                index += 2
                while index < end, !(units[index] == 0x2A && at(index + 1) == 0x2F) { index += 1 }
                index += 2
            case 0x2F where literals: index = expressionEnd(units, index) ?? index + 1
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
    /// After `/…/` at a place, when a regular expression can stand there and ends on its line;
    /// nil for a division, or a tag's.
    private static func expressionEnd(_ units: [unichar], _ start: Int) -> Int? {
        var before = start - 1
        while before >= 0, units[before] == 0x20 || units[before] == 0x09 { before -= 1 }
        if before >= 0, units[before] != 0x0A, !Set("(,=:[!&|?;+{~".utf16).contains(units[before]) {
            var low = before
            while low >= 0, before - low < 10, (0x61...0x7A).contains(units[low]) { low -= 1 }
            guard ["return", "typeof", "case", "in", "of", "await", "yield", "else"].contains(String(decoding: units[(low + 1)..<(before + 1)], as: UTF16.self)) else { return nil }
        }
        var index = start + 1, isInSet = false
        while index < units.count, units[index] != 0x0A {
            switch units[index] {
            case 0x5C: index += 1
            case 0x5B: isInSet = true
            case 0x5D: isInSet = false
            case 0x2F: if !isInSet { return index + 1 }
            default: break
            }
            index += 1
        }
        return nil
    }
}

/// The same where bodies are told by how far lines are set in: Python, Ruby and Lua.
struct SourceIndents {
    enum Scope { case none, function, type, block }
    private struct Line { let start: Int, parent: Int }
    private let text: NSString
    private let patterns: SourcePatterns
    /// The lines that begin something, in order.
    private var lines: [Line] = []
    private var scopes: [Int: Scope] = [:]

    /// Up to `end`, the end of the cursor's line.
    init(_ text: NSString, _ end: Int, _ patterns: SourcePatterns) {
        self.text = text; self.patterns = patterns
        // Not those in a string, nor in Python's brackets: they belong to the one above.
        var starts = [0], depth = 0
        SourceBrackets.scan(text, NSRange(location: 0, length: end), patterns) { offset, unit in
            switch unit {
            case 0x28, 0x5B, 0x7B: depth += 1
            case 0x29, 0x5D, 0x7D: depth = max(0, depth - 1)
            case 0x0A: if depth == 0 || patterns != .python { starts.append(offset + 1) }
            default: break
            }
        }
        var open: [(indent: Int, index: Int)] = []
        for start in starts {
            var at = start, indent = 0
            while at < end, [0x20, 0x09].contains(text.character(at: at)) { indent += text.character(at: at) == 0x09 ? 8 : 1; at += 1 }
            guard at < end, ![0x0A, 0x0D, 0x23].contains(text.character(at: at)) else { continue }
            var after = at
            while after < end, after - at < 8, (0x61...0x7A).contains(text.character(at: after)) { after += 1 }
            let word = text.substring(with: NSRange(location: at, length: after - at))
            if patterns != .python {
                if patterns == .lua, text.character(at: at) == 0x2D { continue }
                // They go on with what the line above them in the same place began, or end it.
                if ["else", "elsif", "elseif", "rescue", "ensure", "when", "in"].contains(word) { continue }
                if ["end", "until"].contains(word) || [0x29, 0x5D, 0x7D].contains(text.character(at: at)) {
                    while let last = open.last, last.indent > indent { open.removeLast() }
                    if word == "end" || word == "until", open.last?.indent == indent { open.removeLast() }
                    continue
                }
            }
            while let last = open.last, last.indent >= indent { open.removeLast() }
            lines.append(Line(start: start, parent: open.last?.index ?? -1))
            open.append((indent, lines.count - 1))
        }
    }
    func start(_ line: Int) -> Int { lines[line].start }
    /// The one a place is in, or that it goes on.
    func line(at offset: Int) -> Int? {
        var low = 0, high = lines.count
        while low < high { let middle = (low + high) / 2; if lines[middle].start <= offset { low = middle + 1 } else { high = middle } }
        return low > 0 ? low - 1 : nil
    }
    mutating func scope(_ line: Int) -> Scope {
        if let known = scopes[line] { return known }
        let start = lines[line].start, whole = text.substring(with: NSRange(location: start, length: min(400, text.lineRange(for: NSRange(location: start, length: 0)).length)))
        func has(_ expression: String) -> Bool { whole.range(of: expression, options: .regularExpression) != nil }
        let scope: Scope = switch patterns {
        case .python: has(#"^\s*(?:async\s+)?def\b"#) ? .function : has(#"^\s*class\b"#) ? .type : .none
        case .ruby: has(#"^\s*(?:(?:private|public|protected|module_function)\s+)?def\b"#) ? .function : has(#"^\s*(?:class|module)\b"#) ? .type : has(#"\bdo\b\s*(?:\|[^|]*\|)?\s*$"#) ? .block : .none
        default: has(#"\bfunction\b"#) ? .function : .block
        }
        scopes[line] = scope
        return scope
    }
    /// What a line is in: the innermost first.
    mutating func scopes(around line: Int) -> [Int] {
        var found: [Int] = [], at = lines[line].parent
        while at >= 0 { if scope(at) != .none { found.append(at) }; at = lines[at].parent }
        return found
    }
    mutating func innermost(around line: Int) -> Int? {
        var at = lines[line].parent
        while at >= 0 { if scope(at) != .none { return at }; at = lines[at].parent }
        return nil
    }
    /// Whether a line is, or is in, another.
    func isWithin(_ line: Int, _ other: Int) -> Bool {
        var at = line
        while at > other { at = lines[at].parent }
        return at == other
    }
}
