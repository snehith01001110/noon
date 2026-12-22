import NoonPhoneKit
import SwiftUI

/// PN1: what this phone is told while the app is closed.
struct NotificationsView: View {
    @Environment(NoonClient.self) private var client
    @Environment(PhoneNotifications.self) private var notifications
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var notifications = notifications
        Form {
            Section {
                Toggle("Alerts", isOn: Binding(get: { notifications.alerts }, set: { on in Task { await notifications.setAlerts(on) } }))
            } footer: {
                Text("When an agent finishes, needs you or hits an error. While you’re using Noon on the Mac, they wait until you leave it.")
            }
            Section {
                Toggle("Live card", isOn: $notifications.card)
            } footer: {
                Text("What your agents are doing, on the Lock Screen and in the Dynamic Island while they work.")
            }
            if let trouble {
                Section {
                    Text(trouble).foregroundStyle(Theme.waiting)
                    if blocked {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
            }
            Section {} footer: {
                Text("Your Mac encrypts what notifications say. Noon’s server and Apple pass them on without being able to read them.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var blocked: Bool {
        (notifications.alerts && notifications.permission == .denied) || (notifications.card && !notifications.cardsAllowed)
    }

    private var trouble: String? {
        if notifications.alerts, notifications.permission == .denied { return "Notifications are off for Noon in this iPhone’s Settings." }
        if notifications.card, !notifications.cardsAllowed { return "Live Activities are off for Noon in this iPhone’s Settings." }
        if client.pushUnanswered { return "Noon on \(client.macName ?? "your Mac") is too old to send notifications. Update it there." }
        if notifications.alerts, let problem = notifications.problem { return "Apple didn’t register this iPhone: \(problem)" }
        return nil
    }
}

/// The one-time offer above the tasks.
struct NotificationsOffer: View {
    @Environment(PhoneNotifications.self) private var notifications
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Get told when an agent finishes or needs you", systemImage: "bell.badge").font(.subheadline.weight(.medium))
            Text("Also shows what your agents are doing on the Lock Screen.").font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 20) {
                Button("Turn On") { Task { await notifications.turnOn() } }.fontWeight(.semibold)
                Button("Not Now") { notifications.decline() }.foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}
