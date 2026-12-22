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

    /// `files.locate`'s bounds, and what fits an ordinary request frame.
    public static let maximumCandidates = 16
    static let maximumBytes = 2048

    /// Nil for a link that can't name a file: another scheme, or nothing left of it.
    public init?(link: String) {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= Self.maximumBytes, !text.utf8.contains(0) else { return nil }
        var found: [Candidate] = []
        func add(_ candidate: Candidate) {
            guard !candidate.path.isEmpty, candidate.path != "/", candidate.path != "~/", !found.contains(candidate) else { return }
            found.append(candidate)
        }
        if let url = Self.fileURL(text) {
            add(url)
        } else if text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil || Self.isOtherScheme(text) {
            return nil
        } else {
            for shorter in Self.shortened(text) {
                let bare = Self.unwrapped(shorter)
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
        // Far more prose than path: the shortest readings are the likely ones, so the
        // middle goes.
        let first = Self.maximumCandidates / 4
        candidates = found.count <= Self.maximumCandidates ? found : found.prefix(first) + found.suffix(Self.maximumCandidates - first)
    }

    /// The text, then with its last word left out, again and again: the longest first,
    /// because a path's own spaces come before the prose after it.
    private static func shortened(_ text: String) -> [String] {
        var result = [text], rest = Substring(text)
        while let space = rest.lastIndex(of: " ") {
            rest = rest[..<space]
            while rest.last == " " { rest = rest.dropLast() }
            if rest.isEmpty { break }
            result.append(String(rest))
        }
        return result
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
