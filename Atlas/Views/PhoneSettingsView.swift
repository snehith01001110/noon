import AppKit
import AtlasCore
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// PH3: Settings → iPhone. Pair a phone with a QR code, see the paired ones, remove one.
struct PhoneSettings: View {
    @ObservedObject var bridge: PhoneBridge
    @State private var showingPair = false

    var body: some View {
        SettingsForm {
            Section {
                if bridge.phones.filter(\.confirmed).isEmpty {
                    Text("No iPhone is paired.").foregroundStyle(.secondary)
                }
                ForEach(bridge.phones.filter(\.confirmed)) { phone in
                    LabeledContent {
                        Button("Remove") { bridge.remove(phone.id) }
                    } label: {
                        Text(phone.name)
                        SettingNote(Self.seen(phone, connected: bridge.connectedPhones.contains(phone.id)))
                    }
                }
                Button("Pair iPhone…") { bridge.beginPairing(); showingPair = true }
            } header: {
                Text("Noon for iPhone")
            } footer: {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    SettingNote("A paired iPhone sees your tasks and their terminals, and can type to their agents, over SSH. Use Tailscale to reach this Mac away from its network.")
                    // Not on the App Store or TestFlight yet (docs/PHONE.md).
                    Link("Noon for iPhone isn’t on the App Store yet: build it from Noon’s source.",
                         destination: URL(string: "https://github.com/snehith01001110/noon/blob/main/docs/PHONE.md")!)
                        .font(.callout)
                }
            }
            if bridge.remoteLogin == false {
                Section {
                    Label("Remote Login is off, so your iPhone can’t reach this Mac. Turn it on in System Settings → General → Sharing.",
                          systemImage: "exclamationmark.triangle")
                    Button("Open Sharing Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!)
                    }
                }
            }
            if let problem = bridge.problem, !showingPair {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
        }
        .onAppear { bridge.checkRemoteLogin() }
        .sheet(isPresented: $showingPair, onDismiss: { bridge.cancelPairing(); bridge.dismissPaired() }) {
            PhonePairSheet(bridge: bridge) { showingPair = false }
        }
    }

    static func seen(_ phone: PairedPhone, connected: Bool) -> String {
        if connected { return "Connected now" }
        guard let seen = phone.lastSeen else { return "Not connected yet" }
        return "Last connected " + seen.formatted(.relative(presentation: .named))
    }
}

/// The QR code the iPhone's camera scans, until that phone connects.
struct PhonePairSheet: View {
    @ObservedObject var bridge: PhoneBridge
    let done: () -> Void

    var body: some View {
        VStack(spacing: AtlasTheme.Space.xl) {
            if let phone = bridge.justPaired {
                Image(systemName: "checkmark.circle.fill").font(.largeTitle).imageScale(.large).foregroundStyle(AtlasTheme.success)
                Text("\(phone.name) is paired").font(.title3.weight(.semibold))
                Text("Your tasks are on it now. You can close this.").foregroundStyle(.secondary)
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            } else if let pairing = bridge.pairing {
                Text("Pair your iPhone").font(.title3.weight(.semibold))
                Text("Scan this code with your iPhone’s camera, or in Noon for iPhone.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let image = Self.qrCode(pairing.url.absoluteString) {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 220, height: 220)
                        .padding(AtlasTheme.Space.l).background(.white, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                }
                HStack(spacing: AtlasTheme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your iPhone…").foregroundStyle(.secondary)
                }
                Text("The code works once, for 10 minutes; your iPhone then makes its own key. Until then anyone who sees it can pair, so don’t share it.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Copy Link") {
                        // This Mac only (no Universal Clipboard), and marked so clipboard
                        // managers don't keep it.
                        let board = NSPasteboard.general
                        board.prepareForNewContents(with: .currentHostOnly)
                        board.setString(pairing.url.absoluteString, forType: .string)
                        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
                            board.setString("", forType: NSPasteboard.PasteboardType(marker))
                        }
                    }
                    Spacer()
                    Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                }
            } else {
                Text("Couldn’t pair").font(.title3.weight(.semibold))
                Text(bridge.problem ?? "The code expired. Try again.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Try Again") { bridge.beginPairing() }
                    Spacer()
                    Button("Close", action: done).keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(AtlasTheme.Space.xxl)
        .frame(width: 340)
    }

    static func qrCode(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
