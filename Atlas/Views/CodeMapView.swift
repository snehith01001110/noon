import SwiftUI

struct CodeMapView: View {
    @EnvironmentObject private var store: AtlasStore
    @State private var selectedArea = "payments"

    var body: some View {
        ZStack {
            Canvas { context, size in
                for x in stride(from: CGFloat(12), to: size.width, by: 24) {
                    for y in stride(from: CGFloat(12), to: size.height, by: 24) {
                        context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.3, height: 1.3)),
                                     with: .color(.white.opacity(0.08)))
                    }
                }
            }.accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 7) {
                            Eyebrow(text: "A view of the whole")
                            Text("Living codebase").font(.system(size: 28, weight: .semibold)).tracking(-0.7)
                            Text("Logical areas, with agent activity in context.")
                                .font(.system(size: 12)).foregroundStyle(AtlasTheme.muted)
                        }
                        Spacer(minLength: 12)
                        StatusBadge(text: "Demo map", color: AtlasTheme.blue)
                    }.padding(.bottom, 2)

                    HStack(spacing: 9) {
                        Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(AtlasTheme.amber)
                        Text("Claude needs your input in Payments").font(.system(size: 11, weight: .medium))
                        Spacer(minLength: 2)
                        Button("View") { selectedArea = "payments"; store.selectAgent("claude-demo") }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(AtlasTheme.amber)
                    }
                    .padding(13).background(AtlasTheme.amber.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AtlasTheme.amber.opacity(0.2)))

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 16) {
                        ForEach(AtlasStore.areas) { area in
                            Button {
                                selectedArea = area.id
                                store.selectedAgentID = area.agentID ?? ""
                            } label: {
                                areaCard(area)
                            }.buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 18) {
                        StatusBadge(text: "Working", color: AtlasTheme.accent)
                        StatusBadge(text: "Needs input", color: AtlasTheme.amber)
                        StatusBadge(text: "Review", color: AtlasTheme.blue)
                    }
                    Text("Select an area to inspect its agent. Area membership and activity shown here are sample data.")
                        .font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
                }.padding(28)
            }
        }
        .onChange(of: store.selectedAgentID, initial: true) { _, agentID in
            if let area = AtlasStore.areas.first(where: { $0.agentID == agentID }) {
                selectedArea = area.id
            }
        }
    }

    private func areaCard(_ area: CodeArea) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(systemName: area.icon).foregroundStyle(area.color).font(.system(size: 16))
                Spacer()
                Text("\(area.fileCount) files").font(.system(size: 9, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(area.name).font(.system(size: 16, weight: .semibold))
                Text(area.subtitle).font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
            }
            Rectangle().fill(AtlasTheme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(area.files, id: \.self) { file in
                    HStack(spacing: 7) {
                        Image(systemName: "doc.text").font(.system(size: 9)).foregroundStyle(AtlasTheme.muted.opacity(0.7))
                        Text(file).font(.system(size: 10, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    }.foregroundStyle(AtlasTheme.text.opacity(0.75))
                }
            }
            if let agent = AtlasStore.demoSessions.first(where: { $0.id == area.agentID }) {
                HStack(spacing: 7) {
                    Circle().fill(agent.state.color).frame(width: 5, height: 5)
                    Text(agent.provider).fontWeight(.medium)
                    Spacer(minLength: 0)
                    Text(agent.state.rawValue)
                }.font(.system(size: 9)).foregroundStyle(agent.state.color)
                    .padding(.top, 4)
            } else {
                Text("No agent in this area").font(.system(size: 9)).foregroundStyle(AtlasTheme.muted).padding(.top, 4)
            }
        }
        .padding(17).frame(maxWidth: .infinity, alignment: .leading)
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(selectedArea == area.id ? area.color.opacity(0.55) : AtlasTheme.line,
                          lineWidth: selectedArea == area.id ? 1.5 : 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(area.name), \(area.fileCount) files")
    }
}

struct AgentInspector: View {
    let agent: AgentSession
    @State private var tab = "Activity"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Eyebrow(text: "Agent detail")
                    Spacer()
                    Text("DEMO").font(.system(size: 9, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                }
                HStack(spacing: 11) {
                    Text(agent.monogram).font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(agent.state.color).frame(width: 43, height: 43)
                        .background(agent.state.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(agent.provider).font(.system(size: 14, weight: .semibold))
                        StatusBadge(text: agent.state.rawValue, color: agent.state.color)
                    }
                }
                Text(agent.task).font(.system(size: 20, weight: .medium)).fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 9) {
                    Eyebrow(text: agent.state == .attention ? "Your input is needed" : "Latest activity")
                    Text(agent.detail).font(.system(size: 12)).lineSpacing(4)
                    if agent.state == .attention {
                        Text("Response controls will connect to the agent runtime.")
                            .font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
                    }
                }.padding(14).atlasPanel()

                VStack(alignment: .leading, spacing: 9) {
                    Eyebrow(text: "Workspace")
                    Label(agent.workspace, systemImage: "arrow.triangle.branch")
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(AtlasTheme.text.opacity(0.8))
                    Text("\(agent.files) changed files · ISO workspace preview")
                        .font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
                }

                Picker("Detail", selection: $tab) {
                    Text("Activity").tag("Activity")
                    Text("Terminal").tag("Terminal")
                }.pickerStyle(.segmented).labelsHidden()

                if tab == "Activity" {
                    VStack(alignment: .leading, spacing: 19) {
                        ForEach(Array(agent.activity.enumerated()), id: \.offset) { index, activity in
                            HStack(alignment: .top, spacing: 11) {
                                Circle().fill(index == 2 ? agent.state.color : AtlasTheme.muted.opacity(0.5))
                                    .frame(width: 5, height: 5).padding(.top, 4)
                                Text(activity).font(.system(size: 11)).foregroundStyle(AtlasTheme.text.opacity(0.8))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Sample transcript · read only").font(.system(size: 9)).foregroundStyle(AtlasTheme.muted)
                        Text(agent.terminal).font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(AtlasTheme.success.opacity(0.9)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(13).background(AtlasTheme.background, in: RoundedRectangle(cornerRadius: 8))
                }
            }.padding(22)
        }.background(AtlasTheme.sidebar)
    }
}
