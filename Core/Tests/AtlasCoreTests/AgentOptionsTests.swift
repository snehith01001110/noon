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

    @Test func effortMapsToEachAgentsOwnOptionAfterTheModeAndBeforeOtherOptions() throws {
        #expect(try AgentOptions(model: "opus", mode: .plan, effort: "xhigh", other: "--verbose").arguments(agent: "Claude Code")
                == ["--model", "opus", "--permission-mode", "plan", "--effort", "xhigh", "--verbose"])
        #expect(try AgentOptions(mode: .ask, effort: "high").arguments(agent: "Codex")
                == ["--sandbox", "read-only", "--ask-for-approval", "on-request", "-c", #"model_reasoning_effort="high""#])
        #expect(AgentOptions.effortLevels(agent: "Claude Code") == ["low", "medium", "high", "xhigh", "max"])
        #expect(AgentOptions.effortLevels(agent: "Codex") == AgentOptions.effortLevels(agent: "Claude Code"))
        #expect(AgentOptions.effortLevels(agent: "Gemini CLI").isEmpty)
        // An effort-only choice is remembered (not the default); blank is the default.
        #expect(!AgentOptions(effort: "low").isDefault)
        #expect(AgentOptions(effort: "").isDefault)
        #expect(try AgentOptions(effort: " ").arguments(agent: "Codex").isEmpty)
    }

    @Test func aRememberedChoiceFromBeforeEffortStillDecodes() throws {
        let saved = Data(#"{"model":"opus","mode":"plan","other":"--verbose"}"#.utf8)
        let options = try JSONDecoder().decode(AgentOptions.self, from: saved)
        #expect(options == AgentOptions(model: "opus", mode: .plan, other: "--verbose") && options.effort == nil)
        let round = try JSONDecoder().decode(AgentOptions.self, from: JSONEncoder().encode(AgentOptions(effort: "max")))
        #expect(round.effort == "max")
    }

    @Test func effortChosenTwiceIsRefusedAndEffortOnlyInOtherOptionsPasses() throws {
        for twice in ["--effort high", "--effort=high", "--verbose --effort low"] {
            #expect(throws: (any Error).self, "\(twice)") { try AgentOptions(effort: "max", other: twice).arguments(agent: "Claude Code") }
            #expect(try AgentOptions(other: twice).arguments(agent: "Claude Code").contains { $0.hasPrefix("--effort") })
        }
        for twice in [#"-c model_reasoning_effort="high""#, #"-c=model_reasoning_effort="high""#, #"-cmodel_reasoning_effort="high""#,
                      #"--config model_reasoning_effort="high""#, #"--config=model_reasoning_effort="high""#,
                      #"-c 'model_reasoning_effort="high"'"#] {
            #expect(throws: (any Error).self, "\(twice)") { try AgentOptions(effort: "low", other: twice).arguments(agent: "Codex") }
            let alone = try AgentOptions(other: twice).arguments(agent: "Codex")
            #expect(alone == (try AgentOptions.words(twice)), "\(twice)")
        }
        // Another setting isn't the effort; Codex's `ultra` goes through Other options (quoted for the shell).
        #expect(try AgentOptions(effort: "low", other: "-c model_verbosity=low").arguments(agent: "Codex").count == 4)
        #expect(try AgentOptions(other: #"-c 'model_reasoning_effort="ultra"'"#).arguments(agent: "Codex")
                == ["-c", #"model_reasoning_effort="ultra""#])
        #expect(try AgentOptions(effort: "low", other: "--effort high").arguments(agent: "Codex").suffix(2) == ["--effort", "high"])
    }

    @Test func theButtonSummarisesTheChosenModelAndEffort() {
        #expect(AgentOptions(model: "opus", effort: "high").summary == "opus · high")
        #expect(AgentOptions(effort: "max").summary == "max")
        #expect(AgentOptions(model: " ", mode: .plan, other: "--verbose").summary == nil)
    }

    private func task(_ id: String, provider: String = "Claude Code", model: String? = nil, effort: String? = nil,
                      at: Int64? = nil, copyOf: String? = nil) throws -> SessionRecord {
        var fields: [String: Any] = ["id": id, "project_id": "p", "title": "t", "provider": provider, "program": "x", "args": [],
                                     "workspace": "/w", "branch": "b", "state": "running", "created_at": 1, "attention": false]
        fields["agent_model"] = model; fields["agent_effort"] = effort; fields["agent_choice_at"] = at; fields["copy_of"] = copyOf
        return try JSONDecoder().decode(SessionRecord.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test func aChangeInTheAgentsTerminalIsTakenOnceAndNeverUndoesANewerPick() throws {
        let changed = try task("a", model: "sonnet", effort: "max", at: 20)
        #expect(changed.agentModel == "sonnet" && changed.agentChoiceAt == 20)
        let quiet = try task("b"), copy = try task("c", model: "x", at: 5, copyOf: "a"), shell = try task("d", provider: "Shell", model: "x", at: 5)
        let older = try task("e", provider: "Codex", effort: "low", at: 10)
        // Newest last, so it wins; copies, other programs and quiet tasks are skipped.
        #expect(AgentTerminalChoice.unseen([changed, quiet, copy, shell, older], seen: [:]).map(\.id) == ["e", "a"])
        #expect(AgentTerminalChoice.unseen([changed], seen: ["a": AgentTerminalChoice.seen(changed)]).isEmpty)
        // Taken into the remembered options, mode and other options kept.
        let picked = AgentOptions(model: "opus", mode: .plan, effort: "high", other: "--verbose")
        #expect(AgentTerminalChoice.adopted(picked, from: changed, last: nil) == AgentOptions(model: "sonnet", mode: .plan, effort: "max", other: "--verbose"))
        // Later only the effort changes: the model seen before isn't applied again over
        // a model picked in Noon since.
        let later = try task("a", model: "sonnet", effort: "low", at: 30)
        #expect(AgentTerminalChoice.adopted(AgentOptions(model: "fable", effort: "max"), from: later, last: AgentTerminalChoice.seen(changed))
                == AgentOptions(model: "fable", effort: "low"))
        // Already the same: nothing to remember.
        #expect(AgentTerminalChoice.adopted(AgentOptions(model: "sonnet", effort: "max"), from: changed, last: nil) == nil)
        // A choice written in Other options stays the user's (and no launch is refused).
        let codex = try task("f", provider: "Codex", model: "gpt-5.4", effort: "high", at: 40)
        let written = AgentOptions(other: #"-m gpt-5.5 -c model_reasoning_effort="low""#)
        #expect(AgentTerminalChoice.adopted(written, from: codex, last: nil) == nil)
        #expect(try AgentTerminalChoice.adopted(AgentOptions(), from: codex, last: nil)?.arguments(agent: "Codex")
                == ["--model", "gpt-5.4", "-c", #"model_reasoning_effort="high""#])
        // `/model default` (the saved setting removed) is Agent's default again.
        let reset = try task("g", model: "default", at: 50)
        #expect(AgentTerminalChoice.adopted(AgentOptions(model: "opus", effort: "high"), from: reset, last: nil)
                == AgentOptions(effort: "high"))
        // At most `limit` remembered, the newest kept.
        let many = Dictionary(uniqueKeysWithValues: (0..<5).map { ("t\($0)", AgentTerminalChoice.Seen(model: nil, effort: nil, at: Int64($0))) })
        #expect(Set(AgentTerminalChoice.pruned(many, limit: 2).keys) == ["t3", "t4"])
    }
}
