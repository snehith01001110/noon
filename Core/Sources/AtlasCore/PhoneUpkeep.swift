import Combine
import Foundation
import ServiceManagement

// PH21: what the Mac looks after by itself so a paired phone keeps finding it: the
// phones' sockets, a gateway that can't get back to its relay, and Noon being open at all.

/// The sockets the gateway joins paired phones to, one each. One that couldn't be made,
/// or whose file is gone from the data folder, is made again at the next `look()`.
@MainActor public final class PhoneSockets {
    private let folder: String
    private let onConnect: @Sendable (PhoneSocketConnection, String) -> Void
    private var servers: [String: PhoneSocketServer] = [:]
    private var wanted: Set<String> = []
    /// Why a phone has no socket, while one hasn't.
    public private(set) var problem: String?

    /// `onConnect` gets each accepted connection and its phone's ID, on the socket's queue.
    public init(folder: String, onConnect: @escaping @Sendable (PhoneSocketConnection, String) -> Void) {
        self.folder = folder; self.onConnect = onConnect
    }

    /// The phones to serve, and no other.
    public func serve(_ phones: Set<String>) {
        wanted = phones
        for (id, server) in servers where !phones.contains(id) { server.stop(); servers[id] = nil }
        look()
    }

    public func look() {
        problem = nil
        for id in wanted.sorted() where servers[id]?.isServed != true {
            servers.removeValue(forKey: id)?.stop()
            let server = PhoneSocketServer(path: PhoneSocketServer.path(folder: folder, phoneID: id))
            server.onConnect = { [onConnect] in onConnect($0, id) }
            do { try server.start(); servers[id] = server }
            catch { problem = error.localizedDescription }
        }
    }

    public func stop() { serve([]) }
}

/// When to start the gateway again because it doesn't work by itself (away from its relay,
/// or not answering) though the Mac has a network: after a minute, or 20 s within a minute of waking. While
/// that doesn't help (the relay itself is down), each wait is twice the last, to 15 min.
struct GatewayWatch {
    private var since: ContinuousClock.Instant?
    private var woke: ContinuousClock.Instant?
    private var tries = 0

    /// The gateway was started for another reason (another relay).
    mutating func startedNew() { since = nil }

    mutating func wokeUp(at now: ContinuousClock.Instant) { woke = now; since = nil; tries = 0 }

    /// `inUse`: a phone is connected or pairing, which a new gateway would cut off.
    mutating func shouldRestart(reached: Bool, network: Bool, inUse: Bool, at now: ContinuousClock.Instant) -> Bool {
        if reached { tries = 0 }
        guard !reached, network, !inUse else { since = nil; return false }
        guard let since else { since = now; return false }
        let justWoke = woke.map { $0.duration(to: now) < .seconds(60) } ?? false
        let limit: Duration = tries == 0 && justWoke ? .seconds(20) : .seconds(min(60 << min(tries, 4), 900))
        guard since.duration(to: now) >= limit else { return false }
        tries += 1
        self.since = now
        return true
    }
}

/// macOS's login items, for this app; tests stand in for it.
public protocol LoginItem {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}
extension SMAppService: LoginItem {}

/// "Open Noon when you log in": off until the user turns it on. macOS keeps the choice, and
/// the user can change it in System Settings, so it's read again, never remembered.
@MainActor public final class OpenAtLogin: ObservableObject {
    @Published public private(set) var on = false
    /// Turned on here and not yet allowed in System Settings.
    @Published public private(set) var needsApproval = false
    @Published public private(set) var problem: String?
    private let item: any LoginItem

    public init(item: any LoginItem = SMAppService.mainApp) { self.item = item; look() }

    public func look() {
        let status = item.status
        on = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }

    public func set(_ wanted: Bool) {
        problem = nil
        do { if wanted { try item.register() } else { try item.unregister() } }
        catch { problem = "macOS didn’t change it: \(error.localizedDescription)" }
        look()
        // Registering what the user once turned off throws, and only they can allow it.
        if needsApproval || on == wanted { problem = nil }
    }
}
