import NoonPhoneKit
import SwiftUI

// PH4: Noon for iPhone. Pair once with the QR code in Noon's Settings on the Mac; then
// see every task Noon has open, and open one to watch its terminal and type to its agent.

@main
struct NoonPhoneApp: App {
    @State private var client = NoonClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(client)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                // The system camera opens the Mac's QR code here.
                .onOpenURL { url in
                    if let pairing = PhonePairing(url: url) { client.pair(pairing) }
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            client.setActive(phase == .active)
        }
    }
}

struct RootView: View {
    @Environment(NoonClient.self) private var client

    var body: some View {
        if client.pairing == nil {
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
