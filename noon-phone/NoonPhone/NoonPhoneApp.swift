import NoonPhoneKit
import SwiftUI

// PH4, PH9: Noon for iPhone. Pair once with the QR code in Noon's Settings on the Mac;
// then see every task Noon has open, and open one to watch its terminal and type to its
// agent, from any network (NoonLink: directly, or through the Mac's relay).

@main
struct NoonPhoneApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var offered: PhoneLinkPairing?
    @State private var problem: String?
    @Environment(\.scenePhase) private var scenePhase

    private var client: NoonClient { delegate.client }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(client)
                .environment(delegate.navigation)
                .environment(delegate.notifications)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                // The system camera opens the Mac's QR code here. A link can come from
                // anywhere, so one that would replace this phone's pairing asks first.
                .onOpenURL { url in
                    if let task = PhoneTaskLink.task(url) {
                        if client.pairing != nil { delegate.navigation.open(task) }
                        return
                    }
                    switch PairingCode(url: url) {
                    case let .code(link): if client.pairing == nil { client.pair(link) } else { offered = link }
                    case let .problem(words): problem = words
                    }
                }
                .alert("Pair with \(offered?.mac ?? "another Mac")?", isPresented: Binding(
                    get: { offered != nil }, set: { if !$0 { offered = nil } })) {
                    Button("Pair", role: .destructive) { if let offered { client.pair(offered) }; offered = nil }
                    Button("Cancel", role: .cancel) { offered = nil }
                } message: {
                    Text(Self.replaceMessage(current: client.pairing, offered: offered))
                }
                .alert("Can’t pair with this code", isPresented: Binding(
                    get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(problem ?? "")
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Inactive is a glance away (Notification Centre, a system question): the
            // connection stays. It's let go only in the background.
            switch phase {
            case .active: client.setActive(true); delegate.notifications.setActive(true)
            case .background: client.setActive(false); delegate.notifications.setActive(false)
            default: break
            }
        }
    }
}

extension NoonPhoneApp {
    static func replaceMessage(current: SavedPairing?, offered: PhoneLinkPairing?) -> String {
        guard let offered else { return "" }
        let now = current.map { "This phone is paired with \($0.link.mac) now; that pairing will be forgotten. " } ?? ""
        return now + "Only continue if you just chose Pair iPhone in Noon’s Settings on that Mac. "
            + "Anything you type in its tasks goes to \(offered.mac)."
    }
}

struct RootView: View {
    @Environment(NoonClient.self) private var client
    @Environment(PhoneNavigation.self) private var navigation
    @Environment(PhoneNotifications.self) private var notifications

    var body: some View {
        @Bindable var navigation = navigation
        Group {
            if client.pairing == nil {
                PairView()
            } else {
                NavigationStack(path: $navigation.path) { TasksView() }
            }
        }
        .onChange(of: client.tasks) { notifications.tasksChanged() }
        .onChange(of: client.pushAnswered) { notifications.tasksChanged() }
        .onChange(of: client.pushUnanswered) { notifications.tasksChanged() }
        .onChange(of: client.pairing?.link.endpoint) { navigation.path = [] }
    }
}
