import SwiftUI

// PN1: how the live card looks. Here rather than in the widget extension, so it can be
// drawn off screen with made-up tasks (NoonPhoneKitTests, PhoneCardTests). It's all the
// user gets when an agent needs them, so who needs them is what it says largest.

/// iOS's own text sizes by number, so that a card drawn off screen on a Mac, whose text
/// styles are smaller, is as tall as on the phone. They grow with the phone's text size.
private struct CardFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    @ScaledMetric(relativeTo: .body) private var larger: CGFloat = 1
    @Environment(\.phoneCardTextScale) private var drawn
    func body(content: Content) -> some View { content.font(.system(size: size * larger * drawn, weight: weight)) }
}
extension View {
    fileprivate func cardFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View { modifier(CardFont(size: size, weight: weight)) }
}
private struct PhoneCardTextScale: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    /// Larger text in an off-screen render: a Mac has no text size to set.
    var phoneCardTextScale: CGFloat {
        get { self[PhoneCardTextScale.self] }
        set { self[PhoneCardTextScale.self] = newValue }
    }
}

/// The Lock Screen's card. iOS cuts one taller than 160 points, so with larger text it
/// shows fewer tasks.
public struct PhoneCardView: View {
    let card: PhoneCard?
    /// The Mac hasn't said anything for a while.
    let stale: Bool

    /// False where it's only drawn (an off-screen render can't draw a link).
    let links: Bool

    static let height: CGFloat = 160

    public init(card: PhoneCard?, stale: Bool, links: Bool = true) { self.card = card; self.stale = stale; self.links = links }

    public var body: some View {
        fitted
        .frame(maxWidth: .infinity, maxHeight: Self.height, alignment: .leading)
        .opacity(stale ? 0.7 : 1)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// As tall as it is: the tests measure this, as `body` hides what's too tall.
    var fitted: some View {
        ViewThatFits(in: .vertical) {
            ForEach([3, 2, 1, 0], id: \.self) { rows in content(rows) }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func content(_ rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                // With little else to say, larger still.
                PhoneCardNumber(card: card, size: brief ? 58 : 44)
                PhoneCardHeadline(card: card, stale: stale, size: brief ? 24 : 20)
                Spacer(minLength: 0)
            }
            if let card, rows > 0 { PhoneCardTasks(card: card, most: rows, links: links) }
        }
    }

    private var brief: Bool { card.map { $0.rows.count < 2 } ?? true }

    /// Behind it: Noon's dark, turned red while someone needs you.
    public static func background(_ card: PhoneCard?) -> Color { card?.calls == true ? Theme.waitingBackground : Theme.background }
    /// The line around the open Dynamic Island.
    public static func keyline(_ card: PhoneCard?) -> Color { card?.calls == true ? Theme.waiting : Theme.accent }
}

extension PhoneCard {
    /// An agent needs the user, or hit an error.
    var calls: Bool { topic == .waiting || topic == .failed }
    fileprivate var color: Color {
        switch topic {
        case .waiting, .failed: Theme.waiting
        case .working: Theme.accent
        case .done: Theme.working
        }
    }
}

/// How many need a response, else how many work, as large as a score. A mark in its place
/// when it's one agent, or when they're done.
public struct PhoneCardNumber: View {
    let card: PhoneCard?
    let size: CGFloat
    public init(card: PhoneCard?, size: CGFloat = 44) { self.card = card; self.size = size }
    public var body: some View {
        Group {
            if let number = card?.number {
                Text("\(number)").font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
            } else {
                PhoneCardMark(card: card).font(.system(size: size * 0.66, weight: .semibold))
            }
        }
        .foregroundStyle(card?.color ?? Theme.accent)
        .lineLimit(1).fixedSize()
        .frame(height: size)
    }
}

/// "agents need a response", or the title of the one that does and what it needs, or of the
/// one that works; under it, the Mac when names are shown.
public struct PhoneCardHeadline: View {
    let card: PhoneCard?
    let stale: Bool
    let size: CGFloat
    public init(card: PhoneCard?, stale: Bool, size: CGFloat = 20) { self.card = card; self.stale = stale; self.size = size }
    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // One at work without its title is "Agent working" and no more.
            if let card, let one = card.alone, one.title != nil || card.calls {
                Text(one.title ?? "An agent").cardFont(size, .bold).foregroundStyle(Theme.foreground).lineLimit(2)
                Text(card.calls ? one.status : card.headline).cardFont(16, .semibold).foregroundStyle(card.color).lineLimit(1)
            } else {
                // Nil: iOS lets it be read only once the phone was unlocked after a restart.
                Text(card?.previewHeadline ?? "Open Noon to see your agents").cardFont(size, .bold).foregroundStyle(Theme.foreground)
                    .lineLimit(card?.mac.isEmpty == true ? 2 : 1).minimumScaleFactor(0.7)
            }
            if let card {
                if !card.mac.isEmpty { from(card) }
                else if stale || !card.others.isEmpty {
                    Text(stale ? "Not updated lately" : card.others).cardFont(13, .medium).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The Mac's name, then as many of the counts as there's room for: the bar shows the rest.
    private func from(_ card: PhoneCard) -> some View {
        let more = stale ? ["Not updated lately"] : card.others.isEmpty ? [] : card.others.components(separatedBy: " · ")
        return ViewThatFits(in: .horizontal) {
            ForEach((0...more.count).reversed(), id: \.self) { shown in
                HStack(spacing: 5) {
                    Image(systemName: "laptopcomputer").cardFont(11).accessibilityLabel("On")
                    Text(([card.mac] + more.prefix(shown)).joined(separator: " · ")).cardFont(13, .medium).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// A bar with a piece for each agent, then the first tasks by name, each a link to its
/// terminal. Not the one whose title is the headline.
public struct PhoneCardTasks: View {
    let card: PhoneCard
    let most: Int
    let links: Bool
    public init(card: PhoneCard, most: Int = 2, links: Bool = true) { self.card = card; self.most = most; self.links = links }

    public var body: some View {
        if pieces.count > 1 || !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if pieces.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(Array(pieces.enumerated()), id: \.offset) { Capsule().fill($0.element).frame(height: 5) }
                    }
                    .accessibilityHidden(true)
                }
                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(rows, id: \.task) { row in
                            if links { Link(destination: PhoneTaskLink.url(row.task)) { line(row) } } else { line(row) }
                        }
                    }
                }
            }
        }
    }

    private var rows: [PhoneCard.Row] { Array(card.rows.filter { $0.task != card.alone?.task }.prefix(most)) }

    /// Who needs you first, then who works, then who is done; twelve at most.
    private var pieces: [Color] {
        let calling = card.waiting + (card.failed ?? 0)
        let all = Array(repeating: Theme.waiting, count: calling) + Array(repeating: Theme.accent, count: card.working)
            + Array(repeating: Theme.working, count: card.finished ?? 0)
        return Array(all.prefix(12))
    }

    private func line(_ row: PhoneCard.Row) -> some View {
        let (symbol, color): (String, Color) = switch (row.waiting, row.over) {
        case (true, _): ("exclamationmark.bubble.fill", Theme.waiting)
        case (_, .failed): ("exclamationmark.triangle.fill", Theme.waiting)
        case (_, .finished): ("checkmark.circle.fill", Theme.working)
        default: ("circle.fill", Theme.accent)
        }
        return HStack(spacing: 8) {
            Image(systemName: symbol).imageScale(symbol == "circle.fill" ? .small : .medium).cardFont(12).foregroundStyle(color)
                .frame(width: 18).accessibilityHidden(true)
            // Shown on a locked phone too: who needs you is what the card is for. The Mac's
            // "Show task titles in notifications" leaves them out.
            Text(row.title ?? "An agent").cardFont(15, .semibold).foregroundStyle(Theme.foreground).lineLimit(1)
            Spacer(minLength: 8)
            Text(row.status).cardFont(15).foregroundStyle(row.waiting || row.over != nil ? color : .secondary).lineLimit(1).layoutPriority(1)
        }
    }
}

/// What the agents are up to, in one symbol.
public struct PhoneCardMark: View {
    let card: PhoneCard?
    public init(card: PhoneCard?) { self.card = card }
    public var body: some View {
        Image(systemName: symbol).foregroundStyle(card?.color ?? Theme.accent).accessibilityLabel(card?.summary ?? "Noon")
    }
    private var symbol: String {
        switch card?.topic {
        case .waiting: "exclamationmark.bubble.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .done: "checkmark.circle.fill"
        case .working, nil: "terminal.fill"
        }
    }
}

/// The number in the small Dynamic Island, from two: who needs you, else who works.
public struct PhoneCardCount: View {
    let card: PhoneCard?
    public init(card: PhoneCard?) { self.card = card }
    public var body: some View {
        if let card, let number = card.number {
            Text("\(number)").font(.system(.body, design: .rounded).weight(.bold)).monospacedDigit().foregroundStyle(card.color)
                .accessibilityLabel(card.summary)
        }
    }
}

/// When iOS has room for one circle only: how many need you, from two, else the symbol.
public struct PhoneCardDot: View {
    let card: PhoneCard?
    public init(card: PhoneCard?) { self.card = card }
    public var body: some View { if card?.calls == true, card?.number != nil { PhoneCardCount(card: card) } else { PhoneCardMark(card: card) } }
}

/// `noon://task/<id>`: opens a task's terminal in the app.
public enum PhoneTaskLink {
    public static func url(_ task: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "noon"; parts.host = "task"; parts.path = "/" + task
        return parts.url ?? URL(string: "noon://task")!
    }
    public static func task(_ url: URL) -> String? {
        guard url.scheme == "noon", url.host() == "task" else { return nil }
        let id = url.lastPathComponent
        return id.isEmpty || id == "/" || id.count > 128 ? nil : id
    }
}
