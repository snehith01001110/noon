import AppKit
import AtlasCore
import SwiftUI

/// Noon → Settings… (⌘,): General, Appearance, Notifications, Workspaces and iPhone, each a
/// grouped form with one short line under a setting only where its effect isn't
/// obvious from its name.
struct AtlasSettingsView: View {
    enum Tab: String, CaseIterable { case general, appearance, notifications, workspaces, iphone }

    @ObservedObject var notifications: AgentNotificationService
    /// PL13: Settings → Workspaces.
    var autoFree: AutoFreeModel? = nil
    /// PL21: the store applies the code font (not observed here).
    var store: AtlasStore? = nil
    /// Sparkle's automatic checks; nil where Noon doesn't update itself (renders).
    var updater: AppUpdater? = nil
    @State var tab: Tab = .general

    /// Whether new tasks' agents may ask Noon about the project's other tasks
    /// (Noon's read-only MCP tools). Read when a task starts; a running task
    /// keeps what it started with.
    static let agentToolsKey = "noon.agentTools"

    /// Honor the earlier “Prioritize Codex chat titles” opt-out on upgrade.
    static let skipCodexToolsKey = "noon.preferCodexTitles"

    /// The switch as a task starts: on unless turned off.
    static var agentToolsOn: Bool {
        UserDefaults.standard.object(forKey: agentToolsKey) as? Bool ?? true
    }

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings(updater: updater)
                .tabItem { Label("General", systemImage: "gearshape") }.tag(Tab.general)
            AppearanceSettings(store: store)
                .tabItem { Label("Appearance", systemImage: "textformat") }.tag(Tab.appearance)
            NotificationSettings(notifications: notifications)
                .tabItem { Label("Notifications", systemImage: "bell.badge") }.tag(Tab.notifications)
            WorkspaceSettings(autoFree: autoFree, store: store)
                .tabItem { Label("Workspaces", systemImage: "square.stack.3d.up") }.tag(Tab.workspaces)
            if let store {
                PhoneSettings(bridge: store.phoneBridge)
                    .tabItem { Label("iPhone", systemImage: "iphone") }.tag(Tab.iphone)
            }
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One tab's grouped form, sized to its content.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A setting's one-line explanation, under it.
struct SettingNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    let updater: AppUpdater?
    @AppStorage(AtlasSettingsView.agentToolsKey) private var agentTools = true
    @AppStorage(AtlasSettingsView.skipCodexToolsKey) private var skipCodexTools = false
    /// AL1: whether a tile an agent stands on shows its connections.
    @AppStorage(MapAgentLines.settingKey) private var agentFileLines = true

    var body: some View {
        SettingsForm {
            Section("Agents") {
                Toggle(isOn: $agentTools) {
                    Text("Let agents see other tasks")
                    SettingNote("Agents can ask Noon which tasks touch the same files. Applies to new tasks.")
                }
                if agentTools {
                    Toggle(isOn: $skipCodexTools) {
                        Text("Skip cross-task tools for Codex")
                        SettingNote("Codex can generate chat titles with these tools on. If your version keeps the prompt as the title, try this for new Codex chats.")
                    }
                }
            }
            Section("Map") {
                Toggle(isOn: $agentFileLines) {
                    Text("Show connections of agents’ files")
                    SettingNote("Draws the imports of the file each agent is working in.")
                }
            }
            if let updater { UpdateSettings(updater: updater) }
        }
    }
}

private struct UpdateSettings: View {
    @ObservedObject var updater: AppUpdater
    var body: some View {
        Section("Updates") {
            Toggle("Check for updates automatically", isOn: Binding(get: { updater.automaticallyChecks },
                                                                    set: { updater.automaticallyChecks = $0 }))
                .disabled(updater.decision != .start)
            LabeledContent("Version \(Self.version)") {
                Button("Check Now") { updater.checkForUpdates() }.disabled(!updater.canCheckForUpdates)
            }
        }
    }
    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
}

private struct AppearanceSettings: View {
    let store: AtlasStore?
    @AppStorage("atlas.fileViewerWraps") private var wraps = false
    @AppStorage(EditorExtras.minimapKey) private var minimap = true
    @AppStorage(EditorExtras.stickyKey) private var sticky = true
    @AppStorage("noon.changes.sideBySide") private var sideBySide = false
    @AppStorage(NotchFullScreen.settingKey) private var aroundCamera = false
    /// The store's (not observed here), for the theme section and the font's preview.
    @State private var themes = ThemeLibrary()

    var body: some View {
        SettingsForm {
            if let store {
                ThemeSection(store: store, themes: themes).onReceive(store.$themes) { themes = $0 }
                CodeFontSection(store: store).id(themes.current)
            }
            Section("Window") {
                Toggle(isOn: $aroundCamera) {
                    Text("Use the area beside the camera in full screen")
                    SettingNote("On displays with a notch. Noon then stays on the current desktop instead of a Space of its own.")
                }
            }
            Section("Files and changes") {
                Toggle("Wrap long lines", isOn: $wraps)
                Toggle(isOn: $minimap) {
                    Text("Show the minimap")
                    SettingNote("The whole file in small beside its text, when the pane is wide enough.")
                }
                Toggle(isOn: $sticky) {
                    Text("Keep the enclosing lines at the top")
                    SettingNote("Sticky scroll: the function and blocks you are in stay in view.")
                }
                Toggle(isOn: $sideBySide) {
                    Text("Show changes side by side")
                    SettingNote("When the pane is wide enough.")
                }
            }
        }
    }
}

private struct NotificationSettings: View {
    @ObservedObject var notifications: AgentNotificationService
    @AppStorage(AgentNotificationService.enabledKey) private var enabled = true
    @AppStorage(AgentNotificationService.completionKey) private var completion = true
    @AppStorage(AgentNotificationService.attentionKey) private var attention = true
    @AppStorage(AgentNotificationService.errorKey) private var errors = true
    @AppStorage(AgentNotificationService.soundKey) private var sound = true
    @AppStorage(AgentNotificationService.titlesKey) private var titles = true
    @AppStorage(AgentAttention.settingKey) private var windowAttention = AgentAttention.subtle

    var body: some View {
        SettingsForm {
            // How hard the window itself calls for your eye (the user's request, November 20).
            Section("In the window") {
                Picker("Agent attention", selection: $windowAttention) {
                    ForEach(AgentAttention.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                SettingNote(windowAttention.note)
            }
            Section {
                Toggle("Notify me about agents", isOn: $enabled)
                permission
            }
            Section("Notify when an agent") {
                Toggle("Needs approval or an answer", isOn: $attention)
                Toggle("Finishes", isOn: $completion)
                Toggle("Hits an error", isOn: $errors)
            }.disabled(!enabled)
            Section {
                Toggle("Play a sound", isOn: $sound)
                Toggle("Show task names", isOn: $titles)
            }.disabled(!enabled)
        }
        .task { await notifications.refreshPermission() }
        .onChange(of: enabled) { _, on in
            notifications.settingsChanged()
            if on { Task { await notifications.authorize() } }
        }
        .onChange(of: completion) { notifications.settingsChanged() }
        .onChange(of: attention) { notifications.settingsChanged() }
        .onChange(of: errors) { notifications.settingsChanged() }
    }

    /// What macOS allows, with the one button that changes it.
    @ViewBuilder private var permission: some View {
        LabeledContent {
            switch notifications.permission {
            case .notAsked:
                Button("Allow…") { Task { await notifications.authorize() } }.disabled(!enabled)
            case .blocked:
                Button("Open System Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            case .allowed:
                EmptyView()
            }
        } label: {
            SettingNote(notifications.permissionText)
        }
        if let error = notifications.deliveryError {
            Text(error).font(.caption).foregroundStyle(AtlasTheme.failure)
        }
    }
}

private struct WorkspaceSettings: View {
    let autoFree: AutoFreeModel?
    let store: AtlasStore?
    @AppStorage("noon.mergeFlow.free") private var freeOnMerge = false

    var body: some View {
        SettingsForm {
            Section {
                Toggle(isOn: $freeOnMerge) {
                    Text("Free the workspace after merging")
                    SettingNote("The default in Commit and Merge.")
                }
            }
            if let autoFree, let store { AutoFreeSettingsSection(model: autoFree).environmentObject(store) }
        }
    }
}

/// PL21: the font, size and line height for terminals, Changes, files and the editor.
/// The fixed-width families installed; the system's font when the chosen one is gone.
struct CodeFontSection: View {
    let store: AtlasStore
    @State private var family = ""
    @State private var size = AtlasStore.defaultFontSize
    @State private var lineHeight = 1.0
    @State private var families: [String] = []

    private var choice: CodeFont { CodeFont(family: family.isEmpty ? nil : family, size: CGFloat(size), lineHeight: CGFloat(lineHeight)) }

    var body: some View {
        Section {
            Picker("Font", selection: $family) {
                Text("System").tag("")
                ForEach(families, id: \.self) { Text($0).tag($0) }
                if !family.isEmpty && !families.contains(family) { Text("\(family) (not installed)").tag(family) }
            }
            LabeledContent("Size") {
                Stepper(value: $size, in: 10...24, step: 1) { Text("\(Int(size)) pt").monospacedDigit() }
            }
            LabeledContent("Line height") {
                HStack {
                    Slider(value: $lineHeight, in: 1...1.6, step: 0.1).frame(width: 140).labelsHidden()
                    Text(lineHeight.formatted(.number.precision(.fractionLength(1)))).monospacedDigit().frame(width: 24, alignment: .trailing)
                }
            }
            Text(verbatim: "func greet(name: String) {\n    print(\"Hello, \\(name)\")\n}")
                .font(Font(choice.font()))
                .lineSpacing(choice.font().pointSize * CGFloat(lineHeight - 1))
                .lineLimit(3)
                .padding(AtlasTheme.Space.m).frame(maxWidth: .infinity, alignment: .leading)
                .background(AtlasTheme.background, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                .accessibilityLabel("Font preview")
        } header: {
            Text("Code font")
        } footer: {
            SettingNote(choice.isMissing ? "“\(family)” isn’t installed, so the system font is used."
                        : "Used in terminals, changes and files. ⌘+ and ⌘− also change the size.")
        }
        .onAppear {
            family = store.codeFontFamily ?? ""; size = store.terminalFontSize; lineHeight = store.codeLineHeight
            families = CodeFont.installedFamilies()
        }
        .onChange(of: family) { _, value in store.codeFontFamily = value.isEmpty ? nil : value }
        .onChange(of: size) { _, value in if store.terminalFontSize != value { store.terminalFontSize = value } }
        // ⌘+, ⌘− and Default Text Size change it while Settings is open (PL21's review).
        .onReceive(store.$terminalFontSize) { value in if size != value { size = value } }
        .onChange(of: lineHeight) { _, value in store.codeLineHeight = (value * 10).rounded() / 10 }
    }
}
