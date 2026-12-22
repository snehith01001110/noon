import SwiftUI

// PN1: how the live card looks. Here rather than in the widget extension, so it can be
// drawn off screen with made-up tasks (NoonPhoneKitTests, PhoneCardTests). It's all the
// user gets when an agent needs them, so who needs them is what it says largest.

/// The Lock Screen's card. iOS cuts one taller than 160 points, so with larger text it
/// shows fewer tasks.
public struct PhoneCardView: View {
    let card: PhoneCard?
    /// The Mac hasn't said anything for a while.
    let stale: Bool

    /// False where it's only drawn (an off-screen render can't draw a link).
    let links: Bool

    let height: CGFloat

    public init(card: PhoneCard?, stale: Bool, links: Bool = true, height: CGFloat = 160) {
        self.card = card; self.stale = stale; self.links = links; self.height = height
    }

    public var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach([3, 2, 1, 0], id: \.self) { rows in content(rows) }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: height, alignment: .leading)
        .opacity(stale ? 0.7 : 1)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func content(_ rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                // With little else to say, larger still.
                PhoneCardNumber(card: card, size: brief ? 58 : 46)
                PhoneCardHeadline(card: card, stale: stale, font: brief ? .title2 : .title3)
                Spacer(minLength: 0)
            }
            if let card, rows > 0, !card.rows.isEmpty { PhoneCardTasks(card: card, most: rows, links: links) }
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

/// How many need you, else how many work, as large as a score; a check when they're done.
public struct PhoneCardNumber: View {
    let card: PhoneCard?
    let size: CGFloat
    public init(card: PhoneCard?, size: CGFloat = 46) { self.card = card; self.size = size }
    public var body: some View {
        Group {
            if let count = card?.count {
                Text("\(count)").font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
            } else {
                PhoneCardMark(card: card).font(.system(size: size * 0.72, weight: .semibold))
            }
        }
        .foregroundStyle(card?.color ?? Theme.accent)
        .lineLimit(1).fixedSize()
        .frame(height: size)
        .accessibilityHidden(card?.count == nil)
    }
}

/// "agents need you", and the others in a line under it.
public struct PhoneCardHeadline: View {
    let card: PhoneCard?
    let stale: Bool
    let font: Font
    public init(card: PhoneCard?, stale: Bool, font: Font = .title3) { self.card = card; self.stale = stale; self.font = font }
    public var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(card?.headline ?? "Agents are working").font(font.weight(.bold)).foregroundStyle(Theme.foreground)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    private var detail: String {
        if stale { return "Not updated lately" }
        guard let card else { return "Noon" }
        return card.others.isEmpty ? card.mac : "\(card.others) · \(card.mac)"
    }
}

/// A bar with a piece for each agent, then the first tasks by name, each a link to its terminal.
public struct PhoneCardTasks: View {
    let card: PhoneCard
    let most: Int
    let links: Bool
    public init(card: PhoneCard, most: Int = 2, links: Bool = true) { self.card = card; self.most = most; self.links = links }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if pieces.count > 1 {
                HStack(spacing: 4) {
                    ForEach(Array(pieces.enumerated()), id: \.offset) { Capsule().fill($0.element).frame(height: 5) }
                }
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(card.rows.prefix(most), id: \.task) { row in
                    if links { Link(destination: PhoneTaskLink.url(row.task)) { line(row) } } else { line(row) }
                }
            }
        }
    }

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
            Image(systemName: symbol).imageScale(symbol == "circle.fill" ? .small : .medium).font(.caption).foregroundStyle(color)
                .frame(width: 18).accessibilityHidden(true)
            Text(row.title ?? "An agent").fontWeight(.semibold).foregroundStyle(Theme.foreground).lineLimit(1).privacySensitive()
            Spacer(minLength: 8)
            Text(row.status).foregroundStyle(row.waiting || row.over != nil ? color : .secondary).lineLimit(1).layoutPriority(1)
        }
        .font(.subheadline)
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

/// The number in the small Dynamic Island: who needs you, else who works.
public struct PhoneCardCount: View {
    let card: PhoneCard?
    public init(card: PhoneCard?) { self.card = card }
    public var body: some View {
        if let card, let count = card.count {
            Text("\(count)").font(.system(.body, design: .rounded).weight(.bold)).monospacedDigit().foregroundStyle(card.color)
                .accessibilityLabel(card.summary)
        }
    }
}

/// When iOS has room for one circle only: how many need you, else the symbol.
public struct PhoneCardDot: View {
    let card: PhoneCard?
    public init(card: PhoneCard?) { self.card = card }
    public var body: some View { if card?.calls == true { PhoneCardCount(card: card) } else { PhoneCardMark(card: card) } }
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
