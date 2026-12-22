import ActivityKit
import NoonPhonePush
import SwiftUI
import WidgetKit

// PN1: draws the live card on the Lock Screen and in the Dynamic Island. Its contents
// arrive sealed and are opened here, on the phone.

@main
struct NoonCardBundle: WidgetBundle {
    var body: some Widget { NoonCard() }
}

struct NoonCard: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NoonActivityAttributes.self) { context in
            let card = context.state.card
            PhoneCardView(card: card, stale: context.isStale)
                .activityBackgroundTint(Theme.background.opacity(0.85))
                .activitySystemActionForegroundColor(Theme.accent)
                .widgetURL(card?.rows.first.map { PhoneTaskLink.url($0.task) })
                .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            let card = context.state.card
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { PhoneCardMark(card: card).font(.title3).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.center) {
                    Text(card?.summary ?? "Agents are working").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.foreground)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let card { PhoneCardRows(card: card).padding(.horizontal, 4).opacity(context.isStale ? 0.7 : 1) }
                }
            } compactLeading: {
                PhoneCardMark(card: card)
            } compactTrailing: {
                PhoneCardCount(card: card)
            } minimal: {
                PhoneCardMark(card: card)
            }
            .widgetURL(card?.rows.first.map { PhoneTaskLink.url($0.task) })
            .keylineTint(Theme.accent)
        }
    }
}
