import AtlasCore
import SwiftUI

// ED3: the line over an open file, as VS Code's breadcrumbs: its folders and name, and at
// the right what can be done with it. The store fills it in (`FileViewerPane`).

/// A file's path as steps: each folder with the ID the Explorer knows it by.
struct EditorBreadcrumbs: View {
    struct Step: Equatable, Identifiable {
        let id: Int
        let name: String
        /// A folder's ID in the file's root; nil for the file, and outside every project.
        let folderID: String?
    }
    let path: String
    let steps: [Step]
    /// Shows a folder in the Explorer; nil where there is none to show it in.
    let reveal: ((String) -> Void)?

    static func steps(path: String, fileID: String?) -> [Step] {
        let names = path.split(separator: "/").map(String.init)
        let folders = fileID.map(FilesNavigation.parentDirIDs(of:)) ?? []
        // The path shown is the file's in its root; a shortened one has other folders.
        let matches = folders.count == names.count - 1
        return names.enumerated().map { index, name in
            Step(id: index, name: name, folderID: matches && index < folders.count ? folders[index] : nil)
        }
    }

    var body: some View {
        // The nearest folders stay when the whole path doesn't fit.
        ViewThatFits(in: .horizontal) {
            row(steps)
            if steps.count > 3 { row(Array(steps.suffix(3)), shortened: true) }
            if steps.count > 2 { row(Array(steps.suffix(2)), shortened: true) }
            Text(steps.last?.name ?? path).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
        .help(path)
        .accessibilityElement(children: .contain).accessibilityLabel("Path")
    }

    private func row(_ shown: [Step], shortened: Bool = false) -> some View {
        HStack(spacing: AtlasTheme.Space.xs) {
            if shortened { Text("…"); chevron }
            ForEach(shown) { step in
                if step.id != shown.first?.id { chevron }
                if let folder = step.folderID, let reveal {
                    BreadcrumbFolder(name: step.name) { reveal(folder) }
                } else {
                    if step.id == steps.last?.id { FileMarkView(name: step.name) }
                    Text(step.name).foregroundStyle(step.id == steps.last?.id ? AtlasTheme.text : AtlasTheme.muted)
                }
            }
        }
        .lineLimit(1).fixedSize()
    }
    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: AtlasTheme.Glyph.xs, weight: .semibold)).accessibilityHidden(true)
    }
}

private struct BreadcrumbFolder: View {
    let name: String
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Text(name).foregroundStyle(hovered ? AtlasTheme.text : AtlasTheme.muted).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help("Show \(name) in the Explorer")
    }
}

/// One of the line's icons.
struct EditorHeaderButton: View {
    let title: String
    let symbol: String
    var help: String? = nil
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) { EditorHeaderIcon(symbol: symbol, hovered: hovered) }
            .buttonStyle(.plain).onHover { hovered = $0 }.help(help ?? title).accessibilityLabel(title)
    }
}

struct EditorHeaderIcon: View {
    let symbol: String
    var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        Image(systemName: symbol).font(.system(size: AtlasTheme.TextSize.small))
            .foregroundStyle(hovered ? AtlasTheme.text : AtlasTheme.muted)
            .frame(width: 24, height: 22)
            .background(hovered ? AtlasTheme.raised : Color.clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            .opacity(isEnabled ? 1 : 0.4).contentShape(Rectangle())
    }
}

/// The line itself: the path, then the actions.
struct EditorHeader<Actions: View>: View {
    static var height: CGFloat { 28 }
    let path: String
    let fileID: String?
    let reveal: ((String) -> Void)?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            EditorBreadcrumbs(path: path, steps: EditorBreadcrumbs.steps(path: path, fileID: fileID), reveal: reveal)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: AtlasTheme.Space.xxs) { actions() }.fixedSize()
        }
        .padding(.leading, AtlasTheme.Space.xl).padding(.trailing, AtlasTheme.Space.m)
        .frame(height: Self.height)
        .background(AtlasTheme.background)
    }
}
