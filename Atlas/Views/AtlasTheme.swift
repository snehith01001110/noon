import AppKit
import AtlasCore
import SwiftUI

/// The window's look (docs/BRAND.md). The comment on each colour names its theme key.
///
/// One meaning per colour (UI3): amber is what waits on the user (a question, an
/// approval, attention, a warning, a modified file) and the primary action; red
/// (`failure`) is what failed; a list's selection is a neutral fill
/// (`selection`), and only the map outlines its selected frame or tile in amber;
/// aqua is an agent at work and a link; agents are never amber or red.
///
/// The colours are the user's theme's (Settings → Appearance; `ThemePalette` has noonlight's
/// values and how a Zed theme file is read): each is read where it is drawn, never kept in a
/// stored property, and a change of theme builds the windows again (`AtlasStore.themes`).
enum AtlasTheme {
    /// One theme's colours, made once.
    private struct Colors {
        let background, sidebar, panel, raised, text, muted, line, success, danger, selection: Color
        let amber, ember, controlTint, link: Color
        let syntax: [NSColor?]
        init(_ theme: ThemePalette) {
            background = hex(theme.background); sidebar = hex(theme.sidebar); panel = hex(theme.panel); raised = hex(theme.raised)
            text = hex(theme.text); muted = contrasting(theme.muted, 1, increased: theme.mutedStrong, 1)
            line = contrasting(theme.text, 0.16, increased: theme.text, 0.4)
            selection = contrasting(theme.text, 0.11, increased: theme.text, 0.22)
            success = hex(theme.success); danger = hex(theme.danger); link = hex(theme.info)
            amber = hex(theme.warning); ember = hex(theme.warningHover); controlTint = hex(theme.controlTint)
            let codes = HighlightClass.allCases.map { kind -> UInt32? in
                switch kind {
                case .keyword: theme.syntax.keyword
                case .tag: theme.syntax.tag
                case .string: theme.syntax.string
                case .comment: theme.syntax.comment
                case .number: theme.syntax.number
                case .constant: theme.syntax.constant
                case .function: theme.syntax.function
                case .type: theme.syntax.type
                case .attribute: theme.syntax.attribute
                case .property: theme.syntax.property
                case .punctuation: theme.syntax.punctuation
                case .embedded: theme.syntax.embedded
                case .operator, .variable: nil
                }
            }
            syntax = codes.map { $0.map { ThemePalette.color($0) } }
        }
    }
    /// Read and set on the main thread only (nothing here draws elsewhere).
    nonisolated(unsafe) private static var colors = Colors(.noonlight)
    @MainActor static func use(_ theme: ThemePalette) { colors = Colors(theme) }

    private static func hex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
    static var background: Color { colors.background }   // editor.background
    static var sidebar: Color { colors.sidebar }         // panel.background
    static var panel: Color { colors.panel }             // elevated_surface.background
    static var raised: Color { colors.raised }           // element.hover
    static var text: Color { colors.text }               // text
    /// Secondary text. PL18: brighter under Increase Contrast.
    static var muted: Color { colors.muted }             // text.muted
    /// The theme's border (noonlight's #332f29) over the editor background, and readable on
    /// raised surfaces too. PL18: hairlines read as lines under Increase Contrast.
    static var line: Color { colors.line }
    static var success: Color { colors.success }         // created
    static var danger: Color { colors.danger }           // error
    /// What failed: an error, a refused operation, a failed merge (UI3: never amber).
    static var failure: Color { danger }
    /// A selected row in a list: neutral, so it never reads as waiting (UI3).
    static var selection: Color { colors.selection }

    // PL18: Increase Contrast and Reduce Transparency.
    /// Draws as under Increase Contrast whatever the system says (the screens' renders).
    nonisolated(unsafe) static var forceIncreasedContrast = false
    /// Draws as under Reduce Transparency whatever the system says (the screens' renders).
    nonisolated(unsafe) static var forceReducedTransparency = false
    /// A colour with a second value under Increase Contrast: the system then gives the
    /// window a high-contrast appearance, which re-resolves it; the system's own flag is
    /// read too, in case the window's forced dark appearance isn't upgraded.
    private static func contrasting(_ value: UInt32, _ alpha: CGFloat, increased: UInt32, _ increasedAlpha: CGFloat) -> Color {
        let normal = ThemePalette.color(value, alpha: alpha), strong = ThemePalette.color(increased, alpha: increasedAlpha)
        return Color(nsColor: NSColor(name: nil) { appearance in
            forceIncreasedContrast || isHighContrast(appearance) || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? strong : normal
        })
    }
    static func isHighContrast(_ appearance: NSAppearance) -> Bool {
        let match = appearance.bestMatch(from: [.darkAqua, .aqua, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua])
        return match == .accessibilityHighContrastDarkAqua || match == .accessibilityHighContrastAqua
    }
    /// The opacity of a surface floating over the map or a list (a token's name, a
    /// legend): solid under Reduce Transparency. Views pass SwiftUI's own setting, so
    /// they redraw when it changes; drawing code reads the system's.
    static func floating(_ opacity: Double, reduce: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency) -> Double {
        reduce || forceReducedTransparency ? 1 : opacity
    }
    /// Questions, approvals, warnings and modified files.
    static var amber: Color { colors.amber }             // warning
    /// What's selected, focused or primary. Amber is the brand's colour. Never a theme's own
    /// accent: in many themes that is blue, like an agent at work.
    static var accent: Color { amber }
    /// The tint for system controls, which draw a white label on it: darker than `accent`
    /// so that label stays readable (3.4:1, against 2.2:1). Also the AccentColor asset.
    static var controlTint: Color { colors.controlTint }
    /// Text and symbols on `accent`.
    static var onAccent: Color { background }            // button.foreground
    /// Links, and what's quietly informative.
    static var link: Color { colors.link }               // info, link_text
    /// Amber under the pointer.
    static var ember: Color { colors.ember }             // button.hoverBackground
    /// An agent at work: never amber, which means it's waiting for you.
    static var working: Color { link }

    /// PL18: the smallest window (was 1120 × 720). Below 852 points with a task's details
    /// open, the sidebar closes itself (`WorkspacePaneWidths.isNarrow`); 600 keeps two task
    /// rows beside the composer.
    static let minimumWindow = CGSize(width: 760, height: 600)

    // PL17: one scale for the window (the map's drawing files keep the sizes ARCHITECTURE.md's
    // "The map at any zoom" sets). scripts/check_spacing.py refuses a bare number in a padding, a
    // stack's spacing, a corner radius or a font size under Atlas/Views.
    /// Spacing and padding. 6 stays a step (the window's most common stack spacing);
    /// `hairline` is for a pill's one-point inset.
    enum Space {
        static let zero: CGFloat = 0, hairline: CGFloat = 1, xxs: CGFloat = 2, xs: CGFloat = 4, s: CGFloat = 6
        static let m: CGFloat = 8, l: CGFloat = 12, xl: CGFloat = 16, xxl: CGFloat = 24, xxxl: CGFloat = 32
    }
    /// Corners: none for panes, small for controls and rows, larger for cards, sheets and popovers.
    enum Radius {
        static let pane: CGFloat = 0, control: CGFloat = 4, card: CGFloat = 8
    }
    /// Text sizes, in points. 10 stays a step for the Tasks rows' and the details'
    /// small print, which 11 would cut (PL0's pictures).
    enum TextSize {
        static let footnote: CGFloat = 10, caption: CGFloat = 11, small: CGFloat = 12, body: CGFloat = 13, title: CGFloat = 15, largeTitle: CGFloat = 20
    }
    /// A symbol's glyph smaller than text (a disclosure chevron).
    enum Glyph {
        static let xs: CGFloat = 8
    }

    /// A `git status --short` code's color, in Changes and Files.
    static func statusColor(_ code: String) -> Color {
        if code.contains("U") { return amber }
        if code.contains("?") { return muted }
        if code.contains("A") { return success }
        if code.contains("D") { return danger }
        return text
    }

    /// Agent colors, from the Noonlight theme's terminal palette: aqua, pink and green
    /// first, as on the website, then blue, violet and teal. Red is left to errors and
    /// amber to selection and waiting, so no agent looks selected or stuck. UI3: slots 4
    /// and 5 were orange (`ember`, amber under the pointer) and cream (`text`).
    /// An agent's color only marks it (token, dot, highlight ring), never fills a card.
    /// The same in every theme, and on the iPhone.
    static let agentPalette = AgentPalette.colors.map(hex)
    static func agentColor(slot: Int) -> Color { agentPalette[(max(1, slot) - 1) % agentPalette.count] }
    /// Slots 7–12 repeat the colors with a hollow dot, so the first and seventh agents still
    /// differ; the cycle then repeats.
    static func agentHollow(slot: Int) -> Bool { ((max(1, slot) - 1) / agentPalette.count) % 2 == 1 }

    /// HL1: a syntax class's text colour in the editor (dark only), from the theme's syntax
    /// section. Each is readable on `background` (contrast 4.5:1 or more): comments use
    /// the theme's dim foreground, as its own comment colour falls short of that.
    static func syntax(_ kind: HighlightClass) -> NSColor { syntaxColors[syntaxIndex(kind)] ?? NSColor(text) }
    /// The colour a class is drawn with, or nil when it stays plain (variables and
    /// operators: colouring them would only add work). Indexed by the class's wire code.
    static var syntaxColors: [NSColor?] { colors.syntax }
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

/// A window's contents, made again when the theme changes. In two steps: the old ones leave
/// first, then the new ones come. With `.id(theme)` SwiftUI does it the other way round, and
/// a view that leaves (a task's row, a diff) would take off the store's "on screen" lists
/// what its replacement had just put there. Set on the next turn of the main queue: within
/// one update SwiftUI would see no change and keep the old contents.
struct ThemedContents<Content: View>: View {
    let theme: ThemePalette
    @ViewBuilder let content: () -> Content
    @State private var shown: ThemePalette
    init(theme: ThemePalette, @ViewBuilder content: @escaping () -> Content) {
        self.theme = theme; self.content = content; _shown = State(initialValue: theme)
    }
    var body: some View {
        ZStack {
            if shown == theme { content() } else { AtlasTheme.background }
        }
        .onChange(of: theme) { _, theme in DispatchQueue.main.async { shown = theme } }
    }
}

/// PL19: the one status pill: its text in its colour on a faint capsule of it.
struct StatusBadge: View {
    let text: String
    var color: Color = AtlasTheme.muted
    var body: some View {
        Text(text).font(.system(size: AtlasTheme.TextSize.footnote, weight: .medium)).foregroundStyle(color)
            .lineLimit(1).padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xxs)
            .background(color.opacity(0.13), in: Capsule())
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1.1)
            .foregroundStyle(AtlasTheme.muted)
    }
}

/// The one empty state: a pane's (centred, filling it) or, `compact`, a list's (one
/// muted line at the list's leading edge, with its detail under it).
struct EmptyState: View {
    var icon: String? = nil
    let title: String
    var detail: String = ""
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var compact = false
    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Group {
                    if let icon { Label(title, systemImage: icon) } else { Text(title) }
                }.font(.system(size: AtlasTheme.TextSize.small))
                if !detail.isEmpty {
                    Text(detail).font(.system(size: AtlasTheme.TextSize.caption)).fixedSize(horizontal: false, vertical: true)
                }
                if let actionTitle, let action {
                    Button(actionTitle, action: action).buttonStyle(.atlasLink).font(.system(size: AtlasTheme.TextSize.caption))
                }
            }
            .foregroundStyle(AtlasTheme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.l)
            .accessibilityElement(children: .combine)
        } else {
            VStack(spacing: AtlasTheme.Space.l) {
                if let icon { Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(AtlasTheme.muted) }
                Text(title).font(.system(size: AtlasTheme.TextSize.largeTitle, weight: .semibold))
                if !detail.isEmpty {
                    Text(detail).font(.system(size: AtlasTheme.TextSize.body)).foregroundStyle(AtlasTheme.muted)
                        .multilineTextAlignment(.center).frame(maxWidth: 390)
                }
                if let actionTitle, let action {
                    Button(actionTitle, action: action).buttonStyle(.atlasProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).padding(AtlasTheme.Space.xxxl)
        }
    }
}

/// PL18: a section inside a pane that is already a surface: no card, a hairline under it.
struct PaneSectionStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
    }
}

extension View {
    func atlasPaneSection() -> some View { modifier(PaneSectionStyle()) }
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
    /// FB1: text the label is at least as wide as ("Attention (99)"), so a changing
    /// count doesn't move the toolbar.
    var reserving: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .frame(width: 16, height: 16).accessibilityHidden(true)
            }
            ZStack(alignment: .leading) {
                if let reserving { Text(reserving).lineLimit(1).hidden().accessibilityHidden(true) }
                Text(title).lineLimit(1).truncationMode(.middle).monospacedDigit()
            }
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

/// The primary action: dark text on amber, as the theme's buttons. The system's prominent
/// button can't do it: its label is white, and an inactive window draws it grey, which
/// would hide a dark label. PL20: the one primary button, for the single primary action
/// of a group; `fillsWidth` for a bar of equal buttons (Fetch, Pull, Push).
struct AtlasProminentButtonStyle: ButtonStyle {
    var fillsWidth = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        AtlasButtonMetrics(controlSize: controlSize, fillsWidth: fillsWidth).apply(configuration.label)
            .foregroundStyle(isEnabled ? AtlasTheme.onAccent : AtlasTheme.muted)
            .background(fill(pressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .contentShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .onHover { hovering = $0 }
    }
    private func fill(pressed: Bool) -> Color {
        guard isEnabled else { return AtlasTheme.raised }
        if pressed { return AtlasTheme.amber.opacity(0.8) }
        return hovering ? AtlasTheme.ember : AtlasTheme.accent
    }
}

/// PL20: every other button of a group (Cancel, Merge… beside Commit, Fetch): the same
/// size as the primary one, text on the raised fill; a destructive one's text is red.
struct AtlasSecondaryButtonStyle: ButtonStyle {
    var fillsWidth = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        AtlasButtonMetrics(controlSize: controlSize, fillsWidth: fillsWidth).apply(configuration.label)
            .foregroundStyle(!isEnabled ? AtlasTheme.muted : configuration.role == .destructive ? AtlasTheme.failure : AtlasTheme.text)
            .background(fill(pressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.line))
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .onHover { hovering = $0 }
    }
    private func fill(pressed: Bool) -> Color {
        if !isEnabled { return AtlasTheme.raised }
        return pressed ? AtlasTheme.panel : hovering ? AtlasTheme.line : AtlasTheme.raised
    }
}

/// The primary and secondary buttons' one size: their text and insets by control size.
private struct AtlasButtonMetrics {
    let controlSize: ControlSize
    let fillsWidth: Bool
    func apply<Label: View>(_ label: Label) -> some View {
        let large = controlSize == .large || controlSize == .extraLarge
        let small = controlSize == .small || controlSize == .mini
        return label
            .font(.system(size: small ? AtlasTheme.TextSize.small : AtlasTheme.TextSize.body, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, large ? AtlasTheme.Space.xl : small ? AtlasTheme.Space.m : AtlasTheme.Space.l)
            .padding(.vertical, large ? AtlasTheme.Space.m : small ? AtlasTheme.Space.xxs + AtlasTheme.Space.hairline : AtlasTheme.Space.xs + AtlasTheme.Space.hairline)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
    }
}

/// UI3: a link, in the one link colour (the system's link style takes the app's
/// amber tint), underlined under the pointer.
struct AtlasLinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(AtlasTheme.link.opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1))
            .underline(hovering).contentShape(Rectangle()).onHover { hovering = $0 }
    }
}

extension ButtonStyle where Self == AtlasLinkButtonStyle {
    static var atlasLink: AtlasLinkButtonStyle { AtlasLinkButtonStyle() }
}

extension ButtonStyle where Self == AtlasProminentButtonStyle {
    static var atlasProminent: AtlasProminentButtonStyle { AtlasProminentButtonStyle() }
}

extension ButtonStyle where Self == AtlasSecondaryButtonStyle {
    static var atlasSecondary: AtlasSecondaryButtonStyle { AtlasSecondaryButtonStyle() }
}

/// A segmented choice with dark text on amber. The system's segmented control keeps a white
/// label on its tint, unreadable on amber.
/// PL18: navigation tabs, one look everywhere (the sidebar's, a task's, Changes'
/// project switch): flat text, the current one marked by a thin amber line. The filled
/// segmented control stays for choices that aren't navigation.
struct AtlasTabBar<Value: Hashable>: View {
    struct Tab {
        let value: Value
        let title: String
        var symbol: String? = nil
    }
    let tabs: [Tab]
    @Binding var selection: Value
    /// What the group is, for VoiceOver.
    let label: String
    var showsTitles = true

    var body: some View {
        HStack(spacing: AtlasTheme.Space.xxs) {
            ForEach(tabs, id: \.value) { tab in
                let selected = tab.value == selection
                Button { selection = tab.value } label: {
                    Group {
                        if !showsTitles, let symbol = tab.symbol { Image(systemName: symbol) } else { Text(tab.title) }
                    }
                    .font(.system(size: AtlasTheme.TextSize.small, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? AtlasTheme.text : AtlasTheme.muted)
                    .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
                    .overlay(alignment: .bottom) {
                        Capsule().fill(selected ? AtlasTheme.accent : .clear).frame(height: AtlasTheme.Space.xxs)
                            .padding(.horizontal, AtlasTheme.Space.s)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showsTitles ? "" : tab.title)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct AtlasSegmentedControl<Value: Hashable>: View {
    struct Segment {
        let value: Value
        let title: String
        var symbol: String? = nil
    }
    let segments: [Segment]
    @Binding var selection: Value
    /// What the group is, for VoiceOver. Set here, not on the view: outside the group it
    /// would replace every segment's own name.
    let label: String
    /// A tooltip and spoken hint for every segment; without one, an icon's tooltip is its title.
    var hint: String? = nil
    var showsTitles = true
    var small = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments, id: \.value) { segment in
                let selected = segment.value == selection
                Button { selection = segment.value } label: {
                    Group {
                        if !showsTitles, let symbol = segment.symbol { Image(systemName: symbol) } else { Text(segment.title) }
                    }
                    .font(.system(size: small ? 11 : 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? AtlasTheme.onAccent : AtlasTheme.muted)
                    .padding(.horizontal, small ? 8 : 10).padding(.vertical, small ? 2 : 3)
                    .background(selected ? AtlasTheme.accent : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(hint ?? (showsTitles ? "" : segment.title))
                .accessibilityLabel(segment.title)
                .accessibilityHint(hint ?? "")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 7))
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// Noon's logo: a lowercase n drawn as the sun's path, with the sun at the top of it.
/// The numbers are `Mark.display` in scripts/render-brand.swift.
struct NoonMark: View {
    private struct Arch: Shape {
        func path(in rect: CGRect) -> Path {
            let scale = min(rect.width / 616, rect.height / 548)
            let radius = 270 * scale, weight = 76 * scale, center = rect.midX
            let spring = rect.minY + (radius + weight / 2)
            let feet = rect.minY + 548 * scale
            var path = Path()
            path.move(to: CGPoint(x: center - radius, y: feet))
            path.addLine(to: CGPoint(x: center - radius, y: spring))
            path.addArc(center: CGPoint(x: center, y: spring), radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: CGPoint(x: center + radius, y: feet))
            return path.strokedPath(StrokeStyle(lineWidth: weight))
        }
    }
    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / 616, geometry.size.height / 548)
            ZStack(alignment: .top) {
                Arch().fill(AtlasTheme.text)
                Circle().fill(AtlasTheme.accent).frame(width: 248 * scale, height: 248 * scale).padding(.top, 122 * scale)
            }
        }.aspectRatio(616 / 548, contentMode: .fit).accessibilityHidden(true)
    }
}

/// How hard Noon calls for your eye about its agents, in the window (Settings →
/// Notifications → "In the window"; the user's request, November 20). Subtle is the
/// look before it: a working token's halo and ring, a working row's breathing bar, an
/// amber dot on a task with news. Bold widens a working token's halo and ring and
/// keeps a task's row lit in its agent's colour while its agent has stopped for you
/// (`TaskRowContent.callsYou`) until the task is opened. Loud draws a working token
/// huge (a disc of its colour beating under it) and flashes that row instead.
enum AgentAttention: String, CaseIterable, Identifiable, Sendable {
    case subtle, bold, loud
    static let settingKey = "noon.agentAttention"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .subtle: "Subtle"
        case .bold: "Bold"
        case .loud: "Loud"
        }
    }
    /// The setting's line under it.
    var note: String {
        switch self {
        case .subtle: "A working agent’s token glows, and a task with news gets an amber dot."
        case .bold: "Working agents glow wider, and a task whose agent finished or waits for you stays lit in its colour until you open it."
        case .loud: "Working agents’ tokens grow huge, and a task whose agent finished or waits for you flashes in its colour until you open it."
        }
    }
}

/// The setting as the window's `\.agentAttention`. `@AppStorage` re-runs the view holding
/// it on any write to the app's preferences (the window's saved frame, each step of a
/// move or resize), so it is held here, a modifier whose body is this line alone, never
/// in the window's body.
struct AgentAttentionEnvironment: ViewModifier {
    @AppStorage(AgentAttention.settingKey) private var attention = AgentAttention.subtle
    func body(content: Content) -> some View { content.environment(\.agentAttention, attention) }
}

/// The window's `AgentAttention` (ContentView sets it from the setting; a render sets its own).
private struct AgentAttentionKey: EnvironmentKey { static let defaultValue = AgentAttention.subtle }
extension EnvironmentValues {
    var agentAttention: AgentAttention {
        get { self[AgentAttentionKey.self] }
        set { self[AgentAttentionKey.self] = newValue }
    }
}

/// PL15: opens Noon Help at a section (set by the window; nil in a harness).
private struct OpenHelpSectionKey: EnvironmentKey { static let defaultValue: (@MainActor (String) -> Void)? = nil }
extension EnvironmentValues {
    var openHelpSection: (@MainActor (String) -> Void)? {
        get { self[OpenHelpSectionKey.self] }
        set { self[OpenHelpSectionKey.self] = newValue }
    }
}

struct AtlasIssueView: View {
    let detail: String
    @Environment(\.openHelpSection) private var openHelpSection
    var body: some View {
        let issue = AtlasIssue(detail)
        VStack(alignment: .leading, spacing: 8) {
            Label(issue.message, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            // PL15: the section of Help that explains it.
            if let anchor = issue.helpAnchor, let openHelpSection {
                Button("Learn More") { openHelpSection(anchor) }.buttonStyle(.link)
            }
            if issue.message != detail {
                DisclosureGroup("Technical details") { Text(detail).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        }.font(.system(size: 12)).foregroundStyle(AtlasTheme.failure)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasTheme.failure.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension View {
    /// The app's look for a sheet, which opens in a window of its own and so does
    /// not inherit the main window's appearance.
    func atlasSheet() -> some View {
        background(AtlasTheme.background).foregroundStyle(AtlasTheme.text).tint(AtlasTheme.controlTint).preferredColorScheme(.dark)
    }
}

/// PL20: the one layout of a sheet: its title (`TextSize.title`, semibold) and an optional
/// subtitle, the content, then its buttons at the bottom right, with an optional action
/// apart from them at the bottom left (Remove Draft); `Space.xl` around it, `Space.l`
/// between. Its buttons are secondary unless one is `.atlasProminent` (the primary one).
/// The sheet sets its own width outside it.
struct AtlasSheetLayout<Content: View, Leading: View, Buttons: View>: View {
    let title: String
    var subtitle: String? = nil
    /// The title's tooltip (a folder's full path).
    var titleHelp: String? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let buttons: () -> Buttons

    init(_ title: String, subtitle: String? = nil, titleHelp: String? = nil, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder buttons: @escaping () -> Buttons) {
        self.title = title; self.subtitle = subtitle; self.titleHelp = titleHelp
        self.content = content; self.leading = leading; self.buttons = buttons
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text(title).font(.system(size: AtlasTheme.TextSize.title, weight: .semibold)).lineLimit(2).truncationMode(.middle)
                    .help(titleHelp ?? "")
                if let subtitle {
                    Text(subtitle).font(.system(size: AtlasTheme.TextSize.body)).foregroundStyle(AtlasTheme.muted).lineLimit(2).help(subtitle)
                }
            }
            content()
            HStack(spacing: AtlasTheme.Space.m) {
                leading()
                Spacer(minLength: AtlasTheme.Space.zero)
                buttons()
            }
            .buttonStyle(.atlasSecondary)
        }
        .padding(AtlasTheme.Space.xl)
    }
}

extension AtlasSheetLayout where Leading == EmptyView {
    init(_ title: String, subtitle: String? = nil, titleHelp: String? = nil, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder buttons: @escaping () -> Buttons) {
        self.init(title, subtitle: subtitle, titleHelp: titleHelp, content: content, leading: { EmptyView() }, buttons: buttons)
    }
}

/// PL20: the one header of the details pane (a task, a project, a map selection, a file,
/// an area): the title in `TextSize.title`, semibold, then its accessories, then Focus
/// Details and Hide; lines under it; one inset (`Space.l` at the sides and top, `Space.s`
/// under).
struct InspectorHeader<Title: View, Accessory: View, Detail: View>: View {
    /// Whether the details fill the window (Focus Details).
    let expanded: Bool
    /// Focus Details' help; Restore's help is shared.
    var focusHelp = "Expand (⌘⇧Return)"
    /// The Hide button's VoiceOver name.
    var hideLabel = "Close"
    let toggleExpanded: () -> Void
    let hide: () -> Void
    @ViewBuilder var title: () -> Title
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            HStack(alignment: .center, spacing: AtlasTheme.Space.m) {
                title().font(.system(size: AtlasTheme.TextSize.title, weight: .semibold))
                Spacer(minLength: AtlasTheme.Space.xs)
                accessory()
                Button(action: toggleExpanded) {
                    Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.buttonStyle(AtlasIconButtonStyle())
                    .accessibilityLabel(expanded ? "Restore Workspace" : "Focus Details")
                    .help(expanded ? "Restore (⌘⇧Return)" : focusHelp)
                Button(action: hide) { Image(systemName: "xmark") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel(hideLabel).help("Close (⌘⇧W)")
            }
            detail()
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension InspectorHeader where Accessory == EmptyView {
    init(expanded: Bool, focusHelp: String = "Expand (⌘⇧Return)", hideLabel: String = "Close",
         toggleExpanded: @escaping () -> Void, hide: @escaping () -> Void,
         @ViewBuilder title: @escaping () -> Title, @ViewBuilder detail: @escaping () -> Detail) {
        self.init(expanded: expanded, focusHelp: focusHelp, hideLabel: hideLabel, toggleExpanded: toggleExpanded, hide: hide,
                  title: title, accessory: { EmptyView() }, detail: detail)
    }
}

/// PL20: the one Reconnect, wherever Noon lost its task service: one title, symbol and
/// help, and unavailable while it reconnects or starts.
struct ReconnectButton: View {
    let reconnecting: Bool
    var connecting = false
    /// In the toolbar, the toolbar's label.
    var toolbar = false
    let action: () -> Void
    static let help = "Connect to Noon again"

    var body: some View {
        let title = reconnecting ? "Reconnecting…" : "Reconnect"
        Button(action: action) {
            if toolbar { AtlasToolbarLabel(title: title, systemImage: "arrow.clockwise") } else { Label(title, systemImage: "arrow.clockwise") }
        }
        .disabled(reconnecting || connecting).help(Self.help)
    }
}
