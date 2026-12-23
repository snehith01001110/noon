import Foundation

// KB5: several cursors, as VS Code has them: which there are, what typing and deleting do
// at each, the run of keys one ⌘Z takes back, and the selections ⌘D and a box make. Pure,
// over UTF-16 offsets; the text view draws them and moves them with the layout.

/// One cursor and its selection: `anchor` stays while `head`, where it blinks, moves.
public struct EditorCursor: Equatable, Sendable {
    public var anchor: Int
    public var head: Int
    /// Where ↑ and ↓ aim, kept while they cross shorter lines.
    public var goal: Double?
    /// The head is at the end of a wrapped row, not at the start of the next, where the
    /// offset is the same.
    public var endsRow: Bool
    public init(anchor: Int, head: Int, goal: Double? = nil, endsRow: Bool = false) { self.anchor = anchor; self.head = head; self.goal = goal; self.endsRow = endsRow }
    public init(at offset: Int) { self.init(anchor: offset, head: offset) }
    public init(_ range: NSRange) { self.init(anchor: range.location, head: NSMaxRange(range)) }

    public var isCaret: Bool { anchor == head }
    public var range: NSRange { NSRange(location: min(anchor, head), length: abs(head - anchor)) }
}

/// At least one cursor, in the order they were made: the first is the main one, the one
/// that stays after Esc; the last is the newest. None overlap: those that met are one.
public struct EditorCursors: Equatable, Sendable {
    /// As many as VS Code keeps.
    public static let limit = 10_000
    public let all: [EditorCursor]
    /// Their places in `all`, in the order they have in the text.
    private let order: [Int]

    public init(_ cursors: [EditorCursor]) {
        var kept = Array(cursors.prefix(Self.limit))
        if kept.isEmpty { kept = [EditorCursor(at: 0)] }
        var sorted = kept.indices.sorted { (kept[$0].range.location, kept[$0].range.length, $0) < (kept[$1].range.location, kept[$1].range.length, $1) }
        var gone: Set<Int> = [], order: [Int] = []
        for index in sorted {
            guard let last = order.last else { order.append(index); continue }
            let before = kept[last].range, next = kept[index].range
            guard next.location < NSMaxRange(before) || (next.location == NSMaxRange(before) && (next.length == 0 || before.length == 0)) else { order.append(index); continue }
            // The older one stays, over both.
            let (older, newer) = last < index ? (last, index) : (index, last)
            let union = NSUnionRange(before, next), shape = kept[older].isCaret ? kept[newer] : kept[older]
            let goal = before == next ? kept[older].goal : nil
            kept[older] = shape.head < shape.anchor ? EditorCursor(anchor: NSMaxRange(union), head: union.location, goal: goal)
                : EditorCursor(anchor: union.location, head: NSMaxRange(union), goal: goal)
            gone.insert(newer)
            order[order.count - 1] = older
        }
        if !gone.isEmpty {
            sorted = kept.indices.filter { !gone.contains($0) }
            let place = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($1, $0) })
            kept = sorted.map { kept[$0] }
            order = order.map { place[$0]! }
        }
        all = kept; self.order = order
    }
    public init(ranges: [NSRange]) { self.init(ranges.map { EditorCursor($0) }) }

    public var main: EditorCursor { all[0] }
    public var newest: EditorCursor { all[all.count - 1] }
    public var isSeveral: Bool { all.count > 1 }
    /// In the order they have in the text.
    public var sorted: [EditorCursor] { order.map { all[$0] } }
    public var ranges: [NSRange] { order.map { all[$0].range } }

    /// Each cursor moved, keeping its age. `cursors` as `sorted` gave them.
    public func moved(to cursors: [EditorCursor]) -> EditorCursors {
        precondition(cursors.count == order.count)
        var next = all
        for (place, cursor) in zip(order, cursors) { next[place] = cursor }
        return EditorCursors(next)
    }
    public func adding(_ cursors: [EditorCursor]) -> EditorCursors { EditorCursors(all + cursors) }
    /// Without the newest (the only one stays).
    public var droppingNewest: EditorCursors { isSeveral ? EditorCursors(Array(all.dropLast())) : self }
    /// ⌥-click at a cursor that is there takes it away.
    public func removing(at offset: Int) -> EditorCursors? {
        guard isSeveral, let index = all.firstIndex(where: { $0.isCaret ? $0.head == offset : NSLocationInRange(offset, $0.range) }) else { return nil }
        var rest = all
        rest.remove(at: index)
        return EditorCursors(rest)
    }
    /// Those that touch a part of the text, in order: only these are drawn.
    public func touching(_ range: NSRange) -> [EditorCursor] {
        var low = 0, high = order.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(all[order[mid]].range) < range.location { low = mid + 1 } else { high = mid }
        }
        var found: [EditorCursor] = []
        while low < order.count, all[order[low]].range.location <= NSMaxRange(range) { found.append(all[order[low]]); low += 1 }
        return found
    }
}

/// An edit at every cursor, and where they are after it.
public struct CursorEdit: Equatable, Sendable {
    public let changes: [TextChange]
    public let cursors: EditorCursors

    /// `pieces`: what goes at each cursor, in the order they have in the text: its
    /// selection, or more. `texts`: what comes there. Pieces that overlap (two cursors
    /// deleting the same word) go as one, and so do their cursors.
    public init(_ cursors: EditorCursors, pieces: [NSRange], texts: [String]) {
        precondition(pieces.count == cursors.all.count && texts.count == pieces.count)
        var parts: [(range: NSRange, text: String, first: Int)] = []
        for index in pieces.indices {
            var part = (range: pieces[index], text: texts[index], first: index)
            while let last = parts.last, part.range.location < NSMaxRange(last.range) || part.range == last.range {
                part = (NSUnionRange(last.range, part.range), last.text + part.text, last.first)
                parts.removeLast()
            }
            parts.append(part)
        }
        var after: [EditorCursor] = [], delta = 0
        for (index, part) in parts.enumerated() {
            let length = (part.text as NSString).length
            let end = part.range.location + delta + length
            delta += length - part.range.length
            let next = index + 1 < parts.count ? parts[index + 1].first : pieces.count
            after += Array(repeating: EditorCursor(at: end), count: next - part.first)
        }
        changes = parts.filter { $0.range.length > 0 || !$0.text.isEmpty }.map { TextChange($0.range, $0.text) }
        self.cursors = cursors.moved(to: after)
    }
    /// The same text at each.
    public init(_ cursors: EditorCursors, typing text: String) {
        self.init(cursors, pieces: cursors.ranges, texts: Array(repeating: text, count: cursors.all.count))
    }
}

/// What one ⌘Z takes back: the keys typed, or deleted with, one after another at the same
/// cursors. Each place's text before and after, so the run can grow with every key.
public struct EditorRun: Equatable, Sendable {
    public enum Kind: Sendable { case typing, deletingBackward, deletingForward, other }
    private struct Place: Equatable, Sendable {
        /// In the text before the run.
        var start: Int
        var old: String
        var new: String
        var added: Int { new.utf16.count - old.utf16.count }
    }
    public let kind: Kind
    private var places: [Place]

    /// `text`: as it is before the changes.
    public init(_ changes: [TextChange], in text: NSString, kind: Kind) {
        self.kind = kind
        places = changes.map { Place(start: $0.range.location, old: text.substring(with: $0.range), new: $0.text) }
    }
    /// Takes in the next key's changes when they go on where the last ended; false when
    /// they are a new run.
    public mutating func extend(_ changes: [TextChange], in text: NSString, kind: Kind) -> Bool {
        guard kind == self.kind, kind != .other, changes.count == places.count else { return false }
        var next = places, delta = 0
        for (index, change) in changes.enumerated() {
            let place = places[index], start = place.start + delta, end = start + place.new.utf16.count
            switch kind {
            case .typing where change.range.length == 0 && change.range.location == end:
                next[index].new += change.text
            case .deletingBackward where change.text.isEmpty && place.new.isEmpty && NSMaxRange(change.range) == start:
                next[index].old = text.substring(with: change.range) + place.old
                next[index].start -= change.range.length
            case .deletingForward where change.text.isEmpty && place.new.isEmpty && change.range.location == start:
                next[index].old += text.substring(with: change.range)
            default: return false
            }
            delta += place.added
        }
        places = next
        return true
    }
    /// Back to the text before: changes to the text as the run left it.
    public var undo: [TextChange] {
        var delta = 0
        return places.map { place in
            defer { delta += place.added }
            return TextChange(NSRange(location: place.start + delta, length: place.new.utf16.count), place.old)
        }
    }
    /// The run again: changes to the text before it.
    public var redo: [TextChange] { places.map { TextChange(NSRange(location: $0.start, length: $0.old.utf16.count), $0.new) } }
}

/// What ⌘D adds more of.
public struct OccurrenceSearch: Equatable, Sendable {
    public var text: String
    public var options: TextFindOptions
    public init(_ text: String, _ options: TextFindOptions) { self.text = text; self.options = options }
}

extension EditorText {
    // MARK: Pasting, and cursors at lines' ends

    /// What each of several cursors gets of pasted text: a line each when there are as many
    /// lines as cursors, otherwise all of it.
    public func pasted(_ string: String, at count: Int) -> [String] {
        let string = withOwnBreaks(string)
        var lines = string.components(separatedBy: lineEnding)
        if lines.count == count + 1, lines.last == "" { lines.removeLast() }
        return count > 1 && lines.count == count ? lines : Array(repeating: string, count: count)
    }

    /// ⌥⇧I: a cursor at the end of each line selected; on the last, where the selection ends.
    public func lineEnds(_ cursors: EditorCursors) -> EditorCursors {
        EditorCursors(cursors.sorted.flatMap { cursor -> [EditorCursor] in
            guard !cursor.isCaret else { return [cursor] }
            let last = line(at: NSMaxRange(cursor.range))
            var ends = (line(at: cursor.range.location)..<max(last, line(at: cursor.range.location))).map { EditorCursor(at: contentEnd($0)) }
            if ends.isEmpty || NSMaxRange(cursor.range) > start(last) { ends.append(EditorCursor(at: NSMaxRange(cursor.range))) }
            return ends
        })
    }

    // MARK: Occurrences

    private func hold(_ cursors: EditorCursors, _ search: OccurrenceSearch) -> Bool {
        cursors.all.allSatisfy { cursor in
            text.substring(with: cursor.range).compare(search.text, options: search.options.caseSensitive ? .literal : [.caseInsensitive, .literal]) == .orderedSame
        }
    }
    /// What ⌘D would add more of: the word at the cursor, as a word and in its own case, or
    /// the text selected, found as the find bar's switches say. `selected` has the cursors
    /// with their words selected, when some had nothing selected. Nil with no word there.
    public func occurrences(of cursors: EditorCursors, like options: TextFindOptions) -> (search: OccurrenceSearch?, selected: EditorCursors)? {
        guard cursors.all.contains(where: \.isCaret) else {
            var options = options
            options.regex = false
            let search = OccurrenceSearch(text.substring(with: cursors.main.range), options)
            // Different texts have no next one.
            return (hold(cursors, search) ? search : nil, cursors)
        }
        let words = cursors.sorted.map { cursor in cursor.isCaret ? word(at: cursor.head).map { EditorCursor($0) } ?? cursor : cursor }
        let selected = cursors.moved(to: words)
        guard selected != cursors else { return nil }
        let search = OccurrenceSearch(text.substring(with: selected.main.range), TextFindOptions(caseSensitive: true, wholeWord: true))
        return (hold(selected, search) ? search : nil, selected)
    }
    /// ⌘D once more: the next one after the newest that isn't selected yet, round the end
    /// of the text. `moving`: in the newest one's place (⌘K ⌘D). Nil when there is none.
    public func addingNext(_ search: OccurrenceSearch, to cursors: EditorCursors, moving: Bool = false) -> EditorCursors? {
        guard let matches = found(search), !matches.isEmpty else { return nil }
        let result = TextFindResult(matches: matches), taken = Set(cursors.ranges), from = result.next(from: NSMaxRange(cursors.newest.range)) ?? 0
        for step in matches.indices {
            let match = matches[(from + step) % matches.count]
            guard !taken.contains(match) else { continue }
            let next = moving ? (cursors.isSeveral ? cursors.droppingNewest.adding([EditorCursor(match)]) : EditorCursors(ranges: [match])) : cursors.adding([EditorCursor(match)])
            return next == cursors ? nil : next
        }
        return nil
    }
    /// ⇧⌘L: every one; the main cursor stays the one it was in.
    public func selectingAll(_ search: OccurrenceSearch, from cursors: EditorCursors) -> EditorCursors? {
        guard var matches = found(search), !matches.isEmpty else { return nil }
        if let index = matches.firstIndex(where: { NSMaxRange($0) >= cursors.main.head }), index > 0 {
            let main = matches.remove(at: index)
            matches.insert(main, at: 0)
        }
        return EditorCursors(ranges: matches)
    }
    private func found(_ search: OccurrenceSearch) -> [NSRange]? {
        guard let pattern = try? TextFindPattern(search.text, search.options) else { return nil }
        return pattern.find(in: text).matches.filter { $0.length > 0 }
    }

    // MARK: Boxes

    /// How wide a character is, in columns: a tab goes to its next stop, and wide letters
    /// and emoji take two.
    private func width(of character: NSRange, at column: Int) -> Int {
        let unit = text.character(at: character.location)
        if unit == 0x09 { return EditorStructure.tabColumns - column % EditorStructure.tabColumns }
        if unit < 0x1100 { return 1 }
        let value = text.substring(with: character).unicodeScalars.first?.value ?? 0
        let wide: [ClosedRange<UInt32>] = [0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
                                           0x1F300...0x1FAFF, 0x20000...0x3FFFD]
        return wide.contains { $0.contains(value) } ? 2 : 1
    }
    private func character(at offset: Int) -> NSRange {
        text.character(at: offset) < 0x300 && (offset + 1 >= length || text.character(at: offset + 1) < 0x300) ? NSRange(location: offset, length: 1)
            : text.rangeOfComposedCharacterSequence(at: offset)
    }
    /// The place of an offset, for a box's corner.
    public func corner(at offset: Int) -> EditorBox.Corner {
        let line = line(at: offset)
        var at = start(line), column = 0
        while at < min(offset, contentEnd(line)) { let next = character(at: at); column += width(of: next, at: column); at = max(at + 1, NSMaxRange(next)) }
        return EditorBox.Corner(line: line, column: column)
    }
    /// The offset in a line nearest to a column, and the column it is at.
    private func offset(_ corner: EditorBox.Corner) -> (offset: Int, column: Int) {
        let end = contentEnd(corner.line)
        var at = start(corner.line), column = 0
        while at < end, column < corner.column {
            let next = character(at: at), wide = width(of: next, at: column)
            // The nearer side of a character as wide as a tab.
            if column + wide > corner.column, (corner.column - column) * 2 < wide { break }
            column += wide; at = max(at + 1, NSMaxRange(next))
        }
        return (min(at, end), column)
    }
    /// A box's cursors, one a line from its first corner on. Lines that end before it have
    /// none; when all do, each has one at its end.
    public func cursors(in box: EditorBox) -> EditorCursors {
        let last = lineCount - 1
        let from = min(max(0, box.from.line), last), to = min(max(0, box.to.line), last)
        let lines = Array(stride(from: from, through: to, by: from <= to ? 1 : -1).prefix(EditorCursors.limit))
        let low = min(box.from.column, box.to.column), high = max(box.from.column, box.to.column)
        let cursors = lines.compactMap { line -> EditorCursor? in
            let start = offset(.init(line: line, column: box.from.column)), end = offset(.init(line: line, column: box.to.column))
            if low < high, min(start.column, end.column) > high || max(start.column, end.column) < low { return nil }
            return EditorCursor(anchor: start.offset, head: end.offset)
        }
        return EditorCursors(cursors.isEmpty ? lines.map { EditorCursor(at: contentEnd($0)) } : cursors)
    }
    /// The box with its moving corner a step away, within the text.
    public func moved(_ box: EditorBox, lines: Int = 0, columns: Int = 0) -> EditorBox {
        var box = box
        box.to.line = min(max(0, box.to.line + lines), lineCount - 1)
        let from = min(box.from.line, box.to.line), to = min(max(box.from.line, box.to.line), from + EditorCursors.limit)
        // No further right than its longest line.
        let widest = columns > 0 ? (from...to).map { corner(at: contentEnd($0)).column }.max() ?? 0 : .max
        box.to.column = max(0, columns > 0 ? min(box.to.column + columns, max(widest, box.to.column)) : box.to.column + columns)
        return box
    }
}

/// A box selection: from the corner it began at to the one that moves.
public struct EditorBox: Equatable, Sendable {
    public struct Corner: Equatable, Sendable {
        /// From 0.
        public var line: Int
        public var column: Int
        public init(line: Int, column: Int) { self.line = line; self.column = column }
    }
    public var from: Corner
    public var to: Corner
    public init(from: Corner, to: Corner) { self.from = from; self.to = to }
}
