import AtlasCore
import AtlasTerminal
import Foundation

/// T1: the window's bottom panel of the user's own terminals (View → Terminal, ⌃`), and
/// the status bar's Terminal button. The terminals belong to each computer's task service
/// (`terminal.*`): the panel lists them, so a terminal on an SSH host comes back after a
/// reconnect, and one the service no longer has goes. A shell that exits cleanly closes
/// its tab, as VS Code's does; one that fails keeps it, with its last output. Closing the
/// last tab hides the panel.
@MainActor
final class TerminalPanelModel: ObservableObject {
    struct Tab: Identifiable, Equatable {
        let id: String
        /// The computer whose task service runs it: "" for this Mac, else the host's id.
        let computer: String
        let root: FilesRoot?
        var title: String
        var folder: String
        let createdAt: Int64
        var ended = false
        var exitCode: Int?
    }

    @Published private(set) var visible: Bool
    @Published private(set) var height: Double
    @Published private(set) var tabs: [Tab] = []
    @Published private(set) var active: String?
    /// The last open or close that failed, in a sentence, until the next one.
    @Published private(set) var error: String?
    @Published private(set) var opening = false
    /// Bumped to put the keyboard in the active terminal.
    @Published private(set) var focusRequest: UInt64 = 0

    /// The panel's own emulators (the tasks' registry would take these for ended tasks).
    let registry = TerminalRegistry()
    /// Each connected computer whose task service has terminals: its key and client.
    var clients: () -> [(computer: String, client: RuntimeClient)] = { [] }
    /// The computer and client a new terminal in `root` would use, or why there is none.
    var place: (FilesRoot) -> Result<(computer: String, client: RuntimeClient), TerminalPlaceError> = { _ in
        .failure(TerminalPlaceError(message: TerminalPanelText.notConnected))
    }
    private let defaults: UserDefaults
    private var polling: Task<Void, Never>?
    /// Terminals closed here, by id, with their computer: a list asked before the close
    /// (the poll's) still names one, and must not bring its tab back. Each is forgotten
    /// once a list of its computer leaves it out, or when its close fails.
    private var closing: [String: String] = [:]

    static let minimumHeight = 120.0
    static let defaultHeight = 260.0
    static let visibleKey = "noon.terminalPanel.visible"  // user-text: internal
    static let heightKey = "noon.terminalPanel.height"  // user-text: internal
    /// How often the terminals are listed: often while some show, rarely otherwise (a
    /// host's terminals reappear after a reconnect).
    static var busyPoll: Duration = .milliseconds(1500)
    static var idlePoll: Duration = .seconds(5)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        visible = defaults.bool(forKey: Self.visibleKey)
        let saved = defaults.double(forKey: Self.heightKey)
        height = saved >= Self.minimumHeight ? saved : Self.defaultHeight
    }

    var activeTab: Tab? { tabs.first { $0.id == active } }
    var runningCount: Int { tabs.filter { !$0.ended }.count }

    func client(for tab: Tab) -> RuntimeClient? { clients().first { $0.computer == tab.computer }?.client }

    func show() {
        if !visible { visible = true; defaults.set(true, forKey: Self.visibleKey) }
        focusRequest &+= 1
    }
    func hide() {
        guard visible else { return }
        visible = false; defaults.set(false, forKey: Self.visibleKey)
    }
    func toggle() { visible ? hide() : show() }
    /// KB3: put away for Zen Mode, and back after it; how it was is what the next launch finds.
    private var aside = false
    func setAside(_ away: Bool) {
        if away, visible { visible = false; aside = true }
        else if !away, aside { aside = false; visible = true }
    }
    /// The panel's height as dragged (kept between launches); never under the minimum.
    func setHeight(_ value: Double) {
        let next = max(Self.minimumHeight, value.rounded())
        guard next != height else { return }
        height = next; defaults.set(next, forKey: Self.heightKey)
    }
    func select(_ id: String) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        active = id; focusRequest &+= 1
    }

    /// Opens a new terminal in `root` and shows it.
    func open(root: FilesRoot) async {
        guard !opening else { return }
        let place: (computer: String, client: RuntimeClient)
        switch self.place(root) {
        case .success(let found): place = found
        case .failure(let reason): error = reason.message; show(); return
        }
        opening = true
        defer { opening = false }
        let id = "term-" + UUID().uuidString.lowercased()
        do {
            let opened = try await place.client.openTerminal(id: id, root: root, columns: 80, rows: 24)
            tabs.append(Tab(id: opened.id, computer: place.computer, root: root, title: opened.title, folder: opened.folder, createdAt: opened.createdAt))
            error = nil
            active = opened.id
            show()
            startPolling()
        } catch {
            self.error = TerminalPanelText.openFailed(error)
            show()
        }
    }

    /// Closes a tab: its shell is hung up (what runs in it gets SIGHUP, then is killed).
    /// The last tab closing hides the panel, as VS Code's does.
    func close(_ id: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: index)
        if active == id { active = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id }
        if tabs.isEmpty { hide() }
        guard let client = client(for: tab) else { return }
        registry.dispose(client: client, sessionID: tab.id)
        closing[tab.id] = tab.computer
        Task { [weak self] in
            do { try await client.closeTerminal(id: tab.id) }
            catch let failure as RuntimeFailure where failure.message.hasPrefix("No such terminal") {}
            catch {
                // It may still run: the next list shows its tab again.
                self?.closing[tab.id] = nil
                self?.error = TerminalPanelText.closeFailed(error)
            }
        }
    }

    /// Lists each connected computer's terminals: new ones (a host's, after a
    /// reconnect) get tabs, gone ones lose theirs, ended ones say so; a shell that
    /// exited with 0 closes its tab. A computer not connected keeps its tabs.
    func refresh() async {
        for (computer, client) in clients() {
            guard let list = try? await client.listTerminals() else { continue }
            apply(list, computer: computer, client: client)
        }
    }

    func apply(_ list: UserTerminalList, computer: String, client: RuntimeClient) {
        let listed = Dictionary(list.terminals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        closing = closing.filter { $0.value != computer || listed[$0.key] != nil }
        var next: [Tab] = []
        var finished: [String] = []
        for var tab in tabs {
            guard tab.computer == computer else { next.append(tab); continue }
            guard let terminal = listed[tab.id] else {
                registry.dispose(client: client, sessionID: tab.id)
                continue
            }
            if terminal.createdAt != tab.createdAt {
                registry.dispose(client: client, sessionID: tab.id)
                continue
            }
            tab.ended = terminal.ended; tab.exitCode = terminal.exitCode
            if terminal.ended && terminal.exitCode == 0 { finished.append(tab.id) }
            next.append(tab)
        }
        let known = Set(next.map(\.id))
        for terminal in list.terminals where !known.contains(terminal.id) && closing[terminal.id] == nil
            && !(terminal.ended && terminal.exitCode == 0) {
            next.append(Tab(id: terminal.id, computer: computer, root: terminal.root, title: terminal.title, folder: terminal.folder, createdAt: terminal.createdAt,
                            ended: terminal.ended, exitCode: terminal.exitCode))
        }
        if next != tabs { tabs = next }
        if active == nil || !tabs.contains(where: { $0.id == active }) { active = tabs.last?.id }
        registry.update(client: client, terminals: Dictionary(
            tabs.filter { $0.computer == computer }.map { ($0.id, $0.ended ? SessionState.exited : .running) },
            uniquingKeysWith: { first, _ in first }))
        for id in finished { close(id) }
    }

    /// Lists the terminals now and then, from the first refresh on.
    func startPolling() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(for: self.tabs.isEmpty ? Self.idlePoll : Self.busyPoll)
            }
        }
    }
    func stopPolling() { polling?.cancel(); polling = nil }
}

/// Why no terminal can open in a place now.
struct TerminalPlaceError: Error, Equatable { let message: String }

/// What the panel and the status bar say.
enum TerminalPanelText {
    static let notConnected = "Noon isn’t connected to this project’s computer yet."
    static let unavailable = "Terminals need a newer Noon on this computer. Update Noon there, then try again."
    static let noFolder = "Open a project to start a terminal in its folder."
    static let empty = "No terminal is open."
    static let newTerminal = "New Terminal"
    static let disconnected = "Reconnecting to this terminal’s computer…"
    static func openFailed(_ error: any Error) -> String {
        "Couldn’t open a terminal: \((error as? RuntimeFailure)?.message ?? error.localizedDescription)"
    }
    static func closeFailed(_ error: any Error) -> String {
        "Couldn’t close the terminal: \((error as? RuntimeFailure)?.message ?? error.localizedDescription)"
    }
    static func exited(_ code: Int?) -> String {
        code.map { "The shell exited with code \($0). Close this tab, or open a new terminal." }
            ?? "The shell was stopped by a signal. Close this tab, or open a new terminal."
    }
    /// The status bar's button: "Terminal", or "Terminal 2" with two running.
    static func statusTitle(_ running: Int) -> String { running > 0 ? "Terminal \(running)" : "Terminal" }
}
