import Foundation

// PV1: a Markdown file as the preview draws it. Foundation reads the Markdown (GitHub's
// tables, strikethrough and bare links included) and says which source lines each piece
// came from; this turns its runs into a flat list of blocks, and adds what it leaves as
// text: a YAML header, task boxes, heading anchors and simple HTML. Nothing here opens,
// fetches or runs anything: links and images are only named (`PreviewReference`).

/// One stretch of text drawn alike.
public struct MarkdownInline: Equatable, Sendable {
    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1), italic = Style(rawValue: 2), code = Style(rawValue: 4)
        public static let strikethrough = Style(rawValue: 8), underline = Style(rawValue: 16)
        public static let superscript = Style(rawValue: 32), lowered = Style(rawValue: 64)
    }
    /// An image's alternative text, for one.
    public var text: String
    public var style: Style
    /// Where it leads, as the file writes it.
    public var link: String?
    public var image: MarkdownImage?
    public init(_ text: String, style: Style = [], link: String? = nil, image: MarkdownImage? = nil) {
        self.text = text; self.style = style; self.link = link; self.image = image
    }
}

public struct MarkdownImage: Equatable, Sendable {
    public var source: String
    /// The width HTML asks for, in points.
    public var width: Int?
    public init(source: String, width: Int? = nil) { self.source = source; self.width = width }
}

/// What a block sits in, outermost first. Blocks of one quote or list item share its `id`.
public enum MarkdownContainer: Equatable, Hashable, Sendable {
    case quote(id: Int)
    case item(id: Int)
}

/// What stands before a list item's first block.
public enum MarkdownMarker: Equatable, Sendable {
    case bullet
    case number(Int)
    case task(done: Bool)
}

public struct MarkdownTable: Equatable, Sendable {
    public enum Alignment: Sendable { case left, center, right }
    public var alignments: [Alignment]
    public var header: [[MarkdownInline]]
    public var rows: [[[MarkdownInline]]]
}

public struct MarkdownBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph
        case heading(level: Int, anchor: String)
        case code(language: String?)
        case table(MarkdownTable)
        case rule
        /// A YAML header between `---` lines, shown as written.
        case frontMatter
    }
    public var kind: Kind
    /// Its text; empty for a table and a rule.
    public var text: [MarkdownInline]
    public var containers: [MarkdownContainer]
    public var marker: MarkdownMarker?
    /// Inside an HTML element that asks for it (a README's title and badges).
    public var centered: Bool
    /// The source lines it came from, 1-based.
    public var lines: ClosedRange<Int>

    /// Its words, for tests and accessibility.
    public var plainText: String {
        if case .table(let table) = kind {
            return ([table.header] + table.rows).map { $0.map { $0.map(\.text).joined() }.joined(separator: " ") }.joined(separator: "\n")
        }
        return text.map(\.text).joined()
    }
}

public struct MarkdownPage: Equatable, Sendable {
    public let blocks: [MarkdownBlock]
    /// Text past this many UTF-8 bytes isn't drawn as a page.
    public static let contentBytes = 512 * 1024
    /// What one page draws at most, so that laying it out never holds the window up: a page
    /// past `mostBlocks` or `mostPieces` isn't drawn at all, a larger table is drawn as its
    /// source, and a paragraph's pieces past `mostInParagraph` as plain text.
    public static let mostBlocks = 20_000, mostPieces = 100_000, mostInParagraph = 2_000
    public static let mostCells = 3_000, mostColumns = 40
    /// Cells of all a page's tables; those after are drawn as their source.
    public static let mostPageCells = 15_000
    /// Containers past this depth are drawn no deeper.
    public static let maximumDepth = 12

    /// Too much to draw: the source shows alone.
    public private(set) var isTooMuch = false

    public init(blocks: [MarkdownBlock]) { self.blocks = blocks }

    /// Reads `markdown`; off the main thread for anything but a small text. Cancelling the
    /// task it runs in stops it early, with a page of no use.
    public init(markdown: String) {
        // Foundation's own reader takes minutes over a table of so many columns.
        guard !Self.hasWideLine(markdown) else { blocks = []; isTooMuch = true; return }
        var builder = MarkdownPageBuilder()
        builder.read(markdown.replacingOccurrences(of: "\r\n", with: "\n"))
        isTooMuch = builder.blocks.count > Self.mostBlocks || builder.pieces > Self.mostPieces
        blocks = isTooMuch ? [] : builder.blocks
    }

    private static func hasWideLine(_ text: String) -> Bool {
        var bars = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") { bars = 0 } else if byte == UInt8(ascii: "|") { bars += 1; if bars > 1001 { return true } }
        }
        return false
    }

    /// The block a `#fragment` names.
    public func block(anchor: String) -> Int? {
        let wanted = (anchor.removingPercentEncoding ?? anchor).lowercased()
        return blocks.firstIndex { if case .heading(_, let own) = $0.kind { own == wanted } else { false } }
    }
    /// The images the page names, each once, in order.
    public var images: [String] {
        var seen: Set<String> = [], result: [String] = []
        func add(_ inlines: [MarkdownInline]) {
            for inline in inlines { if let source = inline.image?.source, seen.insert(source).inserted { result.append(source) } }
        }
        for block in blocks {
            add(block.text)
            if case .table(let table) = block.kind { table.header.forEach(add); table.rows.forEach { $0.forEach(add) } }
        }
        return result
    }
}

private struct MarkdownPageBuilder {
    var blocks: [MarkdownBlock] = []
    /// Text pieces and table cells so far.
    private(set) var pieces = 0
    private var cells = 0
    /// The text's lines, for a table drawn as its source.
    private var sourceLines: [Substring] = []
    private var anchors: [String: Int] = [:]
    /// Lines before the text Foundation read (a YAML header's).
    private var offset = 0
    private var lastLine = 1
    private var markedItems: Set<Int> = []
    private var html = MarkdownHTML()

    mutating func read(_ source: String) {
        let body = frontMatter(source)
        sourceLines = source.split(separator: "\n", omittingEmptySubsequences: false)
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .full,
                                                              failurePolicy: .returnPartiallyParsedIfPossible,
                                                              appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: body, options: options) else {
            blocks.append(MarkdownBlock(kind: .code(language: nil), text: [MarkdownInline(body)], containers: [], marker: nil, centered: false,
                                        lines: (offset + 1)...(offset + max(1, body.split(separator: "\n", omittingEmptySubsequences: false).count))))
            return
        }
        var open: Open?
        for run in parsed.runs {
            // Nothing is read past what a page draws.
            if Task.isCancelled || blocks.count > MarkdownPage.mostBlocks || pieces > MarkdownPage.mostPieces { return }
            let text = String(parsed[run.range].characters)
            let inline = run.inlinePresentationIntent ?? []
            let position = run.markdownSourcePosition
            if inline.contains(.blockHTML) {
                close(&open)
                let first = offset + (position?.startLine ?? lastLine - offset)
                lastLine = max(lastLine, offset + (position?.endLine ?? 0))
                for block in html.blocks(text, lines: first...max(first, lastLine)) { append(block) }
                continue
            }
            guard let components = run.presentationIntent?.components, let leaf = components.first else { continue }
            let table = components.first { if case .table = $0.kind { true } else { false } }
            let identity = (table ?? leaf).identity
            if open?.identity != identity {
                close(&open)
                open = Open(identity: identity, components: components, line: position.map { offset + $0.startLine } ?? lastLine)
            }
            if let position { lastLine = max(lastLine, offset + position.endLine); open?.end = lastLine }
            open?.add(text, inline: inline, link: run.link?.absoluteString, image: run.imageURL?.absoluteString, components: components, html: &html)
        }
        close(&open)
    }

    /// A header between `---` on the first line and the next `---` (or `...`): Foundation
    /// would read it as a rule and a heading. Returns the text after it.
    private mutating func frontMatter(_ source: String) -> String {
        guard source.hasPrefix("---\n") || source.hasPrefix("\u{FEFF}---\n") else { return source }
        let lines = source.split(separator: "\n", maxSplits: 400, omittingEmptySubsequences: false)
        guard let end = lines.dropFirst().prefix(399).firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }),
              // A rule, then prose, then another rule isn't a header: one holds `key:` lines.
              lines[1..<end].contains(where: { $0.range(of: #"^[A-Za-z_][\w .-]*:(\s|$)"#, options: .regularExpression) != nil }) else { return source }
        blocks.append(MarkdownBlock(kind: .frontMatter, text: [MarkdownInline(lines[1..<end].joined(separator: "\n"))], containers: [],
                                    marker: nil, centered: false, lines: 1...(end + 1)))
        offset = end + 1; lastLine = offset + 1
        return lines[(end + 1)...].joined(separator: "\n")
    }

    /// The block being read: Foundation's runs of one paragraph, heading, code or table.
    private struct Open {
        let identity: Int
        let components: [PresentationIntent.IntentType]
        let line: Int
        var end: Int
        var text: [MarkdownInline] = []
        var table: MarkdownTable?

        init(identity: Int, components: [PresentationIntent.IntentType], line: Int) {
            self.identity = identity; self.components = components; self.line = line; end = line
            for component in components {
                if case .table(let columns) = component.kind {
                    table = MarkdownTable(alignments: columns.map {
                        switch $0.alignment {
                        case .center: .center
                        case .right: .right
                        default: .left
                        }
                    }, header: [], rows: [])
                }
            }
        }

        mutating func add(_ raw: String, inline: InlinePresentationIntent, link: String?, image: String?,
                          components: [PresentationIntent.IntentType], html: inout MarkdownHTML) {
            var pieces: [MarkdownInline] = []
            if inline.contains(.inlineHTML) { pieces = html.inline(raw) }
            else if inline.contains(.lineBreak) { pieces = [MarkdownInline("\u{2028}")] }
            else {
                var piece = MarkdownInline(raw, style: html.style, link: link ?? html.link)
                if inline.contains(.stronglyEmphasized) { piece.style.insert(.bold) }
                if inline.contains(.emphasized) { piece.style.insert(.italic) }
                if inline.contains(.code) { piece.style.insert(.code) }
                if inline.contains(.strikethrough) { piece.style.insert(.strikethrough) }
                if let image { piece.image = MarkdownImage(source: image) }
                pieces = [piece]
            }
            guard table != nil else { text.append(contentsOf: pieces); return }
            var column = 0, row: Int?
            for component in components {
                switch component.kind {
                case .tableCell(let index): column = index
                // Foundation counts rows from 1, after the header.
                case .tableRow(let index): row = index - 1
                default: break
                }
            }
            func put(_ cells: inout [[MarkdownInline]]) {
                while cells.count <= column { cells.append([]) }
                cells[column].append(contentsOf: pieces)
            }
            if let row {
                while table!.rows.count <= row { table!.rows.append([]) }
                put(&table!.rows[row])
            } else { put(&table!.header) }
        }
    }

    private mutating func close(_ open: inout Open?) {
        guard let done = open else { return }
        open = nil
        var containers: [MarkdownContainer] = [], marker: MarkdownMarker?
        // Outermost first; the list around an item says whether it's numbered.
        var ordered = false
        var item: Int?
        for component in done.components.reversed() {
            switch component.kind {
            case .orderedList: ordered = true
            case .unorderedList: ordered = false
            case .blockQuote: containers.append(.quote(id: component.identity))
            case .listItem(let ordinal):
                containers.append(.item(id: component.identity))
                item = component.identity
                marker = ordered ? .number(ordinal) : .bullet
            default: break
            }
        }
        // Only an item's first block has its marker.
        if let item, !markedItems.insert(item).inserted { marker = nil }
        if containers.count > MarkdownPage.maximumDepth { containers.removeSubrange(MarkdownPage.maximumDepth...) }
        var text = done.text
        var kind = MarkdownBlock.Kind.paragraph
        if let table = done.table {
            let columns = max(table.header.count, table.alignments.count), own = columns * (table.rows.count + 1)
            if columns > MarkdownPage.mostColumns || own > MarkdownPage.mostCells || cells + own > MarkdownPage.mostPageCells {
                kind = .code(language: nil)
                let last = min(sourceLines.count, max(done.line, done.end))
                text = [MarkdownInline(sourceLines[min(done.line - 1, last)..<last].joined(separator: "\n"))]
            } else { kind = .table(table); text = []; cells += own; pieces += own }
        } else {
            switch done.components.first?.kind {
            case .header(let level): kind = .heading(level: level, anchor: "")
            case .codeBlock(let hint):
                kind = .code(language: hint.flatMap { $0.split(separator: " ").first.map(String.init) })
                if text.last?.text.hasSuffix("\n") == true { text[text.count - 1].text.removeLast() }
            case .thematicBreak: kind = .rule; text = []
            default:
                if marker != nil, let first = text.first, first.style.isEmpty, first.link == nil, let done = Self.taskBox(first.text) {
                    marker = .task(done: done)
                    text[0].text.removeFirst(4)
                }
            }
        }
        append(MarkdownBlock(kind: kind, text: text, containers: containers, marker: marker, centered: html.centered,
                             lines: done.line...max(done.line, done.end)))
        html.endBlock()
    }

    private static func taskBox(_ text: String) -> Bool? {
        if text.hasPrefix("[ ] ") { return false }
        return text.hasPrefix("[x] ") || text.hasPrefix("[X] ") ? true : nil
    }

    private mutating func append(_ block: MarkdownBlock) {
        var block = block
        if block.text.count > MarkdownPage.mostInParagraph {
            let rest = block.text[MarkdownPage.mostInParagraph...].map(\.text).joined()
            block.text = Array(block.text[..<MarkdownPage.mostInParagraph]) + [MarkdownInline(rest)]
        }
        pieces += block.text.count
        if case .heading(let level, _) = block.kind {
            let base = helpAnchor(block.plainText)
            let count = anchors[base, default: 0]
            anchors[base] = count + 1
            block.kind = .heading(level: level, anchor: count == 0 ? base : "\(base)-\(count)")
        }
        blocks.append(block)
    }
}
