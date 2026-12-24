import Foundation
import Testing
@testable import AtlasCore

private func providers(_ json: String) throws -> [ProviderDescriptor] {
    try JSONDecoder().decode([ProviderDescriptor].self, from: Data(json.utf8))
}

private let installed = """
[{"name":"Claude Code","program":"/u/.local/bin/claude","capabilities":["terminal","initial_prompt"],"structured_attention":true,"resume":false},
 {"name":"Codex","program":"/opt/homebrew/bin/codex","capabilities":["terminal","codex_terminal_v1","initial_prompt"],"structured_attention":false,"resume":false},
 {"name":"Shell","program":"/bin/zsh","capabilities":["terminal"],"structured_attention":false,"resume":false}]
"""

@Test func supportedAgentsGetTheirLaunchModes() throws {
    let choices = AgentLaunch.choices(providers: try providers(installed), git: GitStatus(available: true, version: "git version 2.54.0"))
    #expect(choices.map(\.name) == ["Claude Code", "Codex"])
    #expect(choices[0].mode == .claudeHooks && choices[0].available)
    #expect(choices[1].mode == .codexTerminal && choices[1].available)
    #expect(choices[1].summary.contains("Answer approvals in the terminal"))
    let hooks = try providers(installed.replacingOccurrences(of: "\"codex_terminal_v1\"", with: "\"codex_hooks_v1\",\"codex_terminal_v1\""))
    #expect(AgentLaunch.choices(providers: hooks, git: nil)[1].mode == .codexHooks)
}

@Test func codexKeepsToolsByDefaultAndRespectsBothOptOuts() {
    #expect(AgentLaunchAttempt(requested: .codexHooks, selected: .codexHooks).agentTools)
    #expect(AgentLaunchAttempt(requested: .codexTerminal, selected: .codexHooks).agentTools)
    #expect(!AgentLaunchAttempt(requested: .codexHooks, selected: .codexHooks, toolsEnabled: false).agentTools)
    #expect(!AgentLaunchAttempt(requested: .codexTerminal, selected: .codexHooks, skipCodexTools: true).agentTools)
    #expect(AgentLaunchAttempt(requested: .claudeHooks, selected: .claudeHooks, skipCodexTools: true).agentTools)
    #expect(!AgentLaunchAttempt(requested: .claudeHooks, selected: .claudeHooks, toolsEnabled: false).agentTools)
}

@Test func pendingLaunchKeepsItsIntegrationWithoutOverridingObservationOff() throws {
    let upgraded = AgentLaunchAttempt(requested: .codexTerminal, selected: .codexHooks)
    #expect(try upgraded.retryMode(for: .codexTerminal) == .codexHooks)
    // Discovery publishes the upgraded choice; the same task can still retry.
    #expect(try upgraded.retryMode(for: .codexHooks) == .codexHooks)
    for changed: AgentLaunchMode? in [nil, .claudeHooks] {
        do { _ = try upgraded.retryMode(for: changed); Issue.record("Changed observation choice was ignored") }
        catch { #expect(RuntimeClient.isAwaitingReply(error)) }
    }
    // A turn already submitted without hooks cannot gain them on a retry.
    let terminal = AgentLaunchAttempt(requested: .codexTerminal, selected: .codexTerminal)
    #expect(throws: RuntimeFailure.self) { try terminal.retryMode(for: .codexHooks) }
    #expect(try terminal.retryMode(for: .codexTerminal) == .codexTerminal)
}

@Test func codexModelChoicesComeFromTheRuntimeAndUseTheExactModelID() throws {
    let older = AgentLaunch.choices(providers: try providers(installed), git: nil)
    #expect(older[1].models.isEmpty)
    let catalog = #""models":["fixture-sol","fixture-astra"],"name":"Codex""#
    let found = try providers(installed.replacingOccurrences(of: #""name":"Codex""#, with: catalog))
    let choices = AgentLaunch.choices(providers: found, git: nil)
    #expect(choices[0].models == ["fable", "opus", "sonnet"])
    #expect(choices[1].models == ["fixture-sol", "fixture-astra"])
    let selected = try #require(choices[1].models.last)
    #expect(try AgentOptions(model: selected).arguments(agent: "Codex") == ["--model", "fixture-astra"])
}

@Test func missingOrUnsupportedAgentsSayWhatToDo() throws {
    let missing = try providers(#"[{"name":"Claude Code","program":null,"capabilities":["terminal"],"structured_attention":false,"resume":false}]"#)
    let choices = AgentLaunch.choices(providers: missing, git: nil)
    #expect(!choices[0].available && choices[0].problem!.contains("Claude Code wasn’t found") && choices[0].problem!.contains("Rescan"))
    #expect(!choices[1].available && choices[1].problem!.contains("Codex wasn’t found"))
    let old = try providers(#"[{"name":"Codex","program":"/opt/codex","capabilities":["terminal"],"structured_attention":false,"resume":false}]"#)
    let codex = AgentLaunch.choices(providers: old, git: nil)[1]
    #expect(!codex.available && codex.mode == nil && codex.problem!.contains("Update it"))
}

@Test func missingGitBlocksEveryAgentWithTheRightFix() throws {
    let tools = GitStatus(available: false, reason: "command_line_tools_missing")
    let choices = AgentLaunch.choices(providers: try providers(installed), git: tools)
    #expect(choices.allSatisfy { !$0.available && $0.problem!.contains("Command Line Tools") })
    #expect(AgentLaunch.needsCommandLineTools(tools))
    let license = GitStatus(available: false, reason: "git_unusable")
    #expect(AgentLaunch.gitProblem(license)!.contains("open it once") && !AgentLaunch.needsCommandLineTools(license))
    #expect(AgentLaunch.gitProblem(GitStatus(available: true)) == nil && AgentLaunch.gitProblem(nil) == nil)
    let decoded = try JSONDecoder().decode(ToolsStatus.self, from: Data(#"{"git":{"available":true,"version":"git version 2.54.0 (Apple Git-157)"},"providers":[]}"#.utf8))
    #expect(decoded.git.available && decoded.git.version?.contains("Apple Git") == true)
}

@Test func theRuntimesReasonNamesWhatIsWrong() throws {
    let refused = try providers(#"[{"name":"Codex","program":"/opt/codex","capabilities":["terminal"],"structured_attention":false,"resume":false,"problem":"Codex 0.159.0 is older than Atlas supports. Update Codex to 0.160.0 or later, then click Rescan."}]"#)
    #expect(AgentLaunch.choices(providers: refused, git: nil)[1].problem!.contains("0.159.0"))
    let script = try providers(#"[{"name":"Claude Code","program":"/u/.nvm/claude","capabilities":["terminal","initial_prompt"],"structured_attention":false,"resume":false,"problem":"Claude Code was found at /u/.nvm/claude, but it needs node."}]"#)
    let claude = AgentLaunch.choices(providers: script, git: nil)[0]
    #expect(!claude.available && claude.mode == nil && claude.problem!.contains("needs node"))
}

@Test func theServicesPathAddsUserFoldersAndTheNewestNode() {
    let home = "/Users/u"
    let present: Set<String> = ["\(home)/.local/bin", "\(home)/.volta/bin", "\(home)/.nvm/versions/node/v22.11.0/bin", "\(home)/.nvm/versions/node/v9.2.1/bin"]
    let path = RuntimeEnvironment.path(inherited: "/usr/bin:/bin", home: home, exists: present.contains,
                                       list: { _ in ["v9.2.1", "v22.11.0", "system", "v20.1"] })
    #expect(path == "/usr/bin:/bin:\(home)/.local/bin:\(home)/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:\(home)/.volta/bin:\(home)/.nvm/versions/node/v22.11.0/bin:/opt/local/bin")
    #expect(RuntimeEnvironment.path(inherited: nil, home: home, exists: { _ in false }, list: { _ in [] }) == "/usr/bin:/bin:\(home)/.local/bin:\(home)/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin")
}
