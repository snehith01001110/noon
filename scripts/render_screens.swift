import AppKit
import AtlasCore
import Foundation
import SwiftUI
import UserNotifications
@testable import Atlas

// PL0: the window's screens drawn off screen from made-up data.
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

private struct LayoutFixture {
    enum Engine: String { case native, elk }
    let file: URL
    let focus: String
    let engine: Engine
}

private struct Options {
    var fixture = URL(fileURLWithPath: "scripts/fixtures/screens")
    var out = URL(fileURLWithPath: "build/PL0/screens")
    var data = URL(fileURLWithPath: NSTemporaryDirectory())
    var check = false
    var only: Set<String> = []
    /// PL18: draw as under Increase Contrast and Reduce Transparency.
    var accessibility = false
    /// A Zed theme file, added and chosen as Settings → Appearance does.
    var theme: URL?
    var layoutFixture: LayoutFixture?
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
            case "--theme": theme = URL(fileURLWithPath: arguments.next() ?? "")
            case "--layout-fixture":
                guard let file = arguments.next(), let focus = arguments.next(),
                      let engine = arguments.next().flatMap(LayoutFixture.Engine.init(rawValue:)) else {
                    throw RenderFailure(description: "--layout-fixture takes FILE FOCUS native|elk")
                }
                layoutFixture = LayoutFixture(file: URL(fileURLWithPath: file), focus: focus, engine: engine)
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

/// Made-up definitions, as Go to Symbol in the project lists them.
@MainActor private func renderSymbols() -> SymbolList {
    let list = SymbolList()
    list.show([
        SymbolPlace(fileID: retryFileID, path: "src/webhooks/retry.ts", name: "retry", kind: "function", line: 2),
        SymbolPlace(fileID: retryFileID, path: "src/webhooks/retry.ts", name: "RetryPolicy", kind: "class", line: 14),
        SymbolPlace(fileID: retryFileID, path: "src/webhooks/retry.ts", name: "nextRetry", kind: "method", line: 21, container: "RetryPolicy"),
    ], title: "Go to Symbol", note: nil, in: .project(projectAPI))
    return list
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
    let deadline = SuspendingClock.now + .seconds(seconds)
    while !condition() {
        if SuspendingClock.now > deadline { throw RenderFailure(description: "timed out waiting for \(what)") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Lets SwiftUI and AppKit settle: the main queue runs while this sleeps.
@MainActor private func settle(_ seconds: Double = 0.4) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
}

@MainActor private func draw(_ view: AnyView, store: AtlasStore, size: CGSize, windowed: Bool, to url: URL) async throws -> (Double, Int, Double, CGSize) {
    // Time awake only: a lid closed mid-run isn't a slow draw.
    let started = SuspendingClock.now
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
    let milliseconds = (SuspendingClock.now - started) / .milliseconds(1)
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

@MainActor private func layoutFixtureScreen(_ fixture: LayoutFixture) -> Screen {
    let size = CGSize(width: 920, height: 640)
    return Screen(name: fixture.engine.rawValue, summary: "Opened system from \(fixture.file.lastPathComponent)",
                  size: size, prepare: { store in
        let map = store.architectureMap
        store.workspace.showProjectOnMap(projectAPI, focusMap: true)
        try await wait("the layout fixture publication") { map.projection(projectAPI) != nil }
        guard map.projection(projectAPI)?.publication.entities.contains(where: { $0.id == fixture.focus }) == true else {
            throw RenderFailure(description: "the focus is missing from the layout fixture")
        }
        map.enter(projectID: projectAPI, entityID: fixture.focus)
        try await wait("the opened system") {
            map.laidOut[projectAPI]?.scene.request.focus == fixture.focus || map.layoutErrors[projectAPI] != nil
        }
        if let error = map.layoutErrors[projectAPI] { throw RenderFailure(description: error) }
        guard let layout = map.laidOut[projectAPI], !layout.scene.cards.isEmpty else {
            throw RenderFailure(description: "the opened system has no cards")
        }
        let expected = fixture.engine == .elk ? LayoutHelperProtocol.engineID : NativeSceneLayout.engineIdentity.id
        guard layout.geometry.viewKey.engineID == expected else {
            throw RenderFailure(description: "expected \(expected), got \(layout.geometry.viewKey.engineID)")
        }
    }, view: { _ in
        AnyView(WorkspaceCanvasView(collapsed: .constant([])).frame(width: size.width, height: size.height))
    })
}

/// The fixture's merge check, as the runtime would send it.
@MainActor private var fixturePath = URL(fileURLWithPath: "scripts/fixtures/screens")
@MainActor private func fixtureCheck() -> IntegrationPreflight {
    let data = try! Data(contentsOf: fixturePath.appendingPathComponent("runtime.json"))
    let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    let check = (object["session.integration.preflight"] as! [String: Any])["default"]!
    return try! JSONDecoder().decode(IntegrationPreflight.self, from: JSONSerialization.data(withJSONObject: check))
}

/// PL9, GH2: a finished task's changed file as a diff tab, side by side chosen.
private let retryFileID = Data("src/webhooks/retry.ts".utf8).base64EncodedString()
@MainActor private func sideBySide(_ store: AtlasStore) async throws {
    store.workspace.showTasks(); store.workspace.select(.session(taskFinished))
    store.workspace.setDetailTab(.changes, sessionID: taskFinished)
    UserDefaults.standard.set(true, forKey: "noon.changes.sideBySide")
}
@MainActor private func diffTab(_ store: AtlasStore, _ size: CGSize) -> AnyView {
    AnyView(ChangesDiffTab(sessionID: taskFinished, fileID: retryFileID)
        .frame(width: size.width, height: size.height).background(AtlasTheme.background))
}

/// AT3: made-up files attached to the next task: a drawn picture, a log and a folder,
/// each written for the render alone.
@MainActor private func attach(_ names: [String], to store: AtlasStore) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-render-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let urls = try names.map { name in
        let url = folder.appendingPathComponent(name)
        if name.hasSuffix(".png") {
            let picture = NSImage(size: NSSize(width: 60, height: 60), flipped: false) { rect in
                NSColor.systemTeal.setFill(); rect.fill(); NSColor.white.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 12, dy: 12)).fill(); return true
            }
            let bitmap = picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
            try (bitmap?.representation(using: .png, properties: [:]) ?? Data()).write(to: url)
        } else if name.contains(".") { try Data(repeating: 65, count: 787_000).write(to: url) }
        else { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        return url
    }
    store.attachments.attach(files: urls)
    try await wait("the chips") { store.attachments.preparing == 0 }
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

/// The map's agent tokens, drawn by the canvas's own views and rules
/// (`AgentTokenView`, `ArchitectureTokenPlacement`) at five zooms: two agents on a
/// system's top edge (one working, one waiting for an answer), and one on a whole-map
/// tile; then every state at 100 %. Made-up places; the tasks are the fixture's.
@MainActor private func tokenGallery(_ store: AtlasStore) -> AnyView {
    typealias P = ArchitectureTokenPlacement
    let sessions = store.liveSessions
    guard let working = sessions.first(where: { $0.id == taskWorking }), let waiting = sessions.first(where: { $0.id == taskInput }),
          let finished = sessions.first(where: { $0.id == taskFinished }) else { return AnyView(Text("no fixture tasks")) }
    let zooms: [Double] = [0.4, 0.75, 1, 2, 4], column = 248.0, rowHeight = 190.0
    let touch = ArchitectureTouch(path: Array("Core/Sources/AtlasCore/ArchitectureMap.swift".utf8), seq: 1,
                                  at: Int64(Date().timeIntervalSince1970 * 1000), kind: .edit)
    func token(_ session: SessionRecord, slot: Int, form: P.Form, room: Double, scale: Double, busy: Bool, selected: Bool = false,
               glow: TokenGlow = .own) -> some View {
        AgentTokenView(session: session, identity: AgentIdentity(sessionID: session.id, slot: slot), form: form, room: room,
                       touch: touch, live: true, busy: busy, place: "AtlasCore", scale: scale, selected: selected,
                       open: {}, showChanges: {}, rename: {}, hover: { _ in }, pan: { _ in }, glow: glow)
    }
    func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
    }
    // A system 200 × 76 at (0, 40), its top-left at (16, 70) in the panel.
    func system(_ z: Double) -> some View {
        let card = GraphRect(origin: GraphPoint(x: 0, y: 40), size: GraphSize(width: 200, height: 76))
        func screen(_ r: GraphRect) -> CGRect { CGRect(x: r.minX * z + 16, y: (r.minY - 40) * z + 70, width: r.size.width * z, height: r.size.height * z) }
        let placed = P.place([.init(sessionID: working.id, slot: 1, host: "card"), .init(sessionID: waiting.id, slot: 2, host: "card")],
                             hosts: ["card": .init(rect: card, kind: .system)])
        let far = P.height * z < P.compactBelow
        let c = screen(card)
        let marks = P.compact([working.id, waiting.id].enumerated().map { P.Mark(sessionID: $1, slot: $0 + 1, at: GraphPoint(x: c.midX, y: c.midY)) })
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8 * z).fill(AtlasTheme.panel)
                .overlay(RoundedRectangle(cornerRadius: 8 * z).strokeBorder(AtlasTheme.muted.opacity(0.35)))
                .frame(width: c.width, height: c.height).offset(x: c.minX, y: c.minY)
            if 13 * z >= 10 {
                Text("AtlasCore").font(.system(size: 13 * z, weight: .semibold)).foregroundStyle(AtlasTheme.text)
                    .offset(x: c.minX + 12 * z, y: c.minY + 24 * z)
            }
            // As the map draws them: working glows under every token (the working agent is
            // drawn last, so a ring crossing its neighbour would show here).
            ForEach(Array([(TokenGlow.only, waiting, 2, false), (.only, working, 1, true), (.none, waiting, 2, false), (.none, working, 1, true)]
                .enumerated()), id: \.offset) { _, item in
                let (glow, session, slot, busy) = item
                if glow == .only && !busy {
                } else if far, let dot = marks.dots[session.id] {
                    token(session, slot: slot, form: .mark, room: 0, scale: 1, busy: busy, glow: glow)
                        .frame(width: dot.size.width, height: dot.size.height).offset(x: dot.minX, y: dot.minY)
                } else if !far, let slotRect = placed.tokens[session.id].map({ screen($0.rect) }) {
                    let form = P.form(scale: z, slotWidth: slotRect.width)
                    let g = GraphRect(origin: GraphPoint(x: slotRect.minX, y: slotRect.minY), size: GraphSize(width: slotRect.width, height: slotRect.height))
                    let m = form == .tag ? P.tag(in: g, scale: z) : P.mark(in: g)
                    let r = CGRect(x: m.minX, y: m.minY, width: m.size.width, height: m.size.height)
                    token(session, slot: slot, form: form, room: slotRect.width, scale: P.tagScale(z), busy: busy, glow: glow)
                        .frame(width: r.width, height: r.height, alignment: .leading).offset(x: r.minX, y: r.minY)
                }
            }
        }
        .frame(width: column, height: rowHeight, alignment: .topLeading).clipped()
    }
    // Tiles 24 points apart; the agent on the middle one, its changes lit in its colour.
    func tiles(_ z: Double) -> some View {
        let pitch = 24.0 * z, side = pitch * 0.82, middle = CGPoint(x: column / 2, y: rowHeight / 2)
        let colour = AtlasTheme.agentColor(slot: 3)
        return ZStack(alignment: .topLeading) {
            ForEach(-6..<7, id: \.self) { i in
                ForEach(-5..<6, id: \.self) { j in
                    let lit = (i == 0 && j == 0) || (i == 1 && j == 0) || (i == 0 && j == 1)
                    // Lit as the whole map lights an agent's changed files (WholeMapDrawing, 0.9).
                    RoundedRectangle(cornerRadius: max(1, 2 * z)).fill(lit ? colour.opacity(0.9) : Color(white: (i + j) % 3 == 0 ? 0.24 : 0.31))
                        .frame(width: side, height: side)
                        .offset(x: middle.x + Double(i) * pitch - side / 2, y: middle.y + Double(j) * pitch - side / 2)
                }
            }
            token(finished, slot: 3, form: .mark, room: 0, scale: 1, busy: true)
                .frame(width: P.dot, height: P.dot).offset(x: middle.x - P.dot / 2, y: middle.y - P.dot / 2)
        }
        .frame(width: column, height: rowHeight, alignment: .topLeading).clipped()
    }
    func ownTile(_ slot: Int) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(AtlasTheme.agentColor(slot: slot).opacity(0.9)).frame(width: 40, height: 40)
    }
    let states: [(String, AnyView)] = [
        ("idle", AnyView(token(finished, slot: 1, form: .mark, room: 0, scale: 1, busy: false))),
        ("working", AnyView(token(working, slot: 2, form: .mark, room: 0, scale: 1, busy: true))),
        ("selected", AnyView(token(working, slot: 3, form: .mark, room: 0, scale: 1, busy: false, selected: true))),
        ("needs you", AnyView(token(waiting, slot: 4, form: .mark, room: 0, scale: 1, busy: false))),
        ("slot 7", AnyView(token(working, slot: 7, form: .mark, room: 0, scale: 1, busy: false))),
        ("idle, own tile", AnyView(token(finished, slot: 5, form: .mark, room: 0, scale: 1, busy: false).background(ownTile(5)))),
        ("working, own tile", AnyView(token(working, slot: 5, form: .mark, room: 0, scale: 1, busy: true).background(ownTile(5)))),
    ]
    let tags: [(String, AnyView)] = [
        ("working, wide", AnyView(token(working, slot: 1, form: .tag, room: 300, scale: 1, busy: true))),
        ("needs you", AnyView(token(waiting, slot: 2, form: .tag, room: 160, scale: 1, busy: false))),
        ("selected", AnyView(token(finished, slot: 3, form: .tag, room: 160, scale: 1, busy: false, selected: true))),
    ]
    return AnyView(VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 0) { ForEach(zooms, id: \.self) { z in label("\(Int(z * 100)) %").frame(width: column, alignment: .leading).padding(.leading, 16) } }
        HStack(spacing: 0) { ForEach(zooms, id: \.self) { z in system(z).border(AtlasTheme.muted.opacity(0.15)) } }
        HStack(spacing: 0) { ForEach(zooms, id: \.self) { z in tiles(z).border(AtlasTheme.muted.opacity(0.15)) } }
        HStack(alignment: .center, spacing: 28) {
            ForEach(states.indices, id: \.self) { i in VStack(spacing: 14) { states[i].1.frame(width: P.dot, height: P.dot); label(states[i].0) } }
        }
        .padding(.leading, 16).padding(.top, 16)
        HStack(alignment: .center, spacing: 28) {
            ForEach(tags.indices, id: \.self) { i in VStack(alignment: .leading, spacing: 8) { tags[i].1.frame(height: P.height); label(tags[i].0) } }
        }
        .padding(.leading, 16).padding(.top, 8)
    }
    .padding(.vertical, 12).frame(width: 1240, height: 620, alignment: .topLeading).background(AtlasTheme.background)
    .background(PulseClockDriver().frame(width: 0, height: 0)))
}

/// The three `AgentAttention` levels side by side (Settings → Notifications → "In the
/// window"), each in the window's environment as the setting gives it: a working mark
/// beside an idle one, on the map's background and on tiles lit in its colour, a working
/// tag, and the Tasks rows of a working agent, one that finished unseen and one waiting
/// for you. Made-up places; the tasks are the fixture's.
@MainActor private func attentionGallery(_ store: AtlasStore) -> AnyView {
    typealias P = ArchitectureTokenPlacement
    let sessions = store.liveSessions
    guard let working = sessions.first(where: { $0.id == taskWorking }), let finished = sessions.first(where: { $0.id == taskFinished })
    else { return AnyView(Text("no fixture tasks")) }
    let touch = ArchitectureTouch(path: Array("Core/Sources/AtlasCore/ArchitectureMap.swift".utf8), seq: 1,
                                  at: Int64(Date().timeIntervalSince1970 * 1000), kind: .edit)
    func token(_ session: SessionRecord, slot: Int, form: P.Form, room: Double, busy: Bool, glow: TokenGlow) -> some View {
        AgentTokenView(session: session, identity: AgentIdentity(sessionID: session.id, slot: slot), form: form, room: room,
                       touch: touch, live: true, busy: busy, place: "AtlasCore", scale: 1, selected: false,
                       open: {}, showChanges: {}, rename: {}, hover: { _ in }, pan: { _ in }, glow: glow)
    }
    // As the map draws them: the working glow under both marks, 19 pt apart (far out).
    func marks(tiles: Bool) -> some View {
        let colour = AtlasTheme.agentColor(slot: 1), pitch = 20.0, side = pitch * 0.82, middle = CGPoint(x: 170, y: 70)
        return ZStack(alignment: .topLeading) {
            if tiles {
                ForEach(-9..<10, id: \.self) { i in
                    ForEach(-4..<4, id: \.self) { j in
                        let lit = (i == 0 && j == 0) || (i == 1 && j == 0) || (i == 0 && j == 1)
                        RoundedRectangle(cornerRadius: 2).fill(lit ? colour.opacity(0.9) : Color(white: (i + j) % 3 == 0 ? 0.24 : 0.31))
                            .frame(width: side, height: side)
                            .offset(x: middle.x + Double(i) * pitch - side / 2, y: middle.y + Double(j) * pitch - side / 2)
                    }
                }
            }
            ForEach(Array([(TokenGlow.only, working, 1, true, 0.0), (.none, finished, 2, false, 19.0), (.none, working, 1, true, 0.0)].enumerated()),
                    id: \.offset) { _, item in
                let (glow, session, slot, busy, dx) = item
                token(session, slot: slot, form: .mark, room: 0, busy: busy, glow: glow)
                    .frame(width: P.dot, height: P.dot).offset(x: middle.x - P.dot / 2 + dx, y: middle.y - P.dot / 2)
            }
        }
        .frame(width: 400, height: 140, alignment: .topLeading).clipped()
    }
    func tag() -> some View {
        ZStack(alignment: .topLeading) {
            token(working, slot: 1, form: .tag, room: 300, busy: true, glow: .only).frame(height: P.height).offset(x: 60, y: 44)
            token(working, slot: 1, form: .tag, room: 300, busy: true, glow: .none).frame(height: P.height).offset(x: 60, y: 44)
        }
        .frame(width: 400, height: 110, alignment: .topLeading).clipped()
    }
    func row(_ id: String, _ change: (inout TaskRowContent) -> Void = { _ in }) -> some View {
        var content = store.taskRowContent(id) ?? TaskRowContent(id: id)
        content.selected = false
        change(&content)
        return AgentTaskRow(model: TaskRowModel(content), showsProject: false, actions: TaskRowActions()).frame(width: 300)
    }
    func column(_ level: AgentAttention) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(level.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(AtlasTheme.text).padding(.leading, 16)
            marks(tiles: false)
            marks(tiles: true)
            tag()
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                row(taskWorking)
                row(taskFinished) { $0.attention = true; $0.calls = true }
                row(taskInput)
            }
            .padding(.vertical, 8).padding(.horizontal, 50).background(AtlasTheme.sidebar)
        }
        .frame(width: 400, alignment: .topLeading)
        .environment(\.agentAttention, level)
    }
    return AnyView(HStack(alignment: .top, spacing: 12) { ForEach(AgentAttention.allCases) { column($0) } }
        .padding(12).frame(width: 1240, height: 760, alignment: .topLeading).background(AtlasTheme.background)
        .background(PulseClockDriver().frame(width: 0, height: 0)))
}

/// OG8: an Agents row whose work was merged on GitHub while the project's `main` wasn't
/// pulled reads "In origin/main" instead of its figures; with uncommitted files the
/// figures stay. Beside an ordinary row, for comparison.
@MainActor private func upstreamRows(_ store: AtlasStore) -> AnyView {
    let note = "Merged into origin/main. main is 21 commits behind it; pull main to bring it in."
    func row(_ id: String, _ git: TaskRowGit) -> some View {
        var content = store.taskRowContent(id) ?? TaskRowContent(id: id)
        content.selected = false; content.git = git
        return AgentTaskRow(model: TaskRowModel(content), showsProject: false, actions: TaskRowActions()).frame(width: 300)
    }
    var merged = TaskRowGit(files: 12, added: 2964, removed: 3, ahead: 21, target: "main")
    merged.inUpstream = "origin/main"; merged.upstreamNote = note
    var dirty = TaskRowGit(files: 13, added: 2970, removed: 3, ahead: 21, target: "main")
    dirty.upstreamNote = note
    return AnyView(VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
        row(taskWorking, TaskRowGit(files: 4, added: 120, removed: 18, ahead: 2, target: "main"))
        row(taskFinished, merged)
        row(taskInput, dirty)
    }
    .padding(10).frame(width: 320, height: 420, alignment: .topLeading).background(AtlasTheme.sidebar))
}

/// MG10: two agents' rows, one messaged by the other, and one that wasn't.
@MainActor private func messageRows(_ store: AtlasStore) -> AnyView {
    let now = Int64(PulseClock.shared.relativeNow.timeIntervalSince1970 * 1000)
    let messages = [AgentMessages(from: taskWorking, to: taskInput, count: 2, at: now)]
    func row(_ id: String) -> some View {
        var content = store.taskRowContent(id) ?? TaskRowContent(id: id)
        content.selected = false
        content.say(AgentMessageLines(task: id, messages: messages) { store.taskRowContent($0)?.title })
        return AgentTaskRow(model: TaskRowModel(content), showsProject: false, actions: TaskRowActions()).frame(width: 300)
    }
    return AnyView(VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
        row(taskWorking); row(taskInput); row(taskFinished)
    }
    .padding(10).frame(width: 320, height: 420, alignment: .topLeading).background(AtlasTheme.sidebar))
}

/// MG11: the status bar with this Mac and a host overloaded, and with neither.
@MainActor private func statusBars(_ store: AtlasStore) -> AnyView {
    let busy = AgentActivityBoard()
    busy.loads = [ComputerLoad(host: nil, load: MachineLoad(load: 47.2, cores: 18)),
                  ComputerLoad(host: "devbox", load: MachineLoad(load: 71, cores: 16))]
    return AnyView(VStack(spacing: 24) {
        TerminalStatusBar(panel: store.terminalPanel, board: busy, keys: store.keys)
        TerminalStatusBar(panel: store.terminalPanel, board: AgentActivityBoard(), keys: store.keys)
    }
    .padding(.vertical, 24).frame(width: 760, height: 120).background(AtlasTheme.background))
}

@MainActor private func prepareResume(_ store: AtlasStore) {
    store.workspace.showTasks(); store.workspace.select(.session(taskFinished))
    store.workspace.setDetailTab(.terminal, sessionID: taskFinished)
}

@MainActor private func screens() -> [Screen] {
    func window(_ store: AtlasStore) -> AnyView { AnyView(ContentView().background(PulseClockDriver().frame(width: 0, height: 0))) }
    let sshTerminal = TerminalPanelModel()
    let sshFixture = "older-helper-fixture"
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
        Screen(name: "task-resume", summary: "An ended task's Terminal under Resume Agent", prepare: prepareResume, view: window),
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
        // ED3: a longer file, scrolled, with the caret in a block.
        Screen(name: "document-long", summary: "A longer file scrolled into a method, the caret in a block", prepare: { store in
            store.workspace.select(.none)
            let key = FilesKey(root: .session(taskFinished), id: Data("src/webhooks/worker.ts".utf8).base64EncodedString())
            store.workspace.workbench.open(.file(key.root, fileID: key.id))
            let document = store.workspace.workbench.document(key)
            try await wait("the long file's text") { document.buffer.map { $0.length > 0 } ?? false }
            let caret = (document.buffer!.storage.string as NSString).range(of: "(outcome.ok) {").location
            document.selection = NSRange(location: caret + 14, length: 0)
            store.files(for: key.root).setScrollPosition(CGPoint(x: 0, y: 620), for: key)
        }, view: window),
        // KB7: the map, a file and another beside it, the last in use.
        Screen(name: "document-split", summary: "The split editor: the map, a file, and another in use", prepare: { store in
            store.workspace.select(.none)
            let workbench = store.workspace.workbench
            for path in ["src/webhooks/retry.ts", "src/webhooks/worker.ts"] {
                let document = WorkbenchDocument.file(.session(taskFinished), fileID: Data(path.utf8).base64EncodedString())
                workbench.open(document)
                if path.hasSuffix("retry.ts") { workbench.activate(.map); workbench.split(document); workbench.split() } else { workbench.closeOthers(document, in: workbench.state.focusedID) }
            }
        }, view: window),
        // ED2: a file Noon can't show (made up, so Quick Look has nothing to show either).
        Screen(name: "document-preview", summary: "A PDF with no preview: what it is and Copy Path", prepare: { store in
            store.workspace.select(.none)
            store.workspace.workbench.open(.file(.session(taskFinished), fileID: Data("docs/webhooks/spec.pdf".utf8).base64EncodedString()))
        }, view: window),
        // PV1–PV3: a Markdown file and an SVG beside their pages, and a picture.
        Screen(name: "document-markdown", summary: "A Markdown file beside its page", prepare: { store in
            store.workspace.select(.none)
            let key = FilesKey(root: .session(taskFinished), id: Data("docs/webhooks/README.md".utf8).base64EncodedString())
            store.workspace.workbench.open(.file(key.root, fileID: key.id))
            try await wait("the Markdown file's text") { store.workspace.workbench.document(key).buffer.map { $0.length > 0 } ?? false }
            await settle(0.8)
        }, view: window),
        Screen(name: "document-svg", summary: "An SVG beside its drawing", prepare: { store in
            store.workspace.select(.none)
            let key = FilesKey(root: .session(taskFinished), id: Data("docs/webhooks/flow.svg".utf8).base64EncodedString())
            store.workspace.workbench.open(.file(key.root, fileID: key.id))
            try await wait("the SVG's text") { store.workspace.workbench.document(key).buffer.map { $0.length > 0 } ?? false }
        }, view: window),
        Screen(name: "document-picture", summary: "A picture, fitted, with its size", prepare: { store in
            store.workspace.select(.none)
            store.workspace.workbench.open(.file(.session(taskFinished), fileID: Data("docs/webhooks/latency.png".utf8).base64EncodedString()))
        }, view: window),
        // TL2: a file outside every project, named in a terminal: read-only, its whole path.
        Screen(name: "document-outside", summary: "A file outside every project, read-only", prepare: { store in
            store.workspace.select(.none)
            store.workspace.showFile(root: .computer(""), path: Array("Users/ada/.claude/plans/webhook-retries.ts".utf8))
        }, view: window),
        // FF1: Find in Files: the sidebar's results, and one opened at its match.
        Screen(name: "search", summary: "Find in Files: results by file, one open at its match", prepare: { store in
            store.workspace.select(.none); store.workspace.showSearch()
            store.fileSearch.open(preferred: .project(projectAPI)); store.fileSearch.setText("attempt")
            try await wait("the search's results") { store.fileSearch.phase == .done }
            if let file = store.fileSearch.result?.files.first(where: { $0.path.hasSuffix("retry.ts") }), let line = file.lines.dropFirst().first {
                store.openSearchResult(.project(projectAPI), file, line)
            }
        }, view: window),
        // GH2: a changed file opened from Changes (double-click) as a tab in the center.
        Screen(name: "diff-tab", summary: "A task's changed file as a diff tab", prepare: { store in
            store.workspace.showTasks(); store.workspace.select(.session(taskFinished))
            store.workspace.setDetailTab(.changes, sessionID: taskFinished)
            store.workspace.setSelectedFile(retryFileID, sessionID: taskFinished)
            store.workspace.openTab(.changes(sessionID: taskFinished, fileID: retryFileID))
        }, view: window),
        // GH1: a commit clicked in the Repository's history, as a tab.
        Screen(name: "commit-tab", summary: "A commit as a tab", prepare: { store in
            store.workspace.showProject(projectAPI, tab: .repository)
            store.workspace.openCommit(projectID: projectAPI, sha: "7c1e2d3000000000000000000000000000000000", subject: nil)
        }, view: window),
        // PL9: a diff tab side by side, at 900 and 1,400 pt.
        Screen(name: "changes-side-by-side-900", summary: "A diff tab side by side at 900 pt", size: CGSize(width: 900, height: 700),
               prepare: sideBySide, view: { store in diffTab(store, CGSize(width: 900, height: 700)) }),
        Screen(name: "changes-side-by-side-1400", summary: "A diff tab side by side at 1,400 pt", size: CGSize(width: 1400, height: 850),
               prepare: sideBySide, view: { store in diffTab(store, CGSize(width: 1400, height: 850)) }),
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
               view: { store in AnyView(WorkspaceCleanupView(finished: store.autoFree).atlasSheet()) }),
        Screen(name: "settings", summary: "Settings, General", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store)) }),
        Screen(name: "settings-appearance", summary: "Settings, Appearance", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .appearance)) }),
        Screen(name: "settings-notifications", summary: "Settings, Notifications", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .notifications)) }),
        Screen(name: "settings-workspaces", summary: "Settings, Workspaces", size: CGSize(width: 520, height: 420), prepare: { _ in },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .workspaces)) }),
        // PH3, PH8: Settings → iPhone with made-up phones and relay, the relay sheet, and
        // the pairing sheet's states (its code made-up: no key or secret is real).
        Screen(name: "settings-iphone", summary: "Settings, iPhone", size: CGSize(width: 520, height: 620),
               prepare: { store in
                   store.phoneBridge.showForRender(pairing: nil, paired: nil, phones: [
                       PairedPhone(id: "demo00000001", name: "iPhone Air", pairedAt: Date(), lastSeen: Date().addingTimeInterval(-3_600),
                                   confirmed: true, endpoint: String(repeating: "d", count: 64)),
                       PairedPhone(id: "demo00000002", name: "iPad", pairedAt: Date(), lastSeen: nil, confirmed: true,
                                   endpoint: String(repeating: "e", count: 64), needsPairing: true),
                   ], relays: PhoneRelays(main: "https://relay.demo.example/", spare: "https://spare.demo.example/"),
                   relayStates: ["https://relay.demo.example/": true, "https://spare.demo.example/": true])
               },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .iphone)) }),
        // PH12: the relay can't be reached, so only a phone on the Mac's network connects.
        Screen(name: "settings-iphone-unreachable", summary: "Settings, iPhone, relay unreachable", size: CGSize(width: 520, height: 460),
               prepare: { store in
                   store.phoneBridge.showForRender(pairing: nil, paired: nil, phones: [
                       PairedPhone(id: "demo00000001", name: "iPhone Air", pairedAt: Date(), lastSeen: Date().addingTimeInterval(-600),
                                   confirmed: true, endpoint: String(repeating: "d", count: 64)),
                   ], relays: PhoneRelays(main: "https://relay.demo.example/?token=demo"), custom: true,
                   relayStates: ["https://relay.demo.example/": false])
               },
               view: { store in AnyView(AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, tab: .iphone)) }),
        Screen(name: "iphone-relay", summary: "Settings, iPhone, the relay", size: CGSize(width: 440, height: 340),
               prepare: { store in
                   store.phoneBridge.showForRender(pairing: nil, paired: nil, phones: [
                       PairedPhone(id: "demo00000001", name: "iPhone Air", pairedAt: Date(), confirmed: true, endpoint: String(repeating: "d", count: 64)),
                   ], relays: PhoneRelays(main: "https://relay.demo.example/", spare: "https://spare.demo.example/"), custom: true)
               },
               view: { store in AnyView(PhoneRelaySheet(bridge: store.phoneBridge) {}) }),
        Screen(name: "iphone-preparing", summary: "Pair iPhone, getting ready", size: CGSize(width: 340, height: 360),
               prepare: { store in store.phoneBridge.showForRender(pairing: nil, paired: nil, preparing: true) },
               view: { store in AnyView(PhonePairSheet(bridge: store.phoneBridge) {}) }),
        Screen(name: "iphone-pair", summary: "Pair iPhone, the code", size: CGSize(width: 340, height: 520),
               prepare: { store in
                   store.phoneBridge.showForRender(pairing: PhoneLinkPairing(id: "demo00000003", mac: "Demo Mac",
                                                                             endpoint: String(repeating: "0", count: 64),
                                                                             relay: "https://relay.demo.example/",
                                                                             addrs: ["192.168.1.2:52000"], secret: Data(count: 32)),
                                                   paired: nil)
               },
               view: { store in AnyView(PhonePairSheet(bridge: store.phoneBridge) {}) }),
        Screen(name: "iphone-paired", summary: "Pair iPhone, paired", size: CGSize(width: 340, height: 320),
               prepare: { store in
                   store.phoneBridge.showForRender(pairing: nil, paired: PairedPhone(id: "demo00000003", name: "iPhone Air", pairedAt: Date(),
                                                                                     lastSeen: Date(), confirmed: true,
                                                                                     endpoint: String(repeating: "d", count: 64)))
               },
               view: { store in AnyView(PhonePairSheet(bridge: store.phoneBridge) {}) }),
        Screen(name: "help", summary: "Help, on Start here", size: CGSize(width: 980, height: 680), prepare: { _ in },
               view: { _ in AnyView(HelpWindow(model: renderHelp(anchor: nil))) }),
        Screen(name: "help-search", summary: "Help, searching \"cleanup\"", size: CGSize(width: 980, height: 680), prepare: { _ in },
               view: { _ in
                   let model = renderHelp(anchor: "cleaning-up-workspaces"); model.query = "cleanup"
                   return AnyView(HelpWindow(model: model))
               }),
        // KB3: the panels the shortcuts open, and the shortcuts page.
        Screen(name: "command-palette", summary: "The command palette", size: CGSize(width: 560, height: 420), prepare: { _ in },
               view: { _ in AnyView(CommandPalette(commands: KeyBindings.palette, choose: { _ in }, close: {}).atlasSheet()) }),
        Screen(name: "change-language", summary: "Change Language", size: CGSize(width: 560, height: 420), prepare: { _ in },
               view: { _ in AnyView(LanguagePanel(name: "retry.ts", chosen: nil, current: .css, choose: { _ in }, close: {}).atlasSheet()) }),
        Screen(name: "go-to-line", summary: "Go to Line", size: CGSize(width: 360, height: 200), prepare: { _ in },
               view: { _ in AnyView(GoToLinePanel(name: "retry.ts", lineCount: 214, current: 12, choose: { _ in }, close: {}).atlasSheet()) }),
        // KB4: a name's definitions, and one shown over the text.
        Screen(name: "symbols", summary: "Go to Symbol in the project", size: CGSize(width: 560, height: 420), prepare: { _ in },
               view: { _ in AnyView(SymbolListPanel(list: renderSymbols(), close: {}).atlasSheet()) }),
        Screen(name: "peek-definition", summary: "Peek Definition", size: CGSize(width: 620, height: 260), prepare: { _ in },
               view: { _ in
                   let text = "/** Tries again, later each time. */\nexport async function retry(send: () => Promise<Reply>, attempts = 5) {\n  for (let i = 0; i < attempts; i++) {\n    const reply = await send()\n    if (reply.ok) return reply\n    await sleep(2 ** i * 1_000)\n  }\n  throw new Error(\"gave up\")\n}\n"
                   func span(_ word: String, _ kind: HighlightClass) -> HighlightSpan {
                       let found = text.utf8.distance(from: text.startIndex, to: text.range(of: word)!.lowerBound)
                       return HighlightSpan(start: found, end: found + word.utf8.count, kind: kind)
                   }
                   let place = SymbolPlace(fileID: retryFileID, path: "src/webhooks/retry.ts", name: "retry", kind: "function", line: 2, endLine: 9)
                   let spans = [span("/** Tries again, later each time. */", .comment), span("export async function", .keyword), span("retry(".replacingOccurrences(of: "(", with: ""), .function),
                                span("for", .keyword), span("const", .keyword), span("throw new", .keyword), span("\"gave up\"", .string)]
                   return AnyView(DefinitionPeekView(model: DefinitionPeek(places: [place, place], root: .project(projectAPI), lookup: nil,
                                                                           preview: .make(place, text: text, spans: spans))))
               }),
        Screen(name: "save-as", summary: "Save As", size: CGSize(width: 460, height: 260), prepare: { _ in },
               view: { _ in AnyView(NewFilePanel(new: .init(root: .project(projectAPI), path: "src/webhooks/retry.ts",
                                                            source: FilesKey(root: .project(projectAPI), id: retryFileID)),
                                                 scopes: [GoToFileScope(root: .project(projectAPI), title: "Project · api")],
                                                 make: { _, _ in nil }, close: {}).atlasSheet()) }),
        Screen(name: "keyboard-shortcuts", summary: "The Keyboard Shortcuts page", size: CGSize(width: 700, height: 720), prepare: { _ in },
               view: { _ in AnyView(KeyboardShortcutsView()) }),
        Screen(name: "feedback", summary: "Send Feedback", size: CGSize(width: 520, height: 520), prepare: { _ in },
               view: { _ in AnyView(FeedbackSheet(request: FeedbackRequest())) }),
        Screen(name: "attention", summary: "The Attention list", size: CGSize(width: 420, height: 360), prepare: { _ in },
               view: { _ in AnyView(AttentionInboxView()) }),
        Screen(name: "map-tokens", summary: "Agents' tokens on the map at five zooms, and their states",
               // The pulse at 0.35 s of its 1.5 s, the working ring mid-flight, or the moment
               // NOON_RENDER_PULSE names (the clock doesn't run in an off-screen window, so
               // it would show any moment).
               size: CGSize(width: 1240, height: 620), prepare: { _ in
                   let phase = ProcessInfo.processInfo.environment["NOON_RENDER_PULSE"].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } ?? 0.35
                   PulseClock.shared.advance(to: 300 + phase)
               }, view: tokenGallery),
        // OG8: a task merged on GitHub, its project's main not pulled.
        Screen(name: "agents-upstream", summary: "Agents rows: merged on GitHub (In origin/main), and with uncommitted files",
               size: CGSize(width: 320, height: 420), prepare: { _ in }, view: upstreamRows),
        Screen(name: "agents-messages", summary: "Agents rows: one task's agent messaged another's",
               size: CGSize(width: 320, height: 420), prepare: { _ in }, view: messageRows),
        Screen(name: "status-load", summary: "The status bar: this Mac and a host overloaded, and neither",
               size: CGSize(width: 760, height: 120), prepare: { _ in }, view: statusBars),
        // The user's request (November 20): Subtle, Bold and Loud, at the pulse's moment as above.
        Screen(name: "attention-levels", summary: "Agent attention: Subtle, Bold and Loud",
               size: CGSize(width: 1240, height: 760), prepare: { _ in
                   let phase = ProcessInfo.processInfo.environment["NOON_RENDER_PULSE"].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } ?? 0.35
                   PulseClock.shared.advance(to: 300 + phase)
               }, view: attentionGallery),
        // The user's report (November 22): a hidden project's row must read as hidden.
        // Next to last: the screens share one store, and the next shows every project again.
        Screen(name: "projects-hidden", summary: "The Projects list, one project hidden from the map",
               size: CGSize(width: 320, height: 240), prepare: { store in
            store.workspace.select(.none)
            store.setShownOnMap("00000000-0000-4000-8000-00000000a002", false)
        }, view: { store in
            AnyView(ProjectRail(realProjects: store.projects.filter { !$0.isDemo }, expandedNavigator: .constant([]),
                                collapsed: .constant([]), projectRemoval: .constant(nil), showProjectTasks: { _ in })
                .frame(width: 320, height: 240))
        }),
        // T1: the terminal panel under the documents, and the status bar's Terminal button.
        // Last: the panel stays shown for the screens after it.
        Screen(name: "terminal-panel", summary: "The terminal panel with a dev server running", prepare: { store in
            store.workspace.select(.none); store.workspace.focus(.allProjects)
            store.terminalPanel.show()
            await store.terminalPanel.refresh()
            try await wait("the terminal's tab") { store.terminalPanel.activeTab != nil }
            guard let tab = store.terminalPanel.activeTab, let client = store.terminalPanel.client(for: tab) else { return }
            let shown = store.terminalPanel.registry.terminalPresentation(client: client, terminalID: tab.id, state: .running)
            try await wait("the terminal's output") { shown.outputCursor > 0 }
            // The emulator's text isn't drawn off screen here (it is in Play): the render
            // checks the panel's layout, the status bar and the tab.
        }, view: window),
        Screen(name: "ssh-helper-update", summary: "An SSH terminal with an older helper",
               size: CGSize(width: 640, height: 270), prepare: { store in
            guard let client = store.local.client else { throw RenderFailure(description: "Missing render fixture") }
            store.hostStates[sshFixture] = .connected(build: "0.6.0-12+fixture", update: .waiting(tasks: 3, terminals: 1))
            sshTerminal.clients = { [(computer: sshFixture, client: client)] }
            await sshTerminal.refresh()
            guard sshTerminal.activeTab?.computer == sshFixture else { throw RenderFailure(description: "Missing SSH terminal") }
        }, view: { _ in
            AnyView(TerminalPanelView(panel: sshTerminal, scopes: { ([], nil) }))
        }),
        // AT3: the task box's files at the narrowest sidebar, then the sheet's. Last: the
        // store's screens after them would have the chips too.
        Screen(name: "task-attachments", summary: "The New Task box with files and a refused folder, the sidebar at its narrowest", prepare: { store in
            store.workspace.select(.none); store.workspace.showTasks(); store.workspace.setNavigatorWidth(200)
            store.composerText.projectID = UUID(uuidString: projectAPI)
            store.composerText.text = "The login page looks like this on a phone. Find out why."
            try await attach(["Login on a phone.png", "server-error.log", "Screenshots"], to: store)
        }, view: window),
        Screen(name: "new-task-attachments", summary: "New Task with the box's files", size: CGSize(width: 620, height: 560), prepare: { store in
            store.beginTask(projectID: projectAPI, title: "The login page looks like this on a phone. Find out why.")
        }, view: { _ in AnyView(NewTaskView()) }),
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
        // An SVG is drawn by this program started again, as the app does (PV1).
        SVGDrawing.runIfAsked()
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
        let chosen = if let fixture = options.layoutFixture {
            [layoutFixtureScreen(fixture)]
        } else {
            screens().filter { options.only.isEmpty || options.only.contains($0.name) }
        }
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
                // Noonlight unless asked: another run's saved theme is in the same preferences.
                store.themes = ThemeLibrary()
                if let theme = options.theme { store.themes.add(try ThemePalette.read(contentsOf: theme)) }
                let data = options.data.appendingPathComponent(screen.empty ? "empty" : "full")
                try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
                store.agentStorage = AgentIdentityStorage(dataDirectory: data)
                store.hostsLoaded = true
                var arguments = [options.fixture.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("render_screens_runtime.py").path, options.fixture.path, log.path]
                if screen.empty { arguments.append("--empty") }
                if let fixture = options.layoutFixture {
                    let map = store.architectureMap
                    map.storedLevel = { _ in .standard }
                    map.storeLevel = { _, _ in }
                    if fixture.engine == .elk { map.configure(dataDirectory: data) }
                    arguments += ["--layout-fixture", projectAPI, fixture.file.path]
                }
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
