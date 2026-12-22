import AppKit
import AtlasCore
import Combine
import Darwin
import Foundation
import SystemConfiguration

// PH8: Noon for iPhone's side on the Mac (docs/PHONE.md, docs/PHONE_ANYWHERE_SPRINT.md).
// A phone reaches this Mac from any network through `noon-phone-gateway`: iroh, direct
// when it can, else through one relay. Core's `PhoneLinkController` keeps the paired
// phones, the relay and the gateway, and opens and finishes pairings. This bridge serves
// each paired phone's socket in Noon's data folder (`phone-<id>.sock`), which the gateway
// joins its connections to, with a `PhoneRelay` per connection: the Agents list's tasks,
// and the terminal it opens. At start it removes the `authorized_keys` lines a Noon from
// before PH8 wrote for phones paired over SSH (PH10, `PhoneSSHCleanup`). PH12: it keeps
// the Mac awake on power while a phone is paired (`PhoneKeepAwake`), and tells connected
// phones when the Mac goes to sleep or Noon quits (`bye`), so they can say so.

@MainActor
final class PhoneBridge: ObservableObject {
    @Published private(set) var connectedPhones: Set<String> = []
    @Published private var renderProblem: String?
    @Published private var socketProblem: String?
    /// PN1: notifications aren't reaching the phones; nil while they do.
    @Published private(set) var pushProblem: String?

    var phones: [PairedPhone] { link?.book.phones ?? [] }
    var pairing: PhoneLinkPairing? { link?.pairing }
    var preparing: Bool { link?.preparing ?? false }
    /// The book's row, so the name the phone's `hello` brings shows once it arrives.
    var justPaired: PairedPhone? {
        link?.justPaired.map { paired in phones.first { $0.id == paired.id } ?? paired }
    }
    /// The relays this Mac is reached through (before the first pairing, the user's own if
    /// they chose some), and those that are the user's own.
    var macRelays: PhoneRelays? { link?.book.relays ?? customRelays }
    var customRelays: PhoneRelays? { link?.book.customRelays }
    /// Whether the Mac is connected to each, by address; empty while that isn't known.
    var relayStates: [String: Bool] { link?.relayStates ?? [:] }
    var changingRelay: Bool { link?.changingRelay ?? false }
    var problem: String? {
        link?.problem ?? (link?.gatewayProblem ?? socketProblem).map { "iPhones can’t connect right now: \($0) Noon keeps trying." } ?? renderProblem
    }

    /// Settings → iPhone → "Keep this Mac awake while it's plugged in" (PH12).
    var keepAwakeWanted: Bool {
        get { keepAwake.wanted }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: PhoneKeepAwake.defaultsKey)
            keepAwake.wanted = newValue
        }
    }
    /// On battery with the setting on and a phone paired: the Mac sleeps as usual.
    var keepAwakeWaitingForPower: Bool { keepAwake.waitingForPower }

    /// Noon's default relays: the nearest two that answer become the main one and the
    /// spare, at the first pairing. Empty: n0's public relays, meant for testing, until the
    /// default is decided (PHONE_ANYWHERE_SPRINT.md, "Waiting on the user").
    static let defaultRelays: [String] = []
    /// The phone pings every 10 s; this long without a line and its connection closes.
    static let silenceLimit: Duration = .seconds(30)

    private weak var store: AtlasStore?
    private let dataDirectory: URL?
    private let sshKeysFile: URL
    private var link: PhoneLinkController?
    /// What Settings → iPhone observes for the pairing state: the controller itself,
    /// never its changes forwarded through the bridge (test_store_idle.sh); an inert
    /// stand-in, never started, when this Mac has none (no data folder). For observing
    /// only: act through the bridge's own methods, never on what this returns.
    var observedLink: PhoneLinkController { link ?? noLink }
    private lazy var noLink = PhoneLinkController(
        configuration: .init(dataDirectory: FileManager.default.temporaryDirectory, executable: nil), book: PhoneLinkBook())
    private var sockets: PhoneSockets?
    private var relays: [Int: PhoneRelay] = [:]
    private var connections: [Int: PhoneSocketConnection] = [:]
    private var tick: Timer?
    private var ticks = 0
    private var push: PhonePushService?
    private let keepAwake = PhoneKeepAwake(wanted: PhoneKeepAwake.savedWanted())
    /// PH21: "Open Noon when you log in"; made when Settings first asks.
    private(set) lazy var openAtLogin = OpenAtLogin()
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    /// What Settings last showed of "waiting for power", to redraw it when that changes.
    private var shownWaitingForPower = false

    init(store: AtlasStore, dataDirectory: URL?, sshKeysFile: URL = PhoneSSHCleanup.defaultFile()) {
        self.store = store; self.dataDirectory = dataDirectory; self.sshKeysFile = sshKeysFile
        if let dataDirectory {
            let configuration = PhoneLinkController.Configuration(
                dataDirectory: dataDirectory, executable: Bundle.main.url(forAuxiliaryExecutable: "noon-phone-gateway"),
                defaultRelays: Self.defaultRelays)
            adopt(PhoneLinkController(configuration: configuration, book: PhoneLinkBook()))
        }
    }

    private func adopt(_ link: PhoneLinkController) {
        self.link = link
        link.connectedPhones = { [weak self] in self?.connectedPhones ?? [] }
        link.tellRelays = { [weak self] phones, new in
            guard let self else { return }
            for relay in self.relays.values where phones.contains(relay.phoneID) { relay.tellRelays(new) }
        }
        link.phonesChanged = { [weak self] in self?.phonesChanged() }
    }

    var socketFolder: String? { dataDirectory?.path }

    /// At launch: reads the paired phones, removes pairings never finished, serves each
    /// paired phone's socket and starts the gateway when a phone is paired.
    func start() {
        guard let dataDirectory, let socketFolder, let link else { return }
        // Lines an older Noon wrote for this data folder's phones (not another build's).
        // Off the main thread: the file can be on a slow home folder.
        let keysFile = sshKeysFile
        Task.detached(priority: .utility) {
            do { try PhoneSSHCleanup.removeLines(from: keysFile, socketFolder: socketFolder) }
            catch { NSLog("Noon couldn't remove Noon for iPhone's SSH lines: %@", error.localizedDescription) }
        }
        sockets = PhoneSockets(folder: socketFolder) { [weak self] connection, phoneID in
            Task { @MainActor in self?.accept(connection, phoneID: phoneID) }
        }
        push = PhonePushService(folder: dataDirectory)
        push?.onProblem = { [weak self] in self?.pushProblem = $0 }
        // PH15: whose size a task's terminal has changed; the phones that have it open hear it.
        store?.terminalRegistry.onSizeChanged = { [weak self] id in self?.relays.values.forEach { $0.sizeChanged(id) } }
        // `phonesChanged` serves the phones' sockets, and drops the notifications of phones
        // no longer paired, only once the list is read (PH17).
        link.loadAndStart()
        // The Mac is going to sleep: connected phones hear it before the link drops.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relays.values.forEach { $0.bye(.sleep) } }
        }
        // Awake again: a phone whose link survived the sleep forgets that `bye`.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.link?.woke(); self?.relays.values.forEach { $0.back() } }
        }
    }

    /// Noon is quitting: each connected phone hears `bye` first (its socket closes once
    /// that's written), then the gateway stops, still delivering them (PH12).
    func stop() {
        for relay in relays.values { relay.bye(.quit) }
        for connection in connections.values { connection.closeAfterSending() }
        keepAwake.stop()
        for observer in [sleepObserver, wakeObserver].compactMap({ $0 }) {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        sleepObserver = nil; wakeObserver = nil
        link?.stop()
        sockets?.stop()
        tick?.invalidate(); tick = nil
    }

    private func updateKeepAwake() {
        keepAwake.phonePaired = phones.contains(where: \.canConnect)
    }

    // MARK: Pairing

    /// Picks the relay if no phone depends on it yet, starts the gateway, opens a
    /// pairing and shows its code. The code carries no key: the phone makes its own.
    func beginPairing() {
        guard let link else { renderProblem = "Noon’s data folder isn’t available."; return }
        link.beginPairing(macName: Self.macName())
    }

    /// The sheet closed: a pairing no phone used is taken out again.
    func cancelPairing() { link?.cancelPairing() }

    func dismissPaired() { link?.dismissPaired() }

    func setRelays(custom: PhoneRelays?) { link?.setRelays(custom: custom) }

    /// Off-screen renders only (scripts/render_screens.swift): the sheet's and the
    /// pane's states from made-up data, with no gateway started and nothing written.
    func showForRender(pairing: PhoneLinkPairing?, paired: PairedPhone?, phones: [PairedPhone] = [],
                       relays: PhoneRelays? = nil, custom: Bool = false, relayStates: [String: Bool] = [:], preparing: Bool = false) {
        let book = PhoneLinkBook(phones: phones, relay: relays?.main, spare: relays?.spare, customRelay: custom ? relays?.main : nil)
        let configuration = PhoneLinkController.Configuration(dataDirectory: FileManager.default.temporaryDirectory, executable: nil)
        let link = self.link ?? PhoneLinkController(configuration: configuration, book: book)
        if self.link == nil { adopt(link) }
        link.showForRender(book: book, pairing: pairing, paired: paired, relayStates: relayStates, preparing: preparing)
    }

    /// Forgets the phone and closes its connections (the gateway drops it).
    func remove(_ id: String) {
        guard let link, phones.contains(where: { $0.id == id }) else { return }
        link.remove(id)
        for relay in relays.values where relay.phoneID == id {
            relay.refuse("This phone was removed in Noon’s Settings on the Mac.", .removed)
        }
    }

    // MARK: Connections

    private func phonesChanged() {
        push?.keep(Set(phones.map(\.id)))
        serveSockets()
        updateKeepAwake()
        // A phone that must pair again, or one removed, has no business connected.
        let allowed = Set(phones.filter { $0.confirmed && $0.needsPairing != true }.map(\.id))
            .union(phones.filter { !$0.confirmed }.map(\.id))
        for relay in relays.values where !allowed.contains(relay.phoneID) {
            relay.refuse("This phone must pair again in Noon’s Settings on the Mac.", .notPaired)
        }
    }

    /// One socket per paired phone (and one for a pairing open), none for a phone gone.
    private func serveSockets() {
        guard let sockets else { return }
        sockets.serve(Set(phones.map(\.id)))
        socketProblem = sockets.problem
        if phones.isEmpty { tick?.invalidate(); tick = nil; keepAwake.phoneListening = false }
        else if tick == nil {
            tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.onTick() }
            }
        }
    }

    private func accept(_ connection: PhoneSocketConnection, phoneID: String) {
        let id = connection.id
        let relay = PhoneRelay(connectionID: id, phoneID: phoneID, host: self,
                               send: { connection.send($0) }, close: { connection.closeAfterSending() },
                               drained: { await connection.drained() })
        relays[id] = relay
        connections[id] = connection
        // By number: a connection holding itself was never freed.
        connection.onLine = { [weak self] line in
            Task { @MainActor in self?.relays[id]?.receive(line) }
        }
        connection.onClose = { [weak self] in
            Task { @MainActor in self?.closed(id) }
        }
        connection.start()
    }

    private func closed(_ id: Int) {
        relays.removeValue(forKey: id)?.stop(lost: true)
        connections.removeValue(forKey: id)
        connectedPhones = Set(relays.values.map(\.phoneID))
    }

    private func onTick() {
        ticks += 1
        for relay in relays.values {
            // A phone that went away without closing still holds its terminal's size.
            if relay.letGoIfQuiet(after: Self.silenceLimit) { continue }
            relay.refreshTasks()
            if ticks % 10 == 0 { relay.ping() }
        }
        lookForNotifications()
        updateListening()
        // Plugged in or unplugged since the last look.
        if ticks % 10 == 0 {
            // PH21: a socket that failed or is gone, a gateway stuck away from its relay.
            sockets?.look()
            if socketProblem != sockets?.problem { socketProblem = sockets?.problem }
            link?.look(network: NetworkPath.shared.available)
            keepAwake.update()
            if keepAwake.waitingForPower != shownWaitingForPower {
                shownWaitingForPower = keepAwake.waitingForPower
                objectWillChange.send()
            }
        }
    }

    /// PH21: at once when a phone connects: macOS slows the tick of an app nobody uses.
    private func updateListening() {
        let listening = !connectedPhones.isEmpty || push?.isWanted == true
        if keepAwake.phoneListening != listening { keepAwake.phoneListening = listening }
    }

    /// PN1: what the phones that asked are told while their app is closed.
    private func lookForNotifications() {
        // Before this Mac's first snapshot no task is known, which isn't "all done".
        guard let store, let push, store.local.snapshot != nil else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        push.look(.init(sessions: store.liveSessions, tasks: phoneTasks(), mac: Self.macName(), connected: connectedPhones,
                        present: NSApp.isActive && idle < 60,
                        titles: UserDefaults.standard.object(forKey: AgentNotificationService.titlesKey) as? Bool ?? true))
    }

    // MARK: This Mac

    static func macName() -> String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
    }
}

// MARK: - What the relay asks of the app

extension PhoneBridge: PhoneRelayHost {
    var phoneMacName: String { Self.macName() }

    func phoneTasks() -> [PhoneTask] {
        guard let store else { return [] }
        let tasks = store.liveSessions.filter { !$0.isArchived }.map { session -> PhoneTask in
            let connection = store.connection(forSession: session.id)
            let project = connection?.snapshot?.projects.first { $0.id == session.projectID }?.name ?? ""
            let computer = connection?.endpoint.hostID.map { store.hostAliases[$0] ?? $0 } ?? "This Mac"
            return PhoneTask(id: session.id, title: session.headline, project: project, computer: computer,
                             agent: session.provider, status: session.statusLabel, waiting: session.awaitsUser,
                             working: session.isWorking, running: session.state == .running)
        }
        return PhoneTask.ordered(tasks)
    }

    func phoneLink(for sessionID: String) -> (any PhoneTerminalLink)? {
        guard let store, let connection = store.connection(forSession: sessionID), connection.ready,
              let client = connection.client else { return nil }
        return RuntimePhoneLink(client: client, sessionID: sessionID)
    }

    func phoneTaskIsActive(_ sessionID: String) -> Bool { store?.record(sessionID)?.state.isActive ?? false }

    func phoneIsPaired(_ phoneID: String) -> Bool { phones.contains { $0.id == phoneID } }

    func phoneDidConnect(phoneID: String, device: String, connectionID: Int) {
        // The same phone again: its older connections are stale (they still hold sizes).
        for (id, relay) in relays where id != connectionID && relay.phoneID == phoneID {
            relay.replaced()
        }
        link?.seen(id: phoneID, device: device)
        connectedPhones = Set(relays.values.map(\.phoneID))
        updateListening()
    }

    func phoneRelaysToTell(phoneID: String) -> PhoneRelays? { link?.relaysToTell(phone: phoneID) }

    func phoneHeardRelays(phoneID: String, _ relays: PhoneRelays) { link?.phoneHeardRelays(phone: phoneID, relays) }

    func phoneWantsPush(phoneID: String, _ registration: PhonePushRegistration) { push?.register(phoneID, registration) }

    func phoneUsesSize(_ sessionID: String, phoneID: String, connection: Int, grid: TerminalGrid, take: Bool) {
        let phone = phones.first { $0.id == phoneID }
        store?.terminalRegistry.phoneUses(sessionID: sessionID, connection: connection, phone: phoneID,
                                          name: phone?.name ?? "iPhone", grid: grid, take: take)
    }
    func phoneLeavesSize(_ sessionID: String, connection: Int, lost: Bool) {
        store?.terminalRegistry.phoneLeft(sessionID: sessionID, connection: connection, after: lost ? PhoneRelay.sizeKept : nil)
    }
    func phoneSize(_ sessionID: String) -> (grid: TerminalGrid, connection: Int?)? {
        store?.terminalRegistry.phoneSize(sessionID: sessionID)
    }
}

/// A task's terminal through the runtime that owns it: the requests the Mac's own
/// terminal view makes (`RuntimeTerminalTransport`).
struct RuntimePhoneLink: PhoneTerminalLink {
    let client: RuntimeClient
    let sessionID: String

    func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage {
        var params: [String: JSONValue] = ["id": .string(sessionID), "after": .number(Double(after))]
        let waits = wait ? await client.supportsOutputWait() : false
        if waits { params["wait_ms"] = .number(2000) }
        let page = try await client.request("session.output", params: .object(params), timeout: waits ? 17 : 15, as: OutputPage.self)
        return try PhoneOutputPage(page)
    }

    func input(_ bytes: Data) async throws {
        _ = try await client.request("session.input", params: .object(["id": .string(sessionID), "data": .string(bytes.base64EncodedString())]))
    }

    func resize(columns: Int, rows: Int) async throws {
        _ = try await client.request("session.resize", params: .object([
            "id": .string(sessionID), "cols": .number(Double(columns)), "rows": .number(Double(rows)),
        ]))
    }
}
