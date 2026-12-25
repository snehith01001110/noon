import NoonPhoneKit
import SwiftUI

enum NoonWebsite {
    static let privacy = URL(string: "https://thenoonlight.com/privacy/")!
    static let support = URL(string: "https://thenoonlight.com/support/")!
}

// PH4, PH9: Noon for iPhone. Pair once with the QR code in Noon's Settings on the Mac;
// then see every task Noon has open, and open one to watch its terminal and type to its
// agent, from any network (NoonLink: directly, or through the Mac's relay).

@main
struct NoonPhoneApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var demo: NoonClient?
    @State private var offered: PhoneLinkPairing?
    @State private var problem: String?
    @Environment(\.scenePhase) private var scenePhase

    private var client: NoonClient { delegate.client }

    var body: some Scene {
        WindowGroup {
            Group {
                if delegate.lock.locked {
                    LockedView()
                } else {
                    unlocked
                }
            }
            .environment(delegate.lock)
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
            // The system camera opens the Mac's QR code here. A link can come from
            // anywhere, so it asks first.
            .onOpenURL { url in
                if let task = PhoneTaskLink.task(url) {
                    if client.pairing != nil { delegate.navigation.open(task) }
                    return
                }
                switch PairingCode(url: url) {
                case let .code(link): leaveDemo(); offered = link
                case let .problem(words): problem = words
                }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Inactive is a glance away (Notification Centre, a system question): the
            // connection stays. It's let go only in the background.
            switch phase {
            case .active:
                Task { @MainActor in
                    guard UIApplication.shared.applicationState == .active else { return }
                    await delegate.lock.becameActive()
                }
            case .background:
                if delegate.lock.settings.requireUnlock { client.lockTerminal() }
                delegate.lock.enteredBackground()
                guard demo == nil else { return }
                // What was just typed gets a moment to arrive (PH18), then the Mac hears
                // what it hasn't about notifications.
                let app = UIApplication.shared
                var time = UIBackgroundTaskIdentifier.invalid
                func over() { if time != .invalid { app.endBackgroundTask(time); time = .invalid } }
                time = app.beginBackgroundTask(withName: "Noon typing") { over() }
                Task {
                    if await client.leaveScreen() { delegate.notifications.setActive(false) }
                    over()
                }
            default: break
            }
        }
        .onChange(of: client.status == .unpaired) { _, unpaired in
            if !unpaired { leaveDemo() }
        }
        .onChange(of: scenePhase == .active && !delegate.lock.locked && demo == nil, initial: true) { _, ready in
            if ready { client.setActive(true); delegate.notifications.setActive(true) }
        }
    }

    // Keep the navigation path and incoming links, but mount no terminal,
    // scanner, confirmation or pairing prompt until authentication succeeds.
    private var unlocked: some View {
        RootView(demo: demo, openDemo: {
            if client.status == .unpaired { demo = NoonClient.makeReviewDemo() }
        }, leaveDemo: leaveDemo)
            .environment(client)
            .environment(delegate.navigation)
            .environment(delegate.notifications)
            .alert("Pair with \(offered?.mac ?? "another Mac")?", isPresented: Binding(
                get: { offered != nil }, set: { if !$0 { offered = nil } })) {
                Button("Pair", role: .destructive) { if let offered { client.pair(offered) }; offered = nil }
                Button("Cancel", role: .cancel) { offered = nil }
            } message: {
                Text(Self.replaceMessage(current: client.previous ?? client.pairing, offered: offered))
            }
            .alert("Can’t pair with this code", isPresented: Binding(
                get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
            .alert("Noon", isPresented: Binding(get: { client.notice != nil }, set: { if !$0 { client.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(client.notice ?? "")
            }
    }
    private func leaveDemo() {
        demo?.leaveReviewDemo()
        demo = nil
    }
}

extension NoonPhoneApp {
    static func replaceMessage(current: SavedPairing?, offered: PhoneLinkPairing?) -> String {
        guard let offered else { return "" }
        let other = current.flatMap { $0.link.endpoint == offered.endpoint ? nil : $0.mac }
        let now = other.map { "This phone is paired with \($0) now, and stays so until \(offered.mac) accepts the code; \($0)’s notifications stop while it tries. " } ?? ""
        return now + "Only continue if you just chose Pair iPhone in Noon’s Settings on that Mac. "
            + "Anything you type in its tasks goes to \(offered.mac)."
    }
}

struct RootView: View {
    @Environment(NoonClient.self) private var client
    @Environment(PhoneNavigation.self) private var navigation
    @Environment(PhoneNotifications.self) private var notifications
    let demo: NoonClient?
    let openDemo: () -> Void
    let leaveDemo: () -> Void

    var body: some View {
        @Bindable var navigation = navigation
        Group {
            if client.status == .unpaired, let demo {
                NavigationStack { TasksView() }
                    .environment(demo)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        HStack {
                            Label("Demo", systemImage: "sparkles")
                                .foregroundStyle(Theme.accent)
                            Spacer()
                            Button("Leave Demo", action: leaveDemo)
                        }
                        .font(.callout)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Theme.background)
                    }
            } else if client.status == .unpaired {
                PairView(openDemo: openDemo)
            } else {
                NavigationStack(path: $navigation.path) { TasksView() }
            }
        }
        .onChange(of: client.tasks) { notifications.tasksChanged() }
        .onChange(of: client.pushAnswered) { notifications.tasksChanged() }
        .onChange(of: client.pushUnanswered) { notifications.tasksChanged() }
        // Another Mac's tasks. A pairing read late (PH17) keeps what a notification opened.
        .onChange(of: client.pairing?.link.endpoint) { old, _ in if old != nil { navigation.path = [] } }
    }
}
