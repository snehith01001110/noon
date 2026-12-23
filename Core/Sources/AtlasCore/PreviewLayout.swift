import Foundation

// PV1: the rules of a file shown beside its preview: which panes show, where the text's
// links and images lead, and how the two panes scroll together. No views, no reading.

/// What the switch in a previewed file's toolbar offers.
public enum PreviewChoice: String, CaseIterable, Sendable {
    case source, both, preview
}

public enum PreviewLayout {
    /// Side by side needs room for two columns (a commit's Split, too).
    public static let sideBySideWidth: Double = 760
    /// The user's two choices, kept apart: a narrow window never forgets side by side.
    public static let wideKey = "atlas.previewWide", narrowKey = "atlas.previewNarrow"

    public static func isWide(_ width: Double) -> Bool { width >= sideBySideWidth }
    public static func offered(width: Double) -> [PreviewChoice] { isWide(width) ? PreviewChoice.allCases : [.source, .preview] }

    /// What shows. `revealing`: a search result or a `file:line` was opened here, so the
    /// source shows whatever was chosen, until the user picks again.
    public static func shown(wide: PreviewChoice, narrow: PreviewChoice, width: Double, revealing: Bool) -> PreviewChoice {
        if isWide(width) { return revealing && wide == .preview ? .both : wide }
        return revealing || narrow == .source ? .source : .preview
    }
}

/// The text files that have a preview, by name.
public enum PreviewedText: Sendable {
    case markdown, svg

    public init?(path: String) {
        switch (path.lowercased() as NSString).pathExtension {
        case "md", "markdown", "mdown", "mkd", "mdc": self = .markdown
        case "svg": self = .svg
        default: return nil
        }
    }
}

/// Where a link or an image in a previewed file leads. The file is untrusted: only a file
/// under the same root, a heading, or the web and mail (on a click) are ever followed.
public enum PreviewReference: Equatable, Sendable {
    /// A heading of the same page.
    case anchor(String)
    /// A file (or folder) by its raw path under the same root; empty for the root itself.
    case file(path: [UInt8], anchor: String?, line: Int?)
    /// `https`, `http` or `mailto`.
    case web(URL)
    /// Anything else, as written.
    case refused(String)

    /// `destination` as written in the file at `file` (its raw path under its root). A
    /// leading `/` starts at the root, as on GitHub.
    public init(_ destination: String, in file: [UInt8]) {
        let text = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 8192, !text.unicodeScalars.contains(where: { $0.value < 32 }) else { self = .refused(text); return }
        if text.hasPrefix("#") { self = .anchor(String(text.dropFirst())); return }
        if text.hasPrefix("//") { self = Self.web("https:" + text) ?? .refused(text); return }
        if let colon = text.firstIndex(of: ":"), Self.isScheme(text[..<colon]) {
            // `README.md:12` is a line, not a scheme.
            let rest = text[text.index(after: colon)...]
            if !(text[..<colon].contains(".") && rest.first?.isNumber == true) { self = Self.web(text) ?? .refused(text); return }
        }
        var path = Substring(text), anchor: String?, line: Int?
        if let hash = path.firstIndex(of: "#") {
            let fragment = String(path[path.index(after: hash)...])
            path = path[..<hash]
            // GitHub's `#L12` and `#L12-L20`.
            if fragment.first == "L", let number = Int(fragment.dropFirst().prefix { $0.isASCII && $0.isNumber }), number > 0 { line = number }
            else if !fragment.isEmpty { anchor = fragment }
        }
        if let query = path.firstIndex(of: "?") { path = path[..<query] }
        if let colon = path.lastIndex(of: ":"), let number = Int(path[path.index(after: colon)...]), number > 0 {
            line = number; path = path[..<colon]
        }
        guard let raw = Self.bytes(path), !raw.contains(0) else { self = .refused(text); return }
        // From the root, or from the file's own folder.
        var parts = raw.first == UInt8(ascii: "/") ? [] : file.split(separator: UInt8(ascii: "/")).dropLast().map(Array.init)
        for part in raw.split(separator: UInt8(ascii: "/")) {
            if part.elementsEqual(".".utf8) { continue }
            if part.elementsEqual("..".utf8) {
                guard !parts.isEmpty else { self = .refused(text); return }
                parts.removeLast()
            } else { parts.append(Array(part)) }
        }
        self = .file(path: Array(parts.joined(separator: [UInt8(ascii: "/")])), anchor: anchor, line: line)
    }

    private static func isScheme(_ text: Substring) -> Bool {
        guard let first = text.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0)) }
    }
    /// The schemes a click may open, and no other.
    public static func web(_ text: String) -> PreviewReference? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "https", "http": return url.host?.isEmpty == false ? .web(url) : nil
        case "mailto": return .web(url)
        default: return nil
        }
    }
    /// Percent escapes as the bytes they stand for; nil for a broken one.
    private static func bytes(_ text: Substring) -> [UInt8]? {
        var result: [UInt8] = []
        var rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "%") else { result.append(byte); continue }
            guard rest.count >= 2, let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) else { return nil }
            result.append(value); rest = rest.dropFirst(2)
        }
        return result
    }
}

/// How far down the page each source line is drawn: a few known lines, and even steps
/// between them. One pane's place is read as a line (12.5 is half way through line 12) and
/// the other is put at that line.
public struct PreviewScrollMap: Equatable, Sendable {
    public private(set) var lines: [Double] = []
    public private(set) var offsets: [Double] = []

    /// `points` in the page's order, then its end. A line or an offset that goes back (a
    /// footnote, an HTML block's pieces) is left out, so both rise together.
    public init(points: [(line: Double, offset: Double)], endLine: Double, endOffset: Double) {
        for point in [(line: 1, offset: 0)] + points + [(line: endLine, offset: endOffset)] {
            guard let line = lines.last, let offset = offsets.last else { lines.append(point.line); offsets.append(point.offset); continue }
            if point.line > line, point.offset >= offset { lines.append(point.line); offsets.append(point.offset) }
        }
    }

    public func offset(line: Double) -> Double { Self.interpolate(line, from: lines, to: offsets) }
    public func line(offset: Double) -> Double { Self.interpolate(offset, from: offsets, to: lines) }

    private static func interpolate(_ value: Double, from: [Double], to: [Double]) -> Double {
        guard let first = from.first, let last = from.last, value.isFinite else { return to.first ?? 0 }
        if value <= first { return to[0] }
        if value >= last { return to[to.count - 1] }
        // The last known point at or before the value.
        var low = 0, high = from.count - 1
        while low + 1 < high { let middle = (low + high) / 2; if from[middle] <= value { low = middle } else { high = middle } }
        let span = from[high] - from[low]
        return span > 0 ? to[low] + (to[high] - to[low]) * (value - from[low]) / span : to[low]
    }
}
