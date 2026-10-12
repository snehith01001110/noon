import AtlasCore
import Darwin
import Foundation

/// Run with standard input closed: the client must still give the helper a real stdin.
@main struct LayoutHelperClosedStdin {
    static func main() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard fcntl(0, F_GETFD) == -1 else { fatalError("run this with fd 0 closed (0<&-)") }
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        let client = LayoutHelperClient(configuration: .init(executable: URL(fileURLWithPath: environment["ATLAS_LAYOUT_HELPER"]!),
                                                             bundle: URL(fileURLWithPath: environment["ATLAS_LAYOUT_ELK"]!)))
        defer { client.shutdown() }
        let geometry = try await client.layout(SceneLayoutInput.decode(Data(contentsOf: fixture)))
        guard geometry.viewKey.engineID == LayoutHelperProtocol.engineID else { fatalError("unexpected engine") }
        print("Layout helper works with the host's stdin closed")
    }
}
