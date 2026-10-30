import CoreFoundation
import Foundation

// HL1: colouring an open document with HL0's spans. The runtime counts bytes of UTF-8;
// the text view counts UTF-16 units. These pure parts keep the two in step while the
// user types: where each part of the text starts in bytes (`UTF8OffsetIndex`, kept up
// to date from each edit), the spans moved by each edit (`SyntaxSpanStore`), and the
// spans of a stretch of text as UTF-16 ranges (`SyntaxSpanMapping`).

/// One edit in bytes of UTF-8: `removed` bytes at `location` became `inserted` bytes.
public struct ByteEdit: Equatable, Sendable {
    public let location: Int
    public let removed: Int
    public let inserted: Int
    public init(location: Int, removed: Int, inserted: Int) {
        self.location = location; self.removed = removed; self.inserted = inserted
    }
}

public enum UTF8Count {
    /// The UTF-8 bytes of `range` of `text` (Core Foundation's converter, optimised even
    /// in a Debug build). An unpaired surrogate counts one byte.
    public static func bytes(in text: NSString, range: NSRange) -> Int {
        guard range.length > 0 else { return 0 }
        var used: CFIndex = 0
        _ = CFStringGetBytes(text as CFString, CFRange(location: range.location, length: range.length),
                             CFStringBuiltInEncodings.UTF8.rawValue, 0x3F, false, nil, 0, &used)
        return used
    }
}

/// Where the text's UTF-16 units fall in its UTF-8 bytes: a checkpoint about every
/// `step` units (never inside a surrogate pair), and the end. Built once when a
/// document gets spans; each edit recounts only from the checkpoint before it to the
/// first one after it and shifts the rest (a few hundred entries for 2 MiB).
public struct UTF8OffsetIndex: Equatable, Sendable {
    /// Units between checkpoints (tests use fewer).
    public let step: Int
    /// Checkpoints, ascending; the first is (0, 0). The end is `length`/`byteLength`.
    public private(set) var units: [Int] = [0]
    public private(set) var bytes: [Int] = [0]
    public private(set) var length = 0
    public private(set) var byteLength = 0

    public init() { step = 4096 }
    public init(_ text: NSString, step: Int = 4096) {
        self.step = max(2, step)
        length = text.length
        var unit = 0, byte = 0
        while true {
            let next = boundary(in: text, after: unit, limit: length)
            byte += UTF8Count.bytes(in: text, range: NSRange(location: unit, length: next - unit))
            unit = next
            guard unit < length else { break }
            units.append(unit); bytes.append(byte)
        }
        byteLength = byte
    }

    /// A checkpoint `step` units after `unit` (one more past a surrogate pair's first
    /// half), or `limit`.
    private func boundary(in text: NSString, after unit: Int, limit: Int) -> Int {
        var next = unit + step
        guard next < limit else { return limit }
        let high = text.character(at: next - 1)
        if high >= 0xD800, high <= 0xDBFF { next += 1 }
        return min(next, limit)
    }

    /// The last checkpoint at or before `unit`.
    private func checkpoint(atOrBefore unit: Int) -> Int {
        var low = 0, high = units.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if units[mid] <= unit { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The byte offset of a UTF-16 offset of `text` (the text this index describes).
    public func byteOffset(ofUnit unit: Int, in text: NSString) -> Int {
        guard unit > 0 else { return 0 }
        guard unit < length else { return byteLength }
        let index = checkpoint(atOrBefore: unit)
        return bytes[index] + UTF8Count.bytes(in: text, range: NSRange(location: units[index], length: unit - units[index]))
    }

    /// After an edit of `text` (already edited), with `NSTextStorage`'s arguments: the
    /// edit in bytes. Nil when the arguments don't fit what the index describes (it is
    /// then built again from the text, and the caller drops what depended on it).
    public mutating func update(in text: NSString, editedRange: NSRange, changeInLength delta: Int) -> ByteEdit? {
        let location = editedRange.location, newLength = editedRange.length
        let oldEnd = location + newLength - delta
        guard location >= 0, newLength >= 0, oldEnd >= location, oldEnd <= length, length + delta == text.length else {
            self = UTF8OffsetIndex(text, step: step)
            return nil
        }
        let before = checkpoint(atOrBefore: location)
        // The first checkpoint after `before` at or past the edit's old end (or the end).
        var after = before + 1
        while after < units.count, units[after] < oldEnd { after += 1 }
        let oldTargetUnit = after < units.count ? units[after] : length
        let oldTargetByte = after < units.count ? bytes[after] : byteLength
        let newTargetUnit = oldTargetUnit + delta
        // Recount from `before` to the target in the edited text, with fresh checkpoints.
        var freshUnits: [Int] = [], freshBytes: [Int] = []
        var unit = units[before], byte = bytes[before]
        while unit < newTargetUnit {
            let next = boundary(in: text, after: unit, limit: newTargetUnit)
            byte += UTF8Count.bytes(in: text, range: NSRange(location: unit, length: next - unit))
            unit = next
            if unit < newTargetUnit { freshUnits.append(unit); freshBytes.append(byte) }
        }
        let byteDelta = byte - oldTargetByte
        let start = bytes[before] + UTF8Count.bytes(in: text, range: NSRange(location: units[before], length: location - units[before]))
        let inserted = UTF8Count.bytes(in: text, range: editedRange)
        units.replaceSubrange((before + 1)..<after, with: freshUnits)
        bytes.replaceSubrange((before + 1)..<after, with: freshBytes)
        let shifted = before + 1 + freshUnits.count
        if shifted < units.count {
            for index in shifted..<units.count { units[index] += delta; bytes[index] += byteDelta }
        }
        length += delta
        byteLength += byteDelta
        return ByteEdit(location: start, removed: inserted - byteDelta, inserted: inserted)
    }
}

/// HL0's spans of a document, in bytes of the text shown (a file's byte order mark
/// left out), moved by each edit: spans after it shift by its byte delta, spans it
/// touches are dropped (that text shows plain until highlighted again). Shifting is
/// lazy (a gap, as in a gap buffer): spans past `gap` owe `gapDelta`, so typing in one
/// place costs a binary search, not a pass over 100,000 spans.
public struct SyntaxSpanStore: Sendable {
    struct Entry: Sendable {
        var start: Int
        var end: Int
        let kind: HighlightClass
    }
    private var entries: [Entry] = []
    private var gap = 0
    private var gapDelta = 0

    public init() {}
    /// Spans with byte offsets into a text whose first `skip` bytes aren't shown (a
    /// UTF-8 byte order mark, 3 bytes): they move back by `skip`; a span in those bytes
    /// is dropped. Spans out of order or empty are dropped too.
    public init(_ spans: [HighlightSpan], skippingBytes skip: Int = 0) {
        entries.reserveCapacity(spans.count)
        var previousEnd = 0
        for span in spans {
            let start = max(0, span.start - skip), end = span.end - skip
            guard end > start, start >= previousEnd else { continue }
            entries.append(Entry(start: start, end: end, kind: span.kind))
            previousEnd = end
        }
    }

    /// Stored spans, dropped ones included (they hold no bytes).
    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }

    private func start(_ index: Int) -> Int { entries[index].start + (index >= gap ? gapDelta : 0) }
    private func end(_ index: Int) -> Int { entries[index].end + (index >= gap ? gapDelta : 0) }
    /// The first span whose end is past `offset` (ends never decrease).
    private func firstEnding(after offset: Int) -> Int {
        var low = 0, high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if end(mid) > offset { high = mid } else { low = mid + 1 }
        }
        return low
    }
    private func firstStarting(atOrAfter offset: Int) -> Int {
        var low = 0, high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if start(mid) >= offset { high = mid } else { low = mid + 1 }
        }
        return low
    }
    private mutating func moveGap(to index: Int) {
        defer { gap = index }
        guard gapDelta != 0 else { return }
        if index > gap {
            for i in gap..<index { entries[i].start += gapDelta; entries[i].end += gapDelta }
        } else if index < gap {
            for i in index..<gap { entries[i].start -= gapDelta; entries[i].end -= gapDelta }
        }
    }

    /// Moves the spans for an edit of the text.
    public mutating func apply(_ edit: ByteEdit) {
        guard !entries.isEmpty else { return }
        let location = edit.location, oldEnd = edit.location + edit.removed
        let delta = edit.inserted - edit.removed
        // Spans ending at or before the edit stay; spans starting at or after its old end
        // shift; the ones between overlap it (for an insertion: hold it strictly inside).
        let first = firstEnding(after: location)
        let shifted = max(first, firstStarting(atOrAfter: oldEnd))
        moveGap(to: shifted)
        if first < shifted {
            for index in first..<shifted {
                entries[index] = Entry(start: location, end: location, kind: entries[index].kind)
            }
        }
        gapDelta += delta
        if gapDelta != 0, gap == entries.count { gapDelta = 0 }
    }

    /// The spans holding bytes in `lower..<upper`, in order, with their full extent.
    public func forEach(overlapping lower: Int, _ upper: Int, _ body: (Int, Int, HighlightClass) -> Void) {
        guard lower < upper else { return }
        var index = firstEnding(after: lower)
        while index < entries.count {
            let spanStart = start(index)
            guard spanStart < upper else { return }
            let spanEnd = end(index)
            if spanEnd > spanStart { body(spanStart, spanEnd, entries[index].kind) }
            index += 1
        }
    }

    /// How many spans holding bytes in `lower..<upper` satisfy `counted`, stopping at
    /// `limit` (so a dense line costs at most `limit` steps past its first span).
    public func count(overlapping lower: Int, _ upper: Int, limit: Int, where counted: (HighlightClass) -> Bool) -> Int {
        guard lower < upper, limit > 0 else { return 0 }
        var index = firstEnding(after: lower), found = 0
        while index < entries.count, found < limit {
            let spanStart = start(index)
            guard spanStart < upper else { break }
            if end(index) > spanStart, counted(entries[index].kind) { found += 1 }
            index += 1
        }
        return found
    }

    /// Every span still holding bytes (tests).
    public var spans: [HighlightSpan] {
        var result: [HighlightSpan] = []
        forEach(overlapping: 0, Int.max) { result.append(HighlightSpan(start: $0, end: $1, kind: $2)) }
        return result
    }
}

/// HL0's spans of a stretch of text as UTF-16 ranges, for the text view.
public enum SyntaxSpanMapping {
    /// Calls `body` with each span's part inside `range` of `text` (whose first unit
    /// starts at byte `byteStart`), as a UTF-16 range, in order. Returns the byte offset
    /// of the range's end.
    @discardableResult
    public static func ranges(in text: NSString, range: NSRange, byteStart: Int, spans: SyntaxSpanStore,
                              _ body: (NSRange, HighlightClass) -> Void) -> Int {
        guard range.length > 0 else { return byteStart }
        let byteEnd = byteStart + UTF8Count.bytes(in: text, range: range)
        guard !spans.isEmpty else { return byteEnd }
        var parts: [(start: Int, end: Int, kind: HighlightClass)] = []
        spans.forEach(overlapping: byteStart, byteEnd) { start, end, kind in
            parts.append((max(start, byteStart), min(end, byteEnd), kind))
        }
        guard !parts.isEmpty else { return byteEnd }
        if byteEnd - byteStart == range.length {
            // ASCII only: one byte per unit.
            for part in parts {
                body(NSRange(location: range.location + part.start - byteStart, length: part.end - part.start), part.kind)
            }
            return byteEnd
        }
        // Walk the units, counting bytes as `UTF8Count` does: a surrogate pair is 4, an
        // unpaired surrogate 1.
        var units = [UInt16](repeating: 0, count: range.length)
        units.withUnsafeMutableBufferPointer { text.getCharacters($0.baseAddress!, range: range) }
        var byte = byteStart
        var next = 0
        var openedAt: Int?
        var unit = 0
        while unit <= range.length, next < parts.count {
            // Boundaries fall between characters: `unit` is never a pair's second half.
            while next < parts.count {
                let part = parts[next]
                if openedAt == nil {
                    guard byte >= part.start else { break }
                    openedAt = unit
                }
                guard byte >= part.end || unit == range.length else { break }
                let from = openedAt!
                if unit > from { body(NSRange(location: range.location + from, length: unit - from), part.kind) }
                openedAt = nil
                next += 1
            }
            guard unit < range.length else { break }
            let value = units[unit]
            if value < 0x80 { byte += 1; unit += 1 }
            else if value < 0x800 { byte += 2; unit += 1 }
            else if value >= 0xD800, value <= 0xDBFF, unit + 1 < range.length, units[unit + 1] >= 0xDC00, units[unit + 1] <= 0xDFFF {
                byte += 4; unit += 2
            } else if value >= 0xD800, value <= 0xDFFF { byte += 1; unit += 1 }
            else { byte += 3; unit += 1 }
        }
        return byteEnd
    }
}
