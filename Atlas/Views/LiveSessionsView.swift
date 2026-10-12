import SwiftUI
import AtlasCore

struct LiveSessionsView: View {
    @EnvironmentObject private var store: AtlasStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.projectSessions) { session in
                Button { store.selectedLiveSessionID = session.id } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(session.title).font(.headline)
                            Text("\(session.provider) · \(session.statusLabel)\(session.exitCode.map { " · exit \($0)" } ?? "")")
                                .font(.caption).foregroundStyle(AtlasTheme.muted)
                        }
                        Spacer()
                        if session.attention { Image(systemName: "exclamationmark.circle").foregroundStyle(AtlasTheme.amber) }
                        Image(systemName: "terminal")
                    }.padding(16).atlasPanel()
                }.buttonStyle(.plain)
            }
        }
    }
}

struct LaunchSessionView: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    let draft: TaskDraft
    @State private var provider = "Shell"
    @State private var program = "/bin/zsh"
    @State private var arguments = "[]"
    @State private var advanced = false
    @State private var observeClaude = true
    @State private var observeCodex = true
    @State private var error: String?
    @State private var launchID = UUID()
    private var usesClaudeObservation: Bool {
        provider == "Claude Code" && observeClaude && !advanced && arguments.trimmingCharacters(in: .whitespacesAndNewlines) == "[]"
            && program == store.providers.first(where: { $0.name == "Claude Code" })?.program
    }
    private var codexSupported: Bool {
        store.providers.first(where: { $0.name == "Codex" })?.capabilities.contains("codex_hooks_v1") == true
    }
    private var usesCodexObservation: Bool {
        provider == "Codex" && codexSupported && observeCodex && !advanced && arguments.trimmingCharacters(in: .whitespacesAndNewlines) == "[]"
            && program == store.providers.first(where: { $0.name == "Codex" })?.program
    }
    private var codexTerminalSupported: Bool {
        store.providers.first(where: { $0.name == "Codex" })?.capabilities.contains("codex_terminal_v1") == true
    }
    private var usesCodexTerminal: Bool {
        provider == "Codex" && codexTerminalSupported && observeCodex && !usesCodexObservation && !advanced
            && arguments.trimmingCharacters(in: .whitespacesAndNewlines) == "[]"
            && program == store.providers.first(where: { $0.name == "Codex" })?.program
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Run task").font(.title2)
            Text(draft.title).font(.headline)
            Text(store.projects.first { $0.id == draft.projectID }?.name ?? "Unavailable project")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
            if let scope = draft.requestedScope {
                Text(scope.summary).font(.caption).foregroundStyle(AtlasTheme.muted)
                Text("Target areas are context; file access is unrestricted.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Installed agent", selection: $provider) {
                ForEach(store.providers) { descriptor in
                    Text(descriptor.name + (descriptor.program == nil ? " (not found)" : "")).tag(descriptor.name)
                }
                Text("Custom executable").tag("Custom")
            }
            if provider == "Claude Code" && !advanced {
                Toggle("Send task instructions and observe Claude status", isOn: $observeClaude)
            }
            if provider == "Codex" && !advanced && (codexSupported || codexTerminalSupported) {
                Toggle(codexSupported ? "Send task instructions and observe Codex status" : "Send task instructions to Codex", isOn: $observeCodex)
            }
            DisclosureGroup("Advanced launch options", isExpanded: $advanced) {
                TextField("Absolute executable path", text: $program)
                TextField("Arguments as a JSON array", text: $arguments)
                    .font(.system(.body, design: .monospaced))
            }
            if usesCodexTerminal {
                Text("Atlas sends this task to Codex in a new isolated workspace. Reply to questions and approvals in the terminal. Structured activity is unavailable for this version; Atlas reports process status. Your existing login and permission settings are used.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !usesCodexObservation {
                Text(usesClaudeObservation ? "Atlas sends this task to Claude in a new isolated workspace and observes questions, approvals, and finished responses. Your existing login and permission settings are used." : "Atlas opens this command in a new isolated workspace. Enter your instructions in its terminal. Advanced launches report process status only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if usesCodexObservation {
                Text("Atlas sends this task to Codex. Review and trust the Atlas hooks in /hooks, then send a message to begin observation. Tools, approvals and finished turns are observed; file read/edit badges are unavailable. Your login and permission settings are used.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if (usesClaudeObservation || usesCodexObservation || usesCodexTerminal), let scope = draft.requestedScope,
               let prompt = try? scope.effectivePrompt(instructions: draft.title) {
                DisclosureGroup("Instructions sent to agent") { ScrollView { Text(prompt).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100) }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Remove draft", role: .destructive) { store.removeDraft(draft.id); dismiss() }
                    .disabled(!store.runtimeReady || store.busy)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create workspace & launch") {
                    do {
                        let args = try JSONDecoder().decode([String].self, from: Data(arguments.utf8))
                        guard program.hasPrefix("/") else { throw RuntimeFailure("Choose an absolute executable path.") }
                        store.launch(draft: draft, provider: provider, program: program, args: args, launchID: launchID, observeClaude: usesClaudeObservation, observeCodex: usesCodexObservation, submitCodexPrompt: usesCodexTerminal)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!store.runtimeReady || store.busy || program.isEmpty)
            }
        }.padding(28).frame(width: 540)
            .onAppear {
                if let selected = store.providers.first(where: { $0.name == draft.provider }) { provider = selected.name; program = selected.program ?? "" }
            }
            .onChange(of: provider) { _, value in if let selected = store.providers.first(where: { $0.name == value }) { program = selected.program ?? "" } }
    }
}
