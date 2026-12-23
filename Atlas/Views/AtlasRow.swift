import SwiftUI

// PL19: one row for every list in the window (projects and their systems, computers,
// tasks, the Explorer's files, Changes' files): heights from the scale, the theme's
// neutral selection, one hover, one chevron, one icon size per height, counts in the
// monospaced face, one section header. Empty lists use `EmptyState` (compact).

/// A row's height, and the icon that goes with it.
enum AtlasRowHeight {
    /// Files (the Explorer's tree, Changes' list) and a list's section headers.
    case compact
    /// Projects, systems and computers.
    case regular

    var minHeight: CGFloat {
        switch self {
        case .compact: 22
        case .regular: 28
        }
    }
    /// The icon's text size: the row's own text size.
    var iconSize: CGFloat {
        switch self {
        case .compact: AtlasTheme.TextSize.caption
        case .regular: AtlasTheme.TextSize.body
        }
    }
    /// The icon's column, so names line up whatever the symbol's width.
    var iconWidth: CGFloat {
        switch self {
        case .compact: 14
        case .regular: 16
        }
    }
}

extension AtlasTheme {
    /// The pointer over a row: quieter than a selection, never amber.
    static var hover: Color { raised.opacity(0.45) }
    /// A row's fill: selected, else under the pointer (or the keyboard's place), else none.
    static func rowFill(selected: Bool, hovering: Bool) -> Color {
        selected ? selection : hovering ? hover : .clear
    }
    /// The width of a disclosure chevron's column.
    static let chevronWidth: CGFloat = 10
}

/// A row's fill and hover, in the control radius.
struct AtlasRowBackground: ViewModifier {
    let selected: Bool
    /// The keyboard's place in a list, drawn as the pointer's.
    var cursor = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(AtlasTheme.rowFill(selected: selected, hovering: hovering || cursor),
                        in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            .onHover { hovering = $0 }
    }
}

extension View {
    /// PL19: a list row's selection and hover.
    func atlasRow(selected: Bool, cursor: Bool = false) -> some View {
        modifier(AtlasRowBackground(selected: selected, cursor: cursor))
    }
}

/// The one disclosure chevron: down when open.
struct RowChevron: View {
    let open: Bool
    var body: some View {
        Image(systemName: open ? "chevron.down" : "chevron.right")
            .font(.system(size: AtlasTheme.Glyph.xs, weight: .bold)).foregroundStyle(AtlasTheme.muted)
            .frame(width: AtlasTheme.chevronWidth).accessibilityHidden(true)
    }
}

/// A row's leading symbol, sized for its height.
struct RowIcon: View {
    let symbol: String
    var height: AtlasRowHeight = .regular
    var color: Color = AtlasTheme.muted
    var body: some View {
        Image(systemName: symbol).font(.system(size: height.iconSize)).foregroundStyle(color)
            .frame(width: height.iconWidth).accessibilityHidden(true)
    }
}

/// A count beside a title, in the monospaced face.
struct RowCount: View {
    let count: Int
    var body: some View {
        Text("\(count)").font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold, design: .monospaced))
            .padding(.horizontal, AtlasTheme.Space.xs).padding(.vertical, AtlasTheme.Space.hairline)
            .background(AtlasTheme.raised, in: Capsule())
    }
}

/// A list's section title with its count ("Working 2", "Staged 3").
struct RowSectionHeader: View {
    let title: String
    let count: Int
    var body: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            Text(title).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold))
            RowCount(count: count)
            Spacer(minLength: 0)
        }
        .foregroundStyle(AtlasTheme.muted)
        .frame(minHeight: AtlasRowHeight.compact.minHeight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(.isHeader)
    }
}
