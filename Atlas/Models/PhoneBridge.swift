import AtlasCore
import CryptoKit
import Darwin
import Foundation
import SystemConfiguration

// PH2, PH3: Noon for iPhone's side on the Mac (docs/PHONE.md). A paired phone reaches
// this Mac's SSH server; its key's forced command joins the channel to that phone's own
// socket in Noon's data folder (`phone-<id>.sock`), which this bridge serves while the
// phone is paired. Each connection gets a `PhoneRelay`: the Agents list's tasks, and
// the terminal it opens.

/// A phone paired with this Mac, as Settings lists it.
struct PairedPhone: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    let pairedAt: Date
    var lastSeen: Date?
    /// False until the phone's first connection replaced the QR code's key with its own
    /// (`rekey`); a pairing never finished is removed.
    var confirmed: Bool
}

@MainActor
final class PhoneBridge: ObservableObject {
    @Published private(set) var phones: [PairedPhone] = []
    /// The pairing the sheet shows, until its phone connects or the sheet closes.
    @Published private(set) var pairing: PhonePairing?
    /// The phone that just finished pairing (the sheet says so).
    @Published private(set) var justPaired: PairedPhone?
    @Published private(set) var connectedPhones: Set<String> = []
    /// Whether this Mac's SSH server answers (System Settings → Sharing → Remote Login).
    @Published private(set) var remoteLogin: Bool?
    @Published var problem: String?

    private weak var store: AtlasStore?
    private let dataDirectory: URL?
    private let keysFile: URL
    private var servers: [String: PhoneSocketServer] = [:]
    private var relays: [Int: PhoneRelay] = [:]
    private var connections: [Int: PhoneSocketConnection] = [:]
    private var tick: Timer?
    private var ticks = 0
    private var pairingExpiry: Task<Void, Never>?
    /// How long a QR code's key works if no phone connects with it.
    static let pairingLifetime: Duration = .seconds(600)
    /// The phone pings every 10 s; this long without a line and its connection closes.
    static let silenceLimit: Duration = .seconds(30)

    init(store: AtlasStore, dataDirectory: URL?, keysFile: URL = PhoneAuthorizedKeys.defaultFile()) {
        self.store = store; self.dataDirectory = dataDirectory; self.keysFile = keysFile
    }

    var socketFolder: String? { dataDirectory?.path }
    private func socketPath(_ phoneID: String) -> String? {
        socketFolder.map { PhoneAuthorizedKeys.socketPath(folder: $0, phoneID: phoneID) }
    }
    private var phonesFile: URL? { dataDirectory?.appendingPathComponent("phones-v1.json") }

    /// At launch: reads the paired phones, removes pairings never finished, and serves
    /// the socket when a phone is paired.
    func start() {
        guard let phonesFile, let socketFolder else { return }
        if let data = try? Data(contentsOf: phonesFile), let saved = try? JSONDecoder().decode([PairedPhone].self, from: data) {
            phones = saved
        }
        // Only this build's lines (their command leads to its own socket): another Noon
        // build's phones aren't this one's to list or remove.
        let keyIDs = (try? PhoneAuthorizedKeys.phoneIDs(in: keysFile, socketFolder: socketFolder)) ?? []
        for phone in phones where !phone.confirmed { try? PhoneAuthorizedKeys.remove(phoneID: phone.id, from: keysFile) }
        // A line whose phone Noon forgot still lists, so it can be removed.
        phones = phones.filter { $0.confirmed && keyIDs.contains($0.id) }
        for id in keyIDs where !phones.contains(where: { $0.id == id }) {
            phones.append(PairedPhone(id: id, name: "iPhone", pairedAt: Date(), lastSeen: nil, confirmed: true))
        }
        save()
        updateServer()
        checkRemoteLogin()
    }

    func stop() {
        for connection in connections.values { connection.close() }
        for server in servers.values { server.stop() }
        servers = [:]
        tick?.invalidate(); tick = nil
    }

    // MARK: Pairing

    /// Makes the phone's key, lets it in through `authorized_keys`, and returns what the
    /// QR code carries. The private key isn't kept here.
    func beginPairing() {
        cancelPairing()
        problem = nil; justPaired = nil
        do {
            guard socketFolder != nil else { throw PhoneAuthorizedKeys.Failure("Noon’s data folder isn’t available.") }
            guard let hostKey = Self.hostKey() else {
                throw PhoneAuthorizedKeys.Failure("Turn on Remote Login in System Settings → General → Sharing, then try again.")
            }
            let hosts = Self.addresses()
            guard !hosts.isEmpty else { throw PhoneAuthorizedKeys.Failure("This Mac isn’t on a network.") }
            let key = Curve25519.Signing.PrivateKey()
            let id = Self.newID()
            let line = try PhoneAuthorizedKeys.line(publicKey: SSHPublicKeyText.ed25519(key.publicKey.rawRepresentation),
                                                    phoneID: id, socketPath: socketPath(id)!)
            try PhoneAuthorizedKeys.add(line, phoneID: id, to: keysFile)
            phones.append(PairedPhone(id: id, name: "iPhone", pairedAt: Date(), lastSeen: nil, confirmed: false))
            save()
            updateServer()
            pairing = PhonePairing(id: id, mac: Self.macName(), user: NSUserName(), hosts: hosts, hostKey: hostKey,
                                   key: key.rawRepresentation.base64EncodedString())
            pairingExpiry = Task { [weak self] in
                try? await Task.sleep(for: Self.pairingLifetime)
                guard !Task.isCancelled else { return }
                self?.cancelPairing()
            }
        } catch {
            problem = error.localizedDescription
        }
        checkRemoteLogin()
    }

    /// The sheet closed: a key no phone used is taken out again.
    func cancelPairing() {
        pairingExpiry?.cancel(); pairingExpiry = nil
        guard let pairing else { return }
        self.pairing = nil
        if let phone = phones.first(where: { $0.id == pairing.id }), !phone.confirmed { remove(phone.id) }
    }

    func dismissPaired() { justPaired = nil }

    /// Off-screen renders only (scripts/render_screens.swift): the sheet's states from
    /// made-up data, with nothing written to `authorized_keys`.
    func showForRender(pairing: PhonePairing?, paired: PairedPhone?, phones: [PairedPhone] = [], remoteLogin: Bool? = nil) {
        self.pairing = pairing; justPaired = paired; self.phones = phones; self.remoteLogin = remoteLogin
    }

    /// Takes the phone's key out of `authorized_keys` and closes its connections.
    func remove(_ id: String) {
        do { try PhoneAuthorizedKeys.remove(phoneID: id, from: keysFile) }
        catch { problem = error.localizedDescription; return }
        phones.removeAll { $0.id == id }
        save()
        for (connectionID, relay) in relays where relay.phoneID == id {
            relay.refuse("This phone was removed in Noon’s Settings on the Mac.")
            connections[connectionID]?.close()
        }
        updateServer()
    }

    func checkRemoteLogin() {
        Task.detached {
            let answers = Self.sshAnswers()
            await MainActor.run { [weak self] in self?.remoteLogin = answers }
        }
    }

    // MARK: Connections

    /// One socket per paired phone, and none for a phone no longer paired.
    private func updateServer() {
        let wanted = Set(phones.map(\.id))
        for (id, server) in servers where !wanted.contains(id) { server.stop(); servers[id] = nil }
        for id in wanted where servers[id] == nil {
            guard let path = socketPath(id) else { continue }
            let server = PhoneSocketServer(path: path)
            server.onConnect = { [weak self] connection in
                Task { @MainActor in self?.accept(connection, phoneID: id) }
            }
            do { try server.start(); servers[id] = server }
            catch { problem = error.localizedDescription }
        }
        if servers.isEmpty { tick?.invalidate(); tick = nil }
        else if tick == nil {
            tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.onTick() }
            }
        }
    }

    private func accept(_ connection: PhoneSocketConnection, phoneID: String) {
        let relay = PhoneRelay(connectionID: connection.id, phoneID: phoneID, host: self,
                               send: { connection.send($0) }, close: { connection.close() })
        relays[connection.id] = relay
        connections[connection.id] = connection
        connection.onLine = { [weak self] line in
            Task { @MainActor in self?.relays[connection.id]?.receive(line) }
        }
        connection.onClose = { [weak self] in
            Task { @MainActor in self?.closed(connection.id) }
        }
        connection.start()
    }

    private func closed(_ id: Int) {
        relays.removeValue(forKey: id)?.stop()
        connections.removeValue(forKey: id)
        connectedPhones = Set(relays.values.map(\.phoneID))
    }

    private func onTick() {
        ticks += 1
        for (id, relay) in relays {
            // A phone that went away without closing (a network change, the app
            // suspended) still holds its terminal's size: let it go.
            if relay.lastHeard.duration(to: .now) > Self.silenceLimit {
                relay.refuse("Noon didn’t hear from this phone.")
                connections[id]?.close()
                continue
            }
            relay.refreshTasks()
            if ticks % 10 == 0 { relay.ping() }
        }
    }

    private func save() {
        guard let phonesFile, let data = try? JSONEncoder().encode(phones) else { return }
        try? data.write(to: phonesFile, options: [.atomic])
    }

    // MARK: This Mac

    private static func newID() -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return String((0..<12).map { _ in alphabet.randomElement()! })
    }

    static func macName() -> String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
    }

    /// This Mac's SSH host key (the Ed25519 one), as the phone pins it.
    static func hostKey(path: String = "/etc/ssh/ssh_host_ed25519_key.pub") -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count >= 2, parts[0] == "ssh-ed25519" else { return nil }
        return "\(parts[0]) \(parts[1])"
    }

    /// Where the phone can find this Mac, most useful first: Tailscale's addresses
    /// (100.64.0.0/10, reachable from anywhere on the tailnet), then the Mac's
    /// `.local` name and its local network addresses.
    static func addresses() -> [String] {
        var tailscale: [String] = [], local: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            let octets = text.split(separator: ".").compactMap { Int($0) }
            guard octets.count == 4 else { continue }
            if octets[0] == 100 && (64...127).contains(octets[1]) { tailscale.append(text) }
            else if octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 172 && (16...31).contains(octets[1])) {
                local.append(text)
            }
        }
        var names: [String] = []
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty { names.append("\(name).local") }
        var seen = Set<String>()
        return (tailscale + names + local).filter { seen.insert($0).inserted }
    }

    /// Whether something answers on port 22 here; nil-free and quick (a local connect).
    nonisolated static func sshAnswers() -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(22).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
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
            relay.refuse("This phone connected again.")
            connections[id]?.close()
        }
        guard let index = phones.firstIndex(where: { $0.id == phoneID }) else { return }
        phones[index].lastSeen = Date()
        if !device.isEmpty { phones[index].name = device }
        save()
        connectedPhones = Set(relays.values.map(\.phoneID))
    }

    func phoneRekey(phoneID: String, publicKey: String) -> String? {
        guard let index = phones.firstIndex(where: { $0.id == phoneID }) else { return "This phone isn’t paired." }
        // Only once, while pairing: afterwards the phone's key stays as it is.
        guard !phones[index].confirmed else { return "This phone is already paired. Pair it again in Noon’s Settings to change its key." }
        do {
            guard let path = socketPath(phoneID) else { throw PhoneAuthorizedKeys.Failure("Noon’s data folder isn’t available.") }
            let line = try PhoneAuthorizedKeys.line(publicKey: publicKey, phoneID: phoneID, socketPath: path)
            try PhoneAuthorizedKeys.add(line, phoneID: phoneID, to: keysFile)
        } catch { return error.localizedDescription }
        phones[index].confirmed = true
        save()
        if pairing?.id == phoneID {
            pairingExpiry?.cancel(); pairingExpiry = nil
            pairing = nil
            justPaired = phones[index]
        }
        return nil
    }

    func phoneHoldSize(_ sessionID: String) { store?.terminalRegistry.holdSize(sessionID: sessionID) }
    func phoneReleaseSize(_ sessionID: String) { store?.terminalRegistry.releaseSize(sessionID: sessionID) }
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
