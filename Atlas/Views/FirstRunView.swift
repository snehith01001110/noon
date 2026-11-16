import AtlasCore
import SwiftUI

// Moved from WorkspaceCanvasView.swift for the size ratchet (UI4).
/// The first screen, before any project is added (UI10): what Atlas needs, and
/// how to start.
struct FirstRunView: View {
    @EnvironmentObject private var store: AtlasStore
    private var toolsReady: Bool { store.runtimeReady && store.git?.available != false && store.agentChoices.contains(where: \.available) }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xl) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                Text("Welcome to Noon").font(.system(size: AtlasTheme.TextSize.largeTitle, weight: .semibold))
                Text("Noon runs the coding agents you install on your projects, each task in its own workspace, and keeps a live map of every project’s systems.")
                    .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            step(1, "Check your tools", done: toolsReady) { tools }
            step(2, "Add a project", done: false) {
                Text("Choose a folder of code; Noon sets up version control if it has none. Your working files aren’t touched until you merge a task’s changes.")
                    .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                Button("Add Project…") { store.addProject() }.buttonStyle(.atlasProminent).disabled(!store.runtimeReady)
            }
            step(3, "Start a task", done: false) {
                Text("Click New Task (⌘N), write your instructions and press Return. Answer the agent’s questions in its terminal, review its changes, and merge when you’re happy.")
                    .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(AtlasTheme.Space.xxl).frame(maxWidth: 540, alignment: .leading)
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.line))
        .frame(maxWidth: .infinity)
    }

    // Shown only while connected (see `showingWelcome`).
    @ViewBuilder private var tools: some View {
        do {
            toolRow("Git", ready: store.git?.available != false,
                    detail: store.git?.version ?? AgentLaunch.gitProblem(store.git) ?? "Not checked by this version of Noon")
            ForEach(store.agentChoices) { choice in
                toolRow(choice.name, ready: choice.available, detail: choice.available ? "Ready" : (choice.problem ?? ""))
            }
            Text("You need Git and at least one agent. Install and sign in to agents with their makers’ instructions.")
                .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AtlasTheme.Space.m) {
                if let host = store.displayedConnection.endpoint.hostID, store.git?.available == false {
                    Text("Install Git on \(store.hostAliases[host] ?? host).").font(.caption).foregroundStyle(AtlasTheme.muted)
                } else if AgentLaunch.needsCommandLineTools(store.git) {
                    Button("Install Command Line Tools") { store.installCommandLineTools() }
                }
                Button(store.rescanning ? "Rescanning…" : "Rescan") { store.rescanTools() }.disabled(store.rescanning)
            }.controlSize(.small)
        }
    }

    private func toolRow(_ name: String, ready: Bool, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ready ? AtlasTheme.success : AtlasTheme.amber)
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text(name).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(ready ? AtlasTheme.muted : AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    private func step<Content: View>(_ number: Int, _ title: String, done: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: AtlasTheme.Space.l) {
            ZStack {
                Circle().fill(done ? AtlasTheme.success.opacity(0.2) : AtlasTheme.raised).frame(width: 26, height: 26)
                if done { Image(systemName: "checkmark").font(.system(size: AtlasTheme.TextSize.small, weight: .bold)).foregroundStyle(AtlasTheme.success) }
                else { Text("\(number)").font(.system(size: AtlasTheme.TextSize.body, weight: .semibold)) }
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                Text(title).font(.headline)
                content()
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Step \(number): \(title)\(done ? ", done" : "")")
    }
}
