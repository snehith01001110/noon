import Foundation
import Testing
@testable import AtlasCore

/// T1: the user's terminals as `terminal.open` and `terminal.list` describe them.
struct TerminalsTests {
    @Test func aTerminalDecodesWithItsPlaceAndItsEnd() throws {
        let json = #"""
        {"terminals":[
          {"id":"term-1","root":{"project":"p1"},"folder":"/w/p","program":"/bin/zsh","pid":7,"title":"zsh · p","created_at":5,"ended":false,"exit_code":null},
          {"id":"term-2","root":{"session":"s1"},"folder":"/w/s","title":"zsh · s","ended":true,"exit_code":3},
          {"id":"term-3","root":{"later":"x"},"ended":true}
        ],"running":1,"limit":16}
        """#
        let list = try JSONDecoder().decode(UserTerminalList.self, from: Data(json.utf8))
        #expect(list.running == 1 && list.limit == 16)
        #expect(list.terminals[0] == UserTerminal(id: "term-1", root: .project("p1"), folder: "/w/p", title: "zsh · p", createdAt: 5))
        #expect(list.terminals[1].root == .session("s1") && list.terminals[1].ended && list.terminals[1].exitCode == 3)
        // A place a later runtime adds, and fields it leaves out, still decode.
        #expect(list.terminals[2].root == nil && list.terminals[2].folder == "" && list.terminals[2].exitCode == nil)
    }
}
