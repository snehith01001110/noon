import SwiftUI

enum AtlasTheme {
    static let background = Color(red: 0.043, green: 0.063, blue: 0.102)
    static let sidebar = Color(red: 0.055, green: 0.078, blue: 0.122)
    static let panel = Color(red: 0.071, green: 0.102, blue: 0.153)
    static let raised = Color(red: 0.094, green: 0.133, blue: 0.196)
    static let line = Color.white.opacity(0.085)
    static let text = Color(red: 0.92, green: 0.94, blue: 0.96)
    static let muted = Color(red: 0.596, green: 0.659, blue: 0.757)
    static let success = Color(red: 0.43, green: 0.85, blue: 0.68)
    static let amber = Color(red: 0.94, green: 0.73, blue: 0.40)
    static let blue = Color(red: 0.435, green: 0.643, blue: 1.0)
    static let accent = blue
    static let purple = Color(red: 0.68, green: 0.58, blue: 0.91)
}

struct StatusBadge: View {
    let text: String
    var color: Color = AtlasTheme.muted
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(color.opacity(0.09), in: Capsule())
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.8)
            .foregroundStyle(AtlasTheme.muted)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let detail: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(AtlasTheme.accent)
            Text(title).font(.system(size: 21, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(AtlasTheme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 390)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
}

struct PanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AtlasTheme.line))
    }
}

extension View {
    func atlasPanel() -> some View { modifier(PanelStyle()) }
}

