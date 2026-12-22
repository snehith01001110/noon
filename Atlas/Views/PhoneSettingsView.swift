import AppKit
import AtlasCore
import CoreImage
import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI

/// PH3, PH8, PH12: Settings → iPhone. Pair a phone with a QR code, see the paired ones,
/// remove one, choose the relay, see whether the Mac is reachable from anywhere, keep it
/// awake on power. Nothing to turn on in macOS and nothing else to install.
struct PhoneSettings: View {
    @ObservedObject var bridge: PhoneBridge
    /// The pairing state the bridge reads, observed here (a model never forwards another's).
    @ObservedObject private var link: PhoneLinkController
    @State private var showingPair = false
    @State private var showingRelay = false

    init(bridge: PhoneBridge) { self.bridge = bridge; link = bridge.observedLink }

    var body: some View {
        SettingsForm {
            Section {
                if bridge.phones.filter(\.confirmed).isEmpty {
                    // The notice below says why it can't be read (PH17).
                    Text(link.listUnread ? "Paired iPhones can’t be read right now." : "No iPhone is paired.").foregroundStyle(.secondary)
                }
                ForEach(bridge.phones.filter(\.confirmed)) { phone in
                    LabeledContent {
                        Button("Remove") { bridge.remove(phone.id) }
                    } label: {
                        Text(phone.name)
                        SettingNote(Self.seen(phone, connected: bridge.connectedPhones.contains(phone.id), lost: link.isLost(phone)))
                    }
                }
                Button("Pair iPhone…") { bridge.beginPairing(); showingPair = true }
            } header: {
                Text("Noon for iPhone")
            } footer: {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    SettingNote("A paired iPhone sees your tasks and their terminals, and can type to their agents, from any network. It reaches this Mac directly when it can, and through a relay when it can’t. The relay passes encrypted traffic it can’t read.")
                    SettingNote("Notifications are turned on in Noon for iPhone. They go through Noon’s server and Apple, encrypted so that only your iPhone can read them.")
                    // Not on the App Store or TestFlight yet (docs/PHONE.md).
                    Link("Noon for iPhone isn’t on the App Store yet: build it from Noon’s source.",
                         destination: URL(string: "https://github.com/snehith01001110/noon/blob/main/docs/PHONE.md")!)
                        .font(.callout)
                }
            }
            Section {
                LabeledContent {
                    Button("Change…") { showingRelay = true }
                } label: {
                    Text(Self.reachability(bridge.macRelays, states: bridge.relayStates))
                    SettingNote(bridge.changingRelay ? "Changing the relay…"
                        : Self.relayNote(bridge.macRelays, states: bridge.relayStates, custom: bridge.customRelays != nil))
                }
                Toggle(isOn: $bridge.keepAwakeWanted) {
                    Text("Keep this Mac awake while it’s plugged in")
                    SettingNote(Self.keepAwakeNote(waitingForPower: bridge.keepAwakeWaitingForPower))
                }
                OpenAtLoginToggle(login: bridge.openAtLogin)
            } header: {
                Text("Reaching this Mac")
            }
            if let problem = bridge.problem, !showingPair, !showingRelay {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            if let problem = bridge.pushProblem {
                Section { Label(problem, systemImage: "bell.slash").foregroundStyle(.secondary) }
            }
        }
        .sheet(isPresented: $showingPair, onDismiss: { bridge.cancelPairing(); bridge.dismissPaired() }) {
            PhonePairSheet(bridge: bridge) { showingPair = false }
        }
        .sheet(isPresented: $showingRelay) {
            PhoneRelaySheet(bridge: bridge) { showingRelay = false }
        }
    }

    static func seen(_ phone: PairedPhone, connected: Bool, lost: Bool) -> String {
        if phone.needsPairing == true { return "It no longer knows how to find this Mac: pair it again." }
        if connected { return "Connected now" }
        if lost { return "Connect it once on this Mac’s network: it doesn’t have the relay this Mac uses now." }
        guard let seen = phone.lastSeen else { return "Not connected yet" }
        return "Last connected " + seen.formatted(.relative(presentation: .named))
    }

    static func relayName(_ relay: String) -> String { URL(string: relay)?.host ?? relay }

    /// PH12: whether a phone away from this Mac's network can reach it.
    static func reachability(_ relays: PhoneRelays?, states: [String: Bool]) -> String {
        guard let relays else { return "Relays chosen when you pair" }
        guard !states.isEmpty else { return "Reached through a relay" }
        if relays.all.contains(where: { states[PhoneRelays.address($0)] == true }) { return "Reachable from anywhere" }
        return states.values.contains(true) ? "Reachable through the old relay" : "Not reachable from other networks"
    }

    static func relayNote(_ relays: PhoneRelays?, states: [String: Bool], custom: Bool) -> String {
        let whose = custom ? "" : " Noon’s default for now: the nearest of n0’s public relays, meant for testing."
        guard let relays else { return whose.trimmingCharacters(in: .whitespaces) }
        let main = relayName(relays.main), spare = relays.spare.map(relayName)
        // One that isn't known yet isn't said to be out of reach.
        let lost = relays.all.filter { states[PhoneRelays.address($0)] == false }.map(relayName)
        let through = switch (lost.count, spare) {
        case (0, nil): "Through \(main)."
        case let (0, spare?): "Through \(main), or \(spare) if that fails."
        case let (1, spare?): "Through \(lost[0] == main ? spare : main): \(lost[0]) can’t be reached."
        default: "\(lost.formatted(.list(type: .and))) can’t be reached."
            + (states.values.contains(true) ? " Paired iPhones use the old relay until it can." : "")
        }
        return through + whose
    }

    static func keepAwakeNote(waitingForPower: Bool) -> String {
        waitingForPower
            ? "On battery now, so this Mac sleeps as usual until it’s plugged in."
            : "While an iPhone is paired. The display still sleeps; closing the lid or choosing Sleep still sleeps the Mac."
    }
}

/// PH21: the user's choice, kept by macOS (System Settings → General → Login Items).
struct OpenAtLoginToggle: View {
    @ObservedObject var login: OpenAtLogin

    var body: some View {
        Toggle(isOn: Binding(get: { login.on }, set: { login.set($0) })) {
            Text("Open Noon when you log in")
            SettingNote(login.problem ?? (login.needsApproval
                ? "macOS is waiting for you to allow it in System Settings."
                : "Your iPhone reaches this Mac only while Noon is open."))
        }
        .onAppear { login.look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login.look() }
        if login.needsApproval {
            Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}

/// Settings → iPhone → Reaching this Mac → Change…: the user's own relay, with a spare if
/// they have one (PH23), or Noon's default ones.
struct PhoneRelaySheet: View {
    @ObservedObject var bridge: PhoneBridge
    @ObservedObject private var link: PhoneLinkController
    let done: () -> Void
    @State private var address = ""
    @State private var spare = ""

    init(bridge: PhoneBridge, done: @escaping () -> Void) { self.bridge = bridge; link = bridge.observedLink; self.done = done }

    /// What's entered, when it can be used.
    private var relays: PhoneRelays? {
        guard let main = PhoneLinkBook.relayAddress(address) else { return nil }
        guard !spare.isEmpty else { return PhoneRelays(main: main) }
        guard let other = PhoneLinkBook.relayAddress(spare), PhoneRelays.address(other) != PhoneRelays.address(main) else { return nil }
        return PhoneRelays(main: main, spare: other)
    }

    private var mistake: String? {
        if [address, spare].contains(where: { !$0.isEmpty && PhoneLinkBook.relayAddress($0) == nil }) {
            return "A relay’s address is https:// and its name, then ?token=… if your relay asks for one."
        }
        return !address.isEmpty && relays == nil ? "The spare must be another relay." : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("Relay").font(.title3.weight(.semibold))
            Text("Your iPhone reaches this Mac through the relay when it can’t connect directly. Run your own with iroh-relay, or use Noon’s default.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("https://relay.example.com", text: $address)
                .textFieldStyle(.roundedBorder)
                .onSubmit(useRelays)
            TextField("Spare relay (optional)", text: $spare)
                .textFieldStyle(.roundedBorder)
                .onSubmit(useRelays)
            if let mistake { Text(mistake).font(.caption).foregroundStyle(.secondary) }
            if bridge.phones.contains(where: \.confirmed) {
                Text("Each paired iPhone switches the next time it connects, once this Mac has reached the new relay. Keep the old one running until they all have.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Use Noon’s Default") { bridge.setRelays(custom: nil); done() }
                    .disabled(bridge.customRelays == nil)
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Use This Relay", action: useRelays)
                    .keyboardShortcut(.defaultAction)
                    .disabled(relays == nil)
            }
        }
        .padding(AtlasTheme.Space.xxl)
        .frame(width: 440)
        .onAppear { address = bridge.customRelays?.main ?? ""; spare = bridge.customRelays?.spare ?? "" }
    }

    private func useRelays() {
        guard let relays else { return }
        bridge.setRelays(custom: relays)
        done()
    }
}

/// The QR code the iPhone's camera scans, until that phone connects.
struct PhonePairSheet: View {
    @ObservedObject var bridge: PhoneBridge
    @ObservedObject private var link: PhoneLinkController
    let done: () -> Void

    init(bridge: PhoneBridge, done: @escaping () -> Void) { self.bridge = bridge; link = bridge.observedLink; self.done = done }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.xl) {
            if let phone = bridge.justPaired {
                Image(systemName: "checkmark.circle.fill").font(.largeTitle).imageScale(.large).foregroundStyle(AtlasTheme.success)
                Text("\(phone.name) is paired").font(.title3.weight(.semibold))
                Text("Your tasks are on it now.").foregroundStyle(.secondary)
                // PH21: offered here, where it matters; off until chosen.
                OpenAtLoginToggle(login: bridge.openAtLogin).frame(maxWidth: .infinity, alignment: .leading)
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            } else if bridge.preparing {
                Text("Pair your iPhone").font(.title3.weight(.semibold))
                HStack(spacing: AtlasTheme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Getting ready…").foregroundStyle(.secondary)
                }
                .frame(height: 220)
                HStack {
                    Spacer()
                    Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                }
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
                Text("The code works once, for 10 minutes, and carries no key: your iPhone makes its own. Until it’s used, anyone who sees the code can pair, so don’t share it.")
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
