import Foundation
import SwiftTerm
import Testing
import AtlasCore
@testable import AtlasTerminal

@Suite(.serialized) @MainActor struct SSHConsoleTests {
    @Test func cancellingAnEpisodeDiscardsItsQueuedAuthenticationInput() async throws {
        let console = SSHAuthenticationConsole()
        let coordinator = SSHAuthenticationView(console: console).makeCoordinator()
        let view = TerminalView(frame: .zero)
        var observed: [String] = []
        var release: CheckedContinuation<Void, Never>?
        console.onInput = { bytes in
            let text = String(decoding: bytes, as: UTF8.self); observed.append(text)
            if text == "first" { await withCheckedContinuation { release = $0 } }
        }
        coordinator.send(source: view, data: ArraySlice("first".utf8))
        let deadline = Date().addingTimeInterval(3)
        while release == nil { if Date() >= deadline { throw RuntimeFailure("Console input did not start") }; await Task.yield() }
        coordinator.send(source: view, data: ArraySlice("stale-secret".utf8))
        console.clearInput()
        coordinator.send(source: view, data: ArraySlice("new".utf8))
        while !observed.contains("new") { if Date() >= deadline { release?.resume(); throw RuntimeFailure("New console episode did not receive input") }; await Task.yield() }
        release?.resume(); release = nil
        for _ in 0..<10 { await Task.yield() }
        #expect(observed == ["first", "new"])
        console.clear()
    }
}
