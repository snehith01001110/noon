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
    /// A function written in place that has the name in its parameters, as far as its body:
    /// `{ item in`, `(item) =>`, `|item|`.
    func inline(_ name: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name), n = (name.hasPrefix("$") ? "" : #"\b"#) + escaped + #"\b"#
        return switch self {
        case .swift: #"\{\s*(?:\[[^\]\n]*\]\s*)?\(?[^(){}\n]*"# + n + #"[^(){}\n]*\)?\s*(?:async\s*)?(?:throws\s*)?(?:->[^\n{]+)?\s+in\b"#
        case .script, .dart, .cSharp: #"\([^()\n]*"# + n + #"[^()\n]*\)\s*(?::[^=\n]+)?=>|"# + n + #"\s*=>"#
        case .php: #"\bfn\s*\([^()\n]*"# + n + #"[^()\n]*\)\s*(?::[^=\n]+)?=>"#
        // Not `a | name | b`; and a `match`'s arm, `Some(name) =>`.
        case .rust: #"(?:^|[(,={;>&]|\b(?:move|return|mut|else))\s*\|[^|\n]*"# + n + #"[^|\n]*\||^[^\n=|]*"# + n + #"[^\n=]*(?:\bif\b[^\n]*?)?=>"#
        case .jvm: #"\{[^{}\n]*"# + n + #"[^{}\n]*->|\([^()\n]*"# + n + #"[^()\n]*\)\s*->|(?:[(,=]|\breturn)\s*"# + n + #"\s*->"#
        case .python: #"\blambda\b[^:\n]*"# + n + #"[^:\n]*:"#
        case .ruby: #"(?:\{|\bdo)\s*\|[^|\n]*"# + n + #"[^|\n]*\|"#
        default: nil
        }
    }
    /// What `definition(of:)` finds that a bare name around it can mean, and more ways to name
    /// a variable: several at once, a loop's, one without a value.
    func local(_ name: String) -> String {
        let n = "(\(NSRegularExpression.escapedPattern(for: name)))"
        // What stands before another one on the line: `let a = f(x), b = 2`.
        let others = #"(?:[^\n;(){}]|\([^()\n]*\)|\{[^{}\n]*\}){1,400}?,[ \t]*"#
        // `a, b.c, (d` before one that is given a value with them; after `;` or `if …:` too.
        let targets = #"(?:^|;|^[ \t]*(?:if|elif|else|for|while|try|except|finally|with)\b[^\n]*?:)[ \t]*(?:[\w.\[\]]+[ \t]*=[ \t]*)*[(\[]?(?:[*(]*[@\w.]+\)?[ \t]*,[ \t]*)*[*(]*"# + n + #"\)?[ \t]*(?:,[^=\n]*)?[)\]]?[ \t]*="#
        let more: [String] = switch self {
        // Never a method: its name alone doesn't call it.
        case .script: [
            #"\b(?:function\*?|class|interface|type|enum|namespace|const|let|var)[ \t]+"# + n + #"(?:[^\w$]|$)"#,
            #"\b(?:const|let|var)\b"# + others + n + #"[ \t]*(?::[^=\n,;]+)?=(?![=>])"#, #"\b(?:let|var)[ \t]+(?:[\w$]+[ \t]*,[ \t]*)+"# + n + #"(?:[^\w$]|$)"#,
        ]
        case .swift: [#"\b(?:let|var)\b"# + others + n + #"[ \t]*(?::[^=\n,{}]+)?=(?!=)"#, #"\bfor[ \t]+[^\n{]*?\b"# + n + #"\b[^\n{]*?[ \t]in\b"#]
        case .python: [
            targets + "(?:[^=]|$)", #"\bfor[ \t]+[(\[]?(?:[*(]*\w+\)?[ \t]*,[ \t]*)*[*(]*"# + n + #"\b[^\n]*?\bin\b"#, #"\bas[ \t]+\((?:\w+[ \t]*,[ \t]*)*"# + n + #"\b"#, #"\b"# + n + #"[ \t]*:="#,
        ]
        case .ruby: [targets + "(?:[^=~>]|$)", #"^[ \t]*"# + n + #"[ \t]*(?:\|\||&&)="#, #"=>[ \t]*"# + n + #"[ \t]*$"#, #"\bfor[ \t]+(?:\w+[ \t]*,[ \t]*)*"# + n + #"\b"#]
        case .lua: [#"\b(?:local|for)[ \t]+(?:\w+[ \t]*,[ \t]*)*"# + n + #"\b"#]
        case .go: [#"\bvar[ \t]+(?:\w+[ \t]*,[ \t]*)+"# + n + #"\b"#]
        case .rust: [#"\bfor[ \t]+[^\n{]*?\b"# + n + #"\b[^\n{]*?[ \t]in\b"#]
        case .jvm, .cSharp, .dart: [
            #"^[ \t]*(?:[\w<>\[\],.?:@]+[ \t]+){1,4}"# + n + #"[ \t]*;"#, #"\b(?:try|using)[ \t]*\([^\n]*?\b"# + n + #"[ \t]*=(?!=)"#, #"\b(?:instanceof|is|out)[ \t]+(?:final[ \t]+)?[\w.<>\[\],?]+[ \t]+"# + n + #"\b"#,
        ]
        case .c: [#"^[ \t]*(?:[A-Za-z_][\w:<>,]*[ \t*&]+)+"# + n + #"[ \t]*(?:\[[^\]\n]*\][ \t]*)*;"#, #"^[ \t]*(?:[A-Za-z_][\w:<>]*[ \t*&]+)+[\w\[\]]+[^;()\n]*,[ \t*]*"# + n + #"[ \t]*[;=,\[]"#,
                   // Objective-C's parameters.
                   #"^[-+][ \t]*\([^\n;]*\)[ \t]*"# + n + #"(?:[ \t{]|$)"#]
        default: []
        }
        return ((self == .script ? [] : [definition(of: name)]) + more).joined(separator: "|")
    }
    /// Where a value is taken apart: up to the bracket whose names are given parts of it.
    var takesApart: String? {
        switch self {
        case .script: #"\b(?:const|let|var)\s*(?=[{\[])"#
        case .swift: #"\b(?:let|var)\s*(?=\()|\bcase\s+let\s+[\w.]*(?=\()"#
        case .rust: #"\blet\s+(?:[\w:]+\s*)?&?(?=[({\[])"#
        case .jvm: #"\bva[lr]\s*(?=\()|\bfor\s*\(\s*(?=\()"#
        case .php: #"\blist\s*(?=\()"#
        default: nil
        }
    }

    /// Whether the text before a `{`, from the last brace, makes it a class's body or the like.
    func isType(_ text: String) -> Bool {
        let words: String? = switch self {
        case .swift: "class|struct|enum|protocol|extension|actor"
        case .script: "class|interface|enum|namespace|module|type|global"
        case .go: "type"
        case .rust: "struct|enum|trait|impl|mod|union|extern"
        case .jvm: "class|interface|enum|record|object|@interface"
        case .cSharp: "class|struct|interface|enum|record|namespace"
        case .dart: "class|mixin|extension|enum"
        case .c: "class|struct|enum|union|namespace"
        case .php: "class|interface|trait|enum|namespace"
        default: nil
        }
        guard let words else { return false }
        // Without what is in parentheses, whose lines are their own.
        var plain = text
        for _ in 0..<4 { plain = plain.replacingOccurrences(of: #"\([^()]*\)"#, with: self == .c ? "§" : "", options: .regularExpression) }
        let modifiers = "public|private|fileprivate|internal|protected|open|final|static|abstract|sealed|partial|data|inner|export|default|declare|const|pub|unsafe|indirect|nonisolated|readonly|ref|new|value|inline|annotation|expect|actual|extern|base|interface|enum|fun|companion|template|typedef"
        let expression = #"^[ \t]*(?:(?:@[\w.]+|"# + modifiers + #"|\[[^\]\n]*\]|<[^>\n]*>)\s+)*(?:"# + words + #")(?![ \t]+(?:func|var|let|subscript)\b)(?=[ \t]+[\w`"]|[ \t]*<|[ \t]*$)"#
        guard let last = try? NSRegularExpression(pattern: expression, options: .anchorsMatchLines).matches(in: plain, range: NSRange(location: 0, length: (plain as NSString).length)).last else { return false }
        let rest = (plain as NSString).substring(from: NSMaxRange(last.range))
        // `struct point *make(int x) {`
        if rest.contains(";") || (self == .c && (rest.contains("§") || rest.contains("="))) { return false }
        // Another statement after it: that one's body.
        var before = ""
        for (index, line) in rest.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }).enumerated() where !line.isEmpty {
            if index > 0, let end = before.last, !",:=|&<+".contains(end), line.range(of: #"^(?:extends|implements|where|with|on|permits|[:,=|&<>)])"#, options: .regularExpression) == nil { return false }
            before = line
        }
        return true
    }
}
