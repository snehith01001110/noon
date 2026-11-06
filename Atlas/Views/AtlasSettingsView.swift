import SwiftUI

/// Noon's settings (AC4).
struct AtlasSettingsView: View {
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
            Toggle("Agents may ask Noon about other tasks", isOn: $agentTools)
            Text("Claude Code and Codex tasks get three read-only tools that say which other tasks work where, "
                 + "what they share and whether a merge is predicted to conflict. Noon's notes about files "
                 + "other tasks changed are given either way. New tasks use this setting.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460)
    }
}
