import Foundation
import Testing
@testable import AtlasCore

// HL1: keeping HL0's byte spans in step with an edited text, and mapping them to the
// text view's UTF-16 ranges.

/// A deterministic generator (tests repeat exactly).
private struct Seeded {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(max(1, bound)))
    }
}
private let pieces = ["a", "let ", "é", "😀", "\r\n", "\n", "漢字", "x = 1", "👍🏽", "\t", "\"s\""]

private func bytes(_ text: NSString, _ unit: Int) -> Int { (text.substring(to: unit) as String).utf8.count }

@Test func byteIndexMatchesUTF8AcrossEdits() {
    var random = Seeded(state: 7)
    let storage = NSMutableString(string: (0..<300).map { pieces[$0 % pieces.count] }.joined())
    var index = UTF8OffsetIndex(storage, step: 16)
    #expect(index.byteLength == (storage as String).utf8.count && index.length == storage.length)
    for _ in 0..<400 {
        // An edit at a character boundary: replace up to a few characters with a piece.
        let text = storage as String
        let characters = Array(text)
        let at = random.next(characters.count + 1), count = min(random.next(4), characters.count - at)
        let prefix = String(characters[0..<at]), removed = String(characters[at..<(at + count)])
        let inserted = random.next(3) == 0 ? "" : pieces[random.next(pieces.count)]
        let location = (prefix as NSString).length, oldLength = (removed as NSString).length
        storage.replaceCharacters(in: NSRange(location: location, length: oldLength), with: inserted)
        let newLength = (inserted as NSString).length
        let edit = index.update(in: storage, editedRange: NSRange(location: location, length: newLength), changeInLength: newLength - oldLength)
        #expect(edit == ByteEdit(location: prefix.utf8.count, removed: removed.utf8.count, inserted: inserted.utf8.count))
        #expect(index.byteLength == (storage as String).utf8.count && index.length == storage.length)
    }
    // Every character boundary maps to its byte offset.
    var unit = 0
    for character in storage as String {
        #expect(index.byteOffset(ofUnit: unit, in: storage) == bytes(storage, unit))
        unit += (String(character) as NSString).length
    }
    #expect(index.byteLength == UTF8OffsetIndex(storage, step: 16).byteLength)
    // Checkpoints never fall inside a surrogate pair.
    for checkpoint in index.units where checkpoint > 0 && checkpoint < storage.length {
        let unit = storage.character(at: checkpoint)
        #expect(!(unit >= 0xDC00 && unit <= 0xDFFF))
    }
}

@Test func byteIndexRebuildsOnArgumentsThatDontFit() {
    let storage = NSMutableString(string: "héllo")
    var index = UTF8OffsetIndex(storage, step: 2)
    storage.append(" wörld")
    // A wrong change in length: rebuilt, no edit.
    #expect(index.update(in: storage, editedRange: NSRange(location: 5, length: 6), changeInLength: 2) == nil)
    #expect(index.byteLength == (storage as String).utf8.count)
}

/// A plain reference for `SyntaxSpanStore.apply`.
private func naive(_ spans: [HighlightSpan], _ edit: ByteEdit) -> [HighlightSpan] {
    let oldEnd = edit.location + edit.removed, delta = edit.inserted - edit.removed
    return spans.compactMap { span in
        if span.end <= edit.location { return span }
        if span.start >= oldEnd { return HighlightSpan(start: span.start + delta, end: span.end + delta, kind: span.kind) }
        return nil
    }
}

@Test func spansShiftAndDropOnEdits() {
    let kinds = HighlightClass.allCases
    var random = Seeded(state: 11)
    var spans: [HighlightSpan] = []
    var at = 0
    for index in 0..<2_000 {
        at += random.next(4)
        let length = 1 + random.next(6)
        spans.append(HighlightSpan(start: at, end: at + length, kind: kinds[index % kinds.count]))
        at += length
    }
    var store = SyntaxSpanStore(spans)
    var reference = spans
    var total = at + 10
    for step in 0..<1_500 {
        // Mostly typing near one place, sometimes elsewhere (the gap moves both ways).
        let location = step % 50 == 0 ? random.next(total) : min(total, max(0, (reference.dropFirst(reference.count / 2).first?.start ?? 0) + random.next(20) - 10))
        let removed = random.next(3) == 0 ? min(random.next(12), total - location) : 0
        let inserted = random.next(4) == 0 ? 0 : 1 + random.next(5)
        let edit = ByteEdit(location: location, removed: removed, inserted: inserted)
        store.apply(edit)
        reference = naive(reference, edit)
        total += inserted - removed
        if step % 100 == 0 { #expect(store.spans == reference) }
    }
    #expect(store.spans == reference)
    // A query sees the shifted spans that hold bytes in a range, in order.
    if let middle = reference.dropFirst(reference.count / 2).first {
        var seen: [HighlightSpan] = []
        store.forEach(overlapping: middle.start, middle.start + 40) { seen.append(HighlightSpan(start: $0, end: $1, kind: $2)) }
        #expect(seen == reference.filter { $0.end > middle.start && $0.start < middle.start + 40 })
    }
}

@Test func spansAtAnEditsEdges() {
    // "let x" with `let` [0,3) and `x` [4,5).
    var store = SyntaxSpanStore([HighlightSpan(start: 0, end: 3, kind: .keyword), HighlightSpan(start: 4, end: 5, kind: .variable)])
    // Typing right after `let`: it stays, `x` moves.
    store.apply(ByteEdit(location: 3, removed: 0, inserted: 2))
    #expect(store.spans == [HighlightSpan(start: 0, end: 3, kind: .keyword), HighlightSpan(start: 6, end: 7, kind: .variable)])
    // Typing inside `let`: it is dropped (plain until highlighted again).
    store.apply(ByteEdit(location: 1, removed: 0, inserted: 1))
    #expect(store.spans == [HighlightSpan(start: 7, end: 8, kind: .variable)])
    // A multibyte replacement over `x` (1 byte → é, 2 bytes): dropped.
    store.apply(ByteEdit(location: 7, removed: 1, inserted: 2))
    #expect(store.spans.isEmpty && store.count == 2)
}

@Test func byteOrderMarkMovesSpansBack() {
    // HL0 counts the mark's 3 bytes; the editor shows the text without it.
    let store = SyntaxSpanStore([HighlightSpan(start: 3, end: 6, kind: .keyword), HighlightSpan(start: 7, end: 9, kind: .number)], skippingBytes: 3)
    #expect(store.spans == [HighlightSpan(start: 0, end: 3, kind: .keyword), HighlightSpan(start: 4, end: 6, kind: .number)])
    // Out of order or empty spans are dropped.
    let odd = SyntaxSpanStore([HighlightSpan(start: 5, end: 9, kind: .string), HighlightSpan(start: 2, end: 4, kind: .number)])
    #expect(odd.spans == [HighlightSpan(start: 5, end: 9, kind: .string)])
}

private func mapped(_ text: String, _ spans: [HighlightSpan], range: NSRange? = nil) -> [String] {
    let string = text as NSString
    let range = range ?? NSRange(location: 0, length: string.length)
    let start = bytes(string, range.location)
    var result: [String] = []
    let end = SyntaxSpanMapping.ranges(in: string, range: range, byteStart: start, spans: SyntaxSpanStore(spans)) { part, kind in
        result.append("\(kind.rawValue):\(string.substring(with: part))")
    }
    #expect(end == bytes(string, NSMaxRange(range)))
    return result
}

@Test func spansMapToUTF16() {
    // ASCII: one unit per byte.
    #expect(mapped("let x = 1\n", [HighlightSpan(start: 0, end: 3, kind: .keyword), HighlightSpan(start: 8, end: 9, kind: .number)])
            == ["keyword:let", "number:1"])
    // é is 2 bytes and 1 unit; 😀 is 4 bytes and 2 units; 👍🏽 8 bytes and 4 units.
    let text = "s = \"é😀\" // 👍🏽 ok\r\nlet y\n"
    let utf8 = Array(text.utf8)
    func span(_ needle: String, _ kind: HighlightClass) -> HighlightSpan {
        let bytes = Array(needle.utf8)
        let start = (0...(utf8.count - bytes.count)).first { Array(utf8[$0..<($0 + bytes.count)]) == bytes }!
        return HighlightSpan(start: start, end: start + bytes.count, kind: kind)
    }
    let spans = [span("\"é😀\"", .string), span("// 👍🏽 ok", .comment), span("let", .keyword), span("y", .variable)]
    #expect(mapped(text, spans) == ["string:\"é😀\"", "comment:// 👍🏽 ok", "keyword:let", "variable:y"])
    // Part of the text: spans clipped to it (the second line only; CRLF counted).
    let second = (text as NSString).range(of: "let y")
    #expect(mapped(text, spans, range: NSRange(location: second.location - 1, length: 4)) == ["keyword:let"])
    // Starting inside the comment (after the emoji): its tail.
    let ok = (text as NSString).range(of: " ok")
    #expect(mapped(text, spans, range: NSRange(location: ok.location, length: 3)) == ["comment: ok"])
}

@Test func spanCountStopsAtItsLimit() {
    var store = SyntaxSpanStore((0..<50).map { HighlightSpan(start: $0 * 3, end: $0 * 3 + 2, kind: $0 % 2 == 0 ? .keyword : .variable) })
    #expect(store.count(overlapping: 0, 150, limit: 100) { _ in true } == 50)
    #expect(store.count(overlapping: 0, 150, limit: 100) { $0 == .keyword } == 25)
    #expect(store.count(overlapping: 0, 150, limit: 10) { _ in true } == 10)
    // A range's spans only; dropped ones don't count.
    #expect(store.count(overlapping: 30, 60, limit: 100) { _ in true } == 10)
    store.apply(ByteEdit(location: 31, removed: 0, inserted: 1))
    #expect(store.count(overlapping: 30, 61, limit: 100) { _ in true } == 9)
}
