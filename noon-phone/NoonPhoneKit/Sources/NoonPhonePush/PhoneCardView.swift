import SwiftUI

// PN1: how the live card looks. Here rather than in the widget extension, so it can be
// drawn off screen with made-up tasks (NoonPhoneKitTests, PhoneCardRenderTests).

/// The Lock Screen's card.
public struct PhoneCardView: View {
    let card: PhoneCard?
    /// The Mac hasn't said anything for a while.
    let stale: Bool

    /// False where it's only drawn (an off-screen render can't draw a link).
    let links: Bool

    public init(card: PhoneCard?, stale: Bool, links: Bool = true) { self.card = card; self.stale = stale; self.links = links }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PhoneCardMark(card: card).font(.subheadline)
                Text(card?.summary ?? "Agents are working").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.foreground)
                Spacer(minLength: 8)
                Text(stale ? "Not updated lately" : card?.mac ?? "Noon").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let card, !card.rows.isEmpty { PhoneCardRows(card: card, links: links) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(stale ? 0.7 : 1)
    }
}

/// The tasks, each a link to its terminal.
public struct PhoneCardRows: View {
    let card: PhoneCard
    let links: Bool
    public init(card: PhoneCard, links: Bool = true) { self.card = card; self.links = links }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(card.rows, id: \.task) { row in
                if links { Link(destination: PhoneTaskLink.url(row.task)) { line(row) } } else { line(row) }
            }
            let more = card.working + card.waiting - card.rows.count
            if more > 0 { Text("and \(more) more").font(.caption).foregroundStyle(.secondary).padding(.leading, 15) }
        }
    }

    private func line(_ row: PhoneCard.Row) -> some View {
        HStack(spacing: 8) {
            Circle().fill(row.waiting ? Theme.waiting : Theme.working).frame(width: 7, height: 7)
            Text(row.title ?? "An agent").foregroundStyle(Theme.foreground).lineLimit(1).privacySensitive()
            Spacer(minLength: 8)
            Text(row.status).foregroundStyle(row.waiting ? Theme.waiting : .secondary).lineLimit(1).layoutPriority(1)
        }
        .font(.footnote)
    }
}

/// What the agents are up to, in one symbol.
public struct PhoneCardMark: View {
    let card: PhoneCard?
    public init(card: PhoneCard?) { self.card = card }
    public var body: some View {
        Image(systemName: symbol).foregroundStyle(color).accessibilityLabel(card?.summary ?? "Noon")
    }
    private var symbol: String {
        guard let card else { return "terminal.fill" }
        return card.waiting > 0 ? "exclamationmark.bubble.fill" : card.isIdle ? "checkmark.circle.fill" : "terminal.fill"
    }
    private var color: Color { (card?.waiting ?? 0) > 0 ? Theme.waiting : card?.isIdle == true ? Theme.working : Theme.accent }
}

/// The number beside it in the Dynamic Island: who needs you, else who works.
public struct PhoneCardCount: View {
    let card: PhoneCard?
    public init(card: PhoneCard?) { self.card = card }
    public var body: some View {
        if let card, !card.isIdle {
            Text("\(card.waiting > 0 ? card.waiting : card.working)").monospacedDigit().fontWeight(.semibold)
                .foregroundStyle(card.waiting > 0 ? Theme.waiting : Theme.accent)
                .accessibilityLabel(card.summary)
        }
    }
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
