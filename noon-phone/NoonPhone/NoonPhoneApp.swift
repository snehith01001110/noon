import CryptoKit
import NoonPhoneKit
import SwiftUI

// PH4: Noon for iPhone. Pair once with the QR code in Noon's Settings on the Mac; then
// see every task Noon has open, and open one to watch its terminal and type to its agent.

@main
struct NoonPhoneApp: App {
    @State private var client = NoonClient()
    @State private var offered: PhonePairing?
    @State private var newer = false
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
                    if PhoneLinkPairing(url: url) != nil { newer = true; return }
                    guard let pairing = PhonePairing(url: url) else { return }
                    if client.pairing == nil { client.pair(pairing) } else { offered = pairing }
                }
                .alert("Pair with \(offered?.mac ?? "another Mac")?", isPresented: Binding(
                    get: { offered != nil }, set: { if !$0 { offered = nil } })) {
                    Button("Pair", role: .destructive) { if let offered { client.pair(offered) }; offered = nil }
                    Button("Cancel", role: .cancel) { offered = nil }
                } message: {
                    Text(Self.replaceMessage(current: client.pairing, offered: offered))
                }
                .alert("This code needs a newer Noon for iPhone", isPresented: $newer) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(Self.newerCode)
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            client.setActive(phase == .active)
        }
    }
}

extension NoonPhoneApp {
    /// PH8: the Mac shows version 3 codes (iroh); this app pairs over SSH until PH9.
    static let newerCode = "Noon on your Mac now pairs without Remote Login, and this Noon for iPhone can’t use its codes yet: the version that can is still being built. A phone already paired keeps working."

    static func replaceMessage(current: PhonePairing?, offered: PhonePairing?) -> String {
        guard let offered else { return "" }
        let user = "\(offered.user) on \(offered.mac)"
        let now = current.map { "This phone is paired with \($0.mac) now; that pairing will be forgotten. " } ?? ""
        return now + "Only continue if you just chose Pair iPhone in Noon’s Settings on that Mac. "
            + "Anything you type in its tasks goes to \(user).\n\nIts key: \(fingerprint(offered.hostKey))"
    }

    /// OpenSSH's form, as `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` prints it.
    static func fingerprint(_ hostKey: String) -> String {
        let parts = hostKey.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return hostKey }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:" + digest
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
