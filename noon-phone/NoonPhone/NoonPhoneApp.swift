import NoonPhoneKit
import SwiftUI

// PH4, PH9: Noon for iPhone. Pair once with the QR code in Noon's Settings on the Mac;
// then see every task Noon has open, and open one to watch its terminal and type to its
// agent, from any network (NoonLink: directly, or through the Mac's relay).

@main
struct NoonPhoneApp: App {
    @State private var client = NoonClient()
    @State private var offered: PhoneLinkPairing?
    @State private var problem: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(client)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                // The system camera opens the Mac's QR code here. A link can come from
                // anywhere, so one that would replace this phone's pairing asks first.
                .onOpenURL { url in
                    switch PairingCode(url: url) {
                    case let .code(link): if client.isPaired { offered = link } else { client.pair(link) }
                    case let .problem(words): problem = words
                    }
                }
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
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Inactive is a glance away (Notification Centre, a system question): the
            // connection stays. It's let go only in the background.
            switch phase {
            case .active: client.setActive(true)
            case .background: client.setActive(false)
            default: break
            }
        }
    }
}

extension NoonPhoneApp {
    static func replaceMessage(current: SavedPairing?, offered: PhoneLinkPairing?) -> String {
        guard let offered else { return "" }
        let other = current.flatMap { $0.link.endpoint == offered.endpoint ? nil : $0.mac }
        let now = other.map { "This phone is paired with \($0) now, and stays so until \(offered.mac) accepts the code. " } ?? ""
        return now + "Only continue if you just chose Pair iPhone in Noon’s Settings on that Mac. "
            + "Anything you type in its tasks goes to \(offered.mac)."
    }
}

struct RootView: View {
    @Environment(NoonClient.self) private var client

    var body: some View {
        if client.status == .unpaired {
            PairView()
        } else {
            NavigationStack { TasksView() }
        }
    }
}

/// Noon's colours (docs/BRAND.md): the terminal's background and text, and its gold.
enum Theme {
    static let background = Color(red: 0x0f / 255, green: 0x0e / 255, blue: 0x0c / 255)
    static let foreground = Color(red: 0xd4 / 255, green: 0xbe / 255, blue: 0x98 / 255)
    static let accent = Color(red: 0xd8 / 255, green: 0xa6 / 255, blue: 0x57 / 255)
    static let waiting = Color(red: 0xea / 255, green: 0x69 / 255, blue: 0x62 / 255)
    static let working = Color(red: 0xa9 / 255, green: 0xb6 / 255, blue: 0x65 / 255)
}
