import Foundation

/// ED3: what a file is written in, by its name: the status bar's words (and, from ED5, its
/// icon). Only a label: which files get colours is the runtime's to say (HL0).
public enum FileLanguage: String, CaseIterable, Sendable {
    case swift, typeScript, typeScriptReact, javaScript, javaScriptReact, python, go, rust, html, css, scss, less
    case json, yaml, toml, xml, markdown, shell, sql, c, cpp, cSharp, objectiveC, java, kotlin, ruby, php, dart, lua
    case vue, svelte, graphQL, proto, dockerfile, makefile, ini, git, image, plainText

    public init(fileName: String) {
        let name = fileName.lowercased()
        if let known = Self.names[name] { self = known; return }
        if name.hasPrefix("dockerfile.") { self = .dockerfile; return }
        if name.hasPrefix(".env") { self = .ini; return }
        let extensionName = (name as NSString).pathExtension
        self = Self.extensions[extensionName] ?? .plainText
    }

    private static let names: [String: FileLanguage] = [
        "dockerfile": .dockerfile, "containerfile": .dockerfile, "makefile": .makefile, "gnumakefile": .makefile,
        "gemfile": .ruby, "rakefile": .ruby, "podfile": .ruby, "cargo.lock": .toml, "yarn.lock": .yaml, "package.resolved": .json,
        ".bashrc": .shell, ".bash_profile": .shell, ".zshrc": .shell, ".zprofile": .shell, ".zshenv": .shell, ".profile": .shell,
        ".gitignore": .git, ".gitattributes": .git, ".gitmodules": .git, ".gitkeep": .git, ".editorconfig": .ini,
        ".prettierrc": .json, ".eslintrc": .json, ".babelrc": .json,
    ]
    private static let extensions: [String: FileLanguage] = [
        "swift": .swift, "ts": .typeScript, "mts": .typeScript, "cts": .typeScript, "tsx": .typeScriptReact,
        "js": .javaScript, "mjs": .javaScript, "cjs": .javaScript, "jsx": .javaScriptReact, "py": .python, "pyi": .python,
        "go": .go, "rs": .rust, "html": .html, "htm": .html, "css": .css, "scss": .scss, "sass": .scss, "less": .less,
        "json": .json, "jsonc": .json, "json5": .json, "yml": .yaml, "yaml": .yaml, "toml": .toml,
        "xml": .xml, "plist": .xml, "svg": .xml, "xib": .xml, "storyboard": .xml, "md": .markdown, "markdown": .markdown, "mdx": .markdown,
        "sh": .shell, "bash": .shell, "zsh": .shell, "fish": .shell, "sql": .sql, "c": .c, "h": .c,
        "cc": .cpp, "cpp": .cpp, "cxx": .cpp, "hpp": .cpp, "hh": .cpp, "cs": .cSharp, "m": .objectiveC, "mm": .objectiveC,
        "java": .java, "kt": .kotlin, "kts": .kotlin, "rb": .ruby, "php": .php, "dart": .dart, "lua": .lua,
        "vue": .vue, "svelte": .svelte, "graphql": .graphQL, "gql": .graphQL, "proto": .proto, "mk": .makefile,
        "ini": .ini, "cfg": .ini, "conf": .ini, "env": .ini,
        "png": .image, "jpg": .image, "jpeg": .image, "gif": .image, "webp": .image, "heic": .image, "bmp": .image, "tiff": .image, "ico": .image,
    ]

    /// The name `files.highlight` knows it by; nil when it colours no such text.
    public var highlightName: String? {
        let name = switch self {
        case .javaScript, .javaScriptReact: "javascript"
        case .typeScript: "typescript"
        case .typeScriptReact: "tsx"
        default: rawValue.lowercased()
        }
        return HighlightLimits.languages.contains(name) ? name : nil
    }

    /// Its name, as VS Code's status bar has it.
    public var title: String {
        switch self {
        case .swift: "Swift"
        case .typeScript: "TypeScript"
        case .typeScriptReact: "TypeScript JSX"
        case .javaScript: "JavaScript"
        case .javaScriptReact: "JavaScript JSX"
        case .python: "Python"
        case .go: "Go"
        case .rust: "Rust"
        case .html: "HTML"
        case .css: "CSS"
        case .scss: "SCSS"
        case .less: "Less"
        case .json: "JSON"
        case .yaml: "YAML"
        case .toml: "TOML"
        case .xml: "XML"
        case .markdown: "Markdown"
        case .shell: "Shell Script"
        case .sql: "SQL"
        case .c: "C"
        case .cpp: "C++"
        case .cSharp: "C#"
        case .objectiveC: "Objective-C"
        case .java: "Java"
        case .kotlin: "Kotlin"
        case .ruby: "Ruby"
        case .php: "PHP"
        case .dart: "Dart"
        case .lua: "Lua"
        case .vue: "Vue"
        case .svelte: "Svelte"
        case .graphQL: "GraphQL"
        case .proto: "Protocol Buffers"
        case .dockerfile: "Dockerfile"
        case .makefile: "Makefile"
        case .ini: "Properties"
        case .git: "Git"
        case .image: "Image"
        case .plainText: "Plain Text"
        }
    }
}
