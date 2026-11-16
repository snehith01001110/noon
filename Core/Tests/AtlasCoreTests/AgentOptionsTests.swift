import Foundation
import Testing
@testable import AtlasCore

struct AgentOptionsTests {
    @Test func eachModeMapsToTheAgentsOwnOptions() throws {
        #expect(try AgentOptions(model: "opus", mode: .plan).arguments(agent: "Claude Code") == ["--model", "opus", "--permission-mode", "plan"])
        #expect(try AgentOptions(mode: .work).arguments(agent: "Claude Code") == ["--permission-mode", "auto"])
        #expect(try AgentOptions(mode: .ask).arguments(agent: "Codex") == ["--sandbox", "read-only", "--ask-for-approval", "on-request"])
        #expect(try AgentOptions(mode: .plan).arguments(agent: "Codex") == ["--sandbox", "read-only", "--ask-for-approval", "never"])
        #expect(try AgentOptions(model: "gpt-5", mode: .work).arguments(agent: "Codex")
                == ["--model", "gpt-5", "--sandbox", "workspace-write", "--ask-for-approval", "never"])
        // None of Noon's modes turns an agent's safeguards off.
        for mode in AgentMode.allCases {
            for agent in ["Claude Code", "Codex"] {
                let words = AgentOptions.modeArguments(agent: agent, mode: mode)
                #expect(!words.contains { ["bypassPermissions", "dontAsk", "danger-full-access"].contains($0) })
            }
        }
        #expect(try AgentOptions().arguments(agent: "Claude Code").isEmpty && AgentOptions().isDefault)
    }

    @Test func otherOptionsSplitLikeAShellAndNoonsOwnAreRefused() throws {
        #expect(try AgentOptions.words(#"--verbose -c 'model_reasoning_effort="high"' "two words" a\ b"#)
                == ["--verbose", "-c", #"model_reasoning_effort="high""#, "two words", "a b"])
        #expect(throws: (any Error).self) { try AgentOptions.words("'unclosed") }
        for owned in ["--plugin-dir /x", "--session-id=1", "--resume", "--", "-c hooks.Stop=[]", "--config mcp_servers.noon.x=1", "--add-dir /x",
                      "-c=hooks.Stop=[]", "-chooks.Stop=[]", "--config=projects={}"] {
            #expect(throws: (any Error).self, "\(owned)") { try AgentOptions(other: owned).arguments(agent: "Codex") }
        }
        for owned in ["-c", "-r abc", "--continue", "-r"] {
            #expect(throws: (any Error).self, "\(owned)") { try AgentOptions(other: owned).arguments(agent: "Claude Code") }
        }
        // A Codex configuration Noon doesn't set passes.
        #expect(try AgentOptions(other: #"-c model_reasoning_effort="high""#).arguments(agent: "Codex").count == 2)
        // Reachable on purpose, through Other options only.
        #expect(try AgentOptions(other: "--dangerously-skip-permissions").arguments(agent: "Claude Code") == ["--dangerously-skip-permissions"])
    }
}
