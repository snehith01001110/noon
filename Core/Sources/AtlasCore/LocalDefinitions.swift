import Foundation

// KB4: where a text defines a name for the code around the cursor: a function's own variables
// and parameters, which no grammar or index says.

extension EditorText {
    /// From the cursor outwards, one body at a time: the last definition before the cursor in
    /// it, then its function's parameters. Never one in a body that is over.
    /// `outline`: tells the functions around the cursor (one can have no body in braces), and
    /// what types and the file define; that isn't looked for here.
    public func localDefinition(of name: SourceName, language: FileLanguage, outline: FileSymbols) -> NSRange? {
        localDefinition(of: name, language: language, outline: outline, depth: 0)
    }
    /// `depth`: how many texts of several lines, one in another, it is looked for in.
    private func localDefinition(of name: SourceName, language: FileLanguage, outline: FileSymbols, depth: Int) -> NSRange? {
        guard name.access == .plain, let patterns = SourcePatterns(language) else { return nil }
        let brackets = SourceBrackets(text, NSRange(location: 0, length: name.range.location), patterns, interpolates: language != .java)
        let lookup = LocalLookup(text: self, name: name, patterns: patterns, brackets: brackets, isKotlin: language == .kotlin)
        // Code in a text of several lines has its own names first; `#{…}` in it has the file's.
        if depth < 4, let start = brackets.openString, let found = definition(of: name, language: language, inStringFrom: start, depth: depth + 1) { return found }
        // The file's own, unless only the text has it: taken apart, a loop's, one in an `if`.
        let isListed = outline.symbols.contains { $0.name == name.name && $0.container == nil }
        if [.python, .ruby, .lua].contains(patterns) { return lookup.byIndents(isListed: isListed) }
        return lookup.byBraces(functions: outline.functions(holding: line(at: name.range.location) + 1), outlined: outline.isSupported, isListed: isListed)
    }
    private func definition(of name: SourceName, language: FileLanguage, inStringFrom start: Int, depth: Int) -> NSRange? {
        let first = self.start(line(at: start) + 1), last = contentEnd(line(at: name.range.location)), row = self.start(line(at: name.range.location))
        guard first <= name.range.location, last - first < 200_000, name.range.location - row < 2_000 else { return nil }
        let before = text.substring(with: NSRange(location: row, length: name.range.location - row))
        guard before.range(of: #"[#$]\{[^}]*$"#, options: .regularExpression) == nil else { return nil }
        let inner = text.substring(with: NSRange(location: first, length: last - first)), editing = EditorText(inner as NSString, lines: LineStartIndex(inner))
        guard let own = editing.name(at: NSRange(location: name.range.location - first, length: 0), language: language) else { return nil }
        return editing.localDefinition(of: own, language: language, outline: FileSymbols(symbols: [], isSupported: false), depth: depth).map { NSRange(location: $0.location + first, length: $0.length) }
    }
    /// The same anywhere in the text: the nearest above the cursor, else the first below.
    public func anyDefinition(of name: SourceName, language: FileLanguage) -> NSRange? {
        guard let patterns = SourcePatterns(language) else { return nil }
        let whole = NSRange(location: 0, length: length), brackets = SourceBrackets(text, whole, patterns, interpolates: language != .java)
        let found = LocalLookup(text: self, name: name, patterns: patterns, brackets: brackets, isKotlin: language == .kotlin).definitions(patterns.definition(of: name.name), whole).map(\.name)
        return found.last { $0.location <= name.range.location } ?? found.first
    }
}

private struct LocalLookup {
    let text: EditorText
    let name: SourceName
    let patterns: SourcePatterns
    let brackets: SourceBrackets
    let isKotlin: Bool
    private var string: NSString { text.text }
    private var cursor: Int { name.range.location }
    /// Up to the end of the cursor's line: whether that defines something is told by all of it.
    private var end: Int { lineEnd(cursor) }
    /// Not all of a long line: a minified file is one.
    private func lineEnd(_ offset: Int) -> Int { min(offset + 2_000, text.contentEnd(text.line(at: offset))) }

    // MARK: Outwards

    func byBraces(functions: [ClosedRange<Int>], outlined: Bool, isListed: Bool) -> NSRange? {
        let starts = functions.map { text.start(max(0, $0.lowerBound - 1)) }.filter { $0 <= cursor }.sorted(by: >)
        var next = starts[...], to = end
        /// Functions that begin after a place: their bodies, if in braces, were looked in.
        func parameters(after start: Int) -> NSRange? {
            while let from = next.first, from > start {
                next.removeFirst()
                if let found = parameter(from: from) { return found }
            }
            return nil
        }
        for body in brackets.bodies {
            if let found = parameters(after: body.start) ?? nearest(from: body.start, to: to, defining: !(outlined && body.isType)) { return found }
            // A type's: only where they are its members' too.
            if !body.isType || patterns == .jvm || patterns == .cSharp, let found = parameter(in: body.header) { return found }
            to = lineEnd(body.start)
        }
        return parameters(after: -1) ?? nearest(from: 0, to: to, defining: !isListed)
    }
    func byIndents(isListed: Bool) -> NSRange? {
        var indents = SourceIndents(string, end, patterns)
        guard let line = indents.line(at: cursor) else { return nil }
        // Its own parameters, on a function's first line.
        if indents.scope(line) == .function, let found = parameter(ofFunctionAt: indents.start(line)) { return found }
        if patterns == .python, let found = loopInBrackets(from: indents.start(line)) { return found }
        var to = end
        let enclosing = indents.scopes(around: line)
        for scope in enclosing.map(Optional.some) + [nil] {
            let kind = scope.map { indents.scope($0) }, from = scope.map(indents.start) ?? 0
            // Python's methods don't see what their class defines, and the outline has the rest.
            let isDefining = patterns != .python || kind == .function || (kind == .type && scope == enclosing.first) || (scope == nil && !isListed)
            let own = isDefining ? variables(from: from, to: to).last { found in
                guard let at = indents.line(at: found.name.location) else { return false }
                // An argument's name isn't one, `call(user=user)`, nor a comprehension's after
                // it; `call(user := read())` is.
                if patterns == .python, indents.isInBrackets(found.name.location), !isWalrus(found.name), !isTarget(found.name, from: indents.start(at)) { return false }
                return indents.innermost(around: at) == scope
            } : nil
            let inPlace = closures(from: from, to: to).last { closure in
                if patterns != .ruby { return isIn(closure) }
                if string.character(at: closure.whole.location) == 0x7B { return brackets.reaches(from: closure.name.location) }
                return indents.line(at: closure.name.location).map { indents.isWithin(line, $0) } ?? false
            }
            if let found = [own?.name, inPlace?.name].compactMap({ $0 }).max(by: { $0.location < $1.location }) { return found }
            if kind == .function, let found = parameter(ofFunctionAt: from) { return found }
            to = lineEnd(from)
        }
        return nil
    }
    /// The last one before the cursor that means something there: a definition, or a parameter
    /// of a function written in place.
    private func nearest(from: Int, to: Int, defining: Bool) -> NSRange? {
        let own = defining ? variables(from: from, to: to).last { brackets.reaches(from: $0.end <= cursor ? $0.end : $0.name.location) && !brackets.isOver($0.name) } : nil
        // Without definitions, only what the cursor can be in the middle of.
        let inPlace = closures(from: defining ? from : max(from, cursor - 4_000), to: to).last { isIn($0) }
        let arrow = brackets.arrows.last { $0.group.lowerBound >= from && $0.group.lowerBound < to && brackets.isInBody(from: $0.body, cursor: cursor) && parameter(in: [$0.group]) != nil }
        return [own?.name, inPlace?.name, arrow.flatMap { parameter(in: [$0.group]) }].compactMap { $0 }.max { $0.location < $1.location }
    }

    /// `name := …`, not `name: Type`.
    private func isWalrus(_ range: NSRange) -> Bool {
        let rest = NSRange(location: NSMaxRange(range), length: min(20, text.length - NSMaxRange(range)))
        return string.range(of: #"^\s*:="#, options: .regularExpression, range: rest).location != NSNotFound
    }
    /// Whether a name in Python's parentheses is given a value with others: `(key, name) = …`,
    /// `for index, (key, name) in …`.
    private func isTarget(_ range: NSRange, from start: Int) -> Bool {
        guard range.location - start < 2_000 else { return false }
        let before = string.substring(with: NSRange(location: start, length: range.location - start))
        let after = string.substring(with: NSRange(location: NSMaxRange(range), length: min(400, text.length - NSMaxRange(range))))
        let names = #"(?:[\w.*]+(?:\[[^\]\n]*\])?\s*,\s*|[(\[]\s*|[)\]]\s*,\s*)*\*?$"#
        if before.range(of: #"(?:^|;|:)\s*(?:async\s+)?for\s+"# + names + #"|\bas\s+"# + names, options: .regularExpression) != nil { return true }
        return before.range(of: #"(?:^|;)\s*"# + names, options: .regularExpression) != nil && after.range(of: #"^[\w\s.,*()\[\]]*=(?!=)"#, options: .regularExpression) != nil
    }
    /// Python's `[item.name for item in items]`, around the cursor from the inside out: the
    /// loop is after what uses it.
    private func loopInBrackets(from start: Int) -> NSRange? {
        let to = min(text.length, cursor + 4_000)
        guard cursor - start < 20_000 else { return nil }
        // Those the cursor isn't in, and strings, have names of their own.
        var open: [Int] = [], around: [NSRange] = [], others: [Range<Int>] = []
        SourceBrackets.scan(string, NSRange(location: start, length: to - start), patterns, skipping: { range, _ in others.append(range) }) { offset, unit in
            switch unit {
            case 0x28, 0x5B, 0x7B: open.append(offset)
            case 0x29, 0x5D, 0x7D:
                guard let from = open.popLast() else { break }
                if from < cursor, offset >= cursor { around.append(NSRange(location: from, length: offset - from)) } else { others.append(from..<offset) }
            default: break
            }
        }
        let escaped = NSRegularExpression.escapedPattern(for: name.name)
        for brackets in around {
            var found: NSRange?
            matches(#"\bfor[ \t\n]+[(\[]?(?:[*(]*\w+\)?[ \t]*,[ \t]*)*[*(]*\b("# + escaped + #")\b[^\n]*?\bin\b"#, brackets) { match in if found == nil, !others.contains(where: { $0.contains(match.range.location) }) { found = match.range(at: 1) } }
            if let found { return found }
        }
        return nil
    }

    // MARK: Definitions

    /// `end`: from where on it means something, after what is taken apart.
    struct Definition { let name: NSRange, end: Int }
    /// What the name can mean from the cursor on, in order.
    private func variables(from: Int, to: Int) -> [Definition] {
        let range = NSRange(location: from, length: max(0, to - from))
        // Not a member's: `a.name = 1`; `def self.name` is one.
        let named = definitions(patterns.local(name.name), range).filter { [.ruby, .lua].contains(patterns) || $0.name.location == 0 || string.character(at: $0.name.location - 1) != 0x2E }
        return (named + takenApart(range)).filter { $0.name.location <= cursor && !isInItsValue($0) }.sorted { $0.name.location < $1.name.location }
    }
    /// Whether the cursor is in what a definition is given, `let path = path.trimmed`: it
    /// means the one before. Not in JavaScript or C, where it is the same.
    private func isInItsValue(_ definition: Definition) -> Bool {
        guard ![.script, .c, .cSharp, .dart].contains(patterns) else { return false }
        var at = max(definition.end, NSMaxRange(definition.name)), depth = 0, isValue = false, last: unichar = 0
        guard at < cursor, cursor - at < 4_000 else { return false }
        while at < cursor {
            // Not the brackets in a string or a comment.
            if let after = brackets.afterSkipped(at) { at = max(after, at + 1); last = 0x22; continue }
            let unit = string.character(at: at), next = string.character(at: at + 1)
            switch unit {
            case 0x28, 0x5B: depth += 1
            case 0x29, 0x5D: depth -= 1; if depth < 0, isValue { return false }
            case 0x3D where !isValue && next != 0x3D && next != 0x3E && ![0x3D, 0x21, 0x3C, 0x3E].contains(last): isValue = true; depth = 0
            case 0x69 where !isValue && next == 0x6E && last == 0x20 && string.character(at: at + 2) == 0x20: isValue = true; depth = 0
            case 0x7B, 0x3B: return false
            // The next condition: `if let a = b, a.isOpen`, `&& a.is_open()`.
            case 0x2C where isValue && depth == 0 && patterns == .swift: return false
            case 0x77 where isValue && depth == 0 && patterns == .swift && last == 0x20 && string.substring(with: NSRange(location: at, length: min(6, text.length - at))) == "where ": return false
            case 0x26 where isValue && depth == 0 && patterns == .rust && next == 0x26: return false
            case 0x3A where isValue && depth == 0 && patterns == .python: return false
            case 0x0A where depth <= 0 && last != 0x3D: return false
            default: break
            }
            if ![0x09, 0x0A, 0x0D].contains(unit), unit != 0x20 || last != 0x3D { last = unit }
            at += 1
        }
        return isValue
    }
    /// `const { name, key: name = 1 } = …`, over several lines too.
    private func takenApart(_ range: NSRange) -> [Definition] {
        guard let pattern = patterns.takesApart else { return [] }
        var found: [Definition] = []
        matches(pattern, range) { match in
            let start = NSMaxRange(match.range)
            guard start <= cursor, !brackets.isSkipped(match.range.location) else { return }
            // Each bracket: whether what follows in it is a default, up to the next comma.
            var open: [Bool] = [], at = start, names: [NSRange] = []
            repeat {
                if let after = brackets.afterSkipped(at) { at = max(after, at + 1); continue }
                switch string.character(at: at) {
                case 0x7B, 0x5B, 0x28: open.append(open.last ?? false)
                case 0x7D, 0x5D, 0x29: open.removeLast()
                case 0x2C: open[open.count - 1] = open.count > 1 && open[open.count - 2]
                case 0x3D: open[open.count - 1] = true
                default:
                    let here = NSRange(location: at, length: name.range.length)
                    if open.last == false, NSMaxRange(here) < text.length, string.compare(name.name, options: .literal, range: here) == .orderedSame, text.standsAlone(here) {
                        if [0x2C, 0x7D, 0x5D, 0x29, 0x3D].contains(around(here).after) { names.append(here) }
                        at += here.length - 1
                    }
                }
                at += 1
            } while !open.isEmpty && at < min(text.length, start + 4_000)
            if open.isEmpty { found += names.map { Definition(name: $0, end: at) } }
        }
        return found
    }
    /// On the lines that have the name, in the code. Stops when the task it runs in is cancelled.
    func definitions(_ pattern: String, _ range: NSRange) -> [Definition] {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return [] }
        var found: [Definition] = [], rest = range
        while case let here = string.range(of: name.name, options: .literal, range: rest), here.location != NSNotFound, !Task.isCancelled {
            guard text.standsAlone(here) else { rest = NSRange(location: NSMaxRange(here), length: NSMaxRange(range) - NSMaxRange(here)); continue }
            let line = text.line(at: here.location), low = max(range.location, text.start(line)), high = max(NSMaxRange(here), min(NSMaxRange(range), text.contentEnd(line)))
            found += definitions(expression, line: NSRange(location: low, length: high - low))
            rest = NSRange(location: high, length: NSMaxRange(range) - high)
        }
        return found
    }
    private func definitions(_ expression: NSRegularExpression, line: NSRange) -> [Definition] {
        var found: [Definition] = []
        func add(_ name: NSRange) { found.append(Definition(name: name, end: name.location)) }
        matches(expression, line) { match in
            guard let name = (1..<match.numberOfRanges).lazy.map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }), !brackets.isSkipped(name.location) else { return }
            let line = text.line(at: name.location), low = text.start(line), high = text.contentEnd(line)
            guard high - low < 4_000, high >= NSMaxRange(name) else { add(name); return }
            let before = string.substring(with: NSRange(location: low, length: name.location - low)), after = string.substring(with: NSRange(location: NSMaxRange(name), length: high - NSMaxRange(name)))
            if !patterns.isUse(before: before, after: after) { add(name) }
        }
        return found
    }
    private func matches(_ pattern: String, _ range: NSRange, _ body: (NSTextCheckingResult) -> Void) {
        if let expression = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) { matches(expression, range, body) }
    }
    private func matches(_ expression: NSRegularExpression, _ range: NSRange, _ body: (NSTextCheckingResult) -> Void) {
        expression.enumerateMatches(in: string as String, options: [.withTransparentBounds, .withoutAnchoringBounds, .reportProgress], range: range) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            if let match { body(match) }
        }
    }

    // MARK: Functions written in place

    private struct Closure { let name: NSRange, whole: NSRange }
    private func closures(from: Int, to: Int) -> [Closure] {
        guard let pattern = patterns.inline(name.name) else { return [] }
        var found: [Closure] = []
        matches(pattern, NSRange(location: from, length: max(0, to - from))) { match in
            guard match.range.location <= cursor, !brackets.isSkipped(match.range.location) else { return }
            var rest = match.range
            while case let name = string.range(of: name.name, options: .literal, range: rest), name.location != NSNotFound {
                if text.standsAlone(name), isParameterInPlace(name, in: match.range) { found.append(Closure(name: name, whole: match.range)); return }
                rest = NSRange(location: NSMaxRange(name), length: NSMaxRange(match.range) - NSMaxRange(name))
            }
        }
        return found
    }
    /// The cursor is in its parameters or in its body.
    private func isIn(_ closure: Closure) -> Bool {
        guard closure.name.location <= cursor else { return false }
        if cursor < NSMaxRange(closure.whole) { return true }
        // `{ item in …`: in the braces it begins with.
        if string.character(at: closure.whole.location) == 0x7B { return brackets.reaches(from: closure.name.location) }
        return brackets.isInBody(from: NSMaxRange(closure.whole), cursor: cursor)
    }
    private func isParameterInPlace(_ range: NSRange, in whole: NSRange) -> Bool {
        let (before, after, next) = around(range)
        if patterns == .script, let isTaken = isTakenApart(range, from: whole.location) { return isTaken }
        // A function's result: `(item): item is Name => …`, `(id): Name => …`.
        if patterns == .script {
            let line = max(range.location - 400, text.start(text.line(at: range.location))), start = string.substring(with: NSRange(location: line, length: range.location - line))
            if start.range(of: #"(?:\bis\s+|^(?:[^?]|\?[:.?])*\)\s*:[^(){};=]*)$"#, options: .regularExpression) != nil { return false }
            // `item =>`, or one in the parentheses.
            let isAlone = string.range(of: #"^\s*=>"#, options: .regularExpression, range: NSRange(location: NSMaxRange(range), length: min(80, text.length - NSMaxRange(range)))).location != NSNotFound
            return isAlone || ([0x28, 0x2C, 0x5B, 0x2E].contains(before) && [0x29, 0x2C, 0x5D, 0x3A, 0x3F, 0x3D].contains(after) && !isInAngles(range))
        }
        if [0x3A, 0x2E, 0x3C].contains(before) || (before == 0x3D && after != 0x3D) || [0x3E, 0x3C, 0x2E, 0x28].contains(after) { return false }  // : . < =
        if patterns == .swift { return [0x7B, 0x28, 0x2C, 0x5D].contains(before) && ([0x2C, 0x29, 0x3A, 0x2D].contains(after) || ["in", "async", "throws"].contains(next)) }
        // Kotlin's type of a function, `change: (Row) -> Row`.
        if isKotlin, string.character(at: whole.location) == 0x28, isType(NSRange(location: whole.location, length: 0)) { return false }
        // A `match`'s arm: a field's name, `{ path: name }`, a condition's.
        if patterns == .rust, string.character(at: NSMaxRange(whole) - 1) == 0x3E, after == 0x3A || ![0x28, 0x7B, 0x2C, 0x26, 0x5B, 0x40, 0x0A].contains(before) && !startsLine(range) { return ["ref", "mut"].contains(word(before: range.location)) && after != 0x3A }
        // A type, before the name.
        return next.isEmpty
    }

    // MARK: Parameters

    /// The name among a function's parameters: in the parentheses before its body (Go's
    /// receiver has a pair of its own).
    private func parameter(from: Int) -> NSRange? {
        let to = min(text.length, from + 4_000, NSMaxRange(name.range))
        var at = afterAttributes(from, to), depth = 0, square = 0
        let from = at
        while at < to {
            switch string.character(at: at) {
            case _ where brackets.isSkipped(at): break
            case 0x28: depth += 1
            case 0x29: depth -= 1
            // Its body without braces: `(a) =>`, `fun go(a: Int) =`, `def go(a):`.
            case 0x3D where depth <= 0 && (patterns == .jvm || patterns == .script && string.character(at: min(text.length - 1, at + 1)) == 0x3E): return nil
            // `def go[Item: Base](item: Item):`.
            case 0x5B: square += 1
            case 0x5D: square -= 1
            case 0x3A where depth <= 0 && square <= 0 && patterns == .python: return nil
            // `(function name() {`: its body, though in parentheses.
            case 0x7B where patterns == .script && depth > 0 && [0x29, 0x3E].contains(around(NSRange(location: at, length: 1)).before): return nil
            // Its body: { or, in Python and Ruby, the next line.
            case 0x7B, 0x0A: if depth <= 0, at > from { return nil }
            default: break
            }
            at += 1
            guard depth > 0, depth == 1 || !isFlat else { continue }
            if let found = parameter(at: at, to) { return found }
        }
        return nil
    }
    /// On a line that begins a function in Python, Ruby or Lua, where others can be written in
    /// it: the last one's first.
    private func parameter(ofFunctionAt line: Int) -> NSRange? {
        var starts: [Int] = []
        matches(#"\b(?:def|function)\b"#, NSRange(location: line, length: text.contentEnd(text.line(at: line)) - line)) { starts.append($0.range.location) }
        for start in starts.reversed() { if let found = parameter(from: start) { return found } }
        guard patterns == .ruby, let start = starts.first else { return nil }
        // `def go name, *others`.
        var found: NSRange?
        matches(#"\bdef[ \t]+(?:self\.)?[\w?!=]+[ \t]+(?:[^\n(]*,[ \t]*)?[*&]*("# + NSRegularExpression.escapedPattern(for: name.name) + #")\b"#, NSRange(location: start, length: text.contentEnd(text.line(at: line)) - start)) { found = $0.range(at: 1) }
        return found.flatMap { brackets.isSkipped($0.location) || $0.location > cursor ? nil : $0 }
    }
    private func parameter(in header: [ClosedRange<Int>]) -> NSRange? {
        for group in header where group.upperBound - group.lowerBound < 20_000 {
            var depth = 1
            for at in group.lowerBound + 1..<max(group.lowerBound + 1, group.upperBound) {
                switch string.character(at: at - 1) {
                case 0x28 where at - 1 > group.lowerBound: depth += 1
                case 0x29: depth -= 1
                default: break
                }
                if depth > 1, isFlat { continue }
                if let found = parameter(at: at, group.upperBound) { return found }
            }
        }
        return nil
    }
    /// What is in parentheses in a parameter's type or value is never a parameter.
    private var isFlat: Bool { ![.rust, .c].contains(patterns) }
    private func parameter(at: Int, _ to: Int) -> NSRange? {
        let found = NSRange(location: at, length: name.range.length)
        return NSMaxRange(found) <= to && string.compare(name.name, options: .literal, range: found) == .orderedSame && text.standsAlone(found) && !brackets.isSkipped(at) && isParameter(found) ? found : nil
    }
    /// Past the lines above a function that say something about it: `@MainActor`,
    /// `@available(…)`, `#[inline]`, comments.
    private func afterAttributes(_ from: Int, _ to: Int) -> Int {
        var at = from
        while at < to {
            while at < to, [0x20, 0x09, 0x0A, 0x0D].contains(string.character(at: at)) { at += 1 }
            guard at < to else { break }
            let next = at + 1 < text.length ? string.character(at: at + 1) : 0
            let isComment = string.character(at: at) == 0x2F && next == 0x2F
            guard isComment || string.character(at: at) == 0x40 || (string.character(at: at) == 0x23 && next == 0x5B) else { return at }
            // To the end of its line, or of the brackets it opens. A function on the same line?
            let line = text.line(at: at), content = string.substring(with: NSRange(location: at, length: text.contentEnd(line) - at))
            if !isComment, content.range(of: #"\b(?:func|init|subscript|fn|fun|def|function)\b"#, options: .regularExpression) != nil { return at }
            var depth = 0
            while at < to, depth > 0 || string.character(at: at) != 0x0A {
                if !isComment {
                    if [0x28, 0x5B].contains(string.character(at: at)) { depth += 1 }
                    if [0x29, 0x5D].contains(string.character(at: at)) { depth -= 1 }
                }
                at += 1
            }
        }
        return at
    }
    private func startsLine(_ range: NSRange) -> Bool {
        let line = text.start(text.line(at: range.location))
        return range.location - line < 400 && string.substring(with: NSRange(location: line, length: range.location - line)).allSatisfy(\.isWhitespace)
    }
    private func word(before offset: Int) -> String {
        let line = max(offset - 400, text.start(text.line(at: offset)))
        return string.substring(with: NSRange(location: line, length: offset - line)).split { !$0.isLetter }.last.map(String.init) ?? ""
    }
    /// What stands beside a name, blanks left out, and the word after it.
    private func around(_ range: NSRange) -> (before: unichar, after: unichar, next: String) {
        func blank(_ unit: unichar) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(unit) }
        var low = range.location - 1, high = NSMaxRange(range)
        while low >= 0 {
            if blank(string.character(at: low)) { low -= 1 } else if let comment = brackets.comment(at: low) { low = comment - 1 } else { break }
        }
        while high < text.length, blank(string.character(at: high)) { high += 1 }
        var word = high
        while word < text.length, word - high < 20, let unit = Unicode.Scalar(string.character(at: word)), unit == "_" || unit.properties.isAlphabetic { word += 1 }
        return (low >= 0 ? string.character(at: low) : 0, high < text.length ? string.character(at: high) : 0, string.substring(with: NSRange(location: high, length: word - high)))
    }
    /// A parameter's name, not its type or another's default.
    private func isParameter(_ range: NSRange) -> Bool {
        let (before, after, _) = around(range)
        if patterns == .script, let isTaken = isTakenApart(range, from: max(0, range.location - 4_000)) { return isTaken }
        let first = [0x28, 0x2C, 0x2A, 0x2E, 0x7B, 0x5B, 0x26].contains(before)  // ( , * ... { [ &
        let last = [0x29, 0x2C, 0x3D, 0x7D, 0x5D].contains(after)  // ) , = } ]
        switch patterns {
        // name: Type (Swift's may have a label before it).
        case .python:
            // A default of the same name: `key=key`.
            // `key: dict[str, int] = key` too.
            if NSMaxRange(range) < cursor, cursor - NSMaxRange(range) < 200, string.range(of: #"^(?:[^,()\[\n]|\[[^\]\n]*\])*=\s*$"#, options: .regularExpression, range: NSRange(location: NSMaxRange(range), length: cursor - NSMaxRange(range))).location != NSNotFound { return false }
            return (after == 0x3A || [0x29, 0x2C, 0x3D].contains(after)) && [0x28, 0x2C, 0x2A].contains(before)
        // Not a type's: `Pair<[Name]>`, `{ … } & Name`, `? Name : Other`.
        case .script: return first && before != 0x26 && (last || after == 0x3A || after == 0x3F) && !((before == 0x5B || after == 0x5D) && isInAngles(range)) || (after == 0x3A && before != 0x3F && !first)
        case .swift, .rust: return after == 0x3A || (first && last) || (after == 0x3F && first)
        case .go: return first
        // Type name.
        case .jvm, .c, .cSharp, .dart:
            if patterns == .jvm, isType(range) { return false }
            let starts = before == 0x28 || before == 0x2C
            return !starts && (last || after == 0x5B) || (patterns == .jvm && after == 0x3A)
        // `size: 1` in Ruby.
        case .ruby: return last || after == 0x3A
        default: return last
        }
    }
    /// Kotlin's, after what it is of: `row: Row`, `(Int) -> Row`.
    private func isType(_ range: NSRange) -> Bool {
        var low = range.location - 1
        while low >= 0, [0x20, 0x09, 0x0A, 0x0D].contains(string.character(at: low)) { low -= 1 }
        guard low > 0 else { return false }
        let last = string.character(at: low)
        return last == 0x3A || (last == 0x3E && string.character(at: low - 1) == 0x2D)
    }
    /// `<[` before it.
    private func isInAngles(_ range: NSRange) -> Bool {
        var at = range.location - 1
        while at > 0, ![0x5B, 0x28, 0x3B].contains(string.character(at: at)) { at -= 1 }
        return at > 0 && string.character(at: at) == 0x5B && string.character(at: at - 1) == 0x3C
    }
    /// In JavaScript, a name in the braces of a parameter taken apart: `{ user }` and
    /// `{ data: user }` name one, `data` and what is in `{ user }: { user: User }`'s second
    /// pair don't. Nil outside of braces.
    private func isTakenApart(_ range: NSRange, from: Int) -> Bool? {
        var at = range.location - 1, depth = 0, names = true, isInBraces = false
        loop: while at >= from {
            switch string.character(at: at) {
            case 0x29, 0x5D, 0x7D: depth += 1
            case 0x28: if depth == 0 { break loop }; depth -= 1
            case 0x5B: depth = max(0, depth - 1)
            case 0x7B where depth == 0:
                isInBraces = true
                // After a parameter's colon it is a type; after a property's, more of the same.
                names = ![0x3A, 0x26, 0x7C, 0x3C].contains(around(NSRange(location: at, length: 1)).before)
            case 0x7B: depth -= 1
            default: break
            }
            at -= 1
        }
        guard isInBraces else { return nil }
        let (before, after, _) = around(range)
        return names && after != 0x3A && [0x7B, 0x2C, 0x3A, 0x2E, 0x5B].contains(before) && [0x7D, 0x2C, 0x3D, 0x5D].contains(after)
    }
}
