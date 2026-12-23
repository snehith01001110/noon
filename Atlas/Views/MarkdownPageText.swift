import AppKit
import AtlasCore

// PV1: a Markdown page as one attributed string, so it selects, copies and is searched as
// a whole. Tables, quotes and code are TextKit's own text blocks.

/// The page's text and where each block starts in it.
struct MarkdownPageText {
    var text = NSMutableAttributedString()
    /// Each block's first character, in order.
    var starts: [Int] = []
}

/// A picture the page names: drawn, or why it isn't.
enum PreviewPicture: Equatable {
    case loading
    case drawn(NSImage)
    case missing
    /// On the web: never fetched, its name leads there.
    case web(URL)
}

@MainActor
struct MarkdownPageStyle: Equatable {
    /// The editor's size: the page's body is a point larger.
    var fontSize: CGFloat
    var body: CGFloat { fontSize + 1 }
    static let indent: CGFloat = 24
    /// The page's widest column, for reading.
    static let column: CGFloat = 840
    var bodyFont: NSFont { .systemFont(ofSize: body) }
    func heading(_ level: Int) -> NSFont {
        let scale: CGFloat = switch level { case 1: 1.7; case 2: 1.4; case 3: 1.2; case 4: 1.08; default: 1 }
        return .systemFont(ofSize: (body * scale).rounded(), weight: .semibold)
    }
    var codeFont: NSFont { CodeFont(family: CodeFont.current.family, size: body - 1, lineHeight: 1).font() }
}

@MainActor
struct MarkdownPageWriter {
    let style: MarkdownPageStyle
    let pictures: [String: PreviewPicture]
    /// One text block per quote, so its bar runs unbroken past its paragraphs.
    private var quotes: [Int: NSTextBlock] = [:]

    init(style: MarkdownPageStyle, pictures: [String: PreviewPicture]) { self.style = style; self.pictures = pictures }

    static func write(_ blocks: ArraySlice<MarkdownBlock>, style: MarkdownPageStyle, pictures: [String: PreviewPicture]) -> MarkdownPageText {
        var writer = MarkdownPageWriter(style: style, pictures: pictures)
        var page = MarkdownPageText()
        for index in blocks.indices {
            page.starts.append(page.text.length)
            let next = index + 1 < blocks.endIndex ? blocks[index + 1] : nil
            page.text.append(writer.text(blocks[index], next: next))
            writer.space(after: blocks[index], next: next, in: page.text)
        }
        return page
    }

    /// Room under a box, a table or a quote's end: a text block's own margin is drawn as
    /// part of it.
    private func space(after block: MarkdownBlock, next: MarkdownBlock?, in text: NSMutableAttributedString) {
        let quoted = block.containers.compactMap { if case .quote(let id) = $0 { id } else { nil } }
        let kept = quoted.filter { id in next?.containers.contains(.quote(id: id)) == true }
        let boxed: Bool = switch block.kind {
        case .code, .frontMatter, .table: true
        default: false
        }
        guard boxed || kept.count < quoted.count else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = kept.compactMap { quotes[$0] }
        text.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 9), .paragraphStyle: paragraph]))
    }

    /// Each column's share of the width, by its longest cell, so a column of numbers
    /// leaves room for one of sentences.
    static func shares(_ table: MarkdownTable, columns: Int) -> [CGFloat] {
        let longest = (0..<columns).map { column in
            ([table.header] + table.rows).map { row in
                row.indices.contains(column) ? row[column].reduce(0) { $0 + ($1.image == nil ? $1.text.count : 12) } : 0
            }.max() ?? 0
        }
        let weights = longest.map { CGFloat(min(60, max(8, $0))) }
        let total = weights.reduce(0, +)
        return weights.map { $0 / total * 100 }
    }

    private mutating func text(_ block: MarkdownBlock, next: MarkdownBlock?) -> NSAttributedString {
        var indent: CGFloat = 0, enclosing: [NSTextBlock] = []
        for container in block.containers {
            switch container {
            case .item: indent += MarkdownPageStyle.indent
            case .quote(let id):
                let quote = quotes[id] ?? Self.quoteBlock(indent: indent)
                quotes[id] = quote
                enclosing.append(quote); indent = 0
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = enclosing
        paragraph.headIndent = indent; paragraph.firstLineHeadIndent = indent
        paragraph.lineHeightMultiple = 1.15
        // Items of one list stand closer than paragraphs.
        paragraph.paragraphSpacing = next?.marker != nil && !block.containers.isEmpty ? 4 : 10
        if block.centered { paragraph.alignment = .center }
        switch block.kind {
        case .paragraph:
            return line(block, paragraph: paragraph, font: style.bodyFont, indent: indent)
        case .heading(let level, _):
            paragraph.paragraphSpacingBefore = level <= 2 ? 14 : 8
            paragraph.lineHeightMultiple = 1.05
            return line(block, paragraph: paragraph, font: style.heading(level), indent: indent)
        case .code, .frontMatter:
            let words = block.plainText
            // A box is laid out whole before any of it shows: very long code has none.
            if words.utf8.lazy.filter({ $0 == 10 }).prefix(2000).count == 2000 {
                paragraph.paragraphSpacing = 0
                return NSAttributedString(string: words + "\n", attributes: [.font: style.codeFont, .foregroundColor: NSColor(AtlasTheme.text), .paragraphStyle: paragraph])
            }
            let box = NSTextBlock()
            // Without a width a text block is as narrow as its first letter.
            box.setContentWidth(100, type: .percentageValueType)
            box.backgroundColor = NSColor(AtlasTheme.panel)
            box.setWidth(10, type: .absoluteValueType, for: .padding)
            box.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
            paragraph.textBlocks = enclosing + [box]
            paragraph.headIndent = 0; paragraph.firstLineHeadIndent = 0; paragraph.paragraphSpacing = 0; paragraph.alignment = .left
            let code = NSMutableAttributedString(string: words + "\n", attributes: [
                .font: style.codeFont, .foregroundColor: NSColor(block.kind == .frontMatter ? AtlasTheme.muted : AtlasTheme.text), .paragraphStyle: paragraph])
            return code
        case .rule:
            let bar = NSTextBlock()
            bar.setContentWidth(100, type: .percentageValueType)
            bar.setBorderColor(NSColor(AtlasTheme.line))
            bar.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
            bar.setWidth(10, type: .absoluteValueType, for: .margin, edge: .minY)
            paragraph.textBlocks = enclosing + [bar]
            paragraph.paragraphSpacing = 0; paragraph.lineHeightMultiple = 0
            return NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 6), .paragraphStyle: paragraph])
        case .table(let table):
            return self.table(table, enclosing: enclosing, indent: indent)
        }
    }

    private static func quoteBlock(indent: CGFloat) -> NSTextBlock {
        let quote = NSTextBlock()
        quote.setContentWidth(100, type: .percentageValueType)
        quote.setBorderColor(NSColor(AtlasTheme.muted).withAlphaComponent(0.6))
        quote.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        quote.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
        quote.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
        return quote
    }

    /// A paragraph or heading, with its list marker hung before it.
    private func line(_ block: MarkdownBlock, paragraph: NSMutableParagraphStyle, font: NSFont, indent: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let quoted = block.containers.contains { if case .quote = $0 { true } else { false } }
        let colour = NSColor(quoted ? AtlasTheme.muted : AtlasTheme.text)
        if let marker = block.marker, indent > 0 {
            paragraph.firstLineHeadIndent = indent - 18
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            let sign: String = switch marker {
            case .bullet: "•"
            case .number(let number): "\(number)."
            case .task(let done): done ? "☑" : "☐"
            }
            // A long number starts further left, so the text still lines up.
            let width = (sign as NSString).size(withAttributes: [.font: font]).width
            if width > 14 { paragraph.firstLineHeadIndent = max(0, indent - width - 4) }
            result.append(NSAttributedString(string: sign + "\t", attributes: [.font: font, .foregroundColor: NSColor(AtlasTheme.muted)]))
        }
        result.append(inlines(block.text, font: font, colour: colour))
        result.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        return result
    }

    private func table(_ table: MarkdownTable, enclosing: [NSTextBlock], indent: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let grid = NSTextTable()
        grid.numberOfColumns = max(1, table.alignments.count)
        grid.layoutAlgorithm = .automaticLayoutAlgorithm
        // AppKit raises, and the app ends, drawing one that does inside another text block.
        grid.collapsesBorders = enclosing.isEmpty
        grid.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
        let shares = Self.shares(table, columns: grid.numberOfColumns)
        for (row, cells) in ([table.header] + table.rows).enumerated() {
            for column in 0..<grid.numberOfColumns {
                let cell = NSTextTableBlock(table: grid, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setContentWidth(shares[column], type: .percentageValueType)
                cell.setBorderColor(NSColor(AtlasTheme.line))
                cell.setWidth(1, type: .absoluteValueType, for: .border)
                cell.setWidth(6, type: .absoluteValueType, for: .padding)
                if row == 0 { cell.backgroundColor = NSColor(AtlasTheme.panel) }
                let paragraph = NSMutableParagraphStyle()
                paragraph.textBlocks = enclosing + [cell]
                paragraph.lineHeightMultiple = 1.1
                paragraph.alignment = switch table.alignments.indices.contains(column) ? table.alignments[column] : .left {
                case .left: .left
                case .center: .center
                case .right: .right
                }
                let font = row == 0 ? NSFont.systemFont(ofSize: style.body, weight: .semibold) : style.bodyFont
                let text = NSMutableAttributedString(attributedString: inlines(cells.indices.contains(column) ? cells[column] : [], font: font,
                                                                               colour: NSColor(AtlasTheme.text)))
                text.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
                result.append(text)
            }
        }
        return result
    }

    private func inlines(_ inlines: [MarkdownInline], font: NSFont, colour: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for inline in inlines {
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: colour]
            var used = font
            if inline.style.contains(.code) {
                used = CodeFont(family: CodeFont.current.family, size: font.pointSize - 1, lineHeight: 1).font()
                attributes[.backgroundColor] = NSColor(AtlasTheme.raised)
            }
            var traits: NSFontDescriptor.SymbolicTraits = used.fontDescriptor.symbolicTraits
            if inline.style.contains(.bold) { traits.insert(.bold) }
            if inline.style.contains(.italic) { traits.insert(.italic) }
            if traits != used.fontDescriptor.symbolicTraits {
                used = NSFont(descriptor: used.fontDescriptor.withSymbolicTraits(traits), size: used.pointSize) ?? used
            }
            if inline.style.contains(.superscript) || inline.style.contains(.lowered) {
                attributes[.baselineOffset] = font.pointSize * (inline.style.contains(.superscript) ? 0.35 : -0.15)
                used = NSFont(descriptor: used.fontDescriptor, size: font.pointSize * 0.75) ?? used
            }
            attributes[.font] = used
            if inline.style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if inline.style.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            // The destination as written: only `MarkdownPreviewView` decides what a click does.
            if let link = inline.link {
                attributes[.link] = link as NSString; attributes[.toolTip] = link
                attributes[.foregroundColor] = NSColor(AtlasTheme.link)
            }
            guard let image = inline.image else { result.append(NSAttributedString(string: inline.text, attributes: attributes)); continue }
            let name = inline.text.isEmpty ? (image.source as NSString).lastPathComponent : inline.text
            switch pictures[image.source] ?? .loading {
            case .drawn(let picture):
                let attachment = NSTextAttachment()
                attachment.attachmentCell = PreviewPictureCell(picture, width: image.width.map(CGFloat.init), name: name)
                let text = NSMutableAttributedString(attachment: attachment)
                text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
                result.append(text)
            case .web(let url):
                if inline.link == nil { attributes[.link] = url.absoluteString as NSString; attributes[.toolTip] = url.absoluteString }
                attributes[.foregroundColor] = NSColor(AtlasTheme.link)
                result.append(NSAttributedString(string: name, attributes: attributes))
            case .loading, .missing:
                attributes[.foregroundColor] = NSColor(AtlasTheme.muted)
                if pictures[image.source] == .missing, inline.link == nil { attributes[.toolTip] = "Image not found: \(image.source)" }
                result.append(NSAttributedString(string: "[\(name)]", attributes: attributes))
            }
        }
        return result
    }
}

/// A picture in the page's text: its own size (or the width the file asks for), never
/// wider than the line.
final class PreviewPictureCell: NSTextAttachmentCell {
    private let natural: NSSize
    init(_ picture: NSImage, width: CGFloat?, name: String) {
        var size = picture.size
        if let width, size.width > 0 { size = NSSize(width: width, height: size.height * width / size.width) }
        natural = NSSize(width: max(1, size.width), height: max(1, size.height))
        super.init(imageCell: picture)
        setAccessibilityLabel(name)
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func fitted(_ natural: NSSize, width: CGFloat) -> NSSize {
        guard width > 1, natural.width > width else { return natural }
        return NSSize(width: width, height: max(1, (natural.height * width / natural.width).rounded()))
    }
    override nonisolated func cellSize() -> NSSize { MainActor.assumeIsolated { natural } }
    override nonisolated func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                                        glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        MainActor.assumeIsolated { NSRect(origin: .zero, size: Self.fitted(natural, width: lineFrag.width - 2 * 5)) }
    }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        image?.draw(in: cellFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
