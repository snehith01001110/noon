import AppKit
import AtlasCore
import Foundation
@testable import SwiftTerm
import Testing
@testable import AtlasTerminal

/// TL3: which printed text is a link, and what a ⌘-click on it does.
@Suite(.serialized)
@MainActor
struct TerminalLinkTests {
    /// The link under `word`'s first letter on the first row holding it.
    private func link(_ terminal: SwiftTerm.Terminal, at word: String) -> String? {
        for row in 0..<terminal.rows {
            guard let line = terminal.getLine(row: row) else { continue }
            let text = line.translateToString(trimRight: true)
            if let range = text.range(of: word) {
                let column = text.distance(from: text.startIndex, to: range.lowerBound)
                return terminal.link(at: .screen(Position(col: column, row: row)), mode: .explicitAndImplicit)
            }
        }
        return nil
    }
    private func shown(_ text: String, columns: Int = 160) -> SwiftTerm.Terminal {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 2000, height: 400))
        let terminal = view.getTerminal()
        terminal.resize(cols: columns, rows: 12)
        terminal.feed(text: text)
        return terminal
    }

    /// OSC 8: the characters printed while a link is open, narrow and wide, and no others.
    @Test func anOpenLinkCoversItsOwnText() throws {
        func open(_ link: String) -> String { "\u{1b}]8;;\(link)\u{1b}\\" }
        let terminal = shown("ab\(open("https://a.invalid"))cd日é\u{1b}[1mf\(open("https://b.invalid"))gh\(open(""))ij é")
        let line = try #require(terminal.getLine(row: 0))
        let links = (0..<14).map { column in line[column].hasPayload ? (line[column].getPayload() as? String ?? "?") : "" }
        let a = ";https://a.invalid", b = ";https://b.invalid"
        #expect(links == ["", "", a, a, a, a, a, a, b, b, "", "", "", ""])
    }

    @Test(arguments: [
        ("see src/foo.rs:42 for it", "src/foo.rs", "src/foo.rs:42"),
        ("saved in /Users/ada/atlas/build/Next/notes.md, replacing", "/Users", "/Users/ada/atlas/build/Next/notes.md"),
        ("~/.claude/plans/plan.md", "~", "~/.claude/plans/plan.md"),
        // A path with a space keeps its last word whole.
        ("at /Users/ada/Library/Application Support/dev.x/w/src/files.rs:42", "/Users", "/Users/ada/Library/Application Support/dev.x/w/src/files.rs:42"),
        // Two files side by side are two links.
        ("git add src/a.rs docs/b.md", "docs", "docs/b.md"),
        ("git add src/a.rs docs/b.md", "src", "src/a.rs"),
        ("src/a.rs:42 docs/b.md:7", "docs", "docs/b.md:7"),
        ("src/a.rs:42-50 docs/b.md", "docs", "docs/b.md"),
        ("cd /Users/ada/proj && vim src/a.rs", "/Users", "/Users/ada/proj"),
        ("moved /tmp/foo to /Users/ada/a.md", "ada", "/Users/ada/a.md"),
        // Folders in brackets, and a compiler's position.
        ("in src/app/[id]/page.tsx:4 now", "page", "src/app/[id]/page.tsx:4"),
        ("app/(shop)/[[...slug]]/page.tsx", "app", "app/(shop)/[[...slug]]/page.tsx"),
        ("at ~/[x]/a.ts", "~", "~/[x]/a.ts"),
        ("src/a.rs(12,3): error", "src", "src/a.rs(12,3)"),
        ("see (src/a.rs) or [src/b.rs]", "src", "src/a.rs"),
        ("[docs](docs/a.md)", "docs/", "docs/a.md"),
        ("[INFO]/var/log/x.log", "/var", "/var/log/x.log"),
        ("open https://example.com/a.md now", "https", "https://example.com/a.md"),
    ])
    func aPrintedReferenceIsOneLink(text: String, word: String, expected: String) {
        #expect(link(shown(text), at: word) == expected)
    }

    @Test func aLinkSaysWhichCharacterWasClicked() {
        let terminal = shown("Read ~/Documents/atlas and src/foo.rs:42 now")
        let match = terminal.linkMatch(at: .screen(Position(col: 31, row: 0)), mode: .explicitAndImplicit)
        #expect(match?.text.hasPrefix("~/Documents/atlas and src/foo.rs:42") == true && match?.offset == 26)
    }

    @Test func aReferenceTheTerminalOrTheAgentWrappedIsWhole() {
        let path = "/Users/ada/Documents/atlas/build/NextRelease/release-notes-draft.md"
        #expect(link(shown("in " + path, columns: 40), at: "/Users") == path)
        // Claude Code breaks lines itself and indents what follows.
        let broken = "  /Users/ada/Documents/atlas/build/NextRel\r\n  ease/release-notes-draft.md"
        #expect(link(shown(broken, columns: 44), at: "ease") == path)
    }

    @Test func aLongLineIsSearchedQuickly() {
        for word in ["/a b.c/d e/f. g:h/", "a/[b](1,2)", "a/[[b", "/(a)(a)(", "and ", "a(1)", "f(1)g(2)", "[1](2)", "a/", "x:1"] {
            let terminal = shown(String(repeating: word, count: 3600 / word.count), columns: 400)
            let took = ContinuousClock().measure { _ = link(terminal, at: String(word.prefix(2))) }
            #expect(took < .seconds(1), "\(word) \(took)")
        }
    }

    private func click(_ view: TerminalView, at point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: .command, timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    @Test func aCommandClickReachesTheAppAndNeverTheProgramThatHasTheMouse() async throws {
        let transport = FixtureTransport()
        // The program asks for the mouse, as an agent's full screen does.
        transport.append("\u{1b}[?1000h\u{1b}[?1006hsrc/foo.rs:42\r\nplain words\r\nhttps://example.com/x")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        var links: [TerminalLink] = [], pages: [URL] = []
        registry.onOpenLink = { links.append($0) }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "task", state: .running)
        terminal.openWebAddress = { pages.append($0) }
        host.bind(terminal); host.layoutSubtreeIfNeeded()
        try await eventually { terminal.outputCursor == 1 }
        let view = terminal.terminalView, rowHeight = view.bounds.height / CGFloat(view.getTerminal().rows)
        func row(_ index: Int) -> NSPoint { NSPoint(x: 20, y: view.bounds.height - rowHeight * (CGFloat(index) + 0.5)) }

        try click(view, at: row(0), in: window)
        #expect(links.map(\.text) == ["src/foo.rs:42"] && links.first?.clicked == 2 && links.first?.terminalID == "task")
        try click(view, at: row(2), in: window)
        #expect(pages.map(\.absoluteString) == ["https://example.com/x"] && links.count == 1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.inputs.isEmpty, "a link's click was reported to the program: \(transport.inputs.map { String(decoding: $0, as: UTF8.self).debugDescription })")
        // Elsewhere the program still gets the whole click: the press, then the release.
        try click(view, at: row(1), in: window)
        try await eventually { transport.inputs.count >= 2 }
        let sent = String(decoding: transport.inputs.reduce(Data(), +), as: UTF8.self)
        #expect(sent.hasPrefix("\u{1b}[<") && transport.inputs.count == 2 && links.count == 1, "\(sent.debugDescription) \(links.map(\.text))")

        // A press on a link let go elsewhere, and one from elsewhere let go on a link, open
        // nothing; the program gets both halves of the second and nothing of the first.
        let reported = transport.inputs.count
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: .command, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown, row(0))); view.mouseUp(with: try mouse(.leftMouseUp, row(1)))
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.inputs.count == reported && links.count == 1)
        view.mouseDown(with: try mouse(.leftMouseDown, row(1))); view.mouseUp(with: try mouse(.leftMouseUp, row(0)))
        try await eventually { transport.inputs.count == reported + 2 }
        #expect(links.count == 1)
        // A hand that moves a little still clicks; a real drag selects.
        for (distance, opened) in [(2.0, 2), (80.0, 2)] {
            view.mouseDown(with: try mouse(.leftMouseDown, row(0)))
            let end = NSPoint(x: row(0).x + distance, y: row(0).y)
            view.mouseDragged(with: try mouse(.leftMouseDragged, end)); view.mouseUp(with: try mouse(.leftMouseUp, end))
            #expect(links.count == opened)
        }
        #expect(view.selection.active)
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.inputs.count == reported + 2)

        // Why nothing opened is said over the terminal, then goes.
        let before = TerminalNote.shownFor; TerminalNote.shownFor = .milliseconds(80); defer { TerminalNote.shownFor = before }
        links[0].say("No file at src/foo.rs")
        host.layoutSubtreeIfNeeded()
        #expect(!host.note.isHidden && host.note.text == "No file at src/foo.rs" && host.note.frame.width > 40)
        #expect(host.note.hitTest(NSPoint(x: 20, y: 20)) == nil)
        try await eventually { host.note.isHidden }
        // A terminal no longer on screen opens nothing.
        window.orderOut(nil)
        terminal.requestOpenLink(source: view, link: "src/foo.rs", params: [:])
        #expect(links.count == 2)
    }
}
