import SwiftUI

/// One of a search field's switches (Aa, ab, .*), in the Search tab and a file's find
/// bar: lit while on.
struct SearchSwitch: View {
    let label: String
    let help: String
    let on: Bool
    var underline = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold, design: .monospaced)).underline(underline)
                .foregroundStyle(on ? AtlasTheme.onAccent : AtlasTheme.muted)
                .frame(minWidth: 20, minHeight: 18)
                .background(on ? AtlasTheme.accent : Color.clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(help).accessibilityValue(on ? "on" : "off").accessibilityAddTraits(on ? .isSelected : [])
    }
}
