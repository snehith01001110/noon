import AtlasCore
import SwiftUI

// ED5: a file's small coloured mark beside its name, as VS Code's file icons: letters or a
// symbol, by what the file is written in. The colours are the syntax palette's, so they
// follow the editor's (docs/BRAND.md). `FileTypeIcon` (FileTreeView.swift)
// adds folders and links. The map keeps `FileIcon`'s plain symbols: colour there means an
// agent.

/// What a file's icon shows: letters or a system symbol, and the syntax colour it takes.
struct FileMark: Equatable {
    enum Shape: Equatable { case letters(String), symbol(String) }
    let shape: Shape
    /// Nil is the quiet colour of a file nothing is known about.
    let tint: HighlightClass?

    init(name: String) {
        let lower = name.lowercased(), language = FileLanguage(fileName: name)
        if lower.hasSuffix(".lock") || lower == "package-lock.json" || lower == "package.resolved" || lower == "go.sum" {
            self.init(.symbol("lock"), .comment)
        } else if lower.hasSuffix(".pdf") {
            self.init(.symbol("doc.richtext"), .embedded)
        } else {
            self = Self.mark(language)
        }
    }
    private init(_ shape: Shape, _ tint: HighlightClass?) { self.shape = shape; self.tint = tint }

    /// Never the keywords' red: beside a name it would read as a failure.
    private static func mark(_ language: FileLanguage) -> FileMark {
        switch language {
        case .swift: FileMark(.symbol("swift"), .embedded)
        case .typeScript, .typeScriptReact: FileMark(.letters("TS"), .property)
        case .javaScript, .javaScriptReact: FileMark(.letters("JS"), .type)
        case .python: FileMark(.letters("Py"), .function)
        case .go: FileMark(.letters("Go"), .property)
        case .rust: FileMark(.letters("Rs"), .embedded)
        case .html, .xml: FileMark(.letters("<>"), .embedded)
        case .css, .scss, .less: FileMark(.letters("#"), .property)
        case .json: FileMark(.letters("{}"), .type)
        case .yaml: FileMark(.letters("Y"), .number)
        case .toml, .ini: FileMark(.symbol("gearshape"), .punctuation)
        case .markdown: FileMark(.letters("M↓"), .property)
        case .shell: FileMark(.letters("$"), .string)
        case .sql: FileMark(.symbol("cylinder"), .type)
        case .c: FileMark(.letters("C"), .property)
        case .cpp: FileMark(.letters("C+"), .property)
        case .cSharp: FileMark(.letters("C#"), .string)
        case .objectiveC: FileMark(.letters("M"), .property)
        case .java: FileMark(.letters("J"), .embedded)
        case .kotlin: FileMark(.letters("K"), .number)
        case .ruby: FileMark(.letters("Rb"), .number)
        case .php: FileMark(.letters("Ph"), .number)
        case .dart: FileMark(.letters("D"), .property)
        case .lua: FileMark(.letters("Lu"), .property)
        case .vue: FileMark(.letters("V"), .string)
        case .svelte: FileMark(.letters("S"), .embedded)
        case .graphQL, .proto: FileMark(.symbol("point.3.connected.trianglepath.dotted"), .number)
        case .dockerfile: FileMark(.symbol("shippingbox"), .property)
        case .makefile: FileMark(.symbol("hammer"), .punctuation)
        case .git: FileMark(.symbol("arrow.triangle.branch"), .embedded)
        case .image: FileMark(.symbol("photo"), .number)
        case .plainText: FileMark(.symbol("doc.text"), nil)
        }
    }
}

/// The mark at a size, in a fixed width. Hidden from VoiceOver: the name beside it says
/// what the file is.
struct FileMarkView: View {
    let name: String
    var size = AtlasTheme.TextSize.caption
    var width: CGFloat = 14

    var body: some View {
        let mark = FileMark(name: name)
        Group {
            switch mark.shape {
            case .letters(let letters): Text(letters).font(.system(size: size, weight: .bold, design: .rounded)).minimumScaleFactor(0.6)
            case .symbol(let symbol): Image(systemName: symbol).font(.system(size: size))
            }
        }
        .foregroundStyle(mark.tint.map { Color(nsColor: AtlasTheme.syntax($0)) } ?? AtlasTheme.muted)
        .lineLimit(1).frame(width: width).accessibilityHidden(true)
    }
}
