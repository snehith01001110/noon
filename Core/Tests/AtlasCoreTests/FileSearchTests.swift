import Foundation
import Testing
@testable import AtlasCore

/// FF1: Find in Files' reply and where its matches are, in a preview and in a file.
struct FileSearchTests {
    @Test func replyDecodesWithItsStopAndSkippedFiles() throws {
        let json = """
        {"root_path":"/r","files":[{"id":"YS50cw==","path":"a.ts","line_count":3,
          "lines":[{"line":2,"preview_start":4,"preview":"let needle = 1","ranges":[[8,14]]}]}],
         "file_count":1,"line_count":3,"searched":40,"skipped":{"binary":2,"too_large":1,"unreadable":0},
         "truncated":true,"stopped":"limit","observed_at":7}
        """
        let result = try JSONDecoder().decode(FileSearchResult.self, from: Data(json.utf8))
        #expect(result.files.first?.lines.first?.firstMatch == 8..<14)
        #expect(result.stopped == .limit)
        let skipped = try JSONDecoder().decode(FileSearchResult.Skipped.self, from: Data(#"{"binary":2,"too_large":1,"unreadable":0}"#.utf8))
        #expect(result.skipped == skipped)
        #expect(result.shownLines == 1)
        // A complete search, and a reason a later runtime adds.
        let whole = try JSONDecoder().decode(FileSearchResult.self, from: Data(json.replacingOccurrences(of: #""stopped":"limit""#, with: #""stopped":null"#).utf8))
        #expect(whole.stopped == nil)
        let later = try JSONDecoder().decode(FileSearchResult.self, from: Data(json.replacingOccurrences(of: #""stopped":"limit""#, with: #""stopped":"memory""#).utf8))
        #expect(later.stopped == .other)
    }

    @Test func previewMatchesAreUTF16RangesOfThePreview() {
        // "é" is two bytes and one UTF-16 unit; "😀" four bytes and two units.
        let line = FileSearchResult.Line(line: 1, previewStart: 2, preview: "é😀needle x", ranges: [[8, 14], [15, 16], [40, 44]])
        let preview = line.preview as NSString
        #expect(line.previewMatches.map { preview.substring(with: $0) } == ["needle", "x"])
        // A match that starts before the preview (cut by its window) shows its visible part.
        let cut = FileSearchResult.Line(line: 1, previewStart: 10, preview: "dle tail", ranges: [[7, 13]])
        #expect(cut.previewMatches.map { (cut.preview as NSString).substring(with: $0) } == ["dle"])
        #expect(FileSearchResult.Line(line: 1, previewStart: 0, preview: "x", ranges: [[2, 1]]).firstMatch == nil)
    }

    @Test func locationCountsNewlinesAsTheRuntimeDoes() throws {
        let text = "first\r\nsé needle\nthird\u{2028}still third needle\n" as NSString
        let second = try #require(FileSearchLocation.range(in: text, line: 2, bytes: 4..<10))
        #expect(text.substring(with: second) == "needle")
        // U+2028 breaks a line for the editor, not for the search's numbering.
        let third = try #require(FileSearchLocation.range(in: text, line: 3, bytes: 20..<26))
        #expect(text.substring(with: third) == "needle")
        // Past the line's end: clamped to it; past the file's end: nothing.
        let clamped = try #require(FileSearchLocation.range(in: text, line: 1, bytes: 3..<50))
        #expect(text.substring(with: clamped) == "st")
        // The empty line after the last line end is line 4.
        #expect(FileSearchLocation.range(in: text, line: 4, bytes: 0..<0)?.length == 0)
        #expect(FileSearchLocation.range(in: text, line: 5, bytes: 0..<1) == nil)
        #expect(FileSearchLocation.range(in: text, line: 0, bytes: 0..<1) == nil)
    }

    @Test func bytesInsideACharacterRoundDown() {
        #expect(FileSearchLocation.utf16Offset(ofByte: 1, in: "é") == 0)
        #expect(FileSearchLocation.utf16Offset(ofByte: 2, in: "éa") == 1)
        #expect(FileSearchLocation.utf16Offset(ofByte: 4, in: "😀a") == 2)
        #expect(FileSearchLocation.utf16Offset(ofByte: 99, in: "ab") == 2)
    }

    @Test func optionsSayWhatTheRuntimeTakes() {
        var options = FileSearchOptions(text: "x", regex: true, include: "*.ts")
        #expect(options.isSearchable)
        #expect(options.params(root: .project("p"), limit: 5) == .object([
            "root": .object(["project": .string("p")]), "query": .string("x"), "regex": .bool(true),
            "case_sensitive": .bool(false), "whole_word": .bool(false), "include": .string("*.ts"), "exclude": .string(""),
            "limit": .number(5)]))
        for text in ["", "a\0b", String(repeating: "é", count: 513)] {
            options.text = text
            #expect(!options.isSearchable, Comment(rawValue: text))
        }
    }
}
