import Foundation
import Testing
@testable import AtlasCore

@Test func anOverloadedComputerIsSaidWithItsNumbers() throws {
    func snapshot(_ more: String) throws -> RuntimeSnapshot {
        try JSONDecoder().decode(RuntimeSnapshot.self, from: Data("{\"projects\":[],\"drafts\":[],\"sessions\":[]\(more)}".utf8))
    }
    #expect(try snapshot("").machineLoad == nil, "older runtimes say nothing")
    #expect(try snapshot(",\"machine_load\":null").machineLoad == nil)
    #expect(try snapshot(",\"machine_load\":{\"load\":\"x\"}").machineLoad == nil, "one bad field costs only itself")
    let load = try #require(try snapshot(",\"machine_load\":{\"load\":46.71,\"cores\":18}").machineLoad)
    #expect(load.title(host: nil) == "Load 47 on 18 cores")
    #expect(load.title(host: "devbox") == "devbox: load 47 on 18 cores")
    #expect(load.help(host: nil).hasPrefix("This Mac has more work"))
}
