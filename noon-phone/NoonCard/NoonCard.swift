import ActivityKit
import NoonPhonePush
import SwiftUI
import WidgetKit

// PN1: draws the live card on the Lock Screen and in the Dynamic Island. Its contents
// arrive sealed and are opened here, on the phone. When an agent needs the user, finishes
// or hits an error, iOS lights the screen, sounds and shows this card large.

@main
struct NoonCardBundle: WidgetBundle {
    var body: some Widget { NoonCard() }
}

struct NoonCard: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NoonActivityAttributes.self) { context in
            let original = context.state.card
            let card = original?.preview(showDetails: PhonePrivacy.showsDetails)
            PhoneCardView(card: card, stale: context.isStale)
                .activityBackgroundTint(PhoneCardView.background(card).opacity(0.9))
                .activitySystemActionForegroundColor(Theme.accent)
                .widgetURL(original?.tapped.map(PhoneTaskLink.url))
                .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            let original = context.state.card
            let card = original?.preview(showDetails: PhonePrivacy.showsDetails)
            // Large when the card calls the user, or is held; small otherwise.
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { PhoneCardNumber(card: card, size: 42).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) {
                    // Without a number the mark is on the left.
                    if card?.number != nil { PhoneCardMark(card: card).font(.title2).padding(.trailing, 6).padding(.top, 8) }
                }
                DynamicIslandExpandedRegion(.center) {
                    PhoneCardHeadline(card: card, stale: context.isStale).frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let card { PhoneCardTasks(card: card).padding(.horizontal, 6).padding(.top, 4).opacity(context.isStale ? 0.7 : 1) }
                }
            } compactLeading: {
                PhoneCardMark(card: card)
            } compactTrailing: {
                PhoneCardCount(card: card)
            } minimal: {
                PhoneCardDot(card: card)
            }
            .widgetURL(original?.tapped.map(PhoneTaskLink.url))
            .keylineTint(PhoneCardView.keyline(card))
        }
    }
}
