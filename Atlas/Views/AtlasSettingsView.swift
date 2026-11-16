import AppKit
import SwiftUI

/// Noon's settings (AC4).
struct AtlasSettingsView: View {
    @ObservedObject var notifications: AgentNotificationService
    /// PL13: Settings → Workspaces.
    var autoFree: AutoFreeModel? = nil
    @AppStorage(AgentNotificationService.enabledKey) private var notificationsEnabled = true
    @AppStorage(AgentNotificationService.completionKey) private var completion = true
    @AppStorage(AgentNotificationService.attentionKey) private var attention = true
    @AppStorage(AgentNotificationService.errorKey) private var errors = true
    @AppStorage(AgentNotificationService.soundKey) private var sound = true
    @AppStorage(AgentNotificationService.titlesKey) private var titles = true
    /// Whether new tasks' agents may ask Noon about the project's other tasks
    /// (Noon's read-only MCP tools). Read when a task starts; a running task
    /// keeps what it started with.
    @AppStorage(AtlasSettingsView.agentToolsKey) private var agentTools = true
    static let agentToolsKey = "noon.agentTools"

    /// The switch as a task starts: on unless turned off.
    static var agentToolsOn: Bool {
        UserDefaults.standard.object(forKey: agentToolsKey) as? Bool ?? true
    }

    var body: some View {
        Form {
            Section("Notifications") {
                Toggle("Notify when agents need attention", isOn: $notificationsEnabled)
                Group {
                    Toggle("Finished responses and processes", isOn: $completion)
                    Toggle("Input and approval requests", isOn: $attention)
                    Toggle("Agent and process errors", isOn: $errors)
                    Toggle("Play notification sounds", isOn: $sound)
                    Toggle("Show task titles in notifications", isOn: $titles)
                }
                .disabled(!notificationsEnabled)
                Text(notifications.permissionText)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = notifications.deliveryError {
                    Text(error).font(.caption).foregroundStyle(AtlasTheme.failure)
                }
                HStack {
                    Button("Allow Notifications…") { Task { await notifications.authorize() } }
                        .disabled(!notificationsEnabled)
                    Button("System Notification Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            if let autoFree { AutoFreeSettingsSection(model: autoFree) }
            Section("Agent coordination") {
                Toggle("Agents may ask Noon about other tasks", isOn: $agentTools)
                Text("Claude Code and Codex tasks get three read-only tools that say which other tasks work where, "
                     + "what they share and whether a merge is predicted to conflict. Noon's notes about files "
                     + "other tasks changed are given either way. New tasks use this setting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await notifications.refreshPermission() }
        .onChange(of: notificationsEnabled) { _, enabled in
            notifications.settingsChanged()
            if enabled { Task { await notifications.authorize() } }
        }
        .onChange(of: completion) { notifications.settingsChanged() }
        .onChange(of: attention) { notifications.settingsChanged() }
        .onChange(of: errors) { notifications.settingsChanged() }
        .padding(AtlasTheme.Space.xl)
        .frame(width: 460)
    }
}
