import Foundation
import Testing
@testable import AtlasCore

/// PV1: which panes show, where links lead, and how the panes scroll together.
struct PreviewLayoutTests {
    @Test func theSwitchFollowsTheWidthAndKeepsBothChoices() {
        func shown(_ wide: PreviewChoice, _ narrow: PreviewChoice, _ width: Double, _ revealing: Bool = false) -> PreviewChoice {
            PreviewLayout.shown(wide: wide, narrow: narrow, width: width, revealing: revealing)
        }
        #expect(shown(.both, .preview, 760) == .both && shown(.both, .preview, 759) == .preview)
        #expect(shown(.both, .source, 500) == .source && shown(.preview, .source, 900) == .preview)
        // A line to show needs the source.
        #expect(shown(.preview, .preview, 900, true) == .both && shown(.both, .preview, 500, true) == .source)
        #expect(shown(.source, .preview, 900, true) == .source)
        #expect(PreviewLayout.offered(width: 900) == [.source, .both, .preview] && PreviewLayout.offered(width: 500) == [.source, .preview])
    }

    @Test func previewedFilesAreKnownByName() {
        #expect(PreviewedText(path: "docs/A.MD") == .markdown && PreviewedText(path: "a/logo.svg") == .svg)
        #expect(PreviewedText(path: "md") == nil && PreviewedText(path: "a.txt") == nil)
    }

    @Test func linksLeadOnlyToFilesHeadingsTheWebAndMail() {
        func lead(_ text: String, from file: String = "docs/guide/A.md") -> PreviewReference { PreviewReference(text, in: Array(file.utf8)) }
        func file(_ path: String, _ anchor: String? = nil, _ line: Int? = nil) -> PreviewReference { .file(path: Array(path.utf8), anchor: anchor, line: line) }
        #expect(lead("B.md") == file("docs/guide/B.md") && lead("./x/../B.md#Part-2") == file("docs/guide/B.md", "Part-2"))
        #expect(lead("../../README.md") == file("README.md") && lead("/README.md") == file("README.md") && lead("..") == file("docs"))
        #expect(lead("My%20File.md") == file("docs/guide/My File.md") && lead("a.png?raw=true") == file("docs/guide/a.png"))
        #expect(lead("../src/a.rs#L12-L20") == file("docs/src/a.rs", nil, 12) && lead("README.md:12", from: "A.md") == file("README.md", nil, 12))
        #expect(lead("#top") == .anchor("top"))
        #expect(lead("https://example.com/a?b#c") == .web(URL(string: "https://example.com/a?b#c")!))
        #expect(lead("//cdn.example.com/a.png") == .web(URL(string: "https://cdn.example.com/a.png")!))
        #expect(lead("mailto:a@example.com") == .web(URL(string: "mailto:a@example.com")!))
        // Out of the root, another scheme, a broken escape, a control character.
        for bad in ["../../../etc/passwd", "file:///etc/passwd", "javascript:alert(1)", "vscode://x", "x-apple.systempreferences:a", "data:image/png;base64,AA",
                    "%zz", "a%00b", "https:///a", "tel:1", "", "a\u{1}b"] {
            if case .refused = lead(bad) { continue }
            Issue.record("\(bad) leads to \(lead(bad))")
        }
        // An escaped `..` is no way out either.
        #expect(lead("%2e%2e/%2e%2e/%2e%2e/etc") == .refused("%2e%2e/%2e%2e/%2e%2e/etc"))
    }

    @Test func thePanesMeetAtTheSameLine() {
        let map = PreviewScrollMap(points: [(1, 0), (5, 100), (3, 120), (9, 90), (11, 400)], endLine: 21, endOffset: 1000)
        #expect(map.lines == [1, 5, 11, 21], "a line or offset that goes back is left out")
        #expect(map.offset(line: 3) == 50 && map.offset(line: 16) == 700)
        #expect(map.line(offset: 50) == 3 && map.line(offset: 700) == 16)
        #expect(map.offset(line: -4) == 0 && map.offset(line: 99) == 1000 && map.line(offset: .nan) == 1)
        let empty = PreviewScrollMap(points: [], endLine: 1, endOffset: 0)
        #expect(empty.offset(line: 5) == 0 && empty.line(offset: 5) == 1)
    }
}
