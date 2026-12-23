import Foundation

/// PV1: whether an SVG can be handed to the system's drawing code, which draws in this
/// app: a few hundred characters can name each other until they are billions of shapes
/// (`<use>` in `<use>`), and it would try them all. The file is only counted here, and
/// one that can't be read as XML isn't drawn.
public struct SVGCheck: Equatable, Sendable {
    /// Shapes drawn at most, those drawn again by reference counted each time.
    public static let mostElements = 50_000.0
    public static let mostDepth = 200
    /// Pictures held in the file itself (`data:`), whose own sizes are for the caller to check.
    public let embedded: [Data]

    /// Nil for one that must not be drawn.
    public init?(_ text: String) {
        // An XML entity is another way to write a little that reads as a lot.
        guard !text.contains("<!ENTITY") else { return nil }
        let reader = Reader(), parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), !reader.refused, let drawn = reader.drawn(), drawn <= Self.mostElements else { return nil }
        embedded = reader.embedded
    }

    private final class Reader: NSObject, XMLParserDelegate {
        struct Element {
            var parts: [Int] = []
            /// What it names, and how many times that is drawn for it.
            var names: [(id: String, times: Double)] = []
        }
        var elements: [Element] = [], open: [Int] = [], ids: [String: [Int]] = [:], embedded: [Data] = []
        var refused = false
        private var inStyle = false, css = "", points = 0.0
        /// These name what they lead to or move, and draw nothing for it.
        private static let pointing: Set<String> = ["a", "animate", "animateTransform", "animateMotion", "animateColor", "set", "script"]

        private func refuse(_ parser: XMLParser) { refused = true; parser.abortParsing() }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = name.split(separator: ":").last.map(String.init) ?? name
            guard Double(elements.count) < SVGCheck.mostElements, open.count < SVGCheck.mostDepth else { return refuse(parser) }
            var element = Element()
            let corners = Double(max(attributes["d"]?.utf8.count ?? 0, attributes["points"]?.utf8.count ?? 0)) / 2 + 1
            points += corners
            for (key, value) in attributes {
                if key == "id" { ids[value, default: []].append(elements.count) }
                if key == "href" || key.hasSuffix(":href"), !Self.pointing.contains(local) {
                    let target = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if target.hasPrefix("#") { element.names.append((Self.id(target.dropFirst()), 1)) }
                    else if target.lowercased().hasPrefix("data:") {
                        // A drawing within the drawing isn't counted, so it isn't drawn.
                        guard let comma = target.firstIndex(of: ","), !target[..<comma].lowercased().contains("svg"),
                              let data = Data(base64Encoded: String(target[target.index(after: comma)...]), options: .ignoreUnknownCharacters) else { return refuse(parser) }
                        embedded.append(data)
                    }
                }
                if value.contains("(") {
                    guard let named = Self.urls(value) else { return refuse(parser) }
                    // A marker is drawn at each corner.
                    let times = key.hasPrefix("marker") || value.contains("marker") ? corners : 1
                    element.names += named.map { ($0, times) }
                }
            }
            if let parent = open.last { elements[parent].parts.append(elements.count) }
            open.append(elements.count)
            elements.append(element)
            inStyle = local == "style"
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { _ = open.popLast(); inStyle = false }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if inStyle { css += string } }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { if inStyle { css += String(decoding: data, as: UTF8.self) } }

        private static func id(_ text: Substring) -> String { text.removingPercentEncoding ?? String(text) }
        /// The `url(#id)`s of a value; nil for one written so as not to be read.
        private static func urls(_ text: String) -> [String]? {
            guard text.range(of: "url", options: .caseInsensitive) != nil || text.contains("\\") else { return [] }
            guard !text.contains("\\") else { return nil }
            return text.matches(of: /(?i)url\(\s*['"]?\s*#([^'")]*)/).map { id($0.output.1.trimmingCharacters(in: .whitespacesAndNewlines)[...]) }
        }

        /// Shapes drawn, or nil when something names itself.
        func drawn() -> Double? {
            guard !elements.isEmpty else { return nil }
            guard let styled = Self.urls(css) else { return nil }
            var costs = [Double?](repeating: nil, count: elements.count), entered = [Bool](repeating: false, count: elements.count)
            func cost(_ start: Int) -> Double? {
                var waiting = [start]
                while let at = waiting.last {
                    if costs[at] != nil { waiting.removeLast(); continue }
                    var needed: [Int] = [], sum = 1.0
                    for part in elements[at].parts { if let known = costs[part] { sum += known } else { needed.append(part) } }
                    for name in elements[at].names {
                        for target in ids[name.id] ?? [] { if let known = costs[target] { sum += known * name.times } else { needed.append(target) } }
                    }
                    if needed.isEmpty { costs[at] = min(sum, 1e15); waiting.removeLast(); continue }
                    if entered[at] { return nil } // it waits for itself
                    entered[at] = true
                    waiting += needed
                }
                return costs[start]
            }
            // One already waited for further down is worked out there; only a real cycle comes back.
            guard let whole = cost(0) else { return nil }
            // A style sheet can give any shape a mask, a pattern or a marker.
            var most = 0.0
            for id in Set(styled) { for target in ids[id] ?? [] { guard let one = cost(target) else { return nil }; most = max(most, one) } }
            let markers = css.contains("marker") ? points * most : 0
            return whole * (1 + most * Double(min(4, Set(styled).count))) + markers
        }
    }
}
