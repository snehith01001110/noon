import Foundation

/// PL15: Noon's bundled documents (Help, the map's guide, the third-party notices) read
/// as pages in the Help window, drawn natively. The parser covers what those
/// documents use, block by block: headings, paragraphs, lists (nested, numbered),
/// tables, fenced code, quotes and rules. Inline text (bold, italic, code, links,
/// autolinks) is Foundation's own Markdown. Anything else is an `issue`, and a test
/// fails on any, so a document never shows raw markup.
public struct HelpDocument: Equatable, Sendable {
    /// The file's name without `.md` (`NOON_HELP`), which links name.
    public let name: String
    public let title: String
    /// One page per `##` section; text before the first is a page titled as the document.
    public let sections: [HelpSection]
    /// Line-numbered constructs the window can't draw.
    public let issues: [String]

    public init(name: String, markdown: String) {
        self.name = name
        var parser = HelpParser(document: name)
        parser.parse(markdown)
        title = parser.title ?? name
        sections = parser.sections
        issues = parser.issues
    }

    /// Every link in the document's text, as Foundation's Markdown reads it.
    public var links: [URL] {
        sections.flatMap { $0.blocks.flatMap(Self.inline) }.flatMap { text -> [URL] in
            guard let attributed = try? AttributedString(markdown: text, options: HelpDocument.inlineOptions) else { return [] }
            return attributed.runs.compactMap(\.link)
        }
    }
    public static let inlineOptions = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)

    private static func inline(_ block: HelpBlock) -> [String] {
        switch block {
        case .heading(_, let text, _), .paragraph(let text), .quote(let text): [text]
        case .list(_, _, let items): items.flatMap { [$0.text] + $0.children.flatMap(inline) }
        case .table(let header, let rows): header + rows.flatMap { $0 }
        case .code, .rule: []
        }
    }

    /// The section holding an anchor: a section's own, or a heading's inside it.
    public func section(forAnchor anchor: String) -> HelpSection? {
        sections.first { $0.anchors.contains(anchor) }
    }
}

public struct HelpSection: Identifiable, Equatable, Sendable {
    /// `<document>#<anchor>`, unique across documents.
    public var id: String { "\(document)#\(anchor)" }
    public let document: String
    public let anchor: String
    public let title: String
    public let blocks: [HelpBlock]
    /// Its own anchor and its headings'.
    public let anchors: Set<String>
    /// Its words, lowercased, for search.
    public let searchText: String

    /// Lines (1-based) of the section's own text that contain `query`, case-insensitively.
    public func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return needle.isEmpty || searchText.contains(needle) || title.lowercased().contains(needle)
    }
}

public enum HelpBlock: Equatable, Sendable {
    case heading(level: Int, text: String, anchor: String)
    /// Inline Markdown.
    case paragraph(String)
    case list(ordered: Bool, start: Int, items: [HelpListItem])
    case table(header: [String], rows: [[String]])
    case code(String)
    case quote(String)
    case rule
}

extension HelpBlock {
    /// Whether the block's text holds `query` (case-insensitive): search scrolls to the first.
    public func contains(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return !needle.isEmpty && HelpParser.words(self).range(of: needle, options: .caseInsensitive) != nil
    }
}

public struct HelpListItem: Equatable, Sendable {
    public var text: String
    public var children: [HelpBlock]
}

/// A link in a document, as the window follows it.
public enum HelpLink: Equatable, Sendable {
    /// A section in a bundled document (`#anchor`, `MAP_GUIDE.md#anchor`).
    case section(document: String, anchor: String?)
    /// Opened by the system (https, mailto).
    case external(URL)
    case unresolved(String)

    public static func resolve(_ url: URL, from document: String, documents: [HelpDocument]) -> HelpLink {
        if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) { return .external(url) }
        let raw = url.absoluteString
        let (path, fragment): (String, String?) = {
            guard let hash = raw.firstIndex(of: "#") else { return (raw, nil) }
            return (String(raw[..<hash]), String(raw[raw.index(after: hash)...]))
        }()
        let name = path.isEmpty ? document : ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let target = documents.first(where: { $0.name == name }) else { return .unresolved(raw) }
        guard let fragment, !fragment.isEmpty else { return .section(document: name, anchor: nil) }
        let anchor = fragment.removingPercentEncoding ?? fragment
        return target.section(forAnchor: anchor) == nil ? .unresolved(raw) : .section(document: name, anchor: anchor)
    }
}

/// GitHub's heading anchors: lowercase, punctuation dropped (hyphens and
/// underscores kept), spaces as hyphens; repeats numbered.
public func helpAnchor(_ heading: String) -> String {
    let plain = heading.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
    var out = ""
    for scalar in plain.lowercased().unicodeScalars {
        if scalar == " " { out.append("-") }
        else if scalar == "-" || scalar == "_" || CharacterSet.alphanumerics.contains(scalar) { out.unicodeScalars.append(scalar) }
    }
    return out
}

private struct HelpParser {
    let document: String
    var title: String?
    var sections: [HelpSection] = []
    var issues: [String] = []
    private var current: (title: String, anchor: String, blocks: [HelpBlock], anchors: Set<String>)?
    private var used: [String: Int] = [:]

    init(document: String) { self.document = document }

    mutating func parse(_ markdown: String) {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        var paragraph: [String] = []
        func flush(_ parser: inout HelpParser) {
            guard !paragraph.isEmpty else { return }
            parser.append(.paragraph(paragraph.joined(separator: " ")))
            paragraph = []
        }
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let number = index + 1
            if trimmed.isEmpty { flush(&self); index += 1; continue }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush(&self)
                let fence = String(trimmed.prefix(3))
                var code: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[index]); index += 1
                }
                if index == lines.count { issues.append("\(document):\(number): a code block that never closes") }
                append(.code(code.joined(separator: "\n")))
                index += 1
                continue
            }
            if let level = headingLevel(trimmed) {
                flush(&self)
                let text = String(trimmed.dropFirst(level + 1)).trimmingCharacters(in: .whitespaces)
                if let issue = Self.inlineIssue(text) { issues.append("\(document):\(number): \(issue)") }
                switch level {
                case 1: if title == nil { title = text } else { issues.append("\(document):\(number): a second title") }
                case 2: startSection(text)
                default: append(.heading(level: level, text: text, anchor: anchor(for: text)))
                }
                index += 1
                continue
            }
            if trimmed.hasPrefix("|") {
                flush(&self)
                var rows: [[String]] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[index]))
                    if let issue = Self.inlineIssue(lines[index]) { issues.append("\(document):\(index + 1): \(issue)") }
                    index += 1
                }
                if rows.count >= 2, rows[1].allSatisfy({ $0.allSatisfy { "-: ".contains($0) } && !$0.isEmpty }) {
                    if rows.contains(where: { $0.count != rows[0].count }) {
                        issues.append("\(document):\(number): a table row with a different number of cells")
                    }
                    append(.table(header: rows[0], rows: Array(rows.dropFirst(2))))
                } else {
                    issues.append("\(document):\(number): a table without its header line")
                }
                continue
            }
            if trimmed.hasPrefix(">") {
                flush(&self)
                var quoted: [String] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quoted.append(String(lines[index].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    if let issue = Self.inlineIssue(quoted[quoted.count - 1]) { issues.append("\(document):\(index + 1): \(issue)") }
                    index += 1
                }
                append(.quote(quoted.joined(separator: " ")))
                continue
            }
            if paragraph.isEmpty, ["---", "***", "___"].contains(trimmed.replacingOccurrences(of: " ", with: "")) {
                append(.rule); index += 1; continue
            }
            if line.hasPrefix("\t") || (paragraph.isEmpty && line.hasPrefix("    ") && listMarker(line) == nil) {
                issues.append("\(document):\(number): an indented code block or a tab indent")
            }
            if line.range(of: #"^\s*\d{1,3}\) "#, options: .regularExpression) != nil {
                issues.append("\(document):\(number): a list numbered with ')'")
            }
            if listMarker(line) != nil {
                flush(&self)
                let (block, next) = list(lines, from: index)
                append(block)
                index = next
                continue
            }
            if let issue = unsupported(trimmed, previous: paragraph.last) {
                issues.append("\(document):\(number): \(issue)")
            }
            paragraph.append(trimmed)
            index += 1
        }
        flush(&self)
        closeSection()
    }

    private func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") && !text.hasSuffix("\\|") { text.removeLast() }
        // `\|` is a literal bar inside a cell.
        let marker = "\u{0}"
        return text.replacingOccurrences(of: "\\|", with: marker).components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: marker, with: "|").trimmingCharacters(in: .whitespaces) }
    }

    /// The indent, whether ordered, its number and where the text starts.
    private func listMarker(_ line: String) -> (indent: Int, ordered: Bool, number: Int, text: String)? {
        let indent = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(indent)
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            return (indent, false, 0, String(rest.dropFirst(2)))
        }
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count < 4, rest.dropFirst(digits.count).hasPrefix(". ") {
            return (indent, true, Int(digits) ?? 1, String(rest.dropFirst(digits.count + 2)))
        }
        return nil
    }

    /// A list from `start`: items at its indent, deeper ones as their children,
    /// continuation lines joined to the item; ends at a blank line not followed by
    /// more of the list, or at a line indented less.
    private mutating func list(_ lines: [String], from start: Int) -> (HelpBlock, Int) {
        guard let first = listMarker(lines[start]) else { return (.paragraph(""), start + 1) }
        var items: [HelpListItem] = []
        var index = start
        while index < lines.count {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                // A blank line continues the list only when more of it follows.
                var next = index + 1
                while next < lines.count, lines[next].trimmingCharacters(in: .whitespaces).isEmpty { next += 1 }
                if next < lines.count, listMarker(lines[next]) == nil, lines[next].prefix(while: { $0 == " " }).count > first.indent, !items.isEmpty {
                    issues.append("\(document):\(next + 1): a second paragraph inside a list item")
                }
                guard next < lines.count, let marker = listMarker(lines[next]), marker.indent >= first.indent else { break }
                index = next
                continue
            }
            let indent = line.prefix { $0 == " " }.count
            if let marker = listMarker(line), marker.indent == first.indent {
                guard marker.ordered == first.ordered else { break }
                if let issue = Self.inlineIssue(marker.text) { issues.append("\(document):\(index + 1): \(issue)") }
                items.append(HelpListItem(text: marker.text.trimmingCharacters(in: .whitespaces), children: []))
                index += 1
                continue
            }
            if let marker = listMarker(line), marker.indent > first.indent, !items.isEmpty {
                let (child, next) = list(lines, from: index)
                items[items.count - 1].children.append(child)
                index = next
                continue
            }
            guard indent > first.indent || line.hasPrefix("\t"), !items.isEmpty else { break }
            let text = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("\t") { issues.append("\(document):\(index + 1): a tab indent") }
            if text.hasPrefix("```") || text.hasPrefix("~~~") { issues.append("\(document):\(index + 1): a code block inside a list") }
            if let issue = unsupported(text, previous: nil) { issues.append("\(document):\(index + 1): \(issue)") }
            items[items.count - 1].text += " " + text
            index += 1
        }
        return (.list(ordered: first.ordered, start: first.ordered ? first.number : 0, items: items), index)
    }

    /// What the window doesn't draw: HTML blocks, images, setext headings, footnotes
    /// and reference-style link definitions.
    private func unsupported(_ line: String, previous: String?) -> String? {
        if line.hasPrefix("<"), let tag = line.dropFirst().split(whereSeparator: { !$0.isLetter && $0 != "/" }).first,
           ["div", "details", "summary", "br", "img", "p", "table", "span", "a", "sup", "sub", "!--", "/div", "/details", "/p"]
               .contains(tag.lowercased()) {
            return "HTML (\(tag))"
        }
        if line.hasPrefix("<!--") { return "an HTML comment" }
        if line.contains("![") { return "an image" }
        if line.range(of: #"\[\^[^\]]+\]"#, options: .regularExpression) != nil { return "a footnote" }
        if line.range(of: #"^\[[^\]]+\]:\s"#, options: .regularExpression) != nil { return "a reference link definition" }
        if previous != nil, !line.isEmpty, line.allSatisfy({ $0 == "=" || $0 == "-" }) { return "a setext heading" }
        if line.hasSuffix("\\") { return "a backslash line break" }
        return Self.inlineIssue(line)
    }

    /// What inline text can't draw (Foundation's Markdown keeps HTML as literal text):
    /// a tag or comment anywhere outside a code span, an image, a footnote.
    static func inlineIssue(_ text: String) -> String? {
        let outsideCode = text.replacingOccurrences(of: #"`[^`]*`"#, with: "", options: .regularExpression)
        if outsideCode.range(of: #"</?(div|details|summary|br|img|p|table|span|a|sup|sub|kbd|b|i|em|strong|code|pre|ul|ol|li|h[1-6]|hr|tr|td|th)(\s[^>]*)?/?>"#,
                             options: [.regularExpression, .caseInsensitive]) != nil { return "inline HTML" }
        if outsideCode.contains("<!--") { return "an HTML comment" }
        if outsideCode.contains("![") { return "an image" }
        if outsideCode.range(of: #"\[\^[^\]]+\]"#, options: .regularExpression) != nil { return "a footnote" }
        return nil
    }

    private mutating func anchor(for heading: String) -> String {
        let base = helpAnchor(heading)
        let count = used[base, default: 0]
        used[base] = count + 1
        let anchor = count == 0 ? base : "\(base)-\(count)"
        current?.anchors.insert(anchor)
        return anchor
    }

    private mutating func startSection(_ title: String) {
        closeSection()
        current = (title, "", [], [])
        let anchor = anchor(for: title)
        current?.anchor = anchor
    }

    private mutating func append(_ block: HelpBlock) {
        if current == nil {
            let title = self.title ?? document
            current = (title, helpAnchor(title), [], [helpAnchor(title)])
            used[helpAnchor(title), default: 0] += 1
        }
        current?.blocks.append(block)
    }

    private mutating func closeSection() {
        guard let current else { return }
        sections.append(HelpSection(document: document, anchor: current.anchor, title: current.title, blocks: current.blocks,
                                    anchors: current.anchors.union([current.anchor]),
                                    searchText: current.blocks.map(Self.words).joined(separator: "\n").lowercased()))
        self.current = nil
    }

    static func words(_ block: HelpBlock) -> String {
        switch block {
        case .heading(_, let text, _), .paragraph(let text), .code(let text), .quote(let text): text
        case .list(_, _, let items): items.map { ([$0.text] + $0.children.map(words)).joined(separator: "\n") }.joined(separator: "\n")
        case .table(let header, let rows): ([header] + rows).map { $0.joined(separator: " ") }.joined(separator: "\n")
        case .rule: ""
        }
    }
}
