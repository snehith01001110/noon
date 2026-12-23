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
    /// looking around; the name is in a group). Some only look like it: `isUse`.
    public func definition(of name: String) -> String {
        // Never over a line's end: a long text would be read again from each of its lines.
        let n = "(\(NSRegularExpression.escapedPattern(for: name)))", end = #"(?:[^\w$]|$)"#
        // The words before a method's or a field's name.
        let types = #"(?:[\w<>\[\],.?*&:@]+[ \t]+)"#
        let parts: [String] = switch self {
        case .swift: [#"\b(?:func|class|struct|enum|protocol|actor|typealias|associatedtype|let|var|case|macro)[ \t]+`?"# + n + end, #"\bfor[ \t]+"# + n + #"[ \t]+in\b"#]
        case .script: [
            #"\b(?:function\*?|class|interface|type|enum|namespace|const|let|var)[ \t]+"# + n + end,
            #"\b(?:const|let|var)[ \t]*[{\[][^=\n]*\b"# + n + #"\b[^=\n]*[}\]][ \t]*="#,
            // A method: its parentheses are closed before its body.
            #"^[ \t]*(?:(?:public|private|protected|static|async|override|get|set|readonly|abstract)[ \t]+)*"# + n + #"[ \t]*(?:<[^>\n]*>)?\([^;\n]*\)[ \t]*(?::[^;=\n]*)?\{[ \t]*$"#,
        ]
        case .python: [#"^[ \t]*(?:async[ \t]+)?(?:def|class)[ \t]+"# + n + end, #"^[ \t]*"# + n + #"[ \t]*(?::[^=\n]+)?=(?:[^=]|$)"#, #"\b(?:for|as)[ \t]+"# + n + end]
        case .go: [#"\bfunc[ \t]+(?:\([^)\n]*\)[ \t]*)?"# + n + end, #"\b(?:type|const|var)[ \t]+"# + n + end, #"\b"# + n + #"[ \t]*(?:,[^:=\n]*)?:="#]
        case .rust: [#"\b(?:fn|struct|enum|trait|type|const|static|mod|union|let|macro_rules!)[ \t]+(?:mut[ \t]+)?"# + n + end]
        case .jvm: [
            #"\b(?:class|interface|enum|record|object|fun|val|var|typealias)[ \t]+(?:<[^>\n]*>[ \t]*)?(?:\w+\.)?"# + n + end,
            #"^[ \t]*"# + types + "{1,8}" + n + #"[ \t]*\([^;=\n]*$"#,
            #"^[ \t]*"# + types + "{1,6}" + n + #"[ \t]*=(?:[^=]|$)"#, #"\b(?:public|private|protected|static|final)[ \t]+"# + types + "+" + n + #"[ \t]*;"#,
            #"\bfor[ \t]*\([ \t]*"# + types + "{0,4}" + n + #"[ \t]*(?:[:=]|in\b)"#,
        ]
        case .cSharp, .dart: [
            #"\b(?:class|interface|enum|record|struct|namespace|delegate|mixin|extension|typedef|var|final|const)[ \t]+"# + n + end,
            #"^[ \t]*"# + types + "{1,8}" + n + #"[ \t]*(?:<[^>\n]*>)?\([^;=\n]*(?:\{|=>.*)?[ \t]*$"#,
            #"^[ \t]*"# + types + "{1,6}" + n + #"[ \t]*(?:=(?:[^=]|$)|\{[ \t]*get)"#, #"\b(?:public|private|protected|internal|static|late)[ \t]+"# + types + "+" + n + #"[ \t]*;"#,
            #"\bfor(?:each)?[ \t]*\([ \t]*"# + types + "{1,4}" + n + #"[ \t]*(?:=|in\b)"#,
        ]
        case .c: [
            #"\b(?:struct|class|enum|union|namespace)[ \t]+"# + n + #"[ \t]*(?:[:{]|final\b|$)"#, #"#[ \t]*define[ \t]+"# + n + end, #"\btypedef\b[^\n]*\b"# + n + #"[ \t]*;"#,
            #"^[A-Za-z_][\w \t*&:<>,~]*[ \t*&:]"# + n + #"[ \t]*\([^;\n]*$"#,
            // Its type on the line above.
            #"^"# + n + #"[ \t]*\([^;"\n]*\)[ \t]*\{?[ \t]*$"#,
            #"^[-+][ \t]*\([^)\n]*\)[ \t]*"# + n + end, #"@(?:interface|protocol|implementation)[ \t]+"# + n + end,
            #"^[ \t]*(?:[\w:<>,]+[ \t*&]+)+"# + n + #"[ \t]*(?:\[[^\]\n]*\][ \t]*)?=(?:[^=]|$)"#,
            #"\bfor[ \t]*\([ \t]*(?:[\w:<>,]+[ \t*&]+){1,4}"# + n + #"[ \t]*[:=]"#,
        ]
        case .ruby: [#"\b(?:def|class|module)[ \t]+(?:self\.)?"# + n + end, #"^[ \t]*@{0,2}"# + n + #"[ \t]*=(?:[^=~]|$)"#, #"\battr_\w+\b[^\n]*:"# + n + end]
        case .php: [
            #"\b(?:function|class|interface|trait|enum|const)[ \t]+&?"# + n + end, #"^[ \t]*(?:[\w?|\\]+[ \t]+){0,6}"# + n + #"[ \t]*=(?:[^=>]|$)"#,
            #"\bforeach[ \t]*\([^\n]*\bas[ \t]+(?:\$\w+[ \t]*=>[ \t]*)?&?"# + n + #"[ \t]*\)"#,
        ]
        case .lua: [#"\bfunction[ \t]+(?:[\w.]+[.:])?"# + n + end, #"\blocal[ \t]+(?:function[ \t]+)?"# + n + end, #"^[ \t]*"# + n + #"[ \t]*=(?:[^=]|$)"#]
        case .shell: [#"^[ \t]*(?:function[ \t]+)?"# + n + #"[ \t]*\(\)"#, #"^[ \t]*function[ \t]+"# + n + end, #"^[ \t]*(?:(?:export|local|readonly|declare|typeset)[ \t]+(?:-\w+[ \t]+)*)?"# + n + "="]
        case .graphQL: [#"\b(?:type|input|enum|interface|union|scalar|fragment|query|mutation|subscription|directive[ \t]+@)[ \t]*"# + n + end]
        case .proto: [#"\b(?:message|enum|service|rpc)[ \t]+"# + n + end]
        }
        return parts.map { "(?:\($0))" }.joined(separator: "|")
    }
    /// A line one of those expressions takes, that only uses the name: `return name(…)`,
    /// `new name(…)`, a call given a function. `before` and `after`: the line around the name.
    func isUse(before: String, after: String) -> Bool {
        switch self {
        case .jvm, .cSharp, .dart, .c: before.range(of: Self.statement, options: .regularExpression) != nil
        case .script: after.range(of: #"^\s*(?:<[^>]*>)?\(.*\bfunction\b"#, options: .regularExpression) != nil
        default: false
        }
    }
    /// What a type can't be, before the name; the first ones with others between.
    private static let statement = #"(?:^|[^\w$.@])(?:(?:return|throw|await|else|yield|assert|co_return|co_await|co_yield)\s+(?:[\w<>\[\],.?*&:@]+\s+)*|(?:new|case|in|is|as|do|goto|delete|typeof|sizeof|not|and|or)\s+)[*&]*$"#
    /// Of lines found by `definition(of:)`, whether this one defines the name.
    public func defines(_ name: String, in line: String) -> Bool {
        guard let expression = try? NSRegularExpression(pattern: definition(of: name)), let match = expression.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return true }
        guard let range = (1..<match.numberOfRanges).lazy.map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { return true }
        return !isUse(before: (line as NSString).substring(to: range.location), after: (line as NSString).substring(from: NSMaxRange(range)))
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
    /// Where the text defines a name for the code around the cursor: the last one before it in
    /// `scopes` (the functions around it), then their parameters. No scopes: all of the text
    /// above it, as for a callback at the top of a file. Never one in a `{ … }` that is over.
    public func localDefinition(of name: SourceName, language: FileLanguage, scopes: [ClosedRange<Int>]) -> NSRange? {
        guard name.access == .plain, let patterns = SourcePatterns(language) else { return nil }
        let expression = Self.expression([patterns.definition(of: name.name), patterns.inline(name.name)])
        let here = scopes.filter { start(max(0, $0.lowerBound - 1)) <= name.range.location }.sorted { $0.count < $1.count }
        let first = here.map { start(max(0, $0.lowerBound - 1)) }.min() ?? 0
        let brackets = SourceBrackets(text, NSRange(location: first, length: name.range.location - first), patterns)
        for from in here.isEmpty ? [0] : here.map({ start(max(0, $0.lowerBound - 1)) }) {
            // Up to the end of the cursor's line: whether that defines something is told by all of it.
            let to = contentEnd(self.line(at: name.range.location))
            let body = NSRange(location: from, length: max(0, to - from))
            if let found = definitions(expression, body, patterns).last(where: { found in
                guard found.location <= name.range.location else { return false }
                if patterns == .python, brackets.isInParentheses(found.location) { return false }  // an argument's name
                return brackets.reaches(from: found.location)
            }) { return found }
            if !here.isEmpty, let found = parameter(name.name, from: from, before: name.range, patterns) { return found }
        }
        return parameter(name.name, around: name.range, brackets, patterns)
    }
    /// The same anywhere in the text: the nearest above the cursor, else the first below.
    public func anyDefinition(of name: SourceName, language: FileLanguage) -> NSRange? {
        guard let patterns = SourcePatterns(language) else { return nil }
        let found = definitions(Self.expression([patterns.definition(of: name.name)]), NSRange(location: 0, length: length), patterns)
        return found.last { $0.location <= name.range.location } ?? found.first
    }
    private static func expression(_ parts: [String?]) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: parts.compactMap { $0 }.joined(separator: "|"), options: .anchorsMatchLines)
    }
    /// Stops when the task it runs in is cancelled.
    private func definitions(_ expression: NSRegularExpression?, _ range: NSRange, _ patterns: SourcePatterns) -> [NSRange] {
        var found: [NSRange] = []
        expression?.enumerateMatches(in: text as String, options: [.withTransparentBounds, .withoutAnchoringBounds, .reportProgress], range: range) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match, let name = (1..<match.numberOfRanges).lazy.map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { return }
            let line = self.line(at: name.location), low = start(line), high = contentEnd(line)
            guard high - low < 4_000, high >= NSMaxRange(name) else { found.append(name); return }
            let before = text.substring(with: NSRange(location: low, length: name.location - low)), after = text.substring(with: NSRange(location: NSMaxRange(name), length: high - NSMaxRange(name)))
            if !patterns.isUse(before: before, after: after) { found.append(name) }
        }
        return found
    }
    /// The name among a function's parameters: in the parentheses before its body (Go's
    /// receiver has a pair of its own).
    private func parameter(_ name: String, from: Int, before cursor: NSRange, _ patterns: SourcePatterns) -> NSRange? {
        let to = min(length, from + 4_000, NSMaxRange(cursor))
        var at = afterAttributes(from, to), depth = 0
        let from = at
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
            if let found = parameter(name, at: at, to, patterns) { return found }
        }
        return nil
    }
    private func parameter(_ name: String, at: Int, _ to: Int, _ patterns: SourcePatterns) -> NSRange? {
        let found = NSRange(location: at, length: (name as NSString).length)
        return NSMaxRange(found) <= to && text.compare(name, options: .literal, range: found) == .orderedSame && standsAlone(found) && isParameter(found, patterns) ? found : nil
    }
    /// Past the lines above a function that say something about it: `@MainActor`,
    /// `@available(…)`, `#[inline]`, comments.
    private func afterAttributes(_ from: Int, _ to: Int) -> Int {
        var at = from
        while at < to {
            while at < to, [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: at)) { at += 1 }
            guard at < to else { break }
            let next = at + 1 < length ? text.character(at: at + 1) : 0
            let isComment = text.character(at: at) == 0x2F && next == 0x2F
            guard isComment || text.character(at: at) == 0x40 || (text.character(at: at) == 0x23 && next == 0x5B) else { return at }
            // To the end of its line, or of the brackets it opens. A function on the same line?
            let line = self.line(at: at), content = text.substring(with: NSRange(location: at, length: contentEnd(line) - at))
            if !isComment, content.range(of: #"\b(?:func|init|subscript|fn|fun|def|function)\b"#, options: .regularExpression) != nil { return at }
            var depth = 0
            while at < to, depth > 0 || text.character(at: at) != 0x0A {
                if !isComment {
                    if [0x28, 0x5B].contains(text.character(at: at)) { depth += 1 }
                    if [0x29, 0x5D].contains(text.character(at: at)) { depth -= 1 }
                }
                at += 1
            }
        }
        return from
    }
    /// Without a grammar, and for a callback: the parentheses before each body around the
    /// cursor; where bodies have no braces, those of the last function above it.
    private func parameter(_ name: String, around cursor: NSRange, _ brackets: SourceBrackets, _ patterns: SourcePatterns) -> NSRange? {
        switch patterns {
        case .script, .c, .cSharp, .php, .dart:
            for group in brackets.headers {
                for at in group.lowerBound + 1..<max(group.lowerBound + 1, group.upperBound) {
                    if let found = parameter(name, at: at, group.upperBound, patterns) { return found }
                }
            }
        case .ruby, .lua:
            let header = Self.expression([patterns == .ruby ? #"^[ \t]*def\b"# : #"\bfunction\b"#])
            let above = header?.matches(in: text as String, options: .withoutAnchoringBounds, range: NSRange(location: 0, length: cursor.location)) ?? []
            // Lua's are often one in another.
            for function in above.suffix(patterns == .ruby ? 1 : 3).reversed() {
                if let found = parameter(name, from: function.range.location, before: cursor, patterns) { return found }
            }
        default: break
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
