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
    /// Not Java's: `"${"` is just text there.
    private let interpolates: Bool
    /// Every `{`, `}`, `(` and `)`, in order.
    private var marks: [(offset: Int, unit: unichar)] = []
    /// The bodies still open at the end, the innermost first.
    private(set) var bodies: [Body] = []
    /// For each mark, how many `{` are open after it; and the least from there to the end.
    private var depths: [Int] = [], least: [Int] = []
    /// For each mark, whether `(` is the innermost one open after it.
    private var inside: [Bool] = []
    /// The comments and the strings, in order.
    private var skipped: [(range: Range<Int>, isComment: Bool)] = []
    /// JavaScript's functions with parameters on several lines and no braces, `(…) => (`: the
    /// parentheses, and where the body begins.
    private(set) var arrows: [(group: ClosedRange<Int>, body: Int)] = []
    /// Where a string or a comment of several lines begins that the end of the text read is
    /// in: a Ruby `class_eval <<EOC`, a page's template, an example.
    private(set) var openString: Int?

    private static let conditions: Set<String> = ["if", "while", "for", "foreach", "switch", "match", "elseif", "with", "lock", "using", "fixed", "return", "do", "else", "sizeof", "typeof"]

    init(_ text: NSString, _ range: NSRange, _ patterns: SourcePatterns, interpolates: Bool = true) {
        self.interpolates = interpolates
        self.text = text; self.patterns = patterns
        var marks: [(offset: Int, unit: unichar)] = [], skipped: [(range: Range<Int>, isComment: Bool)] = []
        let unended = Self.scan(text, range, patterns, interpolates: interpolates, skipping: { skipped.append(($0, $1)) }) { offset, unit in if [0x28, 0x29, 0x7B, 0x7D].contains(unit) { marks.append((offset, unit)) } }
        self.marks = marks; self.skipped = skipped
        if let unended, text.range(of: "\n", options: .literal, range: NSRange(location: unended, length: NSMaxRange(range) - unended)).location != NSNotFound { openString = unended }
        // `groups`: the parentheses closed in it since its last body, the last few.
        var open: [(unit: unichar, offset: Int, header: ArraySlice<ClosedRange<Int>>, groups: ArraySlice<ClosedRange<Int>>, after: Int, isType: Bool)] = [(0, range.location, [], [], range.location, false)]
        var braces = 0, last = range.location
        for (offset, unit) in marks {
            switch unit {
            case 0x28: open.append((unit, offset, [], [], last, false))
            case 0x29:
                guard open.count > 1, open[open.count - 1].unit == 0x28 else { break }
                let from = open.removeLast().offset
                // Code in a string: `${…}`, `\(…)`.
                if text.character(at: from) != 0x28 || (from > 0 && text.character(at: from - 1) == 0x5C) { break }
                let word = Self.word(before: from, in: text)
                // PHP's `use ($total)` has what is defined outside.
                if !Self.conditions.contains(word), patterns != .php || word != "use" { open[open.count - 1].groups.append(from...offset) }
                if patterns == .script, let body = arrow(after: offset), text.range(of: "\n", options: .literal, range: NSRange(location: from, length: offset - from)).location != NSNotFound { arrows.append((from...offset, body)) }
            case 0x7B:
                braces += 1
                let groups = open[open.count - 1].groups.suffix(4), isType = isInType(offset)
                if !isType { open[open.count - 1].groups = [] }
                open.append((unit, offset, groups, [], last, isType)); last = offset + 1
            default:
                braces -= 1; last = offset + 1
                // Parentheses left open in it are a mistake, or in a string not told apart.
                while open.count > 1, open[open.count - 1].unit == 0x28 { open.removeLast() }
                let isType = open.count > 1 && open.removeLast().isType
                if !isType { open[open.count - 1].groups = [] }
            }
            depths.append(braces); inside.append(open[open.count - 1].unit == 0x28)
        }
        bodies = open.reversed().filter { $0.unit == 0x7B }.map { body in
            var header: [ClosedRange<Int>] = [], end = body.offset
            for group in body.header.reversed() {
                guard !ended(from: group.upperBound + 1, to: end, isNearest: header.isEmpty) else { break }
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

    /// The body of `(…) => value`: nil when it is in braces, or that isn't a function.
    private func arrow(after offset: Int) -> Int? {
        func skip(_ from: Int) -> Int { var at = from; while at < text.length, [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: at)) { at += 1 }; return at }
        let at = skip(offset + 1)
        guard at + 1 < text.length, text.character(at: at) == 0x3D, text.character(at: at + 1) == 0x3E else { return nil }
        let body = skip(at + 2)
        return body < text.length && text.character(at: body) != 0x7B ? body : nil
    }
    /// Whether a `{` begins a type in a function's result: `): Promise<{ id: string }> {`.
    private func isInType(_ offset: Int) -> Bool {
        guard patterns == .script else { return false }
        func before(_ from: Int) -> Int { var at = from - 1; while at >= 0, [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: at)) { at -= 1 }; return at }
        let at = before(offset)
        guard at > 0 else { return false }
        switch text.character(at: at) {
        case 0x3C: return true
        case 0x3A: let next = before(at); return next >= 0 && text.character(at: next) == 0x29
        // Not `a || {`.
        case 0x7C, 0x26: return text.character(at: at - 1) != text.character(at: at)
        default: return false
        }
    }
    /// Whether a place is in a comment or a string; and where the comment begins.
    func isSkipped(_ offset: Int) -> Bool { skipped(at: offset) != nil }
    func comment(at offset: Int) -> Int? { skipped(at: offset).flatMap { $0.isComment ? $0.range.lowerBound : nil } }
    /// After the comment or string a place is in.
    func afterSkipped(_ offset: Int) -> Int? { skipped(at: offset)?.range.upperBound }
    private func skipped(at offset: Int) -> (range: Range<Int>, isComment: Bool)? {
        var low = 0, high = skipped.count
        while low < high { let middle = (low + high) / 2; if skipped[middle].range.lowerBound <= offset { low = middle + 1 } else { high = middle } }
        return low > 0 && skipped[low - 1].range.contains(offset) ? skipped[low - 1] : nil
    }
    private func isFunction(before offset: Int) -> Bool {
        let from = max(0, offset - 300)
        return text.substring(with: NSRange(location: from, length: offset - from)).range(of: #"\b(?:func|fn|init|subscript|set|willSet|didSet)\b[^(){};\n]*$"#, options: .regularExpression) != nil
    }
    /// Whether something ends between a function's parentheses and its body: `;`, or a line
    /// that what follows doesn't belong to. Nor is a call's a function's: `size(a) || {`,
    /// `[key(a), {`.
    private func ended(from: Int, to: Int, isNearest: Bool) -> Bool {
        guard to > from else { return false }
        guard to - from < (patterns == .script ? 2_000 : 400) else { return true }
        var between = Self.withoutComments(text.substring(with: NSRange(location: from, length: to - from)))
        // Nothing, its result's type, `=>`.
        if patterns == .script {
            for _ in 0..<4 { between = between.replacingOccurrences(of: #"\{[^{}]*\}"#, with: "_", options: .regularExpression) }
            let type = #"(?:[^;=?&|,<>]|&(?!&)|\|(?!\|)|=>|<[^;]*>)*"#
            return between.range(of: isNearest ? #"^\s*(?::\s*[^\s{]"# + type + #"|=>\s*[^\s{]"# + type + #")?(?:=>)?\s*$"# : #"^\s*(?::"# + type + #"|=>\s*)$"#, options: .regularExpression) == nil
        }
        if between.range(of: #"^\s*(?:[,?+]|\|\||&&|==)"#, options: .regularExpression) != nil, patterns != .c || isNearest { return true }
        if between.range(of: #"^\s*(?:->[^\n]*)?\s*where\b"#, options: .regularExpression) != nil { return between.contains(";") }
        return between.contains(";") || between.range(of: #"\n\s*(?!\s|->|:|\{|=>|const\b|noexcept\b|override\b|async\b|throws\b|rethrows\b|$)"#, options: .regularExpression) != nil
    }
    private static func withoutComments(_ code: String) -> String {
        code.contains("/") ? code.replacingOccurrences(of: #"/\*[^*]*\*/|//[^\n]*"#, with: "", options: .regularExpression) : code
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
    /// Whether the loop or condition that defines something, `for item in items {`, is over at
    /// the end. Its body begins at the first `{` that isn't in parentheses of its own; after
    /// the loop's, where it has them: `for (const item of [{ … }]) {`.
    func isOver(_ name: NSRange) -> Bool {
        // Not all of a long line: a minified file is one.
        var line = name.location
        while line > 0, name.location - line < 400, text.character(at: line - 1) != 0x0A { line -= 1 }
        let before = text.substring(with: NSRange(location: line, length: name.location - line))
        let words = switch patterns {
        case .swift, .rust, .go: "for|if|while|switch"
        case .c: "for|if|while|switch|catch"
        // What a condition names goes on after it: `if (!(a instanceof B b)) { return; }`.
        default: "for|foreach|while|switch|catch|using|try"
        }
        let isMethod = patterns == .c && [0x2D, 0x2B].contains(text.character(at: line))
        guard isMethod || before.range(of: #"^\s*(?:\}\s*)?(?:else\s+)?(?:\w+:\s*)?(?:"# + words + #")\b"#, options: .regularExpression) != nil else { return false }
        var next = index(after: NSMaxRange(name)), depth = 0
        let isBare = [.swift, .rust, .go].contains(patterns) || isMethod
        while next < marks.count {
            switch marks[next].unit {
            case 0x28: depth += 1
            case 0x29:
                depth -= 1
                // `for (const item of items) use(item)` has no braces.
                if depth < 0, !isBare {
                    guard next + 1 < marks.count, marks[next + 1].unit == 0x7B,
                          Self.withoutComments(text.substring(with: NSRange(location: marks[next].offset + 1, length: marks[next + 1].offset - marks[next].offset - 1))).allSatisfy(\.isWhitespace) else { return false }
                }
            case 0x7B where depth < 0 || (isBare && depth == 0):
                let body = marks[next].offset, inner = depths[next]
                if bodies.contains(where: { $0.start == body }) { return false }
                guard let end = depths[next...].firstIndex(where: { $0 < inner }) else { return false }
                // Go's and C's are known in its `else` too.
                let after = marks[end].offset + 1, rest = text.substring(with: NSRange(location: after, length: min(20, text.length - after)))
                // Go's `range []struct{ … }{ … } {`: a value's braces, before the body's.
                if patterns == .go, rest.range(of: #"^[ \t]*[{(),.;]"#, options: .regularExpression) != nil { next = end + 1; continue }
                guard patterns == .go || patterns == .c, rest.range(of: #"^\s*else\b"#, options: .regularExpression) != nil else { return true }
                next = end; depth = 0
            default: break
            }
            next += 1
        }
        return false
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
        func isOver(_ to: Int, trusting last: Int) -> Bool {
            var depth = 0, isOver = false
            Self.scan(text, NSRange(location: at, length: to - at), patterns, interpolates: interpolates) { offset, unit in
                guard offset < last else { return }
                switch unit {
                case 0x28, 0x5B, 0x7B: depth += 1
                case 0x29, 0x5D, 0x7D: depth -= 1; if depth < 0 { isOver = true }
                case 0x2C, 0x3B: if depth <= 0 { isOver = true }
                default: if depth <= 0, !isArgument, !goesOn(at: offset) { isOver = true }
                }
            }
            return isOver
        }
        // Most are short. What the first look ends in could be a string or an expression.
        if cursor - at > 600, isOver(at + 400, trusting: at + 200) { return false }
        return !isOver(cursor, trusting: cursor)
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

    /// A string being read: what ends it, and what begins code in it.
    private struct Literal {
        enum Code { case none, dollar, hash, brace, backslash }
        var quote: unichar, count = 1, hashes = 0
        /// `${…}`, `#{…}`, `{…}`, `\(…)`.
        var code = Code.none
        /// A backslash means nothing in it.
        var isRaw = false
        /// Else one that isn't closed ends with its line.
        var spansLines = false
    }
    /// Goes through a text's code: each bracket, comma, semicolon and line's end that isn't in
    /// a string, a comment or a regular expression. The code in a string, `${…}`, is code, in
    /// parentheses: that is how its braces are told to `visit`.
    /// `skipping`: each comment and each string, or its parts around such code.
    /// Returns where a string or a comment begins that the range ends in.
    @discardableResult static func scan(_ text: NSString, _ range: NSRange, _ patterns: SourcePatterns, interpolates: Bool = true, skipping: (_ range: Range<Int>, _ isComment: Bool) -> Void = { _, _ in }, _ visit: (_ offset: Int, _ unit: unichar) -> Void) -> Int? {
        var units = [unichar](repeating: 0, count: range.length)
        text.getCharacters(&units, range: range)
        let end = units.count
        func at(_ index: Int) -> unichar { index >= 0 && index < end ? units[index] : 0 }
        let hash = [.python, .ruby, .shell, .php, .graphQL].contains(patterns), slashes = ![.python, .ruby, .shell, .lua, .graphQL].contains(patterns)
        let quoted = [.script, .python, .ruby, .php, .dart, .shell, .lua].contains(patterns), literals = [.script, .swift, .ruby].contains(patterns)
        var index = 0
        // Texts that begin on the next line, up to one with only their word.
        let heredocs = [.ruby, .shell, .php].contains(patterns)
        var waiting: [[unichar]] = []
        // The strings whose code is being read, and how many of its brackets are open.
        var literal: [(Literal, depth: Int)] = [], unended: Int?
        // What may still be read in vain for the end of something that has none.
        var patience = 2_000_000
        func skipped(from start: Int, isComment: Bool) { skipping(range.location + start..<range.location + max(start, min(end, index)), isComment) }
        /// To the end of the line.
        func skipLine() { while index < end, units[index] != 0x0A { index += 1 } }
        /// To the end of the line that begins with a word; false when there is none.
        @discardableResult func skip(to word: [unichar]) -> Bool {
            while index < end {
                while index < end, [0x20, 0x09].contains(units[index]) { index += 1 }
                let isLast = index + word.count <= end && units[index..<(index + word.count)].elementsEqual(word) && !isLetter(at(index + word.count))
                skipLine()
                if isLast { return true }
                index += 1
            }
            return false
        }
        /// The string `start` begins, or goes on with after code in it: to its end, or to the
        /// next code.
        func read(_ string: Literal, from start: Int) {
            func isMarked(_ from: Int) -> Bool { (0..<string.hashes).allSatisfy { at(from + $0) == 0x23 } }
            func opens(_ bracket: Int) {
                index = bracket + 1; skipped(from: start, isComment: false)
                visit(range.location + bracket, 0x28)
                literal.append((string, 0))
            }
            while index < end {
                let unit = units[index]
                if unit == string.quote, string.count == 1 || (at(index + 1) == unit && at(index + 2) == unit), isMarked(index + string.count) {
                    // C#'s `""` in `@"…"`.
                    if string.isRaw, patterns == .cSharp, string.count == 1, at(index + 1) == unit { index += 2; continue }
                    index += string.count + string.hashes; skipped(from: start, isComment: false)
                    return
                }
                switch (unit, string.code) {
                case (0x5C, .backslash) where isMarked(index + 1) && at(index + 1 + string.hashes) == 0x28: opens(index + 1 + string.hashes); return
                case (0x5C, _) where !string.isRaw: index += string.hashes == 0 ? 2 : isMarked(index + 1) ? 2 + string.hashes : 1
                case (0x24, .dollar) where at(index + 1) == 0x7B, (0x23, .hash) where at(index + 1) == 0x7B: opens(index + 1); return
                case (0x7B, .brace): if at(index + 1) == 0x7B { index += 2 } else { opens(index); return }
                case (0x0A, _) where !string.spansLines: skipped(from: start, isComment: false); return
                default: index += 1
                }
            }
            skipped(from: start, isComment: false); unended = range.location + start
        }
        /// After Lua's `[[…]]` or `[=[…]=]` at a place; nil when there is none, or no end.
        func longEnd(_ from: Int) -> Int? {
            var next = from + 1
            guard at(from) == 0x5B else { return nil }
            while at(next) == 0x3D { next += 1 }
            guard at(next) == 0x5B else { return nil }
            let close = [0x5D] + [unichar](repeating: 0x3D, count: next - from - 1) + [0x5D], first = next
            while next + close.count <= end, next - first < patience {
                if units[next] == 0x5D, units[next..<(next + close.count)].elementsEqual(close) { return next + close.count }
                next += 1
            }
            patience -= next - first
            return nil
        }
        /// `</b>'s`.
        func isAfterTag(_ index: Int) -> Bool {
            guard at(index - 1) == 0x3E else { return false }
            var before = index - 2
            while before >= 0, index - before < 60, isLetter(units[before]) || units[before] == 0x2E { before -= 1 }
            return at(before) == 0x2F && at(before - 1) == 0x3C
        }
        /// The one a quote begins, by what is before it.
        func began(by quote: unichar) -> Literal {
            var string = Literal(quote: quote), before = index - 1
            while before >= 0, index - before < 4, isLetter(units[before]) || [0x24, 0x40].contains(units[before]) { before -= 1 }
            let prefix = String(decoding: units[(before + 1)..<index], as: UTF16.self).lowercased()
            if [.swift, .python, .jvm, .cSharp, .dart].contains(patterns), at(index + 1) == quote, at(index + 2) == quote { string.count = 3; string.spansLines = true }
            switch patterns {
            case .script: if quote == 0x60 { string.code = .dollar; string.spansLines = true }
            case .go: if quote == 0x60 { string.isRaw = true; string.spansLines = true }
            case .swift: string.code = .backslash
            case .python: if ["f", "rf", "fr", "t", "rt", "tr"].contains(prefix) { string.code = .brace }
            case .ruby: if quote == 0x22 { string.code = .hash }
            case .dart: if prefix == "r" { string.isRaw = true } else { string.code = .dollar }
            case .jvm: if quote == 0x22, interpolates { string.code = .dollar }
            case .cSharp:
                if prefix.contains("$") { string.code = .brace }
                if prefix.contains("@") { string.isRaw = true; string.spansLines = true }
            case .php: string.spansLines = true
            case .shell: string.spansLines = true; string.isRaw = quote == 0x27
            default: break
            }
            return string
        }
        /// Whether a string of Rust's that goes over lines is closed: by a line with an odd
        /// quote. One that isn't is followed by a line whose strings are whole.
        func isClosed(_ from: Int) -> Bool {
            var next = from, isOver = false
            while next < end, units[next] != 0x22 { if units[next] == 0x0A { isOver = true }; next += units[next] == 0x5C ? 2 : 1 }
            guard next < end, isOver else { return next < end }
            var quotes = 0
            while next < end, units[next] != 0x0A {
                // Not the character `'"'`.
                if units[next] == 0x22, !(at(next - 1) == 0x27 && at(next + 1) == 0x27) { quotes += 1 }
                next += units[next] == 0x5C ? 2 : 1
            }
            return quotes % 2 == 1
        }
        /// `#"…"#`, `r#"…"#`: how many marks from a place on, when a string follows them.
        func marks(_ from: Int) -> Int? {
            var next = from
            while at(next) == 0x23 { next += 1 }
            return at(next) == 0x22 ? next - from : nil
        }
        while index < end {
            let unit = units[index], start = index
            switch unit {
            case 0x0A where !waiting.isEmpty:
                index += 1
                for word in waiting { if !skip(to: word) { unended = range.location + start }; if index < end { index += 1 } }
                waiting = []; index -= 1
                skipped(from: start + 1, isComment: false)
                visit(range.location + index, unit); index += 1
            case 0x0A:
                // Code in a string of one line that wasn't closed.
                if let first = literal.firstIndex(where: { !$0.0.spansLines }) {
                    for _ in first..<literal.count { visit(range.location + index, 0x29) }
                    literal.removeSubrange(first...)
                }
                visit(range.location + index, unit); index += 1
            case 0x28, 0x29, 0x7B, 0x7D:
                if let (string, depth) = literal.last {
                    let isParenthesis = string.code == .backslash
                    if unit == (isParenthesis ? 0x28 : 0x7B) { literal[literal.count - 1].depth += 1 }
                    if unit == (isParenthesis ? 0x29 : 0x7D) {
                        if depth == 0 {
                            visit(range.location + index, 0x29)
                            literal.removeLast(); index += 1; read(string, from: start)
                            continue
                        }
                        literal[literal.count - 1].depth -= 1
                    }
                }
                visit(range.location + index, unit); index += 1
            case 0x5B where patterns == .lua && longEnd(index) != nil: index = longEnd(index)!; skipped(from: start, isComment: false)
            case 0x5B, 0x5D, 0x2C, 0x3B: visit(range.location + index, unit); index += 1
            // In a tag's text: `https://…`.
            case 0x2F where patterns == .script && at(index + 1) == 0x2F && at(index - 1) == 0x3A && isLetter(at(index - 2)) && ![0x20, 0x0A].contains(at(index + 2)): index += 2
            case 0x2F where slashes && at(index + 1) == 0x2F: skipLine(); skipped(from: start, isComment: true)
            case 0x2F where slashes && at(index + 1) == 0x2A:
                index += 2
                var lines = 0
                // In a tag's text: `src/**`.
                let before = at(start - 1)
                while index < end, !(units[index] == 0x2A && at(index + 1) == 0x2F) {
                    if units[index] == 0x0A { lines += 1; if patterns == .script, isLetter(before) || before == 0x2A { break } }
                    index += 1
                }
                if patterns == .script, lines > 0 || index >= end, isLetter(before) || before == 0x2A || (before == 0x3E && at(start - 2) != 0x3D) { index = start + 2; continue }
                if index >= end { unended = range.location + start }
                index += 2; skipped(from: start, isComment: true)
            case 0x2F where literals:
                index = expressionEnd(units, index) ?? index + 1
                if index > start + 1 { skipped(from: start, isComment: false) }
            // `#` begins a word: `${#name}` and `$#` are no comments.
            case 0x23 where hash && (index == 0 || [0x20, 0x09, 0x0A].contains(units[index - 1])): skipLine(); skipped(from: start, isComment: true)
            case 0x23 where patterns == .swift:
                guard let hashes = marks(index) else { while at(index) == 0x23 { index += 1 }; continue }
                index += hashes
                var string = began(by: 0x22); string.hashes = hashes
                index += string.count; read(string, from: start)
            // Rust's `r"…"`, `br#"…"#`.
            case 0x72 where patterns == .rust && (!isLetter(at(index - 1)) || ([0x62, 0x63].contains(at(index - 1)) && !isLetter(at(index - 2)))):
                guard let hashes = marks(index + 1) else { index += 1; continue }
                index += hashes + 2; read(Literal(quote: 0x22, hashes: hashes, isRaw: true, spansLines: true), from: start)
            // C++'s `R"(…)"`.
            case 0x22 where patterns == .c && at(index - 1) == 0x52:
                var next = index + 1
                while next < end, next - index < 18, units[next] != 0x28, units[next] != 0x0A { next += 1 }
                guard at(next) == 0x28 else { index += 1; read(began(by: unit), from: start); continue }
                let close = [0x29] + units[(index + 1)..<next] + [0x22]
                index = next + 1
                while index < end, !(units[index] == 0x29 && index + close.count <= end && units[index..<(index + close.count)].elementsEqual(close)) { index += 1 }
                index += close.count; skipped(from: start, isComment: false)
            case 0x3C where heredocs && at(index + 1) == 0x3C:
                if let word = heredoc(units, index) { waiting.append(word.end); index = word.after } else { index += 2 }
            case 0x3D where patterns == .ruby && (index == 0 || units[index - 1] == 0x0A) && at(index + 1) == 0x62 && at(index + 2) == 0x65:
                if !skip(to: Array("=end".utf16)) { unended = range.location + start }
                skipped(from: start, isComment: true)
            case 0x2D where patterns == .lua && at(index + 1) == 0x2D:
                if let after = longEnd(index + 2) { index = after } else { skipLine() }
                skipped(from: start, isComment: true)
            // Ruby's `$'`, and `%(…)`, `%w[…]`.
            case _ where patterns == .ruby && at(index - 1) == 0x24 && [0x22, 0x27, 0x60].contains(unit): index += 1
            case 0x25 where patterns == .ruby && !isLetter(at(index - 1)):
                let open = isLetter(at(index + 1)) ? index + 2 : index + 1, close: unichar? = [0x28: 0x29, 0x5B: 0x5D, 0x7B: 0x7D][at(open)]
                var next = open + 1, depth = 1
                while let close, next < end, depth > 0, next - open < patience { depth += units[next] == at(open) ? 1 : units[next] == close ? -1 : 0; next += 1 }
                guard close != nil, depth == 0 else { if close != nil { patience -= next - open }; index += 1; continue }
                index = next; skipped(from: start, isComment: false)
            case 0x22, 0x27, 0x60:
                if unit == 0x27, !quoted {
                    // A character; not Rust's lifetime or C++'s digits.
                    if at(index + 1) == 0x5C { index += 2; while index < end, units[index] != 0x27, units[index] != 0x0A { index += 1 }; index += 1 }
                    else { index += at(index + 2) == 0x27 ? 3 : 1 }
                    if index > start + 1 { skipped(from: start, isComment: false) }
                    continue
                }
                if unit == 0x60, patterns != .script, patterns != .go { index += 1; continue }
                // An apostrophe in a tag's text: `It isn't`.
                if unit == 0x27, patterns == .script, index > 0, isLetter(units[index - 1]) || units[index - 1] == 0x7D || isAfterTag(index) { index += 1; continue }
                var string = began(by: unit)
                if patterns == .rust { string.spansLines = isClosed(index + 1) }
                index += string.count; read(string, from: start)
            default: index += 1
            }
        }
        return unended
    }
    fileprivate static func isLetter(_ unit: unichar) -> Bool { (0x61...0x7A).contains(unit) || (0x41...0x5A).contains(unit) || (0x30...0x39).contains(unit) || unit == 0x5F }
    /// `<<~END`, `<<"END"`, `<<<END`: the word that ends the text; nil for a shift.
    private static func heredoc(_ units: [unichar], _ start: Int) -> (end: [unichar], after: Int)? {
        func at(_ index: Int) -> unichar { index < units.count ? units[index] : 0 }
        var index = start + 2, isMarked = false
        if at(index) == 0x3C { index += 1; isMarked = true }
        if at(index) == 0x2D || at(index) == 0x7E { index += 1; isMarked = true }
        let quote = at(index)
        if [0x22, 0x27, 0x60].contains(quote) { index += 1; isMarked = true }
        let from = index
        while isLetter(at(index)) { index += 1 }
        guard index > from, index - from < 60, isMarked || (0x41...0x5A).contains(units[from]) else { return nil }
        let word = Array(units[from..<index])
        if [0x22, 0x27, 0x60].contains(quote) { guard at(index) == quote else { return nil }; index += 1 }
        return (word, index)
    }
    /// After `/…/` at a place, when a regular expression can stand there and ends on its line;
    /// nil for a division, or a tag's.
    private static func expressionEnd(_ units: [unichar], _ start: Int) -> Int? {
        var before = start - 1
        while before >= 0, units[before] == 0x20 || units[before] == 0x09 { before -= 1 }
        if before >= 0, units[before] != 0x0A, !Set("(,=:[!&|?;+{~".utf16).contains(units[before]) {
            var low = before
            while low >= 0, before - low < 10, (0x61...0x7A).contains(units[low]) { low -= 1 }
            guard ["return", "typeof", "case", "in", "of", "await", "yield", "else", "if", "unless", "when", "and", "or", "not", "elsif"].contains(String(decoding: units[(low + 1)..<(before + 1)], as: UTF16.self)) else { return nil }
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
    /// How many brackets are open after each of them.
    private var depths: [(offset: Int, depth: Int)] = []
    /// Python's words that begin a line only outside brackets.
    private static let statements: Set<String> = ["def", "class", "return", "raise", "import", "while", "with", "try", "assert", "del", "pass", "break", "continue", "elif", "except", "finally", "global", "nonlocal"]

    /// Up to `end`, the end of the cursor's line.
    init(_ text: NSString, _ end: Int, _ patterns: SourcePatterns) {
        self.text = text; self.patterns = patterns
        // Where the line begins that a scan is in, and the one of the outermost bracket.
        var row = 0, opening = 0
        // Not those in a string, nor in brackets (Lua writes functions in them): they belong
        // to the one above, as in Ruby a line after a comma does.
        var starts = [0], comment = 0..<0, depths: [(offset: Int, depth: Int)] = []
        var depth = 0 { didSet { if depth != oldValue { depths.append((at, depth)) } } }
        var at = 0
        func goesOn(_ lineEnd: Int) -> Bool {
            var low = (comment.upperBound == lineEnd ? comment.lowerBound : lineEnd) - 1
            while low >= 0, [0x20, 0x09, 0x0D].contains(text.character(at: low)) { low -= 1 }
            return low >= 0 && [0x2C, 0x5C].contains(text.character(at: low))
        }
        func beginsOver(_ start: Int) -> Bool {
            var at = start
            while at < end, [0x20, 0x09].contains(text.character(at: at)) { at += 1 }
            if patterns == .python { return isStatement(at, indent: at - start) }
            return ["def ", "class ", "module ", "end\n"].contains { at + $0.count <= end && text.compare($0, options: .literal, range: NSRange(location: at, length: $0.count)) == .orderedSame }
        }
        // What can't stand in brackets, or an assignment no further in than the line with the
        // bracket: `base = None`, not `user=user`.
        func isStatement(_ start: Int, indent: Int) -> Bool {
            var after = start
            while after < end, after - start < 40, SourceBrackets.isLetter(text.character(at: after)) { after += 1 }
            guard after > start else { return false }
            if after - start < 9, Self.statements.contains(text.substring(with: NSRange(location: start, length: after - start))) { return after == end || text.character(at: after) != 0x3D }
            var from = opening
            while from < start, [0x20, 0x09].contains(text.character(at: from)) { from += 1 }
            guard indent <= from - opening else { return false }
            let line = text.substring(with: NSRange(location: start, length: min(200, text.lineRange(for: NSRange(location: start, length: 0)).upperBound - start, end - start)))
            return line.range(of: #"^[\w.]+(?:\[[^\]\n]*\])?(?:, ?\*?[\w.]+(?:\[[^\]\n]*\])?)*(?::[^=\n]*)? [-+*/|&]?= [^\n]*[^,\s]\s*$|^(?:if|for|async|else)\b.*:\s*$"#, options: .regularExpression) != nil
        }
        SourceBrackets.scan(text, NSRange(location: 0, length: end), patterns, skipping: { if $1 { comment = $0 } }) { offset, unit in
            at = offset
            switch unit {
            case 0x7B where patterns == .ruby, 0x7D where patterns == .ruby: break
            case 0x28, 0x5B, 0x7B: if depth == 0 { opening = row }; depth += 1
            case 0x29, 0x5D, 0x7D: depth = max(0, depth - 1)
            case 0x0A:
                row = offset + 1
                // None of these is in brackets: one before it was left open by mistake.
                if depth > 0, beginsOver(offset + 1) { depth = 0 }
                if patterns == .lua || (depth == 0 && !(patterns == .ruby && goesOn(offset))) { starts.append(offset + 1) }
            default: break
            }
        }
        self.depths = depths
        var open: [(indent: Int, index: Int)] = []
        for start in starts {
            var at = start, indent = 0
            while at < end, [0x20, 0x09].contains(text.character(at: at)) { indent += text.character(at: at) == 0x09 ? 8 : 1; at += 1 }
            guard at < end, ![0x0A, 0x0D, 0x23].contains(text.character(at: at)), patterns != .ruby || at > start || text.character(at: at) != 0x3D else { continue }
            // `.each do |item|` goes on with the line above.
            if patterns == .ruby, text.character(at: at) == 0x2E { continue }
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
    /// Whether a place is in brackets of any kind.
    func isInBrackets(_ offset: Int) -> Bool {
        var low = 0, high = depths.count
        while low < high { let middle = (low + high) / 2; if depths[middle].offset < offset { low = middle + 1 } else { high = middle } }
        return low > 0 && depths[low - 1].depth > 0
    }
    /// The one a place is in, or that it goes on.
    func line(at offset: Int) -> Int? {
        var low = 0, high = lines.count
        while low < high { let middle = (low + high) / 2; if lines[middle].start <= offset { low = middle + 1 } else { high = middle } }
        return low > 0 ? low - 1 : nil
    }
    mutating func scope(_ line: Int) -> Scope {
        if let known = scopes[line] { return known }
        // With the lines that go on with it.
        let start = lines[line].start, end = line + 1 < lines.count ? lines[line + 1].start : NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0)))
        let whole = text.substring(with: NSRange(location: start, length: min(2_000, end - start)))
        func has(_ expression: String) -> Bool { whole.range(of: expression, options: .regularExpression) != nil }
        let scope: Scope = switch patterns {
        case .python: has(#"^\s*(?:async\s+)?def\b"#) ? .function : has(#"^\s*class\b"#) ? .type : .none
        case .ruby: has(#"^\s*(?:(?:private|public|protected|module_function)\s+)?def\b"#) ? .function : has(#"^\s*(?:class|module)\b"#) ? .type : has(#"(?m)\bdo\b[ \t]*(?:\|[^|\n]*\|)?[ \t]*$"#) ? .block : .none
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
