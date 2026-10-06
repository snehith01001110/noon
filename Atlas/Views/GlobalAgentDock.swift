import AtlasCore
import SwiftUI

struct GlobalAgentDockItem: Identifiable, Hashable {
    enum Destination: Hashable {
        case session(String)
        case draft(String)
    }

    let destination: Destination
    let title: String
    let project: String
    let provider: String
    let status: String
    let symbol: String
    let isAttention: Bool
    let isActive: Bool
    let isFailure: Bool
    let outsideFocusedProject: Bool
    var changedFileCount: Int?
    var changesStale = false

    var detailStatus: String {
        status + (changedFileCount.map { " · \($0) \($0 == 1 ? "file" : "files")" } ?? "") + (changesStale ? " · changes stale" : "")
    }

    var id: String {
        switch destination {
        case .session(let value): "session:\(value)"
        case .draft(let value): "draft:\(value)"
        }
    }

    var sessionID: String? {
        if case .session(let value) = destination { value } else { nil }
    }

    var draftID: String? {
        if case .draft(let value) = destination { value } else { nil }
    }

    init(session: SessionRecord, project: String, outsideFocusedProject: Bool, changedFileCount: Int? = nil, changesStale: Bool = false) {
        destination = .session(session.id)
        title = session.title
        self.project = project
        self.outsideFocusedProject = outsideFocusedProject
        self.changedFileCount = changedFileCount; self.changesStale = changesStale
        provider = session.provider
        status = session.statusLabel
        isAttention = session.attention
        isActive = session.state.isActive
        isFailure = session.state == .failed || session.state == .interrupted || session.error != nil
            || (session.state == .running && session.agentState == "error")

        if session.attention {
            symbol = "exclamationmark.circle.fill"
        } else {
            switch session.state {
            case .preparing: symbol = "hourglass"
            case .running: symbol = session.agentState == "working" ? "arrow.triangle.2.circlepath" : "terminal"
            case .stopping: symbol = "stop.circle"
            case .stopped, .exited: symbol = "clock"
            case .failed, .interrupted: symbol = "exclamationmark.triangle.fill"
            }
        }
    }

    init(draft: TaskDraft, project: String) {
        destination = .draft(draft.id.uuidString.lowercased())
        title = draft.title
        self.project = project
        provider = draft.provider
        status = "Saved draft"
        symbol = "square.and.pencil"
        isAttention = false
        isActive = false
        isFailure = false
        outsideFocusedProject = false
    }

    #if DEBUG
    fileprivate init(fixtureID: String, title: String, project: String, provider: String, status: String,
                     symbol: String, attention: Bool = false, active: Bool = true, failure: Bool = false,
                     outsideFocusedProject: Bool = false) {
        destination = .session(fixtureID)
        self.title = title
        self.project = project
        self.provider = provider
        self.status = status
        self.symbol = symbol
        isAttention = attention
        isActive = active
        isFailure = failure
        self.outsideFocusedProject = outsideFocusedProject
    }
    #endif
}

struct GlobalAgentDock: View {
    @Binding var showingAllTasks: Bool
    let items: [GlobalAgentDockItem]
    let searchableItems: [GlobalAgentDockItem]
    let selectedSessionID: String?
    let onSelectSession: (String) -> Void
    let onSelectDraft: (String) -> Void

    private var sessions: [GlobalAgentDockItem] { items.filter { $0.sessionID != nil } }
    private var drafts: [GlobalAgentDockItem] { searchableItems.filter { $0.draftID != nil } }
    private var selectedItem: GlobalAgentDockItem? {
        guard let selectedSessionID else { return nil }
        return searchableItems.first { $0.sessionID == selectedSessionID }
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("Agents").font(.system(size: 12, weight: .semibold))
                    Text("\(sessions.count)").font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                }.accessibilityElement(children: .combine)
                Button { showingAllTasks = true } label: {
                    Label("All tasks", systemImage: "list.bullet")
                        .font(.system(size: 12, weight: .medium))
                }.buttonStyle(.plain).help("Sessions, history and saved drafts (⌘⇧A)")
                    .popover(isPresented: $showingAllTasks, arrowEdge: .top) {
                        AgentTaskSearch(items: searchableItems, onSelectSession: onSelectSession, onSelectDraft: onSelectDraft)
                    }
            }.frame(width: 112, alignment: .leading)

            GeometryReader { geometry in
                let capacity = max(1, min(4, Int((geometry.size.width - 70) / 240)))
                let visible = visibleItems(limit: capacity)
                let visibleDockIDs = Set(visible.compactMap(\.sessionID)).intersection(Set(sessions.compactMap(\.sessionID)))
                let hiddenDockCount = max(0, sessions.count - visibleDockIDs.count)
                HStack(spacing: 8) {
                    if sessions.isEmpty {
                        if let selectedItem {
                            AgentDockRow(item: selectedItem, selected: true) {
                                if let sessionID = selectedItem.sessionID { onSelectSession(sessionID) }
                            }
                            .frame(maxWidth: 232)
                            Spacer(minLength: 0)
                        } else {
                            emptyDockMessage
                        }
                    } else {
                        ForEach(visible) { item in
                            AgentDockRow(item: item, selected: item.sessionID == selectedSessionID) {
                                if let sessionID = item.sessionID { onSelectSession(sessionID) }
                            }
                            .frame(maxWidth: 232)
                        }
                    }
                    if hiddenDockCount > 0 {
                        Button { showingAllTasks = true } label: {
                            VStack(spacing: 3) {
                                Image(systemName: "ellipsis.circle").font(.system(size: 15))
                                Text("+\(hiddenDockCount) more")
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                            }
                            .foregroundStyle(AtlasTheme.blue)
                            .frame(width: 60, height: 60)
                            .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open all tasks; \(hiddenDockCount) more sessions")
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .frame(height: 60)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(AtlasTheme.background)
        .overlay(alignment: .top) { Rectangle().fill(AtlasTheme.line).frame(height: 1) }
    }

    private var emptyDockMessage: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal").foregroundStyle(AtlasTheme.muted)
            Text("No running agents").font(.system(size: 12)).foregroundStyle(AtlasTheme.muted)
            if !drafts.isEmpty {
                Button("\(drafts.count) saved \(drafts.count == 1 ? "draft" : "drafts")") { showingAllTasks = true }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(AtlasTheme.blue)
            }
        }
        .padding(.leading, 10)
        .accessibilityElement(children: .combine)
    }

    private func visibleItems(limit: Int) -> [GlobalAgentDockItem] {
        guard let selectedItem else { return Array(sessions.prefix(limit)) }
        let remaining = sessions.filter { $0.id != selectedItem.id }
        return [selectedItem] + remaining.prefix(max(0, limit - 1))
    }
}

private struct AgentDockRow: View {
    let item: GlobalAgentDockItem
    let selected: Bool
    let action: () -> Void

    private var statusColor: Color {
        if item.isAttention { AtlasTheme.amber }
        else if item.isFailure { .red }
        else if item.isActive { AtlasTheme.blue }
        else { AtlasTheme.muted }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if selected && item.outsideFocusedProject {
                        Text("Other project")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(AtlasTheme.blue)
                            .fixedSize()
                    }
                }
                Text("\(item.project) · \(item.provider)")
                    .font(.system(size: 11))
                    .foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Label(item.detailStatus, systemImage: item.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .frame(height: 60)
            .background(selected ? AtlasTheme.blue.opacity(0.13) : AtlasTheme.panel,
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? AtlasTheme.blue.opacity(0.8) : AtlasTheme.line,
                                  lineWidth: selected ? 1 : 0.7)
            }
        }
        .buttonStyle(.plain)
        .help("\(item.title) · \(item.project) · \(item.provider) · \(item.detailStatus)")
        .accessibilityLabel("\(item.title), \(item.project), \(item.provider), \(item.detailStatus)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AgentTaskSearch: View {
    @Environment(\.dismiss) private var dismiss
    let items: [GlobalAgentDockItem]
    let onSelectSession: (String) -> Void
    let onSelectDraft: (String) -> Void

    @State private var query = ""
    @State private var category = "All"
    @State private var selectedID: String?
    @FocusState private var searchFocused: Bool

    private var matches: [GlobalAgentDockItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scoped = items.filter { item in
            switch category {
            case "Active": item.isActive || item.isAttention
            case "Drafts": item.draftID != nil
            case "History": item.sessionID != nil && !item.isActive && !item.isAttention
            default: true
            }
        }
        guard !needle.isEmpty else { return scoped }
        return scoped.filter {
            [$0.title, $0.project, $0.provider, $0.status, $0.outsideFocusedProject ? "elsewhere off view" : ""]
                .contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("All tasks").font(.system(size: 15, weight: .semibold)); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            Picker("Task category", selection: $category) {
                ForEach(["All", "Active", "Drafts", "History"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            TextField("Search task, project, provider, or status", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit { openFirstMatch() }
                .onKeyPress(.downArrow) { moveSelection(1); return .handled }
                .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
                .accessibilityLabel("Search tasks and history")
            if matches.isEmpty {
                EmptyState(icon: "magnifyingglass", title: "No matching tasks", detail: "Try a task name, project, provider, or status.")
                    .frame(height: 145)
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(matches) { item in
                            Button {
                                select(item)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.symbol)
                                        .foregroundStyle(item.isAttention || item.isFailure ? AtlasTheme.amber : item.isActive ? AtlasTheme.blue : AtlasTheme.muted)
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                        Text("\(item.project) · \(item.provider) · \(item.status)")
                                            .font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(AtlasTheme.muted)
                                }
                                .padding(.horizontal, 9).padding(.vertical, 8)
                                .background(selectedID == item.id ? AtlasTheme.blue.opacity(0.16) : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                            .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
                            .accessibilityLabel("Open \(item.title), \(item.project), \(item.provider), \(item.status)")
                        }
                    }
                }
                .onChange(of: selectedID) { _, value in if let value { proxy.scrollTo(value) } }
                }
            }
            Text("\(matches.count) \(matches.count == 1 ? "task or session" : "tasks and sessions") · ⌘⇧A opens this list")
                .font(.system(size: 11)).foregroundStyle(AtlasTheme.muted)
        }
        .padding(14)
        .frame(width: 500, height: 445)
        .background(AtlasTheme.background)
        .task { searchFocused = true; selectedID = matches.first?.id }
        .onChange(of: query) { _, _ in selectedID = matches.first?.id }
        .onChange(of: category) { _, _ in selectedID = matches.first?.id }
        .onChange(of: matches.map(\.id)) { _, ids in if !ids.contains(selectedID ?? "") { selectedID = ids.first } }
    }

    private func openFirstMatch() {
        guard let first = matches.first(where: { $0.id == selectedID }) ?? matches.first else { return }
        select(first)
    }

    private func moveSelection(_ offset: Int) {
        guard !matches.isEmpty else { return }
        let index = matches.firstIndex { $0.id == selectedID } ?? 0
        selectedID = matches[min(max(0, index + offset), matches.count - 1)].id
    }
    private func select(_ item: GlobalAgentDockItem) {
        if let sessionID = item.sessionID { onSelectSession(sessionID) }
        else if let draftID = item.draftID { onSelectDraft(draftID) }
        dismiss()
    }
}

#if DEBUG
enum AgentDockPreviews {
    static let tasks: [GlobalAgentDockItem] = [
        .init(fixtureID: "demo-1", title: "Refresh account recovery flow", project: "atlas-web", provider: "Claude Code", status: "Working", symbol: "arrow.triangle.2.circlepath"),
        .init(fixtureID: "demo-2", title: "Refresh account recovery flow", project: "identity-api", provider: "Codex", status: "Needs approval", symbol: "checkmark.shield.fill", attention: true),
        .init(fixtureID: "demo-3", title: "Investigate slow query", project: "billing", provider: "Shell", status: "Terminal open", symbol: "terminal"),
        .init(fixtureID: "demo-4", title: "Update event schema", project: "event-gateway", provider: "Gemini CLI", status: "Preparing workspace", symbol: "hourglass"),
        .init(fixtureID: "demo-5", title: "Repair test setup", project: "atlas-web", provider: "OpenCode", status: "Working · provider warning", symbol: "exclamationmark.triangle.fill", attention: true, failure: true),
        .init(fixtureID: "demo-6", title: "Document release steps", project: "desktop-shell", provider: "Shell", status: "Stopping", symbol: "stop.circle"),
        .init(fixtureID: "demo-7", title: "Long task title showing truncation at narrow widths and large systems", project: "customer-identity-service", provider: "Other terminal agent", status: "Terminal open", symbol: "terminal", outsideFocusedProject: true),
        .init(fixtureID: "demo-8", title: "Map new endpoints", project: "mobile", provider: "Claude Code", status: "Needs input", symbol: "bubble.left.and.bubble.right.fill", attention: true)
    ]

    static let drafts = [GlobalAgentDockItem(fixtureID: "draft-demo", title: "Draft: audit retention policy", project: "identity-api", provider: "Claude Code", status: "Saved draft", symbol: "square.and.pencil", active: false)]
    static let history = [
        GlobalAgentDockItem(fixtureID: "failed-demo", title: "Failed: verify build scripts", project: "atlas-web", provider: "Codex", status: "Launch failed", symbol: "exclamationmark.triangle.fill", active: false, failure: true),
        GlobalAgentDockItem(fixtureID: "stopped-demo", title: "Stopped: review localization", project: "mobile", provider: "Shell", status: "Stopped", symbol: "clock", active: false)
    ]

    static func sessions(count: Int) -> [GlobalAgentDockItem] { Array(tasks.prefix(max(0, min(tasks.count, count)))) }
    static var searchable: [GlobalAgentDockItem] { tasks + history + drafts }
}

#Preview("No sessions · demo fixture") {
    GlobalAgentDock(showingAllTasks: .constant(false), items: [], searchableItems: AgentDockPreviews.searchable, selectedSessionID: nil, onSelectSession: { _ in }, onSelectDraft: { _ in })
        .frame(width: 900)
        .background(AtlasTheme.background)
}

#Preview("One session · demo fixture") {
    GlobalAgentDock(showingAllTasks: .constant(false), items: AgentDockPreviews.sessions(count: 1), searchableItems: AgentDockPreviews.searchable, selectedSessionID: "demo-1", onSelectSession: { _ in }, onSelectDraft: { _ in })
        .frame(width: 900)
        .background(AtlasTheme.background)
}

#Preview("Eight sessions · demo fixture") {
    GlobalAgentDock(showingAllTasks: .constant(false), items: AgentDockPreviews.sessions(count: 8), searchableItems: AgentDockPreviews.searchable, selectedSessionID: "demo-7", onSelectSession: { _ in }, onSelectDraft: { _ in })
        .frame(width: 900)
        .background(AtlasTheme.background)
}
#endif
