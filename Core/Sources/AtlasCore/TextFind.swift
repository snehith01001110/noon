import Foundation

// KB2: finding in one open file: the text or regular expression typed, its three
// switches, and what a replacement writes. Pure; the find bar shows and runs it.

public struct TextFindOptions: Equatable, Sendable {
    public var caseSensitive = false
    public var wholeWord = false
    public var regex = false
    public init(caseSensitive: Bool = false, wholeWord: Bool = false, regex: Bool = false) {
        self.caseSensitive = caseSensitive; self.wholeWord = wholeWord; self.regex = regex
    }
}

/// What was found, in order, and why it stopped early.
public struct TextFindResult: Equatable, Sendable {
    public enum Stop: Sendable { case tooMany, tooSlow, tooComplex }
    public var matches: [NSRange]
    public var stopped: Stop?
    public init(matches: [NSRange] = [], stopped: Stop? = nil) { self.matches = matches; self.stopped = stopped }

    /// The first match from `offset` on, or the first of all.
    public func next(from offset: Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        let index = firstIndex(from: offset)
        return index < matches.count ? index : 0
    }
    /// The last match ending by `offset`, or the last of all.
    public func previous(before offset: Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        var index = firstIndex(from: offset) - 1
        while index >= 0, NSMaxRange(matches[index]) > offset { index -= 1 }
        return index >= 0 ? index : matches.count - 1
    }
    /// The match that is exactly this range.
    public func index(of range: NSRange) -> Int? {
        let index = firstIndex(from: range.location)
        return index < matches.count && matches[index] == range ? index : nil
    }
    /// The matches that touch a range.
    public func indices(in range: NSRange) -> Range<Int> {
        var low = firstIndex(from: range.location)
        if low > 0, NSMaxRange(matches[low - 1]) > range.location { low -= 1 }
        return low..<max(low, firstIndex(from: NSMaxRange(range)))
    }
    private func firstIndex(from offset: Int) -> Int {
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].location < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// After an edit, until the text is searched again: matches it touched go, those
    /// behind it move. `edited` is where the new text is, `delta` how much longer it is.
    public mutating func follow(edited: NSRange, delta: Int) {
        let oldEnd = NSMaxRange(edited) - delta
        matches = matches.compactMap { match in
            if NSMaxRange(match) <= edited.location { return match }
            guard match.location >= oldEnd else { return nil }
            return NSRange(location: match.location + delta, length: match.length)
        }
    }
}

public struct TextFindPattern: @unchecked Sendable {
    public enum Failure: Error { case invalid }
    /// Matches kept at most, as VS Code.
    public static let limit = 20_000
    /// A regular expression can take forever: it gets this long.
    public static let patience: Duration = .milliseconds(500)

    private let expression: NSRegularExpression
    private let isRegex: Bool

    /// Nil for an empty search; throws for a regular expression that isn't one.
    public init?(_ text: String, _ options: TextFindOptions) throws {
        guard !text.isEmpty else { return nil }
        var pattern = options.regex ? text : NSRegularExpression.escapedPattern(for: text)
        if options.wholeWord {
            // An end of a word on each side, or a sign that is no part of one.
            pattern = #"(?:(?<!\w)|(?!\w))(?:"# + pattern + #")(?:(?!\w)|(?<!\w))"#
        }
        var flags: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.caseSensitive { flags.insert(.caseInsensitive) }
        do { expression = try NSRegularExpression(pattern: pattern, options: flags) } catch { throw Failure.invalid }
        isRegex = options.regex
    }

    public func find(in text: NSString, limit: Int = TextFindPattern.limit, patience: Duration = TextFindPattern.patience) -> TextFindResult {
        var result = TextFindResult()
        each(in: text, limit: limit, patience: patience, stopped: &result.stopped) { result.matches.append($0.range) }
        return result
    }

    private func each(in text: NSString, limit: Int, patience: Duration, stopped: inout TextFindResult.Stop?,
                      _ body: (NSTextCheckingResult) -> Void) {
        let deadline = ContinuousClock.now + patience
        var count = 0, why: TextFindResult.Stop?
        expression.enumerateMatches(in: text as String, options: [.reportProgress, .reportCompletion], range: NSRange(location: 0, length: text.length)) { match, flags, stop in
            // The engine gave up (its stack is limited): what comes after wasn't searched. It
            // says so only at the end.
            if flags.contains(.internalError) { why = .tooComplex }
            if flags.contains(.completed) { return }
            if let match {
                if count == limit { why = .tooMany; stop.pointee = true; return }
                count += 1
                body(match)
            }
            if match == nil || count % 256 == 0, ContinuousClock.now > deadline { why = .tooSlow; stop.pointee = true }
        }
        stopped = why
    }

    /// Every match replaced, as one edit; the selections go along. Nil without a match.
    public func replaceAll(in text: NSString, with template: String, selections: [NSRange]) -> (edit: EditorEdit, count: Int)? {
        var changes: [TextChange] = [], stopped: TextFindResult.Stop?
        // All of them, however many: a file half replaced helps no one.
        each(in: text, limit: .max, patience: .seconds(10), stopped: &stopped) { match in
            changes.append(TextChange(match.range, replacement(for: match, in: text, template)))
        }
        guard stopped == nil, !changes.isEmpty else { return nil }
        let editor = EditorText(text, lines: LineStartIndex())
        return editor.edit(changes, selections).map { ($0, changes.count) }
    }
    /// One match (as `find` gave it) replaced; the cursor goes behind the new text.
    public func replace(_ range: NSRange, in text: NSString, with template: String) -> EditorEdit? {
        // Matched again where it is, seeing the text around it.
        let options: NSRegularExpression.MatchingOptions = [.anchored, .withTransparentBounds, .withoutAnchoringBounds]
        let rest = NSRange(location: range.location, length: text.length - range.location)
        var found = expression.firstMatch(in: text as String, options: options, range: rest)
        if found == nil, rest.length == 0, range.location > 0 {
            // Nothing is left to match in at the very end: from the character before.
            let last = NSRange(location: range.location - 1, length: 1)
            found = expression.matches(in: text as String, options: [.withTransparentBounds, .withoutAnchoringBounds], range: last).last
        }
        guard let match = found, match.range == range else { return nil }
        let new = replacement(for: match, in: text, template)
        return EditorEdit(changes: [TextChange(range, new)], selections: [NSRange(location: range.location + (new as NSString).length, length: 0)])
    }

    /// The text put in for a match. With a regular expression `$1` is a group, `$&` or `$0`
    /// the match, `$$` a dollar sign, and `\n`, `\t` and `\\` are what they say.
    private func replacement(for match: NSTextCheckingResult, in text: NSString, _ template: String) -> String {
        guard isRegex, template.contains(where: { $0 == "$" || $0 == "\\" }) else { return template }
        func group(_ number: Int) -> String {
            let range = match.range(at: number)
            return range.location == NSNotFound ? "" : text.substring(with: range)
        }
        var result = ""
        let characters = Array(template)
        var index = 0
        while index < characters.count {
            let character = characters[index], next = index + 1 < characters.count ? characters[index + 1] : nil
            switch (character, next) {
            case ("\\", "n"): result += "\n"; index += 2
            case ("\\", "t"): result += "\t"; index += 2
            case ("\\", "\\"): result += "\\"; index += 2
            case ("$", "$"): result += "$"; index += 2
            case ("$", "&"): result += group(0); index += 2
            case ("$", let digit?) where digit.isASCII && digit.isNumber:
                // Two digits when there are so many groups, as "$1" and a 0 otherwise.
                var number = digit.wholeNumberValue!, length = 2
                if index + 2 < characters.count, let second = characters[index + 2].wholeNumberValue, characters[index + 2].isASCII,
                   number * 10 + second < match.numberOfRanges { number = number * 10 + second; length = 3 }
                if number < match.numberOfRanges { result += group(number) } else { result += String(characters[index..<index + length]) }
                index += length
            default: result.append(character); index += 1
            }
        }
        return result
    }
}
