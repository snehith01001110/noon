import NoonPhoneKit
import SwiftUI

/// Every task Noon has open on the Mac, the ones waiting for you first.
struct TasksView: View {
    @Environment(NoonClient.self) private var client
    @State private var confirmingUnpair = false
    @State private var showingLicenses = false
    @State private var showingPrivacy = false
    @State private var showingNotifications = false
    @Environment(PhoneNotifications.self) private var notifications

    var body: some View {
        List {
            if !client.isReviewDemo, !notifications.offered, client.hasHeardFromMac { Section { NotificationsOffer() } }
            Section {
                ForEach(needsPairing ? [] : client.tasks) { task in
                    NavigationLink(value: task.id) { TaskRow(task: task) }
                }
            } header: {
                StatusLine()
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .overlay {
            if client.tasks.isEmpty || needsPairing {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: "terminal")
                } description: {
                    Text(emptyDetail)
                } actions: {
                    if let goBack { Button(goBack) { client.goBack() } }
                    else if needsPairing { Button("Pair Again") { client.unpair() }.buttonStyle(.borderedProminent) }
                }
            }
        }
        .navigationTitle(client.macName ?? "Noon")
        .navigationDestination(for: String.self) { task in TerminalScreen(taskID: task).id(task) }
        .navigationDestination(isPresented: $showingNotifications) { NotificationsView() }
        .navigationDestination(isPresented: $showingPrivacy) { PrivacyView() }
        .navigationDestination(isPresented: $showingLicenses) { LicensesView() }
        .refreshable { if !client.isReviewDemo { client.reconnect() } }
        .toolbar {
            if !client.isReviewDemo {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Reconnect", systemImage: "arrow.clockwise") { client.reconnect() }
                        Button("Notifications", systemImage: "bell") { showingNotifications = true }
                        Button("Privacy Mode", systemImage: "lock.shield") { showingPrivacy = true }
                        CopyConnectionDetails()
                        Button("Licenses", systemImage: "doc.text") { showingLicenses = true }
                        Link(destination: NoonWebsite.privacy) { Label("Privacy Policy", systemImage: "hand.raised") }
                        Link(destination: NoonWebsite.support) { Label("Support", systemImage: "questionmark.circle") }
                        if let goBack {
                            Button(goBack, systemImage: "arrow.uturn.backward") { client.goBack() }
                        } else {
                            Button("Unpair This Mac", systemImage: "xmark.circle", role: .destructive) { confirmingUnpair = true }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .confirmationDialog("Unpair \(client.macName ?? "this Mac")?", isPresented: $confirmingUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { client.unpair() }
        } message: {
            Text("To pair again, show a new code in Noon’s Settings on the Mac. Remove this phone there too.")
        }
    }

    /// Giving up on the code being tried: back to the other Mac, or to this same one as it
    /// was paired before (an old code of its own can't tell the two apart otherwise).
    private var goBack: String? {
        guard client.previous != nil else { return nil }
        return client.otherMac.map { "Go Back to \($0.mac)" } ?? "Stop Trying This Code"
    }

    private var needsPairing: Bool { if case .needsPairing = client.status { true } else { false } }

    private var emptyTitle: String {
        switch client.status {
        case .connected: return "No tasks"
        case .needsPairing: return "Not paired any more"
        default: break
        }
        return client.hasHeardFromMac ? "Not connected" : "Connecting to \(client.macName ?? "your Mac")"
    }

    private var emptyDetail: String {
        switch client.status {
        case .connected: "Tasks you start in Noon on the Mac show here."
        case let .offline(reason) where !reason.isEmpty: reason
        case let .needsPairing(reason): reason
        default: "Noon needs to be open on the Mac, and the Mac awake."
        }
    }
}

/// PH24: what happened to the connection, on the clipboard, for a report. It goes nowhere
/// by itself.
struct CopyConnectionDetails: View {
    @Environment(NoonClient.self) private var client
    @State private var copied = false
    var body: some View {
        Button(copied ? "Copied" : "Copy Connection Details", systemImage: copied ? "checkmark" : "doc.on.doc") {
            let app = Bundle.main.infoDictionary ?? [:]
            UIPasteboard.general.string = client.connectionDetails(about: [
                "App: \(app["CFBundleShortVersionString"] as? String ?? "?") (\(app["CFBundleVersion"] as? String ?? "?"))",
                "\(UIDevice.current.model), \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            ])
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            copied = true
        }
        .task(id: copied) { try? await Task.sleep(for: .seconds(2)); copied = false }
    }
}

/// Whether the phone is talking to the Mac right now.
struct StatusLine: View {
    @Environment(NoonClient.self) private var client
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).lineLimit(2)
        }
        .font(.footnote)
        .textCase(nil)
    }
    private var color: Color {
        switch client.status {
        case .connected: Theme.working
        case .connecting: Theme.accent
        default: .secondary
        }
    }
    private var text: String {
        if client.isReviewDemo { return "Sample tasks" }
        return switch client.status {
        case .connected: "Live"
        case .connecting: "Connecting…"
        case let .offline(reason): reason.isEmpty ? "Not connected" : reason
        case let .needsPairing(reason): reason
        case .unpaired: "Not paired"
        }
    }
}

struct TaskRow: View {
    let task: PhoneTask
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(task.title).font(.body.weight(.medium)).lineLimit(2)
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(task.status).foregroundStyle(task.waiting ? Theme.waiting : .secondary)
                Text("·").foregroundStyle(.tertiary)
                Text(detail).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.footnote)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
    private var color: Color { task.waiting ? Theme.waiting : task.working ? Theme.working : task.running ? Theme.accent : .secondary }
    private var detail: String {
        [task.project, task.computer == "This Mac" ? nil : task.computer, task.agent].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
