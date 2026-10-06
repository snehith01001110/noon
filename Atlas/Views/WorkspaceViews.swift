import SwiftUI

struct AgentsView: View {
    @EnvironmentObject private var store: AtlasStore
    @State private var launchDraft: TaskDraft?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Eyebrow(text: "Sessions & drafts")
                Text("A place for every task").font(.system(size: 28, weight: .semibold))
                Text(store.selectedProject.isDemo ? "Explore sample sessions or save a task draft." : "Launch an installed agent in a retained ISO workspace.")
                    .font(.system(size: 13)).foregroundStyle(AtlasTheme.muted)
                ForEach(store.projectDrafts) { draft in
                    HStack(spacing: 14) {
                        Image(systemName: "square.and.pencil").foregroundStyle(AtlasTheme.accent)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(draft.title).font(.system(size: 14, weight: .medium))
                            Text(draft.provider).font(.system(size: 11)).foregroundStyle(AtlasTheme.muted)
                        }
                        Spacer()
                        Button("Run…") { launchDraft = draft }.disabled(!store.runtimeReady || store.busy)
                        StatusBadge(text: "Draft", color: AtlasTheme.muted)
                    }.padding(20).atlasPanel()
                        .contextMenu {
                            Button("Delete draft") { store.removeDraft(draft.id) }
                        }
                }
                LiveSessionsView()
                ForEach(store.sessions) { agent in
                    Button {
                        store.selectAgent(agent.id)
                        store.section = .map
                    } label: {
                        HStack(spacing: 16) {
                            Text(agent.monogram).font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(agent.state.color).frame(width: 46, height: 46)
                                .background(agent.state.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 7) {
                                Text(agent.task).font(.system(size: 15, weight: .medium))
                                Text("\(agent.provider) · \(agent.workspace)")
                                    .font(.system(size: 11)).foregroundStyle(AtlasTheme.muted)
                            }
                            Spacer()
                            StatusBadge(text: agent.state.rawValue, color: agent.state.color)
                            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
                        }.padding(20).atlasPanel()
                    }.buttonStyle(.plain)
                }
                if store.sessions.isEmpty && store.projectDrafts.isEmpty && store.projectSessions.isEmpty {
                    EmptyState(icon: "terminal", title: "Start with a task", detail: "Use New task to save your first draft.")
                        .frame(height: 260)
                }
            }.padding(32)
        }.sheet(item: $launchDraft) { LaunchSessionView(draft: $0).environmentObject(store) }
    }
}

struct ChangesView: View {
    @EnvironmentObject private var store: AtlasStore

    var body: some View {
        if store.selectedProject.isDemo && store.selectedLiveSession == nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Eyebrow(text: "Review before you merge")
                    HStack {
                        Text("Changes").font(.system(size: 28, weight: .semibold))
                        Spacer()
                        StatusBadge(text: "Demo review", color: AtlasTheme.blue)
                    }
                    VStack(alignment: .leading, spacing: 15) {
                        Text("Cover expired session tokens").font(.system(size: 19, weight: .medium))
                        Text("Gemini CLI · test/expired-tokens").font(.system(size: 12)).foregroundStyle(AtlasTheme.muted)
                        HStack(spacing: 18) {
                            StatusBadge(text: "2 files", color: AtlasTheme.blue)
                            StatusBadge(text: "8 tests passed", color: AtlasTheme.success)
                            Text("Sample result").font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
                        }
                    }.padding(22).frame(maxWidth: .infinity, alignment: .leading).atlasPanel()
                    VStack(alignment: .leading, spacing: 0) {
                        Text("tests/test_session.py").font(.system(size: 12, design: .monospaced)).padding(18)
                        Rectangle().fill(AtlasTheme.line).frame(height: 1)
                        Text("  def test_session_token():\n      assert session.is_valid()\n\n+ def test_expired_session_token():\n+     session = make_session(expired=True)\n+     assert not session.is_valid()")
                            .font(.system(size: 12, design: .monospaced)).lineSpacing(8)
                            .foregroundStyle(AtlasTheme.success).textSelection(.enabled)
                            .padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    }.atlasPanel()
                    Text("This is a sample review. Real projects show workspace diffs in Changes; test results and merging remain planned.")
                        .font(.system(size: 12)).foregroundStyle(AtlasTheme.muted)
                }.padding(32)
            }
        } else {
            LiveChangesView()
        }
    }
}

struct BuildPlanView: View {
    @EnvironmentObject private var store: AtlasStore
    private let phases = [
        ("01", "Application foundation", "Native app, SQLite persistence, versioned Swift–Rust bridge, and lifecycle tests.", true),
        ("02", "Harden ISO", "Restricted, tested creation path with locked retained workspaces. Setup, GC, and deletion remain disabled.", false),
        ("03", "Run a real task", "Installed commands run in ISO workspaces with supervised PTYs and real terminals.", true),
        ("04", "Connect providers", "Claude prompt submission and observed attention are connected. Additional structured adapters and resumption remain planned.", false),
        ("05", "Build the living map", "Live folder/package inventory and change overlays are connected. Editable logical areas and dependency analysis remain planned.", false),
        ("06", "Respond and review", "Observed Claude attention and real workspace diffs are connected. Test results, integration checks, and manual merging remain planned.", false),
        ("07", "Validate the full workflow", "Concurrent projects, interrupted sessions, noisy terminals, window reopening, and recovery.", false)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Eyebrow(text: "From foundation to daily use")
                Text("The build plan").font(.system(size: 28, weight: .semibold))
                Text("Atlas coordinates the agents you choose, using your existing installations and logins.")
                    .font(.system(size: 13)).foregroundStyle(AtlasTheme.muted)
                ForEach(phases, id: \.0) { number, title, detail, done in
                    HStack(alignment: .top, spacing: 18) {
                        Text(number).font(.system(size: 12, design: .monospaced)).foregroundStyle(done ? AtlasTheme.success : AtlasTheme.muted)
                            .padding(.top, 3)
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(title).font(.system(size: 15, weight: .medium))
                                Spacer()
                                if done { StatusBadge(text: "Implemented", color: AtlasTheme.success) }
                            }
                            Text(detail).font(.system(size: 12)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(20).atlasPanel()
                }
                Button("Open project documentation") { store.openDocumentation() }
                    .buttonStyle(.bordered)
            }.padding(32)
        }
    }
}
