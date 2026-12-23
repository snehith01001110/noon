import Foundation
import Testing
@testable import AtlasCore

/// PV1: a Markdown file read into the preview's blocks.
struct MarkdownPageTests {
    private func page(_ text: String) -> MarkdownPage { MarkdownPage(markdown: text) }
    private func kinds(_ page: MarkdownPage) -> [String] {
        page.blocks.map {
            switch $0.kind {
            case .paragraph: "p"
            case .heading(let level, _): "h\(level)"
            case .code: "code"
            case .table: "table"
            case .rule: "rule"
            case .frontMatter: "yaml"
            }
        }
    }

    @Test func blocksKeepTheirSourceLines() {
        let page = page("# Title\n\nOne\ntwo.\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\n---\n\nEnd\n")
        #expect(kinds(page) == ["h1", "p", "code", "rule", "p"])
        #expect(page.blocks.map(\.lines.lowerBound) == [1, 3, 6, 10, 14])
        #expect(page.blocks[1].plainText == "One two.")
        #expect(page.blocks[2].kind == .code(language: "swift"))
        #expect(page.blocks[2].plainText == "let a = 1\n\nlet b = 2")
    }

    @Test func aYAMLHeaderIsNotAHeading() {
        let page = page("---\nname: a-skill\ndescription: Does it.\n---\n\n# Title\n")
        #expect(kinds(page) == ["yaml", "h1"])
        #expect(page.blocks[0].plainText == "name: a-skill\ndescription: Does it.")
        #expect(page.blocks[0].lines == 1...4 && page.blocks[1].lines.lowerBound == 6)
        // Two rules around prose stay rules; a header that never ends is text.
        #expect(kinds(self.page("---\n\nJust prose.\n\n---\n")) == ["rule", "p", "rule"])
        #expect(kinds(self.page("---\nname: x\n")).first == "rule")
    }

    @Test func listsNestAndMarkOnlyTheirFirstBlock() {
        let page = page("- [ ] todo\n- [x] done\n  1. one\n\n     more of one\n  2. two\n- plain\n")
        #expect(page.blocks.map(\.marker) == [.task(done: false), .task(done: true), .number(1), nil, .number(2), .bullet])
        #expect(page.blocks.map(\.plainText) == ["todo", "done", "one", "more of one", "two", "plain"])
        #expect(page.blocks.map(\.containers.count) == [1, 1, 2, 2, 2, 1])
        #expect(page.blocks[2].containers == page.blocks[3].containers, "one item")
    }

    @Test func inlineStylesLinksAndImages() {
        let page = page("**b** *i* `c` ~~s~~ [site](https://example.com/a) ![A logo](img/logo.png) line  \nbreak")
        let text = page.blocks[0].text
        #expect(text.first { $0.text == "b" }?.style == .bold && text.first { $0.text == "i" }?.style == .italic)
        #expect(text.first { $0.text == "c" }?.style == .code && text.first { $0.text == "s" }?.style == .strikethrough)
        #expect(text.first { $0.text == "site" }?.link == "https://example.com/a")
        #expect(text.first { $0.image != nil } == MarkdownInline("A logo", image: MarkdownImage(source: "img/logo.png")))
        #expect(page.images == ["img/logo.png"])
        #expect(page.blocks[0].plainText.contains("\u{2028}break"))
    }

    @Test func tablesKeepEmptyCellsAndAlignment() throws {
        let page = page("| a | b | c |\n|:--|:-:|--:|\n| 1 |  | `3` |\n| 4 | 5 | 6 |\n")
        guard case .table(let table) = page.blocks[0].kind else { Issue.record("no table"); return }
        #expect(table.alignments == [.left, .center, .right])
        #expect(table.header.map { $0.map(\.text).joined() } == ["a", "b", "c"])
        #expect(table.rows.map { $0.map { $0.map(\.text).joined() } } == [["1", "", "3"], ["4", "5", "6"]])
        #expect(table.rows[0][2][0].style == .code)
    }

    @Test func headingsAreFoundByGitHubsAnchors() {
        let page = page("## What's `new`?\n\n## Same\n\n## Same\n")
        #expect(page.block(anchor: "whats-new") == 0)
        #expect(page.block(anchor: "same-1") == 2 && page.block(anchor: "Same") == 1)
        #expect(page.block(anchor: "missing") == nil)
    }

    @Test func simpleHTMLIsDrawnAndTheRestDropped() {
        let page = page("""
        <!-- hidden -->
        <h1 align="center"><img src="docs/logo.svg" width="80" alt="Logo"> Noon</h1>
        <p align="center"><a href="https://example.com"><b>Site</b></a> &amp; more<br>next</p>
        <script>alert(1)</script>

        <details><summary>More</summary>

        Inside **it**.

        </details>

        Press <kbd>K</kbd> now<!-- quiet -->.
        """)
        #expect(kinds(page) == ["h1", "p", "p", "p", "p"])
        #expect(page.blocks[0].text.first?.image == MarkdownImage(source: "docs/logo.svg", width: 80))
        #expect(page.blocks[0].centered && page.blocks[1].centered && !page.blocks[2].centered)
        #expect(page.blocks[1].plainText == "Site & more\u{2028}next")
        #expect(page.blocks[1].text.first?.link == "https://example.com" && page.blocks[1].text.first?.style == .bold)
        #expect(page.blocks[2].plainText == "More" && page.blocks[2].text[0].style == .bold)
        #expect(page.blocks[4].plainText == "Press K now.")
        #expect(page.blocks[4].text.first { $0.text == "K" }?.style == .code)
        #expect(!page.blocks.contains { $0.plainText.contains("alert") || $0.plainText.contains("hidden") })
    }

    @Test func unfinishedHTMLStaysText() {
        #expect(MarkdownHTML.tokens("a < b and <c") == [.text("a < b and <c")])
        #expect(MarkdownHTML.tokens("x<img src=\"a") == [.text("x<img src=\"a")])
        #expect(MarkdownHTML.tokens("<!-- open") == [.text("<!-- open")])
        #expect(MarkdownHTML.decoded("&lt;a&gt; &#65;&#x42; &nope; & &#0;") == "<a> AB &nope; & &#0;")
    }

    private static let hostile: [(name: String, text: String)] = [
        ("quotes", String(repeating: ">", count: 100_000) + " a"), ("brackets", String(repeating: "[", count: 100_000)),
        ("less than", String(repeating: "<", count: 200_000)), ("comments", String(repeating: "<!--", count: 50_000)),
        ("tags", String(repeating: "<a ", count: 60_000)), ("divs", String(repeating: "<div>", count: 40_000)),
        ("attributes", String(repeating: "<a href=\"", count: 40_000)), ("ampersands", "<p>" + String(repeating: "&", count: 200_000)),
        ("deep list", (0..<400).map { String(repeating: "  ", count: $0) + "- a" }.joined(separator: "\n")),
        // The review's: a quote never closed, open emphasis, line breaks, wide tables, links.
        ("open quote", "<div>\n" + String(repeating: "<a ", count: 40_000) + "='>"),
        ("open quotes", "<div>\n" + String(repeating: "<a ' b='", count: 15_000) + ">"),
        ("bold in a block", "<div>\n" + String(repeating: "<b>a", count: 32_000)), ("bold", String(repeating: "<b>a", count: 32_000)),
        ("breaks", String(repeating: "<br>", count: 32_000)), ("breaks in a block", "<div>\n" + String(repeating: "<br>", count: 32_000)),
        ("links", String(repeating: "[a](b) ", count: 20_000)),
        ("wide table", "|" + String(repeating: "a|", count: 1000) + "\n|" + String(repeating: "-|", count: 1000) + "\n" + String(repeating: "|a|\n", count: 25_000)),
        ("headings", String(repeating: "# a\n", count: 30_000)), ("items", String(repeating: "- a\n", count: 30_000)),
    ]
    /// Text an agent wrote can be anything: it neither crashes nor stalls the reader.
    /// One after another: side by side they would hold up the other suites.
    @Test func hostileTextIsReadQuickly() async {
        for (name, text) in Self.hostile {
            let start = ContinuousClock.now
            let page = page(text)
            let took = ContinuousClock.now - start
            #expect(took < .seconds(5), "\(name) took \(took)")
            #expect(page.blocks.count <= MarkdownPage.mostBlocks && page.blocks.allSatisfy { $0.text.count <= MarkdownPage.mostInParagraph + 1 })
            #expect(page.blocks.allSatisfy { $0.containers.count <= MarkdownPage.maximumDepth })
            await Task.yield()
        }
    }

    @Test func aTableTooLargeToDrawIsItsSource() {
        let table = "| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 2000)
        let page = page("Before\n\n" + table + "\nAfter")
        #expect(page.blocks.map(\.kind) == [.paragraph, .code(language: nil), .paragraph])
        #expect(page.blocks[1].plainText.hasPrefix("| a | b |\n|---|---|\n| 1 | 2 |") && page.blocks[1].plainText.hasSuffix("| 1 | 2 |"))
        // Below a YAML header, too.
        #expect(MarkdownPage(markdown: "---\nname: x\n---\n" + table).blocks[1].plainText.hasPrefix("| a | b |"))
        #expect(MarkdownPage(markdown: String(repeating: "a\n\n", count: MarkdownPage.mostBlocks + 1)).isTooMuch)
        #expect(!page.isTooMuch)
        #expect(MarkdownPage(markdown: "|" + String(repeating: "a|", count: 60_000) + "\n|" + String(repeating: "-|", count: 60_000)).isTooMuch)
    }

    @Test func cancellingStopsTheReader() async {
        let text = String(repeating: "- a\n", count: 60_000)
        let task = Task.detached { MarkdownPage(markdown: text) }
        task.cancel()
        #expect(await task.value.blocks.count < 10)
    }

    /// Every word of this repository's own documents is drawn.
    @Test func thisRepositorysDocumentsLoseNoWords() throws {
        let root = HelpDocumentTests.root
        var files = ["README.md", "AGENTS.md", "CONTRIBUTING.md", "THIRD_PARTY_NOTICES.md"].map { root.appendingPathComponent($0) }
        files += try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("docs"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
        #expect(files.count > 10)
        func words(_ text: String) -> Set<String> {
            Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 })
        }
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let page = page(source)
            var drawn = page.blocks.map(\.plainText).joined(separator: "\n")
            for block in page.blocks {
                var pieces = block.text
                if case .code(let language) = block.kind { drawn += "\n" + (language ?? "") }
                if case .table(let table) = block.kind { pieces += table.header.flatMap { $0 } + table.rows.flatMap { $0.flatMap { $0 } } }
                for piece in pieces { drawn += " " + piece.text + " " + (piece.link?.removingPercentEncoding ?? "") + " " + (piece.image?.source ?? "") }
            }
            // Each piece by itself too: `require`s is drawn "requires".
            // Tags' own names and attributes aren't words of the text.
            let prose = source.replacingOccurrences(of: #"<!--[\s\S]*?-->|</?[a-zA-Z][^>\n]*>"#, with: " ", options: .regularExpression)
            let lost = words(prose).subtracting(words(drawn))
            #expect(lost.isEmpty, "\(file.lastPathComponent): \(lost.sorted().prefix(12))")
            var last = 0
            for block in page.blocks { #expect(block.lines.lowerBound >= last, "\(file.lastPathComponent)"); last = block.lines.lowerBound }
        }
    }
}
