import AppKit
import AtlasCore
import SwiftUI

// FC1: the map ends at files. An opened folder with no systems inside shows one small
// card per file (`ArchitectureFileGrid`), drawn over the canvas like system cards; the
// canvas's input surface hit-tests them (click selects, double-click opens the
// document), so the cards themselves take no pointer input and never stop a pan.
// These views read no store (the file inspector, `FileInspector`, is with the map's
// other inspectors), so the off-screen probe can draw them.

/// A file card: the file's kind icon and name; dimmed when the analysis doesn't read
/// the file (not a source file). Drawn at its displayed size, like system cards.
struct ArchitectureFileCardView: View, @MainActor Equatable {
    let file: ArchitectureFileGrid.File
    /// Shown dimmed after the name when another card has the same name.
    var subfolder: String? = nil
    let scale: Double
    /// MZ11: its size on screen: below 60 % its name at 11 pt, too small for that none.
    var size: CGSize = .zero
    let selected: Bool
    let hovered: Bool
    /// What VoiceOver's actions do (not part of equality: the canvas makes new ones per render).
    var select: () -> Void = {}
    var open: () -> Void = {}

    static func == (a: Self, b: Self) -> Bool {
        a.file == b.file && a.subfolder == b.subfolder && a.scale == b.scale && a.size == b.size && a.selected == b.selected && a.hovered == b.hovered
    }
    #if DEBUG
    /// Bodies evaluated, for the off-screen probe (`scripts/test_file_cards.sh`).
    nonisolated(unsafe) static var bodies = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.bodies += 1
        #endif
        let shape = RoundedRectangle(cornerRadius: 6 * scale)
        let detail = SceneCardDetail.of(scale: scale, width: size.width, height: size.height), full = detail == .full
        HStack(spacing: 6 * scale) {
            if full {
                Image(systemName: FileIcon.cardSymbol(name: file.name, kind: file.kind)).font(.system(size: 11 * scale))
                    .foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
            }
            if detail != .block {
                Text(file.name).font(.system(size: full ? 12 * scale : SceneCardDetail.nameSize, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(file.source ? AtlasTheme.text : AtlasTheme.muted).layoutPriority(1)
            }
            if full, let subfolder {
                Text(subfolder).font(.system(size: 10 * scale)).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.head)
            }
        }
        .padding(.horizontal, full ? 8 * scale : 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(selected ? AtlasTheme.selection : file.source ? AtlasTheme.panel : AtlasTheme.panel.opacity(0.55), in: shape)
        .overlay(shape.stroke(selected ? AtlasTheme.accent : hovered ? AtlasTheme.accent.opacity(0.75) : AtlasTheme.line,
                              lineWidth: (selected ? 2 : hovered ? 1.5 : 1) * min(scale, 1)))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((subfolder.map { "\(file.name) in \($0)" } ?? file.name) + (file.source ? "" : ", not a source file"))
        .accessibilityHint(file.path)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select() }
        .accessibilityAction(named: "Open") { open() }
    }
}

/// The "and N more" card: selecting it selects the folder, whose inspector lists them all.
struct ArchitectureFileOverflowView: View {
    let count: Int?
    let scale: Double
    let hovered: Bool
    var select: () -> Void = {}
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6 * scale)
        Text(ArchitectureFileText.more(count)).font(.system(size: 12 * scale, weight: .medium)).foregroundStyle(AtlasTheme.link)
            .lineLimit(1).padding(.horizontal, 8 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(AtlasTheme.raised.opacity(0.6), in: shape)
            .overlay(shape.stroke(hovered ? AtlasTheme.accent.opacity(0.75) : AtlasTheme.line, style: StrokeStyle(lineWidth: min(scale, 1), dash: [4 * scale, 3 * scale])))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore).accessibilityLabel(ArchitectureFileText.more(count))
            .accessibilityHint("Shows every file in the folder's details").accessibilityAddTraits(.isButton)
            .accessibilityAction { select() }
    }
}

/// An opened folder whose files aren't drawn yet: listing them, or why not.
struct ArchitectureFolderFilesStatus: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let listing: EntityFilesListing?
    let available: Bool
    let retry: () -> Void
    var body: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            if !available {
                Text(EntityFilesText.unavailable).foregroundStyle(AtlasTheme.muted)
            } else if let error = listing?.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure).lineLimit(3)
                Button("Try Again", action: retry).controlSize(.small)
            } else if listing?.isComplete == true {
                Text(EntityFilesText.empty).foregroundStyle(AtlasTheme.muted)
            } else {
                ProgressView().controlSize(.small)
                Text(EntityFilesText.loading).foregroundStyle(AtlasTheme.muted)
            }
        }
        .font(.callout).padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
        .background(AtlasTheme.background.opacity(AtlasTheme.floating(0.9, reduce: reduceTransparency)), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        .frame(maxWidth: 420, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

/// What the file-card views and inspector say.
enum ArchitectureFileText {
    static func more(_ count: Int?) -> String {
        guard let count else { return "More files…" }
        return "and \(count.formatted()) more"
    }
    static let notSource = "Not a file the map reads for systems or connections."
    static let noAgents = "No agent’s last change or read was this file."
}

extension FileIcon {
    /// A file card's symbol: by kind, then by extension (code, data, text, images).
    static func cardSymbol(name: String, kind: FileEntry.Kind) -> String {
        guard kind == .file else { return symbol(name: name, kind: kind) }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "rs", "go", "py", "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "java", "kt", "kts", "c", "h", "cc",
             "cpp", "hpp", "m", "mm", "rb", "php", "cs", "scala", "dart", "lua", "zig", "ex", "exs", "erl", "hs", "clj", "vue", "svelte":
            return "chevron.left.forwardslash.chevron.right"
        case "sh", "bash", "zsh", "fish", "ps1": return "terminal"
        case "html", "htm", "xml", "css", "scss", "sass", "less": return "globe"
        case "json", "yaml", "yml", "toml", "ini", "cfg", "conf", "plist", "xcconfig", "env", "lock": return "curlybraces"
        case "md", "markdown", "txt", "rst", "adoc": return "doc.plaintext"
        case "sql", "db", "sqlite": return "cylinder"
        case "pdf": return "doc.richtext"
        default: return symbol(name: name, kind: kind)
        }
    }
}
