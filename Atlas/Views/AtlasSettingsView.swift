import AppKit
import AtlasCore
import SwiftUI

/// Noon's settings (AC4).
struct AtlasSettingsView: View {
    @ObservedObject var notifications: AgentNotificationService
    /// PL13: Settings → Workspaces.
    var autoFree: AutoFreeModel? = nil
    /// PL21: Settings → Terminal (the store applies the font; not observed here).
    var store: AtlasStore? = nil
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
    /// AL1: whether a tile an agent stands on shows its connections.
    @AppStorage(MapAgentLines.settingKey) private var agentFileLines = true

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
            Section("Map") {
                Toggle("Show connections of agents' files", isOn: $agentFileLines)
                Text("On the whole map, the tile an agent's token stands on shows its imports and importers, "
                     + "as when you point at it, a little quieter. Pointing at another file brings its own forward.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let store { TerminalFontSection(store: store) }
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

/// PL21: the font, size and line height for terminals, Changes, files and the editor.
/// The fixed-width families installed; the system's font when the chosen one is gone.
struct TerminalFontSection: View {
    let store: AtlasStore
    @State private var family = ""
    @State private var size = AtlasStore.defaultFontSize
    @State private var lineHeight = 1.0
    @State private var families: [String] = []

    private var choice: CodeFont { CodeFont(family: family.isEmpty ? nil : family, size: CGFloat(size), lineHeight: CGFloat(lineHeight)) }

    var body: some View {
        Section("Terminal") {
            Picker("Font", selection: $family) {
                Text("System").tag("")
                ForEach(families, id: \.self) { Text($0).tag($0) }
                if !family.isEmpty && !families.contains(family) { Text("\(family) (not installed)").tag(family) }
            }
            Stepper("Size: \(Int(size)) pt", value: $size, in: 10...24, step: 1)
            LabeledContent("Line height") {
                HStack {
                    Slider(value: $lineHeight, in: 1...1.6, step: 0.1).frame(width: 160)
                    Text(lineHeight.formatted(.number.precision(.fractionLength(1)))).monospacedDigit()
                }
            }
            Text("func greet(name: String) {\n    print(\"Hello, \\(name)\")\n}")
                .font(Font(choice.font()))
                .lineSpacing(choice.font().pointSize * CGFloat(lineHeight - 1))
                .padding(AtlasTheme.Space.m).frame(maxWidth: .infinity, alignment: .leading)
                .background(AtlasTheme.background, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            if choice.isMissing {
                Text("“\(family)” isn’t installed on this Mac, so the system’s font is used.").font(.caption).foregroundStyle(.secondary)
            }
            Text("For terminals, Changes, files and the editor. The colours stay Noon’s; ⌘+ and ⌘− change the size too.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            family = store.codeFontFamily ?? ""; size = store.terminalFontSize; lineHeight = store.codeLineHeight
            families = CodeFont.installedFamilies()
        }
        .onChange(of: family) { _, value in store.codeFontFamily = value.isEmpty ? nil : value }
        .onChange(of: size) { _, value in if store.terminalFontSize != value { store.terminalFontSize = value } }
        .onChange(of: lineHeight) { _, value in store.codeLineHeight = (value * 10).rounded() / 10 }
    }
}
