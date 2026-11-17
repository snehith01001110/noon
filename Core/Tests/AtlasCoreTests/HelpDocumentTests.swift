import Foundation
import Testing
@testable import AtlasCore

/// PL15: the bundled documents draw with nothing unsupported, every link resolves, and
/// Help opens on "Start here".
struct HelpDocumentTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let bundled = ["docs/NOON_HELP.md", "docs/MAP_GUIDE.md", "THIRD_PARTY_NOTICES.md"]

    static func documents() throws -> [HelpDocument] {
        try bundled.map { path in
            let url = root.appendingPathComponent(path)
            return HelpDocument(name: url.deletingPathExtension().lastPathComponent, markdown: try String(contentsOf: url, encoding: .utf8))
        }
    }

    @Test func everyBundledDocumentDrawsWithNothingUnsupported() throws {
        for document in try Self.documents() {
            #expect(document.issues.isEmpty, "\(document.issues)")
            #expect(!document.sections.isEmpty)
            #expect(Set(document.sections.map(\.id)).count == document.sections.count, "section ids repeat in \(document.name)")
        }
    }

    @Test func everyLinkResolves() throws {
        let documents = try Self.documents()
        for document in documents {
            for link in document.links {
                if case .unresolved(let raw) = HelpLink.resolve(link, from: document.name, documents: documents) {
                    Issue.record("\(document.name): \(raw) leads nowhere")
                }
            }
        }
    }

    @Test func helpOpensOnStartHereOfFortyLinesAtMost() throws {
        let text = try String(contentsOf: Self.root.appendingPathComponent("docs/NOON_HELP.md"), encoding: .utf8)
        let help = HelpDocument(name: "NOON_HELP", markdown: text)
        // The intro page (before any section) is Start here itself, or Start here comes first.
        let first = help.sections.first { $0.title != help.title } ?? help.sections[0]
        #expect(first.title == "Start here")
        let lines = text.components(separatedBy: "\n")
        let start = try #require(lines.firstIndex(of: "## Start here"))
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.count
        #expect(end - start <= 40, "Start here is \(end - start) lines")
    }

    @Test func learnMoreOpensASectionThatExists() throws {
        let help = try Self.documents()[0]
        let details = ["Runtime disconnected", "Too many task workspaces.", "fatal: not a git repository (or any of the parent directories): .git",
                       "Git inspection timed out after 30 s", "Runtime request timed out"]
        for detail in details {
            let anchor = try #require(AtlasIssue(detail).helpAnchor, "\(detail)")
            #expect(help.section(forAnchor: anchor) != nil, "\(anchor)")
        }
        #expect(AtlasIssue("something else").helpAnchor == nil)
    }

    @Test func blocksListsTablesAndAnchors() {
        let markdown = """
        # Guide

        Intro **bold** with `code`.

        ## First part

        1. One
           continued
        2. Two
           - nested
             more
        3. Three

        | A | B |
        | --- | :-: |
        | x \\| y | z |

        ```
        code <here>
        ```

        > quoted
        > on two lines

        ---

        ### Detail

        ## First part

        <div>raw</div>

        ![picture](a.png)
        """
        let document = HelpDocument(name: "GUIDE", markdown: markdown)
        #expect(document.title == "Guide")
        #expect(document.sections.map(\.anchor) == ["guide", "first-part", "first-part-1"])
        let blocks = document.sections[1].blocks
        guard case .list(true, 1, let items) = blocks[0] else { Issue.record("no list: \(blocks)"); return }
        #expect(items.map(\.text) == ["One continued", "Two", "Three"])
        guard case .list(false, _, let nested) = items[1].children.first else { Issue.record("no nested list"); return }
        #expect(nested.map(\.text) == ["nested more"])
        #expect(blocks[1] == .table(header: ["A", "B"], rows: [["x | y", "z"]]))
        #expect(blocks[2] == .code("code <here>"))
        #expect(blocks[3] == .quote("quoted on two lines"))
        #expect(blocks[4] == .rule)
        #expect(blocks[5] == .heading(level: 3, text: "Detail", anchor: "detail"))
        #expect(document.section(forAnchor: "detail")?.title == "First part")
        #expect(document.issues.count == 2, "\(document.issues)")
        #expect(document.sections[1].matches("CONTINUED"))
    }

    @Test func whatTheWindowCantDrawIsAnIssueWhereverItIs() {
        let cases = [
            "1. Run this:\n   ```sh\n   brew install noon\n   ```\n2. Then",
            "- Item\n\n  A second paragraph.",
            "Press <kbd>⌘F</kbd> to search",
            "line one<br>",
            "- See ![the map](map.png)",
            "- <details>x</details>",
            "Text\n\n    git status\n    git log",
            "1) first\n2) second",
            "- item\n\t- tabbed child",
            "Subtitle\n---",
            "a hard\\\nbreak",
            "| A | B |\n| - | - |\n| x | y | z |",
            "### A <span>heading</span>",
            "> a <b>quote</b>",
        ]
        for markdown in cases {
            #expect(!HelpDocument(name: "T", markdown: "# T\n\n" + markdown).issues.isEmpty, "\(markdown)")
        }
        // What is drawn stays clean: code spans keep their tags, autolinks and prose brackets.
        for markdown in ["Run `<div>` here", "Mail <a@b.co> or see <https://x.co>", "say **on <alias>**"] {
            #expect(HelpDocument(name: "T", markdown: "# T\n\n" + markdown).issues.isEmpty, "\(markdown)")
        }
    }

    @Test func searchFindsTextInsideCodeBlocks() {
        let document = HelpDocument(name: "T", markdown: "# T\n\n## Licenses\n\nIntro.\n\n```\nThe zlib License\n```")
        let blocks = document.sections[0].blocks
        #expect(blocks.firstIndex { $0.contains("ZLIB") } == 1)
        #expect(document.sections[0].matches("zlib"))
    }

    @Test func linksResolveToSectionsOtherDocumentsOrTheSystem() {
        let help = HelpDocument(name: "NOON_HELP", markdown: "# Help\n\n## Cleaning up workspaces\n\nSee [map](MAP_GUIDE.md#limits).")
        let map = HelpDocument(name: "MAP_GUIDE", markdown: "# Map\n\n## Limits\n\ntext")
        let all = [help, map]
        #expect(HelpLink.resolve(URL(string: "#cleaning-up-workspaces")!, from: "NOON_HELP", documents: all)
            == .section(document: "NOON_HELP", anchor: "cleaning-up-workspaces"))
        #expect(HelpLink.resolve(URL(string: "MAP_GUIDE.md#limits")!, from: "NOON_HELP", documents: all)
            == .section(document: "MAP_GUIDE", anchor: "limits"))
        #expect(HelpLink.resolve(URL(string: "#nowhere")!, from: "NOON_HELP", documents: all) == .unresolved("#nowhere"))
        #expect(HelpLink.resolve(URL(string: "https://thenoonlight.com")!, from: "NOON_HELP", documents: all)
            == .external(URL(string: "https://thenoonlight.com")!))
        #expect(help.links.map(\.absoluteString) == ["MAP_GUIDE.md#limits"])
    }
}
