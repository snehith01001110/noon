import Foundation

// KB4: where a text defines a name for the code around the cursor: a function's own variables
// and parameters, which no grammar or index says.

extension EditorText {
    /// From the cursor outwards, one body at a time: the last definition before the cursor in
    /// it, then its function's parameters. Never one in a body that is over.
    /// `functions`: the lines of those around the cursor, as the outline tells them (one can
    /// have no body in braces). `outlined`: the outline tells what types and the whole file
    /// define, so that isn't looked for here.
    public func localDefinition(of name: SourceName, language: FileLanguage, functions: [ClosedRange<Int>] = [], outlined: Bool) -> NSRange? {
        guard name.access == .plain, let patterns = SourcePatterns(language) else { return nil }
        let lookup = LocalLookup(text: self, name: name, patterns: patterns)
        return [.python, .ruby, .lua].contains(patterns) ? lookup.byIndents(outlined: outlined) : lookup.byBraces(functions: functions, outlined: outlined)
    }
    /// The same anywhere in the text: the nearest above the cursor, else the first below.
    public func anyDefinition(of name: SourceName, language: FileLanguage) -> NSRange? {
        guard let patterns = SourcePatterns(language) else { return nil }
        let found = LocalLookup(text: self, name: name, patterns: patterns).definitions(patterns.definition(of: name.name), NSRange(location: 0, length: length))
        return found.last { $0.location <= name.range.location } ?? found.first
    }
}

private struct LocalLookup {
    let text: EditorText
    let name: SourceName
    let patterns: SourcePatterns
    private var string: NSString { text.text }
    private var cursor: Int { name.range.location }
    /// Up to the end of the cursor's line: whether that defines something is told by all of it.
    private var end: Int { text.contentEnd(text.line(at: cursor)) }

    // MARK: Outwards

    func byBraces(functions: [ClosedRange<Int>], outlined: Bool) -> NSRange? {
        let brackets = SourceBrackets(string, NSRange(location: 0, length: cursor), patterns)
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
            if let found = parameters(after: body.start) ?? nearest(from: body.start, to: to, defining: !(outlined && body.isType), brackets) { return found }
            // A type's: only where they are its members' too.
            if !body.isType || patterns == .jvm || patterns == .cSharp, let found = parameter(in: body.header) { return found }
            to = text.contentEnd(text.line(at: body.start))
        }
        return parameters(after: -1) ?? nearest(from: 0, to: to, defining: !outlined, brackets)
    }
    func byIndents(outlined: Bool) -> NSRange? {
        var indents = SourceIndents(string, end, patterns)
        let brackets = SourceBrackets(string, NSRange(location: 0, length: cursor), patterns)
        guard let line = indents.line(at: cursor) else { return nil }
        // Its own parameters, on a function's first line.
        if indents.scope(line) == .function, let found = parameter(ofFunctionAt: indents.start(line)) { return found }
        var to = end
        let around = indents.scopes(around: line)
        for scope in around.map(Optional.some) + [nil] {
            let kind = scope.map { indents.scope($0) }, from = scope.map(indents.start) ?? 0
            // Python's methods don't see what their class defines, and the outline has the rest.
            let isDefining = patterns != .python || kind == .function || (kind == .type && scope == around.first) || (scope == nil && !outlined)
            let own = isDefining ? definitions(patterns.local(name.name), NSRange(location: from, length: max(0, to - from))).last { found in
                guard found.location <= cursor, patterns != .python || !brackets.isInParentheses(found.location), let at = indents.line(at: found.location) else { return false }
                return indents.innermost(around: at) == scope
            } : nil
            let inPlace = closures(from: from, to: to).last { closure in
                if patterns != .ruby { return isIn(closure, brackets) }
                if string.character(at: closure.whole.location) == 0x7B { return brackets.reaches(from: closure.name.location) }
                return indents.line(at: closure.name.location).map { indents.isWithin(line, $0) } ?? false
            }
            if let found = [own, inPlace?.name].compactMap({ $0 }).max(by: { $0.location < $1.location }) { return found }
            if kind == .function, let found = parameter(ofFunctionAt: from) { return found }
            to = text.contentEnd(text.line(at: from))
        }
        return nil
    }
    /// The last one before the cursor that means something there: a definition, or a parameter
    /// of a function written in place.
    private func nearest(from: Int, to: Int, defining: Bool, _ brackets: SourceBrackets) -> NSRange? {
        let own = defining ? definitions(patterns.local(name.name), NSRange(location: from, length: max(0, to - from))).last { $0.location <= cursor && brackets.reaches(from: $0.location) } : nil
        // Without definitions, only what the cursor can be in the middle of.
        let inPlace = closures(from: defining ? from : max(from, cursor - 4_000), to: to).last { isIn($0, brackets) }
        return [own, inPlace?.name].compactMap { $0 }.max { $0.location < $1.location }
    }

    // MARK: Definitions

    /// Stops when the task it runs in is cancelled.
    func definitions(_ pattern: String, _ range: NSRange) -> [NSRange] {
        var found: [NSRange] = []
        matches(pattern, range) { match in
            guard let name = (1..<match.numberOfRanges).lazy.map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { return }
            let line = text.line(at: name.location), low = text.start(line), high = text.contentEnd(line)
            guard high - low < 4_000, high >= NSMaxRange(name) else { found.append(name); return }
            let before = string.substring(with: NSRange(location: low, length: name.location - low)), after = string.substring(with: NSRange(location: NSMaxRange(name), length: high - NSMaxRange(name)))
            if !patterns.isUse(before: before, after: after) { found.append(name) }
        }
        return found
    }
    private func matches(_ pattern: String, _ range: NSRange, _ body: (NSTextCheckingResult) -> Void) {
        let expression = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
        expression?.enumerateMatches(in: string as String, options: [.withTransparentBounds, .withoutAnchoringBounds, .reportProgress], range: range) { match, _, stop in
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
            guard match.range.location <= cursor else { return }
            var rest = match.range
            while case let name = string.range(of: name.name, options: .literal, range: rest), name.location != NSNotFound {
                if text.standsAlone(name), isParameterInPlace(name, in: match.range) { found.append(Closure(name: name, whole: match.range)); return }
                rest = NSRange(location: NSMaxRange(name), length: NSMaxRange(match.range) - NSMaxRange(name))
            }
        }
        return found
    }
    /// The cursor is in its parameters or in its body.
    private func isIn(_ closure: Closure, _ brackets: SourceBrackets) -> Bool {
        guard closure.name.location <= cursor else { return false }
        if cursor < NSMaxRange(closure.whole) { return true }
        // `{ item in …`: in the braces it begins with.
        if string.character(at: closure.whole.location) == 0x7B { return brackets.reaches(from: closure.name.location) }
        return brackets.isInBody(from: NSMaxRange(closure.whole), cursor: cursor)
    }
    private func isParameterInPlace(_ range: NSRange, in whole: NSRange) -> Bool {
        let (before, after, next) = around(range)
        if patterns == .script, let isTaken = isTakenApart(range, from: whole.location) { return isTaken }
        if [0x3A, 0x2E, 0x3C].contains(before) || (before == 0x3D && after != 0x3D) || [0x3E, 0x3C, 0x2E, 0x28].contains(after) { return false }  // : . < =
        if patterns == .swift { return [0x7B, 0x28, 0x2C, 0x5D].contains(before) && ([0x2C, 0x29, 0x3A].contains(after) || ["in", "async", "throws"].contains(next)) }
        // A type, before the name.
        return next.isEmpty
    }

    // MARK: Parameters

    /// The name among a function's parameters: in the parentheses before its body (Go's
    /// receiver has a pair of its own).
    private func parameter(from: Int) -> NSRange? {
        let to = min(text.length, from + 4_000, NSMaxRange(name.range))
        var at = afterAttributes(from, to), depth = 0
        let from = at
        while at < to {
            switch string.character(at: at) {
            case 0x28: depth += 1
            case 0x29: depth -= 1
            // Its body: { or, in Python and Ruby, the next line.
            case 0x7B, 0x0A: if depth <= 0, at > from { return nil }
            default: break
            }
            at += 1
            guard depth > 0 else { continue }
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
        return nil
    }
    private func parameter(in header: [ClosedRange<Int>]) -> NSRange? {
        for group in header where group.upperBound - group.lowerBound < 20_000 {
            for at in group.lowerBound + 1..<max(group.lowerBound + 1, group.upperBound) {
                if let found = parameter(at: at, group.upperBound) { return found }
            }
        }
        return nil
    }
    private func parameter(at: Int, _ to: Int) -> NSRange? {
        let found = NSRange(location: at, length: name.range.length)
        return NSMaxRange(found) <= to && string.compare(name.name, options: .literal, range: found) == .orderedSame && text.standsAlone(found) && isParameter(found) ? found : nil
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
        return from
    }
    /// What stands beside a name, blanks left out, and the word after it.
    private func around(_ range: NSRange) -> (before: unichar, after: unichar, next: String) {
        func blank(_ unit: unichar) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(unit) }
        var low = range.location - 1, high = NSMaxRange(range)
        while low >= 0, blank(string.character(at: low)) { low -= 1 }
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
        case .swift, .script, .python, .rust: return after == 0x3A || (first && last) || (after == 0x3F && first)
        case .go: return first
        // Type name.
        case .jvm, .c, .cSharp, .dart:
            let starts = before == 0x28 || before == 0x2C
            return !starts && (last || after == 0x5B) || (patterns == .jvm && after == 0x3A)
        default: return last
        }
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
                names = around(NSRange(location: at, length: 1)).before != 0x3A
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
