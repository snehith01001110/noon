import AppKit
import AtlasCore
import SwiftUI

enum AtlasTheme {
    static let background = Color(red: 0.075, green: 0.082, blue: 0.098)
    static let sidebar = Color(red: 0.106, green: 0.114, blue: 0.133)
    static let panel = Color(red: 0.133, green: 0.145, blue: 0.169)
    static let raised = Color(red: 0.18, green: 0.196, blue: 0.227)
    static let line = Color.white.opacity(0.12)
    static let text = Color(red: 0.92, green: 0.94, blue: 0.96)
    static let muted = Color(red: 0.68, green: 0.72, blue: 0.79)
    static let success = Color(red: 0.43, green: 0.85, blue: 0.68)
    static let amber = Color(red: 0.94, green: 0.73, blue: 0.40)
    static let blue = Color(red: 0.435, green: 0.643, blue: 1.0)
    static let accent = blue
    static let purple = Color(red: 0.68, green: 0.58, blue: 0.91)
    static let danger = Color(red: 0.96, green: 0.47, blue: 0.51)
    /// A `git status --short` code's color, in Changes and Files.
    static func statusColor(_ code: String) -> Color {
        if code.contains("U") { return amber }
        if code.contains("?") { return muted }
        if code.contains("A") { return success }
        if code.contains("D") { return .red }
        return text
    }

    /// Agent colors, from the Noonlight theme's terminal palette: yellow, blue, green,
    /// purple, orange, aqua. Its red is left to errors. An agent's color only marks it
    /// (token, dot, highlight ring), never fills a card.
    static let agentPalette = [
        Color(red: 216 / 255, green: 166 / 255, blue: 87 / 255),
        Color(red: 125 / 255, green: 174 / 255, blue: 163 / 255),
        Color(red: 169 / 255, green: 182 / 255, blue: 101 / 255),
        Color(red: 211 / 255, green: 134 / 255, blue: 155 / 255),
        Color(red: 231 / 255, green: 138 / 255, blue: 78 / 255),
        Color(red: 137 / 255, green: 180 / 255, blue: 130 / 255),
    ]
    static func agentColor(slot: Int) -> Color { agentPalette[(max(1, slot) - 1) % agentPalette.count] }
    /// Slots 7–12 repeat the colors with a hollow dot, so Agent 1 and Agent 7 still
    /// differ; the cycle then repeats.
    static func agentHollow(slot: Int) -> Bool { ((max(1, slot) - 1) / agentPalette.count) % 2 == 1 }

    /// HL1: a syntax class's text colour in the editor (dark only). Each is readable on
    /// `background` (contrast 5:1 or more); plain classes are the text colour.
    static func syntax(_ kind: HighlightClass) -> NSColor { syntaxColors[syntaxIndex(kind)] ?? NSColor(text) }
    /// The colour a class is drawn with, or nil when it stays plain (variables and
    /// operators: colouring them would only add work). Indexed by the class's wire code.
    static let syntaxColors: [NSColor?] = HighlightClass.allCases.map { kind in
        switch kind {
        case .keyword: NSColor(red: 0.78, green: 0.60, blue: 0.98, alpha: 1)       // purple
        case .tag: NSColor(red: 0.78, green: 0.60, blue: 0.98, alpha: 1)           // purple, as keywords
        case .string: NSColor(success)                                              // green
        case .comment: NSColor(red: 0.50, green: 0.55, blue: 0.62, alpha: 1)       // grey, under muted
        case .number, .constant: NSColor(amber)                                     // amber
        case .function: NSColor(blue)                                               // blue
        case .type: NSColor(red: 0.38, green: 0.80, blue: 0.84, alpha: 1)          // teal
        case .property: NSColor(red: 0.74, green: 0.82, blue: 0.95, alpha: 1)      // text, tinted blue
        case .attribute: NSColor(red: 0.90, green: 0.80, blue: 0.62, alpha: 1)     // text, tinted amber
        case .punctuation: NSColor(red: 0.62, green: 0.66, blue: 0.73, alpha: 1)   // muted
        case .embedded: NSColor(red: 0.86, green: 0.64, blue: 0.36, alpha: 1)      // dim amber (escapes)
        case .operator, .variable: nil                                              // plain
        }
    }
    static func syntaxIndex(_ kind: HighlightClass) -> Int {
        switch kind {
        case .keyword: 0
        case .string: 1
        case .comment: 2
        case .number: 3
        case .function: 4
        case .type: 5
        case .constant: 6
        case .property: 7
        case .punctuation: 8
        case .operator: 9
        case .tag: 10
        case .attribute: 11
        case .variable: 12
        case .embedded: 13
        }
    }
}

struct StatusBadge: View {
    let text: String
    var color: Color = AtlasTheme.muted
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(color.opacity(0.09), in: Capsule())
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1.1)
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

/// Use one centered content box inside the native toolbar button chrome.
struct AtlasToolbarLabel: View {
    let title: String
    var systemImage: String? = nil
    var showsMenuIndicator = false

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .frame(width: 16, height: 16).accessibilityHidden(true)
            }
            Text(title).lineLimit(1).truncationMode(.middle)
            if showsMenuIndicator {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 12, height: 16).padding(.leading, 4).accessibilityHidden(true)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .frame(height: 20, alignment: .center)
        .accessibilityElement(children: .combine)
    }
}


/// Consistent inset controls; padding belongs inside the hit target.
struct AtlasIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .frame(minWidth: 30, minHeight: 30)
            .background(configuration.isPressed ? AtlasTheme.accent.opacity(0.24) : AtlasTheme.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(AtlasTheme.line))
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct AtlasIssueView: View {
    let detail: String
    var body: some View {
        let issue = AtlasIssue(detail)
        VStack(alignment: .leading, spacing: 8) {
            Label(issue.message, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            if issue.message != detail {
                DisclosureGroup("Technical details") { Text(detail).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        }.font(.system(size: 12)).foregroundStyle(AtlasTheme.amber)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension View {
    /// The app's look for a sheet, which opens in a window of its own and so does
    /// not inherit the main window's appearance.
    func atlasSheet() -> some View {
        background(AtlasTheme.background).foregroundStyle(AtlasTheme.text).tint(AtlasTheme.accent).preferredColorScheme(.dark)
    }
}
