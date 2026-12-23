import Foundation

// KB4: how languages write a definition, for what no grammar or index says: a function's
// own variables and parameters, languages Noon has no grammar for, and definitions not
// committed yet. Found by the words around the name, so it can miss one, and takes a
// line that only looks like one.

/// Languages whose files use each other's definitions, written alike.
public enum SourcePatterns: CaseIterable, Sendable {
    case swift, script, python, go, rust, jvm, cSharp, c, ruby, php, dart, lua, shell, graphQL, proto

    public init?(_ language: FileLanguage) {
        switch language {
        case .swift: self = .swift
        case .typeScript, .typeScriptReact, .javaScript, .javaScriptReact, .vue, .svelte: self = .script
        case .python: self = .python
        case .go: self = .go
        case .rust: self = .rust
        case .java, .kotlin: self = .jvm
        case .cSharp: self = .cSharp
        case .c, .cpp, .objectiveC: self = .c
        case .ruby: self = .ruby
        case .php: self = .php
        case .dart: self = .dart
        case .lua: self = .lua
        case .shell: self = .shell
        case .graphQL: self = .graphQL
        case .proto: self = .proto
        default: return nil
        }
    }
    /// The files to look in, as Find in Files takes them.
    public var files: String {
        switch self {
        case .swift: "*.swift"
        case .script: "*.ts, *.tsx, *.mts, *.cts, *.js, *.jsx, *.mjs, *.cjs, *.vue, *.svelte"
        case .python: "*.py, *.pyi"
        case .go: "*.go"
        case .rust: "*.rs"
        case .jvm: "*.java, *.kt, *.kts"
        case .cSharp: "*.cs"
        case .c: "*.c, *.h, *.cc, *.cpp, *.cxx, *.hpp, *.hh, *.m, *.mm"
        case .ruby: "*.rb, Rakefile, Gemfile"
        case .php: "*.php"
        case .dart: "*.dart"
        case .lua: "*.lua"
        case .shell: "*.sh, *.bash, *.zsh"
        case .graphQL: "*.graphql, *.gql"
        case .proto: "*.proto"
        }
    }

    /// A line that defines the name, for this Mac's expressions and the runtime's alike (no
    /// looking around; the name is in a group).
    public func definition(of name: String) -> String {
        let n = "(\(NSRegularExpression.escapedPattern(for: name)))", end = #"(?:[^\w$]|$)"#
        // The words before a method's or a field's name.
        let types = #"(?:[\w<>\[\],.?*&:@]+\s+)"#
        let parts: [String] = switch self {
        case .swift: [#"\b(?:func|class|struct|enum|protocol|actor|typealias|associatedtype|let|var|case|macro)\s+`?"# + n + end, #"\bfor\s+"# + n + #"\s+in\b"#]
        case .script: [
            #"\b(?:function\*?|class|interface|type|enum|namespace|const|let|var)\s+"# + n + end,
            #"\b(?:const|let|var)\s*[{\[][^=\n]*\b"# + n + #"\b[^=\n]*[}\]]\s*="#,
            #"^\s*(?:(?:public|private|protected|static|async|override|get|set|readonly|abstract)\s+)*"# + n + #"\s*(?:<[^>\n]*>)?\([^;\n]*\{\s*$"#,
        ]
        case .python: [#"^\s*(?:async\s+)?(?:def|class)\s+"# + n + end, #"^\s*"# + n + #"\s*(?::[^=\n]+)?=(?:[^=]|$)"#, #"\b(?:for|as)\s+"# + n + end]
        case .go: [#"\bfunc\s+(?:\([^)\n]*\)\s*)?"# + n + end, #"\b(?:type|const|var)\s+"# + n + end, #"\b"# + n + #"\s*(?:,[^:=\n]*)?:="#]
        case .rust: [#"\b(?:fn|struct|enum|trait|type|const|static|mod|union|let|macro_rules!)\s+(?:mut\s+)?"# + n + end]
        case .jvm: [
            #"\b(?:class|interface|enum|record|object|fun|val|var|typealias)\s+(?:<[^>\n]*>\s*)?(?:\w+\.)?"# + n + end,
            #"^\s*"# + types + "{1,8}" + n + #"\s*\([^;=\n]*$"#,
            #"^\s*"# + types + "{1,6}" + n + #"\s*=(?:[^=]|$)"#, #"\b(?:public|private|protected|static|final)\s+"# + types + "+" + n + #"\s*;"#,
        ]
        case .cSharp, .dart: [
            #"\b(?:class|interface|enum|record|struct|namespace|delegate|mixin|extension|typedef|var|final|const)\s+"# + n + end,
            #"^\s*"# + types + "{1,8}" + n + #"\s*(?:<[^>\n]*>)?\([^;=\n]*(?:\{|=>.*)?\s*$"#,
            #"^\s*"# + types + "{1,6}" + n + #"\s*(?:=(?:[^=]|$)|\{\s*get)"#, #"\b(?:public|private|protected|internal|static|late)\s+"# + types + "+" + n + #"\s*;"#,
        ]
        case .c: [
            #"\b(?:struct|class|enum|union|namespace)\s+"# + n + #"\s*(?:[:{]|final\b|$)"#, #"#\s*define\s+"# + n + end, #"\btypedef\b[^\n]*\b"# + n + #"\s*;"#,
            #"^[A-Za-z_][\w\s*&:<>,~]*[\s*&:]"# + n + #"\s*\([^;\n]*$"#, #"^[-+]\s*\([^)\n]*\)\s*"# + n + end, #"@(?:interface|protocol|implementation)\s+"# + n + end,
            #"^\s*(?:[\w:<>,]+[\s*&]+)+"# + n + #"\s*(?:\[[^\]\n]*\]\s*)?=(?:[^=]|$)"#,
        ]
        case .ruby: [#"\b(?:def|class|module)\s+(?:self\.)?"# + n + end, #"^\s*@{0,2}"# + n + #"\s*=(?:[^=~]|$)"#, #"\battr_\w+\b[^\n]*:"# + n + end]
        case .php: [#"\b(?:function|class|interface|trait|enum|const)\s+&?"# + n + end, #"^\s*(?:[\w?|\\]+\s+)*"# + n + #"\s*=(?:[^=>]|$)"#]
        case .lua: [#"\bfunction\s+(?:[\w.]+[.:])?"# + n + end, #"\blocal\s+(?:function\s+)?"# + n + end, #"^\s*"# + n + #"\s*=(?:[^=]|$)"#]
        case .shell: [#"^\s*(?:function\s+)?"# + n + #"\s*\(\)"#, #"^\s*function\s+"# + n + end, #"^\s*(?:(?:export|local|readonly|declare|typeset)\s+(?:-\w+\s+)*)?"# + n + "="]
        case .graphQL: [#"\b(?:type|input|enum|interface|union|scalar|fragment|query|mutation|subscription|directive\s+@)\s*"# + n + end]
        case .proto: [#"\b(?:message|enum|service|rpc)\s+"# + n + end]
        }
        return parts.map { "(?:\($0))" }.joined(separator: "|")
    }
    /// The parameters of a function written in place: `{ item in`, `(item) =>`, `|item|`.
    func inline(_ name: String) -> String? {
        let n = #"\b("# + NSRegularExpression.escapedPattern(for: name) + #")\b"#
        return switch self {
        case .swift: #"\{\s*(?:\[[^\]\n]*\]\s*)?\(?[^(){}\n]*"# + n + #"[^(){}\n]*\)?\s*(?:async\s*)?(?:throws\s*)?(?:->[^\n{]+)?\s+in\b"#
        case .script, .dart, .cSharp: #"\([^()\n]*"# + n + #"[^()\n]*\)\s*(?::[^=\n]+)?=>|"# + n + #"\s*=>"#
        case .rust: #"\|[^|\n]*"# + n + #"[^|\n]*\|"#
        case .jvm: #"\{[^{}\n]*"# + n + #"[^{}\n]*->|\([^()\n]*"# + n + #"[^()\n]*\)\s*->|"# + n + #"\s*->"#
        case .python: #"\blambda\b[^:\n]*"# + n + #"[^:\n]*:"#
        case .ruby: #"(?:\{|\bdo)\s*\|[^|\n]*"# + n + #"[^|\n]*\|"#
        default: nil
        }
    }
}

extension EditorText {
    /// Where the text defines a name: for a function's own variables, the last one before the
    /// cursor in the functions around it (`functions`), then their parameters.
    public func localDefinition(of name: SourceName, language: FileLanguage, functions: [ClosedRange<Int>]) -> NSRange? {
        guard name.access == .plain, let patterns = SourcePatterns(language) else { return nil }
        let expression = Self.expression([patterns.definition(of: name.name), patterns.inline(name.name)])
        for lines in functions.sorted(by: { $0.count < $1.count }) {
            let from = start(max(0, lines.lowerBound - 1))
            guard from <= name.range.location else { continue }
            // Up to the end of the cursor's line: what is defined there counts too.
            let body = NSRange(location: from, length: min(length, NSMaxRange(name.range) + 1) - from)
            if let found = definitions(expression, body).last(where: { $0.location <= name.range.location }) { return found }
            if let found = parameter(name.name, from: from, before: name.range, patterns) { return found }
        }
        return nil
    }
    /// The same anywhere in the text: the nearest above the cursor, else the first below.
    public func anyDefinition(of name: SourceName, language: FileLanguage) -> NSRange? {
        guard let patterns = SourcePatterns(language) else { return nil }
        let found = definitions(Self.expression([patterns.definition(of: name.name)]), NSRange(location: 0, length: length))
        return found.last { $0.location <= name.range.location } ?? found.first
    }
    private static func expression(_ parts: [String?]) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: parts.compactMap { $0 }.joined(separator: "|"), options: .anchorsMatchLines)
    }
    private func definitions(_ expression: NSRegularExpression?, _ range: NSRange) -> [NSRange] {
        expression?.matches(in: text as String, options: .withTransparentBounds, range: range).compactMap { match in
            (1..<match.numberOfRanges).lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }
        } ?? []
    }
    /// The name among a function's parameters: in the parentheses before its body (Go's
    /// receiver has a pair of its own).
    private func parameter(_ name: String, from: Int, before cursor: NSRange, _ patterns: SourcePatterns) -> NSRange? {
        let to = min(length, from + 4_000, NSMaxRange(cursor))
        var at = from, depth = 0
        while at < to {
            switch text.character(at: at) {
            case 0x28: depth += 1
            case 0x29: depth -= 1
            // Its body: { or, in Python and Ruby, the next line.
            case 0x7B, 0x0A: if depth <= 0, at > from { return nil }
            default: break
            }
            at += 1
            guard depth > 0 else { continue }
            let found = NSRange(location: at, length: (name as NSString).length)
            if NSMaxRange(found) <= to, text.compare(name, options: .literal, range: found) == .orderedSame, standsAlone(found), isParameter(found, patterns) { return found }
        }
        return nil
    }
    /// A parameter's name, not its type or another's default.
    private func isParameter(_ range: NSRange, _ patterns: SourcePatterns) -> Bool {
        func blank(_ unit: unichar) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(unit) }
        var low = range.location - 1, high = NSMaxRange(range)
        while low >= 0, blank(text.character(at: low)) { low -= 1 }
        while high < length, blank(text.character(at: high)) { high += 1 }
        let before = low >= 0 ? text.character(at: low) : 0, after = high < length ? text.character(at: high) : 0
        let first = [0x28, 0x2C, 0x2A, 0x2E, 0x7B, 0x5B, 0x26].contains(before)  // ( , * ... { [ &
        let last = [0x29, 0x2C, 0x3D, 0x7D, 0x5D].contains(after)  // ) , = } ]
        switch patterns {
        // name: Type (Swift's may have a label before it).
        case .swift, .script, .python, .rust: return after == 0x3A || (first && last) || (after == 0x3F && first)
        case .go: return first
        // Type name.
        case .jvm, .c, .cSharp, .dart:
            let starts = before == 0x28 || before == 0x2C
            return !starts && (last || after == 0x5B) || (patterns == .jvm && after == 0x3A)
        default: return last
        }
    }
}
