import Foundation

/// MG11: a computer that has more work than its cores can do, from the snapshot's
/// `machine_load` (absent while it isn't, and from runtimes before it).
public struct MachineLoad: Decodable, Equatable, Sendable {
    public let load: Double; public let cores: Int
    public init(load: Double, cores: Int) { self.load = load; self.cores = cores }

    /// The status bar's words; `host` is nil for this Mac.
    public func title(host: String?) -> String {
        let load = "\(Int(load.rounded())) on \(cores) cores"
        return host.map { "\($0): load \(load)" } ?? "Load \(load)"
    }

    public func help(host: String?) -> String {
        "\(host ?? "This Mac") has more work than its cores can do. Builds and tests take longer, and tests with time limits may fail. Noon doesn’t pause anything."
    }
}
