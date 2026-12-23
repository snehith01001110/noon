import Foundation

// KB1: the editor's line commands, as VS Code has them: what each changes in the text and
// where the selections go. Pure, over UTF-16 text and any number of selections (sorted,
// not overlapping), so several cursors use them as one does. The text view makes the
// changes as one undo step.

/// One replacement, in the offsets of the text before the edit.
public struct TextChange: Equatable, Sendable {
    public let range: NSRange
    public let text: String
    /// Where a cursor or a selection's edge at text put in goes.
    enum Side: Sendable {
        /// A cursor goes behind it; a selection's edge stays outside.
        case natural
        /// Everything goes behind it (a comment's opening mark).
        case opens
        /// Everything stays before it (its closing mark).
        case closes
    }
    let side: Side
    init(_ range: NSRange, _ text: String, _ side: Side = .natural) { self.range = range; self.text = text; self.side = side }
    var added: Int { (text as NSString).length - range.length }
}

/// An edit: its replacements in order, not overlapping, and the selections after it.
public struct EditorEdit: Equatable, Sendable {
    public let changes: [TextChange]
    public let selections: [NSRange]

    /// The replacements to make, those that meet as one (a text view wants no two at one place).
    public var replacements: [(range: NSRange, text: String)] { Self.replacements(changes) }
    public static func replacements(_ changes: [TextChange]) -> [(range: NSRange, text: String)] {
        var result: [(range: NSRange, text: String)] = []
        for change in changes {
            if let last = result.last, change.range.location == NSMaxRange(last.range) {
                result[result.count - 1] = (NSUnionRange(last.range, change.range), last.text + change.text)
            } else { result.append((change.range, change.text)) }
        }
        return result
    }

    /// The text after the edit (tests; the view edits its storage).
    public func applied(to text: String) -> String {
        let result = NSMutableString(string: text)
        for change in replacements.reversed() { result.replaceCharacters(in: change.range, with: change.text) }
        return result as String
    }
}

/// How a language writes comments.
public struct CommentSyntax: Equatable, Sendable {
    public let line: String?
    public let blockOpen: String?
    public let blockClose: String?
    init(_ line: String?, _ open: String? = nil, _ close: String? = nil) { self.line = line; blockOpen = open; blockClose = close }
}

extension FileLanguage {
    /// Nil for a file with no comments (JSON's is `//`, which VS Code writes there too).
    public var comments: CommentSyntax? {
        switch self {
        case .swift, .typeScript, .typeScriptReact, .javaScript, .javaScriptReact, .go, .rust, .scss, .less, .json, .c, .cpp, .cSharp,
             .objectiveC, .java, .kotlin, .php, .dart, .proto: CommentSyntax("//", "/*", "*/")
        case .css: CommentSyntax(nil, "/*", "*/")
        case .html, .xml, .markdown, .vue, .svelte: CommentSyntax(nil, "<!--", "-->")
        case .python: CommentSyntax("#", "\"\"\"", "\"\"\"")
        case .ruby: CommentSyntax("#", "=begin", "=end")
        case .yaml, .toml, .shell, .graphQL, .dockerfile, .makefile, .ini, .git: CommentSyntax("#")
        case .sql: CommentSyntax("--", "/*", "*/")
        case .lua: CommentSyntax("--", "--[[", "]]")
        case .image, .plainText: nil
        }
    }
}

/// The text a command works on. Lines count from 0 here, and a break at the end of the
/// text starts one more, empty line, as the editor shows it.
public struct EditorText {
    let text: NSString
    private let index: LineStartIndex
    /// What a new line gets: the file's own line break.
    let lineEnding: String
    let length: Int
    private let endsWithBreak: Bool
    /// Strings and comments, whose brackets don't count.
    let excluded: (NSRange) -> [NSRange]

    public init(_ text: NSString, lines: LineStartIndex, lineEnding: String = "\n", excluded: @escaping (NSRange) -> [NSRange] = { _ in [] }) {
        self.text = text; index = lines; self.lineEnding = lineEnding; self.excluded = excluded
        length = text.length
        endsWithBreak = length > 0 && Self.isBreak(text.character(at: length - 1))
    }

    private static func isBreak(_ unit: unichar) -> Bool { unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 }
    private static func isBlank(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 }

    // MARK: Lines

    var lineCount: Int { index.starts.count + (endsWithBreak ? 1 : 0) }
    func start(_ line: Int) -> Int { line < index.starts.count ? index.starts[line] : length }
    /// After the line's break.
    func end(_ line: Int) -> Int { line + 1 < index.starts.count ? index.starts[line + 1] : length }
    /// Before the line's break.
    func contentEnd(_ line: Int) -> Int {
        let start = start(line), end = end(line)
        guard end > start, Self.isBreak(text.character(at: end - 1)) else { return end }
        return end - 2 >= start && text.character(at: end - 1) == 0x0A && text.character(at: end - 2) == 0x0D ? end - 2 : end - 1
    }
    func line(at offset: Int) -> Int {
        endsWithBreak && offset >= length ? lineCount - 1 : index.lineNumber(atCharacter: offset) - 1
    }
    /// After the line's leading spaces and tabs.
    func indentEnd(_ line: Int) -> Int {
        var at = start(line)
        let end = contentEnd(line)
        while at < end, Self.isBlank(text.character(at: at)) { at += 1 }
        return at
    }
    func string(_ from: Int, _ to: Int) -> String { text.substring(with: NSRange(location: from, length: max(0, to - from))) }

    /// The lines a selection covers. One that ends before a line's first character doesn't
    /// cover that line.
    func lines(_ selection: NSRange) -> ClosedRange<Int> {
        let first = line(at: selection.location)
        var last = line(at: NSMaxRange(selection))
        if last > first, start(last) == NSMaxRange(selection) { last -= 1 }
        return first...last
    }
    /// The selections' lines in order, those sharing a line together; `touching` also puts
    /// neighbouring lines together.
    private func groups(_ selections: [NSRange], touching: Bool) -> [(lines: ClosedRange<Int>, selections: [NSRange])] {
        var groups: [(lines: ClosedRange<Int>, selections: [NSRange])] = []
        for selection in selections {
            let covered = lines(selection)
            if let last = groups.last, covered.lowerBound <= last.lines.upperBound + (touching ? 1 : 0) {
                groups[groups.count - 1] = (last.lines.lowerBound...max(last.lines.upperBound, covered.upperBound), last.selections + [selection])
            } else { groups.append((covered, [selection])) }
        }
        return groups
    }

    // MARK: Copying, cutting and deleting lines

    /// What Copy puts on the pasteboard: the selected text, or with nothing selected the
    /// whole lines (`wholeLines`: pasted above the line the cursor is on).
    public func copied(_ selections: [NSRange]) -> (text: String, wholeLines: Bool) {
        let selected = selections.filter { $0.length > 0 }
        if !selected.isEmpty { return (selected.map(text.substring(with:)).joined(separator: lineEnding), false) }
        return (groups(selections, touching: false).map { group in
            group.lines.map { line in
                let whole = string(start(line), end(line))
                return end(line) > contentEnd(line) ? whole : whole + lineEnding
            }.joined()
        }.joined(), true)
    }
    public func cut(_ selections: [NSRange]) -> EditorEdit? {
        guard selections.allSatisfy({ $0.length == 0 }) else {
            return edit(selections.filter { $0.length > 0 }.map { TextChange($0, "") }, selections)
        }
        return deleteLines(selections, keepingColumn: false)
    }

    /// ⇧⌘K. The cursor keeps its column on the line that takes their place.
    public func deleteLines(_ selections: [NSRange], keepingColumn: Bool = true) -> EditorEdit? {
        guard length > 0 else { return nil }
        var changes: [TextChange] = [], carets: [NSRange] = []
        for group in groups(selections, touching: true) {
            let low = group.lines.lowerBound, high = group.lines.upperBound
            // The last line takes the break before it along: no empty line stays behind.
            let atEnd = high == lineCount - 1
            let from = atEnd && low > 0 ? contentEnd(low - 1) : start(low)
            let to = end(high)
            guard to > from else { continue }
            changes.append(TextChange(NSRange(location: from, length: to - from), ""))
            let next = atEnd ? low - 1 : high + 1
            for selection in group.selections {
                let caret = NSMaxRange(selection)
                let column = keepingColumn ? caret - start(line(at: caret)) : 0
                let place = next < 0 ? from : min(start(next) + column, contentEnd(next))
                carets.append(NSRange(location: atEnd && !keepingColumn ? from : wholeCharacter(place), length: 0))
            }
        }
        return edit(changes, carets)
    }

    /// ⌥⇧↓ and ⌥⇧↑: the lines twice, with the selection on the lower or the upper copy.
    public func copyLines(_ selections: [NSRange], down: Bool) -> EditorEdit? {
        var changes: [TextChange] = [], moved: [NSRange] = [], delta = 0
        for group in groups(selections, touching: false) {
            let low = group.lines.lowerBound, high = group.lines.upperBound
            let copy = string(start(low), contentEnd(high)) + lineEnding
            let added = (copy as NSString).length
            changes.append(TextChange(NSRange(location: start(low), length: 0), copy))
            for selection in group.selections { moved.append(selection.moved(by: delta + (down ? added : 0))) }
            delta += added
        }
        return EditorEdit(changes: changes, selections: moved)
    }

    /// ⌥↓ and ⌥↑: the lines change places with the one after or before them.
    public func moveLines(_ selections: [NSRange], down: Bool) -> EditorEdit? {
        var changes: [TextChange] = [], moved: [NSRange] = []
        for group in groups(selections, touching: true) {
            let low = group.lines.lowerBound, high = group.lines.upperBound
            guard down ? high + 1 < lineCount : low > 0 else { moved += group.selections; continue }
            let shift: Int
            if down {
                let other = string(contentEnd(high), end(high)) , line = string(start(high + 1), contentEnd(high + 1))
                changes.append(TextChange(NSRange(location: start(low), length: 0), line + other))
                changes.append(TextChange(NSRange(location: contentEnd(high), length: contentEnd(high + 1) - contentEnd(high)), ""))
                shift = ((line + other) as NSString).length
            } else {
                let line = string(start(low - 1), contentEnd(low - 1)), other = string(contentEnd(low - 1), end(low - 1))
                changes.append(TextChange(NSRange(location: start(low - 1), length: start(low) - start(low - 1)), ""))
                changes.append(TextChange(NSRange(location: contentEnd(high), length: 0), other + line))
                shift = -((other + line) as NSString).length
            }
            for selection in group.selections { moved.append(selection.moved(by: shift)) }
        }
        guard !changes.isEmpty else { return nil }
        let total = length
        return EditorEdit(changes: changes, selections: moved.map { $0.within(total) })
    }

    /// ⌘Return and ⇧⌘Return: a new line below or above, indented as this one.
    public func insertLine(_ selections: [NSRange], below: Bool) -> EditorEdit? {
        var changes: [TextChange] = [], carets: [NSRange] = [], delta = 0
        var done = -1
        for selection in selections {
            let line = line(at: below ? NSMaxRange(selection) : selection.location)
            guard line > done else { continue }
            done = line
            let indent = string(start(line), indentEnd(line))
            let at = below ? contentEnd(line) : start(line)
            let new = below ? lineEnding + indent : indent + lineEnding
            changes.append(TextChange(NSRange(location: at, length: 0), new))
            let added = (new as NSString).length
            carets.append(NSRange(location: at + delta + (below ? added : (indent as NSString).length), length: 0))
            delta += added
        }
        return EditorEdit(changes: changes, selections: carets)
    }

    // MARK: Indentation

    /// ⌘] and ⌘[: to the next or the previous level. Empty lines among several stay empty.
    public func indentLines(_ selections: [NSRange], by unit: EditorIndentation, outdent: Bool = false) -> EditorEdit? {
        let size = unit.columns
        var changes: [TextChange] = []
        for group in groups(selections, touching: false) {
            for line in group.lines {
                let from = start(line), to = indentEnd(line)
                if group.lines.count > 1, contentEnd(line) == from { continue }
                let old = string(from, to)
                var columns = 0
                for character in old { columns += character == "\t" ? EditorStructure.tabColumns - columns % EditorStructure.tabColumns : 1 }
                let wanted = outdent ? max(0, (columns - 1) / size) * size : (columns / size + 1) * size
                let new: String = switch unit {
                case .tabs: String(repeating: "\t", count: wanted / EditorStructure.tabColumns)
                case .spaces: String(repeating: " ", count: wanted)
                }
                guard new != old else { continue }
                // Only the end that differs: the rest of the line's look stays.
                let same = new.commonPrefix(with: old, options: .literal)
                let kept = (same as NSString).length
                changes.append(TextChange(NSRange(location: from + kept, length: to - from - kept), String(new.dropFirst(same.count))))
            }
        }
        return edit(changes, selections)
    }

    // MARK: Comments

    public enum CommentAction: Sendable { case toggle, add, remove }

    /// ⌘/, ⌘K ⌘C and ⌘K ⌘U. A language with only block comments gets one around the lines.
    public func lineComments(_ selections: [NSRange], syntax: CommentSyntax, _ action: CommentAction = .toggle) -> EditorEdit? {
        guard let token = syntax.line else { return linesInBlock(selections, syntax: syntax, action) }
        let size = (token as NSString).length
        var changes: [TextChange] = []
        for group in groups(selections, touching: false) {
            var lines = group.lines.filter { indentEnd($0) < contentEnd($0) }
            // Only blank lines: they are commented, not passed over.
            if lines.isEmpty { lines = Array(group.lines) }
            func isComment(_ line: Int) -> Bool { has(token, at: indentEnd(line)) }
            let removes = action == .remove || (action == .toggle && lines.allSatisfy(isComment))
            if removes {
                for line in lines where isComment(line) {
                    let at = indentEnd(line)
                    let space = at + size < contentEnd(line) && text.character(at: at + size) == 0x20 ? 1 : 0
                    changes.append(TextChange(NSRange(location: at, length: size + space), ""))
                }
            } else {
                // All at the column of the least indented.
                let column = lines.map { EditorStructure.column(of: indentEnd($0), lineStart: start($0), in: text) }.min() ?? 1
                for line in lines {
                    var at = start(line)
                    let end = indentEnd(line)
                    while at < end, EditorStructure.column(of: at, lineStart: start(line), in: text) < column { at += 1 }
                    changes.append(TextChange(NSRange(location: at, length: 0), token + " "))
                }
            }
        }
        return edit(changes, selections)
    }

    private func linesInBlock(_ selections: [NSRange], syntax: CommentSyntax, _ action: CommentAction) -> EditorEdit? {
        guard let open = syntax.blockOpen, let close = syntax.blockClose else { return nil }
        let openSize = (open as NSString).length, closeSize = (close as NSString).length
        var changes: [TextChange] = []
        for group in groups(selections, touching: false) {
            let from = indentEnd(group.lines.lowerBound)
            var to = contentEnd(group.lines.upperBound)
            while to > from, Self.isBlank(text.character(at: to - 1)) { to -= 1 }
            let within = NSRange(location: from, length: to - from)
            // One comment around it all: the first closing mark is the last thing.
            let closing = text.range(of: close, options: .literal, range: NSRange(location: min(to, from + openSize), length: max(0, to - from - openSize)))
            let commented = has(open, at: from) && closing.location != NSNotFound && NSMaxRange(closing) == to
            // Comments among the lines: these languages have none inside another.
            let holdsComments = !commented && [open, close].contains { text.range(of: $0, options: .literal, range: within).location != NSNotFound }
            if commented, action != .add {
                changes += removal(open: from, openSize: openSize, close: to - closeSize, closeSize: closeSize)
            } else if !commented, !holdsComments, action != .remove {
                changes += wrapping(from, to, open: open, close: close)
            }
        }
        return edit(changes, selections)
    }

    /// ⌥⇧A: a block comment around each selection, or its removal when the selection is in one.
    public func blockComments(_ selections: [NSRange], syntax: CommentSyntax) -> EditorEdit? {
        guard let open = syntax.blockOpen, let close = syntax.blockClose else { return nil }
        let openSize = (open as NSString).length, closeSize = (close as NSString).length
        var changes: [TextChange] = []
        for selection in selections {
            // One comment may hold several of them: its marks go once.
            let done = changes.last.map { NSMaxRange($0.range) } ?? 0
            guard changes.isEmpty || selection.location > done else { continue }
            if let (first, last) = surrounding(selection, open: open, close: close), first >= done {
                changes += removal(open: first, openSize: openSize, close: last, closeSize: closeSize)
            } else { changes += wrapping(selection.location, NSMaxRange(selection), open: open, close: close) }
        }
        return edit(changes, selections)
    }
    private func wrapping(_ from: Int, _ to: Int, open: String, close: String) -> [TextChange] {
        [TextChange(NSRange(location: from, length: 0), open + " ", .opens), TextChange(NSRange(location: to, length: 0), " " + close, .closes)]
    }

    /// The comment marks around a selection, on its own first and last lines.
    private func surrounding(_ selection: NSRange, open: String, close: String) -> (open: Int, close: Int)? {
        let openSize = (open as NSString).length, closeSize = (close as NSString).length
        let first = line(at: selection.location), last = line(at: NSMaxRange(selection))
        let before = NSRange(location: start(first), length: min(contentEnd(first), selection.location + openSize) - start(first))
        let opening = text.range(of: open, options: [.backwards, .literal], range: before)
        guard opening.location != NSNotFound else { return nil }
        let from = max(NSMaxRange(opening), max(start(last), NSMaxRange(selection) - closeSize))
        guard from <= contentEnd(last) else { return nil }
        let closing = text.range(of: close, options: .literal, range: NSRange(location: from, length: contentEnd(last) - from))
        guard closing.location != NSNotFound, NSMaxRange(closing) >= NSMaxRange(selection) || closing.location >= NSMaxRange(opening) else { return nil }
        // Another comment ends before the selection, or begins after it: not in one.
        let lead = NSRange(location: NSMaxRange(opening), length: max(0, min(selection.location, closing.location) - NSMaxRange(opening)))
        if text.range(of: close, options: .literal, range: lead).location != NSNotFound { return nil }
        if open != close {
            let tail = NSRange(location: min(NSMaxRange(selection), closing.location), length: max(0, closing.location - NSMaxRange(selection)))
            if text.range(of: open, options: .literal, range: tail).location != NSNotFound { return nil }
        }
        return (opening.location, closing.location)
    }
    /// Both marks, each with one space inside it.
    private func removal(open: Int, openSize: Int, close: Int, closeSize: Int) -> [TextChange] {
        let inner = open + openSize
        let after = inner < close && text.character(at: inner) == 0x20 ? 1 : 0
        let before = close - 1 >= inner + after && text.character(at: close - 1) == 0x20 ? 1 : 0
        return [TextChange(NSRange(location: open, length: openSize + after), ""),
                TextChange(NSRange(location: close - before, length: closeSize + before), "")]
    }
    private func has(_ token: String, at offset: Int) -> Bool {
        let size = (token as NSString).length
        return offset + size <= length && text.substring(with: NSRange(location: offset, length: size)) == token
    }

    // MARK: Whitespace

    /// ⌘K ⌘X: the spaces and tabs at the lines' ends.
    public func trimTrailingWhitespace(_ selections: [NSRange]) -> EditorEdit? {
        var changes: [TextChange] = []
        for line in 0..<lineCount {
            let from = start(line), end = contentEnd(line)
            var at = end
            while at > from, Self.isBlank(text.character(at: at - 1)) { at -= 1 }
            if at < end { changes.append(TextChange(NSRange(location: at, length: end - at), "")) }
        }
        return edit(changes, selections)
    }

    // MARK: Whole lines on the pasteboard, and Tab

    /// Pasting lines that were copied whole: above the line each cursor is on.
    public func insertWholeLines(_ lines: String, _ selections: [NSRange]) -> EditorEdit? {
        let lines = withOwnBreaks(lines)
        var done = -1
        let changes: [TextChange] = selections.compactMap { selection in
            let line = line(at: selection.location)
            guard line > done else { return nil }
            done = line
            return TextChange(NSRange(location: start(line), length: 0), lines)
        }
        return edit(changes, selections)
    }
    /// Text from elsewhere with this file's line breaks.
    func withOwnBreaks(_ string: String) -> String {
        guard string.utf16.contains(0x0D) || lineEnding != "\n" else { return string }
        let plain = string.replacingOccurrences(of: "\r\n", with: "\n", options: .literal).replacingOccurrences(of: "\r", with: "\n", options: .literal)
        return lineEnding == "\n" ? plain : plain.replacingOccurrences(of: "\n", with: lineEnding, options: .literal)
    }
    /// A selection reaches over a line's break: Tab indents instead of replacing it.
    public func coversLines(_ selections: [NSRange]) -> Bool {
        selections.contains { line(at: $0.location) != line(at: NSMaxRange($0)) }
    }

    // MARK: Selecting and moving

    /// ⌘L: the whole lines, and one more each time.
    public func selectLines(_ selections: [NSRange]) -> [NSRange] {
        Self.merged(selections.map { selection in
            let from = start(line(at: selection.location)), to = end(line(at: NSMaxRange(selection)))
            return NSRange(location: from, length: to - from)
        })
    }

    public func lineStart(at offset: Int) -> Int { start(line(at: offset)) }
    /// Before the line's break.
    public func lineEnd(at offset: Int) -> Int { contentEnd(line(at: offset)) }

    /// Where Home goes: the line's first character that isn't blank, or its very start
    /// from there.
    public func home(_ caret: Int) -> Int {
        let line = line(at: caret), start = start(line), first = indentEnd(line)
        return caret != start && caret <= first ? start : first
    }

    /// ⇧⌘\: from a bracket to its partner; otherwise the end of the brackets around the
    /// cursor, or the next bracket.
    public func bracketJump(_ caret: Int) -> Int? {
        if let (low, high) = EditorStructure.matchingBrackets(at: caret, in: text, excluded: excluded) {
            return caret == low || caret - 1 == low ? high : low
        }
        if let (_, close) = enclosingBrackets(NSRange(location: caret, length: 0)) { return close }
        let ahead = NSRange(location: caret, length: min(Self.bracketLook, length - caret))
        var from = ahead.location
        while from < NSMaxRange(ahead) {
            let found = text.rangeOfCharacter(from: Self.brackets, options: .literal, range: NSRange(location: from, length: NSMaxRange(ahead) - from))
            guard found.location != NSNotFound else { return nil }
            if !isExcluded(found.location) { return found.location }
            from = NSMaxRange(found)
        }
        return nil
    }
    private static let brackets = CharacterSet(charactersIn: "()[]{}")
    /// How far ahead a bracket is looked for, and how far back the one around the cursor.
    private static let bracketLook = 20_000, enclosingLook = 200_000
    private func isExcluded(_ offset: Int) -> Bool {
        excluded(NSRange(location: offset, length: 1)).contains { NSLocationInRange(offset, $0) }
    }

    /// The offsets of the closest brackets with the whole selection between them.
    func enclosingBrackets(_ selection: NSRange) -> (open: Int, close: Int)? {
        var depth: [unichar: Int] = [:]
        var at = selection.location, tries = 0
        let floor = max(0, at - Self.enclosingLook)
        var units = [unichar](repeating: 0, count: 4_096)
        while at > floor, tries < 20 {
            let range = NSRange(location: max(floor, at - units.count), length: at - max(floor, at - units.count))
            text.getCharacters(&units, range: range)
            var skips: [NSRange]?
            for step in stride(from: range.length - 1, through: 0, by: -1) {
                let unit = units[step], offset = range.location + step
                let opening: unichar
                let opens: Bool
                switch unit {
                case 40, 91, 123: (opening, opens) = (unit, true)
                case 41: (opening, opens) = (40, false)
                case 93, 125: (opening, opens) = (unit - 2, false)
                default: continue
                }
                let skipped = skips ?? excluded(range)
                skips = skipped
                if skipped.contains(where: { NSLocationInRange(offset, $0) }) { continue }
                if !opens { depth[opening, default: 0] += 1; continue }
                if depth[opening, default: 0] > 0 { depth[opening]! -= 1; continue }
                tries += 1
                if let (low, high) = EditorStructure.matchingBrackets(at: offset, in: text, excluded: excluded), low == offset,
                   high >= NSMaxRange(selection) { return (low, high) }
                if tries >= 20 { return nil }
            }
            at = range.location
        }
        return nil
    }

    /// The word the offset is in or beside; nil between signs or blanks.
    func word(at offset: Int) -> NSRange? {
        var low = offset, high = offset
        while low > 0, isWord(text.character(at: low - 1)) { low -= 1 }
        while high < length, isWord(text.character(at: high)) { high += 1 }
        return high > low ? NSRange(location: low, length: high - low) : nil
    }
    /// What Find opens with: the selected text when it is within a line, or the word at the
    /// cursor.
    public func searchSeed(_ selection: NSRange) -> String? {
        if selection.length == 0 { return word(at: selection.location).map(text.substring(with:)) }
        return coversLines([selection]) ? nil : text.substring(with: selection)
    }

    /// ⌃⇧⌘→: the smallest of these that holds the selection and more: the word, the string
    /// or comment, what is between the brackets around it, the brackets too, the lines'
    /// text, the lines, everything.
    public func expanded(_ selection: NSRange) -> NSRange {
        var candidates: [NSRange] = []
        func add(_ from: Int, _ to: Int) { if to > from { candidates.append(NSRange(location: from, length: to - from)) } }
        let first = word(at: selection.location), last = word(at: NSMaxRange(selection))
        add(first?.location ?? selection.location, last.map { NSMaxRange($0) } ?? NSMaxRange(selection))
        let lines = lines(selection)
        let around = NSRange(location: start(lines.lowerBound), length: end(lines.upperBound) - start(lines.lowerBound))
        for literal in excluded(around) where literal.location <= selection.location && NSMaxRange(literal) >= NSMaxRange(selection) {
            add(literal.location, NSMaxRange(literal))
            if literal.length > 2, text.character(at: literal.location) == text.character(at: NSMaxRange(literal) - 1),
               [0x22, 0x27, 0x60].contains(text.character(at: literal.location)) { add(literal.location + 1, NSMaxRange(literal) - 1) }
        }
        if let (open, close) = enclosingBrackets(selection) { add(open + 1, close); add(open, close + 1) }
        add(indentEnd(lines.lowerBound), contentEnd(lines.upperBound))
        add(start(lines.lowerBound), end(lines.upperBound))
        add(0, length)
        return candidates.filter { $0.location <= selection.location && NSMaxRange($0) >= NSMaxRange(selection) && $0.length > selection.length }
            .min { $0.length < $1.length } ?? selection
    }
    /// A letter, digit or underscore (a surrogate counts as a letter: emoji stay whole).
    func isWord(_ unit: unichar) -> Bool {
        if unit < 0x80 { return unit == 0x5F || (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) }
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    // MARK: Selections through changes

    /// Never inside a surrogate pair or a composed character.
    private func wholeCharacter(_ offset: Int) -> Int {
        offset > 0 && offset < length ? text.rangeOfComposedCharacterSequence(at: offset).location : offset
    }

    /// The edit with its selections carried along: a cursor moves behind text put in at
    /// it, and a selection grows only with what is put in inside it. Nil without changes.
    func edit(_ changes: [TextChange], _ selections: [NSRange]) -> EditorEdit? {
        guard !changes.isEmpty else { return nil }
        var walk = OffsetWalk(changes: changes)
        return EditorEdit(changes: changes, selections: Self.merged(selections.map { selection in
            let start = walk.moved(selection.location, after: selection.length == 0)
            guard selection.length > 0 else { return NSRange(location: start, length: 0) }
            return NSRange(location: start, length: max(0, walk.moved(NSMaxRange(selection), after: true) - start))
        }))
    }

    /// In order, with those that overlap (or are the same cursor) as one.
    public static func merged(_ selections: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for next in selections.sorted(by: { ($0.location, $0.length) < ($1.location, $1.length) }) {
            guard let last = result.last else { result.append(next); continue }
            let overlaps = next.location < NSMaxRange(last) || (next.location == NSMaxRange(last) && (next.length == 0 || last.length == 0))
            if overlaps { result[result.count - 1] = NSUnionRange(last, next) } else { result.append(next) }
        }
        return result
    }
}

/// Where offsets of the old text are after its changes. Asked in ascending order: one pass
/// over any number of selections and changes.
struct OffsetWalk {
    let changes: [TextChange]
    private var next = 0
    private var delta = 0
    init(changes: [TextChange]) { self.changes = changes }

    /// `after`: text put in at the offset goes before it.
    mutating func moved(_ offset: Int, after: Bool) -> Int {
        while next < changes.count {
            let change = changes[next], end = NSMaxRange(change.range)
            guard end < offset || (end == offset && (change.range.length > 0 || change.side == .opens || (after && change.side == .natural))) else { break }
            delta += change.added
            next += 1
        }
        guard next < changes.count, changes[next].range.location < offset else { return offset + delta }
        // Inside a replaced part: as far into the new text, at most its end.
        let change = changes[next]
        return change.range.location + delta + min(offset - change.range.location, (change.text as NSString).length)
    }
}

public extension NSRange {
    /// A selection after an edit elsewhere in the text: `range` is what is new, `delta` how
    /// much longer the text is. What the edit replaced under it is no longer selected.
    func moved(byEdit range: NSRange, delta: Int) -> NSRange {
        let end = NSMaxRange(range), before = end - delta
        func moved(_ offset: Int) -> Int { offset < range.location ? offset : offset >= before ? offset + delta : min(offset, end) }
        let start = moved(location)
        return NSRange(location: start, length: Swift.max(0, moved(NSMaxRange(self)) - start))
    }
}
private extension NSRange {
    func moved(by delta: Int) -> NSRange { NSRange(location: location + delta, length: length) }
    func within(_ total: Int) -> NSRange {
        let start = min(max(0, location), total)
        return NSRange(location: start, length: min(length, total - start))
    }
}
