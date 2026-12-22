import Foundation
import Network

/// PH12: whether this phone has a network path at all, so "this iPhone isn't connected"
/// is told apart from the Mac or its relay not answering. PH20: and when it changes, so
/// the phone looks for its Mac again at once. PH21: the Mac's own, so its gateway isn't
/// blamed for having no network (this file is Core's, linked into NoonPhoneKit).
public final class NetworkPath: @unchecked Sendable {
    public static let shared = NetworkPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    // Until the first update, assume a network: never blame the phone on a guess.
    private var satisfied = true
    private var seen: [String]?
    private var observers: [@Sendable () -> Void] = []

    /// Called, on any thread, after each change: a network gone, back, or another one.
    public func observe(_ observer: @escaping @Sendable () -> Void) { lock.withLock { observers.append(observer) } }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            // iOS reports more than that (a network becoming "expensive", say).
            let now = ["\(path.status)"] + path.availableInterfaces.map(\.name) + path.gateways.map { "\($0)" }
            let observers = self.lock.withLock { () -> [@Sendable () -> Void] in
                self.satisfied = path.status == .satisfied
                // The first report is what the first dial already uses.
                defer { self.seen = now }
                return self.seen == nil || self.seen == now ? [] : self.observers
            }
            for observer in observers { observer() }
        }
        monitor.start(queue: DispatchQueue(label: "dev.thenoonlight.noon.network-path"))
    }

    public var available: Bool { lock.withLock { satisfied } }
}
