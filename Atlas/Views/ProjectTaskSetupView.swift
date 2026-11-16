import AtlasCore
import SwiftUI

/// PL3: a project's "Setup for new tasks" in its details: the ignored files each new
/// workspace gets ("Bring along", a checklist the runtime fills with suggestions)
/// and a command run in it before the agent ("Then run"). Nothing runs until the
/// user saves; a command found in the repository is only a suggestion.
struct ProjectTaskSetupSection: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    @State private var rows: [TaskSetupChecklist.Row] = []
    @State private var commands: [TaskSetupSuggestions.Command] = []
    @State private var command = ""
    @State private var saved: TaskSetup?
    @State private var newPattern = ""
    @State private var loading = false
    @State private var error: String?
    @State private var available = true

    private var edited: TaskSetup {
        TaskSetup(bring: rows.filter(\.ticked).map(\.pattern), command: command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : command)
    }
    private var changed: Bool { edited != (saved ?? TaskSetup()) }

    var body: some View {
        DisclosureGroup("Setup for new tasks") {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                if !available {
                    Text("This computer's Noon can't set up new tasks. Update Noon on it.").foregroundStyle(AtlasTheme.muted)
                } else {
                    Text("Bring along").font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
                    Text("Files Git ignores that each new task's workspace gets from this project's folder, such as .env.")
                        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                    ForEach($rows) { $row in
                        Toggle(isOn: $row.ticked) {
                            VStack(alignment: .leading, spacing: AtlasTheme.Space.hairline) {
                                Text(row.pattern).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                                if let reason = row.reason {
                                    Text(reason).font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted)
                                }
                            }
                        }.toggleStyle(.checkbox)
                    }
                    HStack(spacing: AtlasTheme.Space.s) {
                        TextField("Another pattern, like config/local.json", text: $newPattern)
                            .textFieldStyle(.roundedBorder).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                            .onSubmit(addPattern)
                        Button("Add", action: addPattern).disabled(newPattern.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text("Then run").font(.system(size: AtlasTheme.TextSize.small, weight: .semibold)).padding(.top, AtlasTheme.Space.xs)
                    HStack(spacing: AtlasTheme.Space.s) {
                        TextField("A command, like npm ci", text: $command)
                            .textFieldStyle(.roundedBorder).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                        if !commands.isEmpty {
                            Menu("Suggestions") {
                                ForEach(commands) { suggestion in
                                    Button("\(suggestion.command) — \(suggestion.reason)") { command = suggestion.command }
                                }
                            }.fixedSize()
                        }
                    }
                    Text("It runs in each new task's terminal before the agent starts, with NOON_PROJECT_ROOT, NOON_WORKSPACE and NOON_TASK_ID set. If it fails, the task asks whether to run it again or start the agent anyway.")
                        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                    if let error { Text(error).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.failure) }
                    HStack {
                        Spacer()
                        Button("Revert") { apply(saved) }.disabled(!changed || loading)
                        Button("Save") { save() }.buttonStyle(.atlasProminent).disabled(!changed || loading)
                    }
                }
            }.padding(.top, AtlasTheme.Space.xs)
        }
        .font(.callout)
        .task(id: projectID) { await load() }
    }

    private func addPattern() {
        let pattern = newPattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return }
        if let index = rows.firstIndex(where: { $0.pattern == pattern }) { rows[index].ticked = true }
        else { rows.append(.init(pattern: pattern, ticked: true, reason: nil)) }
        newPattern = ""
    }

    private func apply(_ setup: TaskSetup?) {
        rows = rows.map { row in var row = row; row.ticked = setup?.bring.contains(row.pattern) ?? false; return row }
        command = setup?.command ?? ""
    }

    private func load() async {
        guard let client = store.client(forProject: projectID) else { available = false; return }
        loading = true; defer { loading = false }
        do {
            let state = try await client.taskSetup(projectID: projectID)
            saved = state.setup
            rows = TaskSetupChecklist.rows(saved: state.setup, suggestions: state.suggestions)
            commands = state.suggestions.commands
            command = state.setup?.command ?? ""
            error = nil
        } catch {
            let message = error.localizedDescription
            if message.contains("unknown method") || message.contains("Unknown method") { available = false } else { self.error = message }
        }
    }

    private func save() {
        guard let client = store.client(forProject: projectID) else { return }
        let setup = edited
        loading = true
        Task {
            defer { loading = false }
            do {
                try await client.saveTaskSetup(projectID: projectID, setup)
                saved = setup.isEmpty ? nil : setup
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// PL4: "Let agents trust Noon's workspaces" in a project's details: the answer to
/// the question its first task asked, changeable at any time.
struct ProjectAgentTrustToggle: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    @State private var saving = false

    private var project: AtlasProject? { store.projects.first { $0.id.uuidString.lowercased() == projectID } }

    var body: some View {
        if let project, let trust = project.agentTrust {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Toggle("Let agents trust Noon's workspaces", isOn: Binding(get: { trust == "trusted" }, set: { set($0) }))
                    .toggleStyle(.switch).controlSize(.small).disabled(saving)
                Text(AgentTrustText.explanation + " It covers neither Codex's one-time hook review nor any permission prompt.")
                    .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.top, AtlasTheme.Space.xs)
        }
    }

    private func set(_ trusted: Bool) {
        guard let client = store.client(forProject: projectID) else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await client.setAgentTrust(projectID: projectID, trusted: trusted)
                try? await store.refresh()
            } catch { store.runtimeError = error.localizedDescription }
        }
    }
}
