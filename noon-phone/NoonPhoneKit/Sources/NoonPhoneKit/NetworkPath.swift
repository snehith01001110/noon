import Foundation
import Network

/// PH12: whether this phone has a network path at all, so "this iPhone isn't connected"
/// is told apart from the Mac or its relay not answering.
public final class NetworkPath: @unchecked Sendable {
    public static let shared = NetworkPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    // Until the first update, assume a network: never blame the phone on a guess.
    private var satisfied = true

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.satisfied = path.status == .satisfied }
        }
        monitor.start(queue: DispatchQueue(label: "dev.thenoonlight.noon.network-path"))
    }

    public var available: Bool { lock.withLock { satisfied } }
}
