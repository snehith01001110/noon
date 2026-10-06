import AppKit
import CoreText
import Testing
@testable import SwiftTerm

@Suite(.serialized)
@MainActor
struct TerminalConcealTests {
    private func view(_ text: String) -> TerminalView {
        _ = NSApplication.shared
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400),
            font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.feed(text: text)
        return view
    }

    private func rendered(_ view: TerminalView) throws -> ViewLineInfo {
        let terminal = view.getTerminal()
        return view.buildAttributedString(row: 0, line: try #require(terminal.getLine(row: 0)),
            cols: terminal.getDims().cols)
    }

    @Test func concealOmitsUnicodeCustomGlyphsAndDecorationsWithoutChangingBuffer() throws {
        let view = view("\u{1b}[8;4;9mH日本e\u{301}█─\u{e0b0}\u{1b}[28mR")
        let result = try rendered(view)
        #expect(result.segments.map { $0.attributedString.string }.joined()
            .trimmingCharacters(in: .whitespaces) == "R")
        let following = try #require(result.segments.first { $0.attributedString.string.contains("R") })
        let offset = (following.attributedString.string as NSString).range(of: "R").location
        #expect(following.column + following.cellOrdinal(forUTF16: offset) * following.columnWidth == 9)
        #expect(result.blockElements.isEmpty && result.boxDrawings.isEmpty && result.powerlineGlyphs.isEmpty)
        #expect(result.kittyPlaceholders.isEmpty)
        for segment in result.segments {
            segment.attributedString.enumerateAttributes(in: NSRange(location: 0,
                length: segment.attributedString.length)) { attributes, range, _ in
                if segment.attributedString.attributedSubstring(from: range).string.contains("R") { return }
                #expect(attributes[.underlineStyle] == nil)
                #expect(attributes[.strikethroughStyle] == nil)
            }
        }
        let line = try #require(view.getTerminal().getLine(row: 0))
        #expect(view.getTerminal().getCharacter(for: line[0]) == "H")
        #expect(line[1].width == 2 && line[3].width == 2)
        #expect(line[0].attribute.style.contains(.invisible))
    }

    @Test func selectionInverseAndLinksKeepConcealedCellsBlankAndRevealRestoresText() throws {
        let view = view("\u{1b}[7;8;4;9m\u{1b}]8;;https://example.invalid\u{1b}\\HIDE\u{1b}]8;;\u{1b}\\")
        view.selection?.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 0))
        let concealed = try rendered(view)
        #expect(concealed.segments.allSatisfy { $0.attributedString.string.allSatisfy { $0 == " " } })
        let line = try #require(view.getTerminal().getLine(row: 0))
        let attributes = try #require(view.getAttributes(line[0].attribute, withUrl: true))
        #expect(attributes[.underlineStyle] == nil && attributes[.strikethroughStyle] == nil)
        #expect(attributes[.backgroundColor] != nil)
        view.feed(text: "\u{1b}[28m\rSHOW")
        let revealed = try rendered(view)
        #expect(revealed.segments.map { $0.attributedString.string }.joined().hasPrefix("SHOW"))
        #expect(view.getTerminal().getLine(row: 0)?[0].attribute.style.contains(.invisible) == false)
    }

    @Test func blockCursorDoesNotRevealConcealedOrdinaryOrPowerlineGlyphs() throws {
        let view = view("\u{1b}[8mH\u{e0b0}\u{1b}[28m")
        let line = try #require(view.getTerminal().getLine(row: 0))
        let caret = CaretView(frame: CGRect(x: 0, y: 0, width: 12, height: 20),
            cursorStyle: .steadyBlock, terminal: view)
        for column in 0..<2 {
            caret.setText(ch: line[column])
            #expect(caret.powerlineCodePoint == nil)
            #expect(CTLineGetImageBounds(try #require(caret.ctline), nil).isEmpty)
        }
        view.feed(text: "\r\u{1b}[28mH")
        caret.setText(ch: line[0])
        #expect(!CTLineGetImageBounds(try #require(caret.ctline), nil).isEmpty)
    }
}
