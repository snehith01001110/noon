import AtlasCore
import AtlasLayoutEngine
import Darwin
import Foundation

// atlas-layout --elk <path to elk.bundled.js>
// Speaks LayoutHelperProtocol on stdin/stdout. Diagnostics go to stderr.
signal(SIGPIPE, SIG_IGN)
let arguments = CommandLine.arguments
guard arguments.count == 3, arguments[1] == "--elk" else {
    FileHandle.standardError.write(Data("usage: atlas-layout --elk <elk.bundled.js>\n".utf8))
    exit(64)
}
do {
    let source = try ELKHost.verifiedSource(at: URL(fileURLWithPath: arguments[2]), expectedSHA256: LayoutHelperProtocol.bundleSHA256)
    let host = try ELKHost(source: source)
    let hooks = ProcessInfo.processInfo.environment["ATLAS_LAYOUT_TEST_HOOKS"] == "1"
    HelperServer(host: host, hooksEnabled: hooks).run()
} catch {
    FileHandle.standardError.write(Data("atlas-layout: \(error)\n".utf8))
    exit(66)
}
