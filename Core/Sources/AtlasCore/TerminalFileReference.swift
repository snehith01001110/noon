import Foundation

/// TL3: what a link clicked in a terminal may name, likeliest first: agents print paths
/// with a line after them (`src/a.rs:42:5`, `a.swift(12,3)`, `a.md#L7`), quoted, at a
/// sentence's end, and with spaces the terminal can't tell from the words that follow.
/// Which one is a file is for the terminal's own computer to say (`files.locate`).
public struct TerminalFileReference: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        /// Absolute, under `~/`, or relative to where the terminal is.
        public let path: String
        /// 1-based, as printed; nil when none was.
        public let line: Int?
        public init(path: String, line: Int? = nil) { self.path = path; self.line = line }
    }
    public let candidates: [Candidate]
    /// The path to name when none of them exists.
    public let shown: String

    /// `files.locate`'s bounds, and what fits an ordinary request frame.
    public static let maximumCandidates = 16
    static let maximumBytes = 2048

    /// Nil for a link that can't name a file: another scheme, or nothing left of it.
    /// `clicked`: the character clicked. The terminal's pattern can take in several words
    /// ("/tmp/a and src/b.rs"), so only a reading that covers it counts.
    public init?(link: String, clicked: Int? = nil) {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let clicked = max(0, (clicked ?? 0) - link.prefix { $0.isWhitespace }.count)
        guard !text.isEmpty, text.utf8.count <= Self.maximumBytes, !text.utf8.contains(0) else { return nil }
        var found: [Candidate] = []
        func add(_ candidate: Candidate) {
            guard !candidate.path.isEmpty, candidate.path != "/", candidate.path != "~/", !found.contains(candidate) else { return }
            found.append(candidate)
        }
        if let url = Self.fileURL(text) {
            add(url)
            shown = url.path
        } else if text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil || Self.isOtherScheme(text) {
            return nil
        } else {
            let (readings, named) = Self.readings(text, clicked: clicked)
            shown = Self.position(Self.unwrapped(named)).path
            for reading in readings {
                let bare = Self.unwrapped(reading)
                let parsed = Self.position(bare)
                add(parsed)
                // A name that really ends in ":12" or "(1)".
                if parsed.path != bare { add(Candidate(path: bare)) }
                // Git's diff headers.
                if parsed.path.hasPrefix("a/") || parsed.path.hasPrefix("b/") {
                    add(Candidate(path: String(parsed.path.dropFirst(2)), line: parsed.line))
                }
            }
        }
        guard !found.isEmpty else { return nil }
        // Too many: the longest hold a path's own spaces, the shortest leave out prose.
        let longest = 4
        candidates = found.count <= Self.maximumCandidates ? found
            : found.prefix(longest) + found.suffix(Self.maximumCandidates - longest)
    }

    /// The runs of words around the clicked one that may be a path, the longest first (a
    /// path's own spaces come before the prose beside it), and the likeliest one's text. A
    /// path starts at the text's start or at a word with a "/"; or the word is a bare name.
    private static func readings(_ text: String, clicked: Int) -> ([String], named: String) {
        var words: [Range<String.Index>] = [], at = text.startIndex
        while at < text.endIndex {
            let end = text[at...].firstIndex(of: " ") ?? text.endIndex
            if end > at { words.append(at..<end) }
            at = end < text.endIndex ? text.index(after: end) : end
        }
        let target = text.index(text.startIndex, offsetBy: clicked, limitedBy: text.endIndex) ?? text.endIndex
        let chosen = words.lastIndex { $0.lowerBound <= target } ?? 0
        let starts = (0...chosen).filter { $0 == 0 || text[words[$0]].contains("/") }
        // It ends by the first word with an extension from there on; without one, anywhere.
        let ends = (chosen..<words.count).filter {
            position(unwrapped(String(text[words[$0]]))).path.range(of: #"\.\w{1,10}$"#, options: .regularExpression) != nil
        }
        var runs = starts.flatMap { start in (chosen...(ends.first ?? words.count - 1)).map { (start, $0) } }
        // Or by a later one: "Client 2.0 Assets/logo.svg".
        runs += ends.dropFirst().prefix(2).map { (0, $0) }
        if starts.last != chosen { runs.append((chosen, chosen)) }
        runs.sort { ($0.1 - $0.0, $1.0) > ($1.1 - $1.0, $0.0) }
        func string(_ run: (Int, Int)) -> String { String(text[words[run.0].lowerBound..<words[run.1].upperBound]) }
        // For words only: a path whose folder's name goes on after a space.
        var named = (starts.last ?? 0, chosen)
        while named.1 + 1 < words.count, let first = text[words[named.1 + 1]].first, !"/~.".contains(first),
              text[words[named.1 + 1]].contains("/"), text[words[named.1]].split(separator: "/").last?.contains(".") != true { named.1 += 1 }
        return (runs.map(string), string(named))
    }

    private static let openers: Set<Character> = ["\"", "'", "`", "(", "[", "<", "{", "“", "‘"]
    private static let closers: [Character: Character] = [")": "(", "]": "[", ">": "<", "}": "{"]

    /// Without the quotes, brackets and punctuation around it. A closing bracket stays
    /// when its opening one is inside (`app/[id]`, `a.ts(12)`).
    private static func unwrapped(_ text: String) -> String {
        var value = Substring(text)
        while let first = value.first, openers.contains(first) {
            if let close = closers.first(where: { $0.value == first })?.key, value.dropFirst().contains(close),
               value.last != close { break } // "[id]/page.tsx"
            value = value.dropFirst()
        }
        while let last = value.last {
            if let open = closers[last] {
                guard value.filter({ $0 == last }).count > value.filter({ $0 == open }).count else { break }
            } else if !".,;:!?\"'`”’…".contains(last) || value == "." || value == ".." || value.hasSuffix("/..") || value.hasSuffix("/.") {
                break
            }
            value = value.dropLast()
        }
        return String(value)
    }

    /// Splits a printed position off a path: `:42`, `:42:5`, `:42-50`, `(42)`, `(42,5)`,
    /// `#L42`, `#L42-L50`, `#L42C5`.
    private static func position(_ text: String) -> Candidate {
        for pattern in [#":(\d{1,9})(?::\d{1,9})?(?:-\d{1,9}(?::\d{1,9})?)?$"#, #"\((\d{1,9})(?:, ?\d{1,9})?\)$"#,
                        #"#L?(\d{1,9})(?:C\d{1,9})?(?:-L?\d{1,9}(?:C\d{1,9})?)?$"#] {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let whole = Range(match.range, in: text), let digits = Range(match.range(at: 1), in: text),
                  whole.lowerBound > text.startIndex else { continue }
            let line = Int(text[digits]) ?? 0
            return Candidate(path: String(text[..<whole.lowerBound]), line: line > 0 ? line : nil)
        }
        return Candidate(path: text)
    }

    /// `file:///a%20b.md#L3`, `file://host/a` (the terminal's own computer, whatever the
    /// host says) and `file:/a`.
    private static func fileURL(_ text: String) -> Candidate? {
        guard text.lowercased().hasPrefix("file:") else { return nil }
        var rest = text.dropFirst("file:".count)
        if rest.hasPrefix("//") {
            rest = rest.dropFirst(2)
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            rest = rest[slash...]
        }
        guard rest.hasPrefix("/") else { return nil }
        // The position is read before decoding: an encoded "#" or ":" is the name's own.
        let parsed = position(unwrapped(String(rest)))
        guard let path = parsed.path.removingPercentEncoding, !path.utf8.contains(0) else { return nil }
        return Candidate(path: path, line: parsed.line)
    }

    /// Schemes without "//" that the terminal also links.
    private static func isOtherScheme(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["file:", "mailto:", "tel:", "magnet:", "news:", "ssh:", "javascript:", "data:"].contains(where: lower.hasPrefix)
    }
}
