import Foundation

/// PV1: the little HTML that READMEs use, read as text for the preview: headings,
/// paragraphs, lists, line breaks, emphasis, links and images. Any other tag is dropped
/// and what it holds kept; comments, scripts and style sheets go whole. Nothing is run,
/// and no attribute but `href`, `src`, `alt`, `width` and `align` is read.
struct MarkdownHTML {
    /// Elements followed at once; past them an opening tag changes nothing.
    private static let mostOpen = 64
    private var styles: [(tag: String, style: MarkdownInline.Style)] = [] { didSet { style = styles.reduce(into: []) { $0.formUnion($1.style) } } }
    private var links: [String?] = []
    /// Open `div`, `p` and `center` elements, and whether each centres its text.
    private var aligned: [(tag: String, centered: Bool)] = []

    /// The open emphasis together, worked out when it changes and not for every piece of text.
    private(set) var style: MarkdownInline.Style = []
    var link: String? { links.last ?? nil }
    var centered: Bool { aligned.contains { $0.centered } }

    /// Emphasis never outlives the Markdown block it was opened in.
    mutating func endBlock() { if !styles.isEmpty { styles = [] }; links = [] }

    private static let emphasis: [String: MarkdownInline.Style] = [
        "b": .bold, "strong": .bold, "i": .italic, "em": .italic, "code": .code, "kbd": .code, "samp": .code, "tt": .code,
        "s": .strikethrough, "del": .strikethrough, "strike": .strikethrough, "u": .underline, "ins": .underline,
        "sup": .superscript, "sub": .lowered,
    ]
    private static let hidden: Set<String> = ["script", "style", "template", "svg", "iframe", "object", "noscript"]
    private static let flowing: Set<String> = ["p", "div", "center", "section", "article", "header", "footer", "details", "summary", "table", "thead",
                                               "tbody", "tr", "ul", "ol", "dl", "dt", "dd", "blockquote", "figure", "figcaption", "picture"]

    /// One inline tag (or comment) inside a Markdown paragraph.
    mutating func inline(_ raw: String) -> [MarkdownInline] {
        var found: [MarkdownInline] = []
        for token in Self.tokens(raw) {
            switch token {
            case .text(let text): found.append(MarkdownInline(text, style: style, link: link))
            case .tag(let tag): if let piece = apply(tag) { found.append(piece) }
            }
        }
        return found
    }

    /// What an inline tag draws, if anything; emphasis and links change the state.
    private mutating func apply(_ tag: Tag) -> MarkdownInline? {
        if let style = Self.emphasis[tag.name] {
            if tag.closing { if let at = styles.lastIndex(where: { $0.tag == tag.name }) { styles.remove(at: at) } }
            else if !tag.empty, styles.count < Self.mostOpen { styles.append((tag.name, style)) }
            return nil
        }
        switch tag.name {
        case "br": return MarkdownInline("\u{2028}")
        case "a":
            if tag.closing { _ = links.popLast() } else if !tag.empty, links.count < Self.mostOpen { links.append(tag.attributes["href"]) }
            return nil
        case "img":
            guard !tag.closing, let source = tag.attributes["src"], !source.isEmpty else { return nil }
            let width = tag.attributes["width"].flatMap { value in Int(value.prefix { $0.isASCII && $0.isNumber }) }
            // A percentage isn't points.
            let points = tag.attributes["width"]?.hasSuffix("%") == true ? nil : width.flatMap { $0 > 0 ? $0 : nil }
            return MarkdownInline(tag.attributes["alt"] ?? "", style: style, link: link, image: MarkdownImage(source: source, width: points))
        default: return nil
        }
    }

    /// A block of HTML as the preview's blocks.
    mutating func blocks(_ raw: String, lines: ClosedRange<Int>) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = [], text: [MarkdownInline] = []
        var kind = MarkdownBlock.Kind.paragraph, marker: MarkdownMarker?, preformatted = false, skipping: String?
        func flush(_ html: MarkdownHTML) {
            let trimmed = preformatted ? text : Self.trimmed(text)
            if trimmed.contains(where: { $0.image != nil || !$0.text.isEmpty }) {
                result.append(MarkdownBlock(kind: kind, text: trimmed, containers: [], marker: marker, centered: html.centered, lines: lines))
            }
            text = []; marker = nil
        }
        for token in Self.tokens(raw) {
            if Task.isCancelled { return [] }
            switch token {
            case .text(let words):
                guard skipping == nil else { continue }
                let shown = preformatted ? words : Self.collapsed(words, after: text.last?.text)
                if !shown.isEmpty { text.append(MarkdownInline(shown, style: preformatted ? [] : style, link: link)) }
            case .tag(let tag):
                if let waiting = skipping { if tag.closing, tag.name == waiting { skipping = nil }; continue }
                if Self.hidden.contains(tag.name) { if !tag.closing, !tag.empty { skipping = tag.name }; continue }
                if tag.name.count == 2, tag.name.first == "h", let level = tag.name.last?.wholeNumberValue, (1...6).contains(level) {
                    flush(self)
                    align(tag)
                    kind = tag.closing ? .paragraph : .heading(level: level, anchor: "")
                } else if tag.name == "pre" {
                    flush(self)
                    preformatted = !tag.closing
                    kind = tag.closing ? .paragraph : .code(language: nil)
                } else if tag.name == "li" {
                    flush(self)
                    if !tag.closing { marker = .bullet }
                } else if tag.name == "hr" {
                    flush(self)
                    result.append(MarkdownBlock(kind: .rule, text: [], containers: [], marker: nil, centered: false, lines: lines))
                } else if Self.flowing.contains(tag.name) {
                    flush(self)
                    align(tag)
                    if tag.name == "summary" { if tag.closing { closeStyle("summary") } else if styles.count < Self.mostOpen { styles.append(("summary", .bold)) } }
                } else if tag.name == "td" || tag.name == "th" {
                    if tag.closing { text.append(MarkdownInline("  ")) }
                } else if !(preformatted && tag.name == "code"), let piece = apply(tag) { text.append(piece) }
            }
        }
        flush(self)
        endBlock()
        return result
    }

    private mutating func closeStyle(_ tag: String) { if let at = styles.lastIndex(where: { $0.tag == tag }) { styles.remove(at: at) } }
    private mutating func align(_ tag: Tag) {
        // Elements whose end can be left out aren't followed past their block.
        if tag.closing {
            if let at = aligned.lastIndex(where: { $0.tag == tag.name }) { aligned.removeSubrange(at...) }
        } else if !tag.empty, aligned.count < Self.mostOpen {
            aligned.append((tag.name, tag.name == "center" || tag.attributes["align"]?.lowercased() == "center"))
        }
    }

    // MARK: Reading tags

    struct Tag: Equatable {
        var name: String
        var closing = false
        /// `<br/>`.
        var empty = false
        var attributes: [String: String] = [:]
    }
    enum Token: Equatable {
        case text(String)
        case tag(Tag)
    }

    /// Text and tags in order; comments, declarations and processing instructions dropped.
    /// A `<` that starts no tag is text.
    static func tokens(_ raw: String) -> [Token] {
        var result: [Token] = []
        let source = Array(raw.unicodeScalars)
        var index = 0, start = 0
        func text(_ end: Int) {
            guard end > start else { return }
            var view = String.UnicodeScalarView(); view.append(contentsOf: source[start..<end])
            result.append(.text(decoded(String(view))))
        }
        func find(_ wanted: String, from: Int) -> Int? {
            let wanted = Array(wanted.unicodeScalars)
            var at = from
            while at + wanted.count <= source.count {
                if source[at] == wanted[0], Array(source[at..<(at + wanted.count)]) == wanted { return at + wanted.count }
                at += 1
            }
            return nil
        }
        // Looked for once: a text full of unfinished comments isn't searched again and again.
        var noComment = false, unfinished = 0
        let lastEnd = source.lastIndex(of: ">") ?? -1
        while index < source.count {
            guard source[index] == "<", index + 1 < source.count else { index += 1; continue }
            let next = source[index + 1]
            if next == "!" || next == "?" {
                let comment = index + 3 < source.count && source[index + 2] == "-" && source[index + 3] == "-"
                if comment ? noComment : index > lastEnd { index += 1; continue }
                guard let end = comment ? find("-->", from: index + 4) : find(">", from: index + 1) else {
                    if comment { noComment = true }
                    index += 1; continue
                }
                text(index); index = end; start = end
                continue
            }
            guard next == "/" || isLetter(next), index < lastEnd, unfinished < 1000 else { index += 1; continue }
            guard let (tag, end) = tag(source, at: index) else { unfinished += 1; index += 1; continue }
            text(index); result.append(.tag(tag)); index = end; start = end
        }
        text(source.count)
        return result
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool { scalar.isASCII && scalar.properties.isAlphabetic }
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" }

    /// A longer tag is text, so that one never closed isn't read to the text's end from
    /// every `<` in it.
    private static let longestTag = 4096
    /// The tag at `<`, and the index after its `>`. A `<` in it, outside quotes, means it
    /// was never closed.
    private static func tag(_ all: [Unicode.Scalar], at start: Int) -> (Tag, Int)? {
        let source = all[..<min(all.count, start + longestTag)]
        var index = start + 1
        var tag = Tag(name: "")
        if source[index] == "/" { tag.closing = true; index += 1 }
        func word(_ stops: (Unicode.Scalar) -> Bool) -> String {
            var view = String.UnicodeScalarView()
            while index < source.endIndex, !isSpace(source[index]), source[index] != "<", !stops(source[index]) { view.append(source[index]); index += 1 }
            return String(view)
        }
        tag.name = word { $0 == ">" || $0 == "/" }.lowercased()
        guard let first = tag.name.unicodeScalars.first, isLetter(first), tag.name.count <= 32 else { return nil }
        while index < source.endIndex {
            if source[index] == ">" { return (tag, index + 1) }
            if source[index] == "<" { return nil }
            if source[index] == "/" { tag.empty = index + 1 < source.endIndex && source[index + 1] == ">"; index += 1; continue }
            if isSpace(source[index]) { index += 1; continue }
            let name = word { $0 == "=" || $0 == ">" || $0 == "/" }.lowercased()
            while index < source.endIndex, isSpace(source[index]) { index += 1 }
            guard index < source.endIndex, source[index] == "=" else {
                if name.isEmpty { index += 1 }
                continue
            }
            index += 1
            while index < source.endIndex, isSpace(source[index]) { index += 1 }
            guard index < source.endIndex else { return nil }
            var value = ""
            if source[index] == "\"" || source[index] == "'" {
                let quote = source[index]
                index += 1
                var view = String.UnicodeScalarView()
                while index < source.endIndex, source[index] != quote { view.append(source[index]); index += 1 }
                guard index < source.endIndex else { return nil }
                index += 1
                value = String(view)
            } else { value = word { $0 == ">" } }
            if !name.isEmpty, tag.attributes[name] == nil, tag.attributes.count < 32 { tag.attributes[name] = decoded(value) }
        }
        return nil
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "copy": "©", "reg": "®", "trade": "™", "hellip": "…",
        "mdash": "—", "ndash": "–", "bull": "•", "middot": "·", "rarr": "→", "larr": "←", "check": "✓", "times": "×",
    ]
    static func decoded(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = "", rest = Substring(text)
        while let at = rest.firstIndex(of: "&") {
            result += rest[..<at]
            rest = rest[at...]
            guard let end = rest.prefix(12).firstIndex(of: ";") else { result += "&"; rest = rest.dropFirst(); continue }
            let name = rest[rest.index(after: at)..<end]
            var found = entities[String(name)]
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                found = value.flatMap(Unicode.Scalar.init).flatMap { $0.value == 0 ? nil : String(Character($0)) }
            }
            if let found { result += found; rest = rest[rest.index(after: end)...] } else { result += "&"; rest = rest.dropFirst() }
        }
        return result + rest
    }

    /// Runs of white space as one space; none at a line's start.
    private static func collapsed(_ text: String, after previous: String?) -> String {
        var result = "", space = previous.map { $0.last.map { $0 == " " || $0 == "\u{2028}" } ?? false } ?? true
        for character in text {
            if character == " " || character == "\n" || character == "\t" { if !space { result.append(" ") }; space = true }
            else { result.append(character); space = false }
        }
        return result
    }
    private static func trimmed(_ text: [MarkdownInline]) -> [MarkdownInline] {
        func blank(_ piece: MarkdownInline) -> Bool { piece.image == nil && piece.text.allSatisfy { $0 == " " || $0 == "\u{2028}" } }
        guard let first = text.firstIndex(where: { !blank($0) }), let last = text.lastIndex(where: { !blank($0) }) else { return [] }
        var text = Array(text[first...last])
        if let last = text.last, last.image == nil {
            text[text.count - 1].text = String(last.text.reversed().drop { $0 == " " }.reversed())
        }
        return text
    }
}
