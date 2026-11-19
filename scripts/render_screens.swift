import AppKit
import AtlasCore
import Foundation
import SwiftUI
import UserNotifications
@testable import Atlas

// PL0: the window's screens drawn off screen from made-up data (docs/LAUNCH_SPRINT.md).
// Linked to a private Debug build's objects by scripts/render_screens.sh; the store talks
// to scripts/render_screens_runtime.py, which answers from scripts/fixtures/screens/.
// Nothing is launched, no window is put on screen and nothing is captured from the display:
// each view is drawn into a bitmap with `cacheDisplay`.

@MainActor private final class NoNotifications: AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws {}
    func remove(_ identifiers: [String]) {}
}

private struct RenderFailure: Error, CustomStringConvertible { let description: String }

private struct Options {
    var fixture = URL(fileURLWithPath: "scripts/fixtures/screens")
    var out = URL(fileURLWithPath: "build/PL0/screens")
    var data = URL(fileURLWithPath: NSTemporaryDirectory())
    var check = false
    var only: Set<String> = []
    /// PL18: draw as under Increase Contrast and Reduce Transparency.
    var accessibility = false
    init() throws {
        var arguments = CommandLine.arguments.dropFirst().makeIterator()
        while let argument = arguments.next() {
            switch argument {
            case "--fixture": fixture = URL(fileURLWithPath: arguments.next() ?? "")
            case "--out": out = URL(fileURLWithPath: arguments.next() ?? "")
            case "--data": data = URL(fileURLWithPath: arguments.next() ?? "")
            case "--only": only.formUnion((arguments.next() ?? "").split(separator: ",").map(String.init))
            case "--check": check = true
            case "--accessibility": accessibility = true
            default: throw RenderFailure(description: "unknown argument \(argument)")
            }
        }
    }
}

/// One picture of one screen at one size.
private struct Rendered: Encodable {
    let screen: String
    let width: Int, height: Int
    let file: String
    let milliseconds: Double
    /// The share of pixels that differ from the most common colour: a blank render is ~0.
    let inked: Double
    let colours: Int
}

/// A screen: how to put the store in its state, then the view to draw.
private struct Screen {
    let name: String
    let summary: String
    /// Sheets and popovers: the most room they get (they're drawn at the size they ask
    /// for, as a sheet window is); nil: the window's two sizes.
    var size: CGSize? = nil
    var empty = false
    let prepare: @MainActor (AtlasStore) async throws -> Void
    let view: @MainActor (AtlasStore) -> AnyView
}

/// PL15: Help from the repository's own documents (the program has no app bundle).
@MainActor private func renderHelp(anchor: String?) -> HelpModel {
    let model = HelpModel {
        [("NOON_HELP", "docs/NOON_HELP.md"), ("MAP_GUIDE", "docs/MAP_GUIDE.md"), ("THIRD_PARTY_NOTICES", "THIRD_PARTY_NOTICES.md")].compactMap {
            guard let text = try? String(contentsOfFile: $0.1, encoding: .utf8) else { return nil }
            return HelpDocument(name: $0.0, markdown: text)
        }
    }
    model.show(anchor: anchor)
    return model
}

// The former minimum, the default and (PL18) the minimum window (AtlasApp.minimumWindow),
// in that order: the store keeps the map's camera from one size to the next, so the
// smallest goes last and the two others match their earlier pictures.
private let windowSizes = [CGSize(width: 1120, height: 720), CGSize(width: 1360, height: 850), CGSize(width: 760, height: 600)]

@MainActor private func wait(_ what: String, seconds: Double = 10, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > deadline { throw RenderFailure(description: "timed out waiting for \(what)") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Lets SwiftUI and AppKit settle: the main queue runs while this sleeps.
@MainActor private func settle(_ seconds: Double = 0.4) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
}

@MainActor private func draw(_ view: AnyView, store: AtlasStore, size: CGSize, windowed: Bool, to url: URL) async throws -> (Double, Int, Double, CGSize) {
    let started = Date()
    // A sheet's window draws the system's dark window background under the view.
    let backed = windowed ? view : AnyView(view.background(Color(nsColor: .windowBackgroundColor)))
    let host = NSHostingView(rootView: backed.atlasStore(store).preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark).frame(width: windowed ? size.width : nil, height: windowed ? size.height : nil))
    host.appearance = NSAppearance(named: .darkAqua)
    // The window's own toolbar and title bar come from the SwiftUI scene's toolbar.
    if windowed { host.sceneBridgingOptions = [.toolbars, .title] }
    let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                          styleMask: windowed ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.titled, .fullSizeContentView],
                          backing: .buffered, defer: false)
    if windowed { window.title = "Noon"; window.toolbarStyle = .unifiedCompact }
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    await settle(0.6)
    // A sheet then takes the size its view asks for, as a sheet window does.
    var drawnSize = size
    if !windowed {
        let fitting = host.fittingSize
        drawnSize = CGSize(width: max(1, fitting.width.rounded(.up)), height: max(1, fitting.height.rounded(.up)))
        window.setContentSize(drawnSize)
        host.frame = NSRect(origin: .zero, size: drawnSize)
    }
    host.layoutSubtreeIfNeeded()
    await settle(0.2)
    // The window's frame view draws the title bar and toolbar too.
    let drawn: NSView = windowed ? (host.superview ?? host) : host
    guard let rep = drawn.bitmapImageRepForCachingDisplay(in: drawn.bounds) else { throw RenderFailure(description: "no bitmap") }
    drawn.cacheDisplay(in: drawn.bounds, to: rep)
    window.close()
    guard let png = rep.representation(using: .png, properties: [:]) else { throw RenderFailure(description: "no PNG") }
    try png.write(to: url)
    let milliseconds = Date().timeIntervalSince(started) * 1000
    // How much is drawn: pixels unlike the most common colour, and how many colours (sampled).
    var counts: [UInt32: Int] = [:]
    let step = 4
    var samples = 0
    if let data = rep.bitmapData {
        let bytesPerRow = rep.bytesPerRow, bpp = rep.bitsPerPixel / 8
        for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
            for x in stride(from: 0, to: rep.pixelsWide, by: step) {
                let p = data + y * bytesPerRow + x * bpp
                let key = (UInt32(p[0]) >> 3) << 10 | (UInt32(p[1]) >> 3) << 5 | (UInt32(p[2]) >> 3)
                counts[key, default: 0] += 1; samples += 1
            }
        }
    }
    let common = counts.values.max() ?? 0
    let inked = samples == 0 ? 0 : Double(samples - common) / Double(samples)
    return (milliseconds, counts.count, inked, drawnSize)
}

private let taskWorking = "00000000-0000-4000-8000-000000000001"
private let taskInput = "00000000-0000-4000-8000-000000000002"
private let taskFinished = "00000000-0000-4000-8000-000000000005"
private let taskMerged = "00000000-0000-4000-8000-000000000006"
private let projectAPI = "f0466c34-c3d9-4295-9d38-04c3cf415f9c"

/// The fixture's merge check, as the runtime would send it.
@MainActor private var fixturePath = URL(fileURLWithPath: "scripts/fixtures/screens")
@MainActor private func fixtureCheck() -> IntegrationPreflight {
    let data = try! Data(contentsOf: fixturePath.appendingPathComponent("runtime.json"))
    let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    let check = (object["session.integration.preflight"] as! [String: Any])["default"]!
    return try! JSONDecoder().decode(IntegrationPreflight.self, from: JSONSerialization.data(withJSONObject: check))
}

/// PL9: the finished task's Changes in Diff mode, side by side chosen.
@MainActor private func sideBySide(_ store: AtlasStore) async throws {
    store.workspace.showTasks(); store.workspace.select(.session(taskFinished))
    store.workspace.setDetailTab(.changes, sessionID: taskFinished)
    UserDefaults.standard.set(true, forKey: "noon.changes.sideBySide")
}
@MainActor private func changesPane(_ store: AtlasStore, _ size: CGSize) -> AnyView {
    AnyView(SessionChangesContent(sessionID: taskFinished, review: store.reviews(forSession: taskFinished),
                                  commits: (store.connection(forSession: taskFinished) ?? store.unavailable).commits)
        .frame(width: size.width, height: size.height).background(AtlasTheme.background))
}

/// SK3: the composer's card with the list open over the typed name.
@MainActor private func skillSuggestions() -> some View {
    let model = AgentSkillsModel()
    model.preview(agent: "Claude Code", skills: [
        AgentSkill(name: "release", description: "Tag, build and publish a release", source: .project, argumentHint: "[version]"),
        AgentSkill(name: "review", description: "Review the current branch for bugs", source: .personal),
        AgentSkill(name: "refactor-plan", description: "Plan a refactor before changing code", source: .personal),
        AgentSkill(name: "tools:repro", description: "Reproduce a reported bug in a test", source: .plugin),
        AgentSkill(name: "deploy", description: "Not matched", source: .project),
    ], text: "/re")
    return VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
        Spacer(minLength: 0)
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            SkillSuggestionList(model: model)
            PromptEditor(text: .constant("/re"), canSubmit: true, onSubmit: {}, inset: NSSize(width: 13, height: 10), hooks: model.hooks)
                .frame(height: 38)
        }
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.accent.opacity(0.55)))
    }
    .padding(AtlasTheme.Space.m).frame(width: 380, height: 300).background(AtlasTheme.background)
}

@MainActor private func screens() -> [Screen] {
    func window(_ store: AtlasStore) -> AnyView { AnyView(ContentView().background(PulseClockDriver().frame(width: 0, height: 0))) }
    return [
        Screen(name: "welcome", summary: "The first screen, with no project", empty: true, prepare: { _ in }, view: window),
        // PL14: the first session's guide, one callout per placement.
        Screen(name: "guide-tools", summary: "The guide: install an agent", empty: true, prepare: { store in
            store.guide.preview(.tools, facts: .init())
        }, view: window),
        Screen(name: "guide-map", summary: "The guide: the map is building", prepare: { store in
            store.workspace.select(.none); store.workspace.showTasks()
            store.guide.preview(.readMap, facts: .init(hasAgent: true, projects: 1))
        }, view: window),
        Screen(name: "guide-two", summary: "The guide: start two tasks", prepare: { store in
            store.workspace.select(.none); store.workspace.showTasks()
            store.guide.preview(.startTwo, facts: .init(hasAgent: true, projects: 1, mapReady: true, tasks: 1))
        }, view: window),
        Screen(name: "guide-token", summary: "The guide: the first agent on the map", prepare: { store in
            store.workspace.select(.none); store.workspace.showTasks()
            store.guide.preview(.firstToken, facts: .init(hasAgent: true, projects: 1, mapReady: true, tasks: 2, tokenOnMap: true))
        }, view: window),
        Screen(name: "tasks-empty", summary: "The Tasks list with no task", empty: true, prepare: { store in
            store.workspace.select(.none); store.workspace.showTasks()
        }, view: window),
        Screen(name: "tasks", summary: "The Tasks list with six tasks", prepare: { store in
            store.workspace.select(.none); store.workspace.showTasks()
        }, view: window),
        Screen(name: "task-terminal", summary: "A working task's Terminal", prepare: { store in
            store.workspace.showTasks(); store.workspace.select(.session(taskWorking))
            store.workspace.setDetailTab(.terminal, sessionID: taskWorking)
        }, view: window),
        Screen(name: "task-changes", summary: "A finished task's Changes with a diff", prepare: { store in
            store.workspace.showTasks(); store.workspace.select(.session(taskFinished))
            store.workspace.setDetailTab(.changes, sessionID: taskFinished)
        }, view: window),
        Screen(name: "repository", summary: "A project's Repository tab", prepare: { store in
            store.workspace.showProject(projectAPI, tab: .repository)
        }, view: window),
        Screen(name: "document", summary: "A file open in the document tabs", prepare: { store in
            store.workspace.select(.none)
            store.workspace.workbench.open(.file(.session(taskFinished), fileID: Data("src/webhooks/retry.ts".utf8).base64EncodedString()))
        }, view: window),
        // PL9: Changes side by side, at the two widths a details pane gets (Focus Details).
        Screen(name: "changes-side-by-side-900", summary: "Changes side by side at 900 pt", size: CGSize(width: 900, height: 700),
               prepare: sideBySide, view: { store in changesPane(store, CGSize(width: 900, height: 700)) }),
        Screen(name: "changes-side-by-side-1400", summary: "Changes side by side at 1,400 pt", size: CGSize(width: 1400, height: 850),
               prepare: sideBySide, view: { store in changesPane(store, CGSize(width: 1400, height: 850)) }),
        Screen(name: "merge", summary: "Commit and Merge", size: CGSize(width: 520, height: 560), prepare: { store in
            store.workspace.showTasks(); store.workspace.select(.session(taskFinished))
        }, view: { store in AnyView(MergeFlowSheet(flows: store.mergeFlows, sessionID: taskFinished)) }),
        Screen(name: "new-task", summary: "New Task", size: CGSize(width: 620, height: 560), prepare: { _ in },
               view: { _ in AnyView(NewTaskView()) }),
        // EF1: a project chosen, so the agent's Model, Mode and Effort show (remembered).
        Screen(name: "new-task-options", summary: "New Task with the agent's options", size: CGSize(width: 620, height: 560), prepare: { store in
            let project = "f0466c34-c3d9-4295-9d38-04c3cf415f9c"
            store.rememberAgentOptions(AgentOptions(model: "opus", mode: .plan, effort: "high"), projectID: project, agent: "Claude Code")
            store.beginTask(projectID: project)
        }, view: { _ in AnyView(NewTaskView()) }),
        // SK3: the task box's skill suggestions, from made-up skills, "/re" typed.
        Screen(name: "skill-suggestions", summary: "Skills suggested in the task box", size: CGSize(width: 380, height: 300), prepare: { _ in },
               view: { _ in AnyView(skillSuggestions()) }),
        Screen(name: "cleanup", summary: "Workspace Cleanup", size: CGSize(width: 900, height: 600), prepare: { _ in },
               view: { _ in AnyView(WorkspaceCleanupView().atlasSheet()) }),
        Screen(name: "settings", summary: "Settings, General", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store)) }),
        Screen(name: "settings-appearance", summary: "Settings, Appearance", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .appearance)) }),
        Screen(name: "settings-notifications", summary: "Settings, Notifications", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .notifications)) }),
        Screen(name: "settings-workspaces", summary: "Settings, Workspaces", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .workspaces)) }),
        Screen(name: "help", summary: "Help, on Start here", size: CGSize(width: 980, height: 680), prepare: { _ in },
               view: { _ in AnyView(HelpWindow(model: renderHelp(anchor: nil))) }),
        Screen(name: "help-search", summary: "Help, searching \"cleanup\"", size: CGSize(width: 980, height: 680), prepare: { _ in },
               view: { _ in
                   let model = renderHelp(anchor: "cleaning-up-workspaces"); model.query = "cleanup"
                   return AnyView(HelpWindow(model: model))
               }),
        Screen(name: "feedback", summary: "Send Feedback", size: CGSize(width: 520, height: 520), prepare: { _ in },
               view: { _ in AnyView(FeedbackSheet(request: FeedbackRequest())) }),
        Screen(name: "attention", summary: "The Attention list", size: CGSize(width: 420, height: 360), prepare: { _ in },
               view: { _ in AnyView(AttentionInboxView()) }),
    ]
}

@main private struct RenderScreens {
    /// The preference domains this run may have written (the stores' suites, whose
    /// values are only registered, and this program's own, where the store keeps
    /// its settings), removed through the preferences daemon on every way out, so
    /// nothing stays in the user's ~/Library/Preferences.
    @MainActor static var suites: [String] = []
    @MainActor static func removeSuites() {
        UserDefaults.standard.synchronize()
        for name in suites + [ProcessInfo.processInfo.processName] {
            UserDefaults.standard.removePersistentDomain(forName: name)
        }
        UserDefaults.standard.synchronize()
        suites.removeAll()
    }
    @MainActor static func main() async {
        let failed: Bool
        do { failed = try await run() } catch {
            FileHandle.standardError.write(Data("render_screens: \(error)\n".utf8))
            failed = true
        }
        removeSuites()
        exit(failed ? 1 : 0)
    }

    /// True when `--check` fails.
    @MainActor static func run() async throws -> Bool {
        let options = try Options()
        AtlasTheme.forceIncreasedContrast = options.accessibility
        AtlasTheme.forceReducedTransparency = options.accessibility
        fixturePath = options.fixture
        NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: options.out, withIntermediateDirectories: true)
        let log = options.out.appendingPathComponent("runtime-requests.log")
        try? FileManager.default.removeItem(at: log)
        var rendered: [Rendered] = []
        var failures: [String] = []
        var stores: [Bool: AtlasStore] = [:]
        var clients: [RuntimeClient] = []
        defer { clients.forEach { $0.disconnect() } }
        let chosen = screens().filter { options.only.isEmpty || options.only.contains($0.name) }
        for screen in chosen {
            let store: AtlasStore
            if let existing = stores[screen.empty] { store = existing } else {
                let defaultsName = "noon-render-screens-\(UUID().uuidString)"
                suites.append(defaultsName)
                let defaults = UserDefaults(suiteName: defaultsName)!
                // Registered, never written: notifications off.
                defaults.register(defaults: [AgentNotificationService.enabledKey: false])
                store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: NoNotifications(), defaults: defaults))
                store.inspections.isPresented = { true }
                let data = options.data.appendingPathComponent(screen.empty ? "empty" : "full")
                try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
                store.agentStorage = AgentIdentityStorage(dataDirectory: data)
                store.hostsLoaded = true
                var arguments = [options.fixture.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("render_screens_runtime.py").path, options.fixture.path, log.path]
                if screen.empty { arguments.append("--empty") }
                let client = try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/usr/bin/python3"),
                    arguments: arguments, environment: [:], dataDirectory: data, logName: "runtime.log"))
                clients.append(client)
                store.local.start(client: client)
                try await wait("the stand-in runtime") { store.local.ready }
                try await store.local.loadTools()
                await settle(0.5)
                stores[screen.empty] = store
            }
            try await screen.prepare(store)
            await settle(0.3)
            for size in screen.size.map({ [$0] }) ?? windowSizes {
                let file = screen.size == nil ? "\(screen.name)-\(Int(size.width))x\(Int(size.height)).png" : "\(screen.name).png"
                // A picture of a disconnected or failing store isn't the screen.
                if !store.local.ready { failures.append("\(file): the stand-in runtime disconnected") }
                if let error = store.local.error { failures.append("\(file): connection error: \(error)") }
                if let error = store.runtimeError { failures.append("\(file): runtime error: \(error)"); store.runtimeError = nil }
                do {
                    let (ms, colours, inked, drawnSize) = try await draw(screen.view(store), store: store, size: size, windowed: screen.size == nil,
                                                              to: options.out.appendingPathComponent(file))
                    rendered.append(Rendered(screen: screen.name, width: Int(drawnSize.width), height: Int(drawnSize.height),
                                             file: file, milliseconds: (ms * 10).rounded() / 10, inked: (inked * 1000).rounded() / 1000, colours: colours))
                    print(String(format: "%@ %@ %d×%d, %.0f ms, %.1f%% drawn, %d colours", screen.name, file,
                                 Int(drawnSize.width), Int(drawnSize.height), ms, inked * 100, colours))
                    if inked < 0.01 || colours < 4 { failures.append("\(file) is blank (\(colours) colours)") }
                    if ms > 10_000 { failures.append("\(file) took \(Int(ms)) ms") }
                } catch { failures.append("\(file): \(error)") }
            }
        }
        // A request the made-up data doesn't answer shows an error on some screen.
        let logged = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let unanswered = Array(Set(logged.split(separator: "\n").map(String.init))).sorted()
        failures += unanswered.map { "the stand-in runtime: \($0)" }
        struct Report: Encodable { let screens: [Rendered]; let failures: [String]; let unanswered: [String] }
        let report = Report(screens: rendered, failures: failures, unanswered: unanswered)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: options.out.appendingPathComponent("report.json"))
        for failure in failures { print("FAIL \(failure)") }
        clients.forEach { $0.disconnect() }; clients.removeAll()
        return options.check && !failures.isEmpty
    }
}
