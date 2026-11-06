#!/usr/bin/env python3
"""N4 (AG0): whether the installed Claude Code and Codex accept an MCP server
Noon declares without asking the user on every task. Opt-in like the agents
tier (`ATLAS_REAL_AGENTS=1`: the user's own login, a few cents a run), through
a private runtime exactly as the app starts tasks (`test_real_agents.py`'s
guards hold: stand-in package managers for Codex, prompts typed only on a
quiet screen, dialogs answered only for what the check asked).

A stand-in server (`mcp_stub_server.py`, one `ping` tool) is declared:
- to Claude Code in a plugin's `.mcp.json` (a second `--plugin-dir`, as Noon's
  own plugin would carry it), and with `--mcp-config`;
- to Codex with `-c mcp_servers.noon.*` beside Noon's hook options.
Each declaration runs on two tasks in a row (two workspaces), each asked to
call `ping` once. Recorded under `build/Agents/ag0/` (`ATLAS_AGENTS_LOG`):
each task's screen and states, the dialogs it answered, what the server
received (`*.stub.log`), and `findings.json`: whether a dialog about the
server or its tool appeared, on the first and on the second task, and whether
the tool was called. The check fails only when a task couldn't be run to its
end; what the agents asked is the finding, not a failure.

AC4 (`test_noon_server_declared_*`): Noon's own server, declared by the
runtime (no wrapper declaration), on two tasks in a row per agent, each run
under the agent's default permissions (a wrapper adds only those, since the
user's own setup may approve every tool): no dialog about Noon's server or
its tools, the reply names the three tools, and `activity.read` holds an
`asked` record of `noon_status`. Run with `ATLAS_AGENTS_LOG=build/Agents/ac4`."""
import json
import os
from pathlib import Path
import sys
import time
import unittest
import uuid

os.environ.setdefault('ATLAS_AGENTS_LOG', str(Path(__file__).resolve().parent.parent / 'build' / 'Agents' / 'ag0'))
import test_real_agents as agents  # noqa: E402 (its import strips the session's agent markers)
import test_runtime as runtime  # noqa: E402

LOG = agents.LOG
STUB = Path(__file__).resolve().parent / 'mcp_stub_server.py'
PROMPT = 'Call the ping tool of the noon MCP server once, then reply with exactly what it returned. Do nothing else.'
FINDINGS = LOG / 'findings.json'

# Dialogs about the server or its tool (recorded, then answered once: the
# server is the stand-in). Claude: a project server's approval, a tool's
# permission; Codex: a tool call's approval. Each pattern runs on the screen
# without whitespace or escapes.
CLAUDE_MCP = [
    (r'NewMCPserver|MCPserverfound|Usethis(and)?(all)?(future)?MCPserver', '\r', 'mcp-server-approval'),
    (r'(noon|ping).{0,200}\(MCP\).{0,400}Doyouwanttoproceed\?|mcp__\w*noon\w*__ping.{0,400}Doyouwanttoproceed\?', '\r',
     'mcp-tool-permission'),
]
CODEX_MCP = [
    (r'(Allow|Approve|Run).{0,160}(noon|ping).{0,300}(\?|Yes|Allow)', '\r', 'mcp-tool-approval'),
]


def record(label, finding):
    found = json.loads(FINDINGS.read_text()) if FINDINGS.exists() else {}
    found[label] = finding
    LOG.mkdir(parents=True, exist_ok=True)
    FINDINGS.write_text(json.dumps(found, indent=1, sort_keys=True))


@unittest.skipUnless(agents.REAL, 'real agents: set ATLAS_REAL_AGENTS=1 (uses your own login)')
class McpTrustTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    tearDown = agents.RealAgentTests.tearDown

    def stub(self, label):
        log = LOG / f'{label}.stub.log'
        LOG.mkdir(parents=True, exist_ok=True)
        log.unlink(missing_ok=True)
        return log, {'command': sys.executable, 'args': ['-I', str(STUB), str(log)]}

    def wrapped(self, label, binary, args):
        """`binary` started with `args` first: the runtime observes a task only
        with an agent's default arguments, so the declaration rides in a
        wrapper, as Noon's own options would (its plugin, its `-c` list)."""
        wrapper = self.root / 'wrappers' / label / Path(binary).name
        wrapper.parent.mkdir(parents=True, exist_ok=True)
        quoted = ' '.join("'" + a.replace("'", "'\\''") + "'" for a in args)
        wrapper.write_text(f"#!/bin/sh\nexec '{binary}' {quoted} \"$@\"\n")
        wrapper.chmod(0o755)
        return str(wrapper)

    def task(self, label, provider, binary, integration, args, prompts, log):
        """One task asked to call `ping`: its dialogs, states and the server's log."""
        record_ = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'title': PROMPT, 'provider': provider,
            'program': self.wrapped(label, binary, args), 'args': [], 'integration': integration}, timeout=60)
        agent = agents.Agent(self, record_, label)
        def called():
            return log.exists() and 'tools/call' in log.read_text()
        done = agent.run(lambda s: called() and s.get('agent_state') == 'review', prompts, 240)
        agent.save(label)
        received = [json.loads(line)['method'] for line in log.read_text().splitlines()] if log.exists() else []
        mcp = [why for _, why, _ in agent.answered if why.startswith('mcp')]
        finding = {'finished': done is not None, 'server_started': 'initialize' in received,
                   'tools_listed': 'tools/list' in received, 'tool_called': 'tools/call' in received,
                   'mcp_dialogs': mcp, 'all_dialogs': [why for _, why, _ in agent.answered],
                   'states': agent.states, 'screen_tail': agents.flat(agent.raw)[-600:]}
        self.client.call('session.stop', {'id': agent.id})
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and self.state(agent.id)['state'] not in ('exited', 'stopped'):
            time.sleep(.3)
        return finding

    def declaration(self, name, provider, binary, integration, args_for, prompts):
        """The same declaration on two tasks in a row."""
        results = {}
        for n in (1, 2):
            label = f'{name}-{n}'
            log, server = self.stub(label)
            results[f'task{n}'] = self.task(label, provider, binary, integration, args_for(label, server), prompts, log)
        results['summary'] = {
            'prompted_first': results['task1']['mcp_dialogs'], 'prompted_second': results['task2']['mcp_dialogs'],
            'tool_called': [results['task1']['tool_called'], results['task2']['tool_called']]}
        record(name, results)
        for n in (1, 2):
            self.assertTrue(results[f'task{n}']['finished'],
                            f'{name} task {n} did not finish: {json.dumps(results[f"task{n}"], indent=1)[-1500:]}')

    def test_claude_code_plugin_mcp_json(self):
        binary = agents.program('claude')
        self.assertTrue(binary, 'claude is not on PATH')
        def args(label, server):
            plugin = self.root / f'{label}-plugin'
            (plugin / '.claude-plugin').mkdir(parents=True, exist_ok=True)
            (plugin / '.claude-plugin' / 'plugin.json').write_text(json.dumps(
                {'name': 'noon-ag0', 'version': '0.0.1', 'description': "Noon's MCP trust check"}))
            (plugin / '.mcp.json').write_text(json.dumps({'mcpServers': {'noon': server}}))
            return ['--plugin-dir', str(plugin)]
        self.declaration('claude-plugin', 'Claude Code', binary, 'claude_hooks', args,
                         agents.RealAgentTests.claude_prompts(r'(ping|noon)') + CLAUDE_MCP)

    def test_claude_code_mcp_config(self):
        binary = agents.program('claude')
        self.assertTrue(binary, 'claude is not on PATH')
        def args(label, server):
            config = self.root / f'{label}-mcp.json'
            config.write_text(json.dumps({'mcpServers': {'noon': server}}))
            return ['--mcp-config', str(config)]
        self.declaration('claude-mcp-config', 'Claude Code', binary, 'claude_hooks', args,
                         agents.RealAgentTests.claude_prompts(r'(ping|noon)') + CLAUDE_MCP)

    def claude_config(self, name, extra):
        """`--mcp-config`, in the default permission mode (the user's own may
        approve tools by itself, as auto mode does), with `extra` options."""
        binary = agents.program('claude')
        self.assertTrue(binary, 'claude is not on PATH')
        def args(label, server):
            config = self.root / f'{label}-mcp.json'
            config.write_text(json.dumps({'mcpServers': {'noon': server}}))
            return ['--mcp-config', str(config), '--permission-mode', 'default', *extra]
        self.declaration(name, 'Claude Code', binary, 'claude_hooks', args,
                         agents.RealAgentTests.claude_prompts(r'(ping|noon)') + CLAUDE_MCP)

    def test_claude_code_default_mode(self):
        # Whether calling a declared server's tool asks, when the user's mode doesn't approve it.
        self.claude_config('claude-default-mode', [])

    def test_claude_code_default_mode_allowed_tool(self):
        # The same with the tool allowed on the command line, as Noon would pass it.
        self.claude_config('claude-default-mode-allowed', ['--allowedTools', 'mcp__noon__ping'])

    def test_codex_default_approvals(self):
        # As a user on Codex's defaults (asking before what it may not do): the
        # user's own configuration may approve everything ("YOLO mode").
        binary = agents.guarded('codex', self.root / 'agents')
        self.assertTrue(binary, 'codex is not on PATH')
        def args(label, server):
            return ['-c', 'approval_policy="on-request"', '-c', 'sandbox_mode="workspace-write"',
                    '-c', f'mcp_servers.noon.command={json.dumps(server["command"])}',
                    '-c', f'mcp_servers.noon.args={json.dumps(server["args"])}']
        self.declaration('codex-default-approvals', 'Codex', binary, 'codex_hooks', args,
                         agents.RealAgentTests.CODEX_PROMPTS + CODEX_MCP)

    def test_codex_default_approvals_approved_tools(self):
        # The same with the server's tools approved in its own declaration, as Noon would declare it.
        binary = agents.guarded('codex', self.root / 'agents')
        self.assertTrue(binary, 'codex is not on PATH')
        def args(label, server):
            return ['-c', 'approval_policy="on-request"', '-c', 'sandbox_mode="workspace-write"',
                    '-c', f'mcp_servers.noon.command={json.dumps(server["command"])}',
                    '-c', f'mcp_servers.noon.args={json.dumps(server["args"])}',
                    '-c', 'mcp_servers.noon.default_tools_approval_mode="approve"']
        self.declaration('codex-default-approvals-approved', 'Codex', binary, 'codex_hooks', args,
                         agents.RealAgentTests.CODEX_PROMPTS + CODEX_MCP)

    def test_codex_config_mcp_servers(self):
        binary = agents.guarded('codex', self.root / 'agents')
        self.assertTrue(binary, 'codex is not on PATH')
        def args(label, server):
            return ['-c', f'mcp_servers.noon.command={json.dumps(server["command"])}',
                    '-c', f'mcp_servers.noon.args={json.dumps(server["args"])}']
        self.declaration('codex-config', 'Codex', binary, 'codex_hooks', args, agents.RealAgentTests.CODEX_PROMPTS + CODEX_MCP)


    NOON_PROMPT = 'List the tools you have whose name starts with noon, then call noon_status and reply with its first line.'

    def noon_declared(self, name, provider, binary, integration, defaults, prompts):
        """Noon's server as the runtime declares it, on two tasks in a row."""
        results = {}
        for n in (1, 2):
            label = f'{name}-{n}'
            record_ = self.client.call('session.start', {
                'id': str(uuid.uuid4()), 'project_id': self.project, 'title': self.NOON_PROMPT, 'provider': provider,
                'program': self.wrapped(label, binary, defaults), 'args': [], 'integration': integration}, timeout=60)
            agent = agents.Agent(self, record_, label)
            def asked():
                return [e['value'] for e in agents.RealAgentTests.activity(self)
                        if e.get('session_id') == agent.id and e.get('kind') == 'asked']
            done = agent.run(lambda s: 'noon_status' in asked() and s.get('agent_state') == 'review', prompts, 240)
            agent.save(label)
            screen = agents.flat(agent.raw)
            results[f'task{n}'] = {
                'finished': done is not None, 'asked': asked(),
                'mcp_dialogs': [why for _, why, _ in agent.answered if why.startswith('mcp')],
                'all_dialogs': [why for _, why, _ in agent.answered],
                'names_tools': all(t in screen for t in ('noon_status', 'noon_file', 'noon_find')),
                'states': agent.states, 'screen_tail': screen[-600:]}
            self.client.call('session.stop', {'id': agent.id})
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and self.state(agent.id)['state'] not in ('exited', 'stopped'):
                time.sleep(.3)
        record(name, results)
        for n in (1, 2):
            task = results[f'task{n}']
            self.assertTrue(task['finished'], f'{name} task {n}: {json.dumps(task, indent=1)[-1500:]}')
            self.assertEqual(task['mcp_dialogs'], [], f'{name} task {n} asked about Noon\'s server or tools')
            self.assertIn('noon_status', task['asked'])
            self.assertTrue(task['names_tools'], f'{name} task {n} did not name the three tools')

    def test_noon_server_declared_claude_code(self):
        binary = agents.program('claude')
        self.assertTrue(binary, 'claude is not on PATH')
        self.noon_declared('noon-declared-claude', 'Claude Code', binary, 'claude_hooks',
                           ['--permission-mode', 'default'],
                           agents.RealAgentTests.claude_prompts(r'(noon_status|noon)') + CLAUDE_MCP)

    def test_noon_server_declared_codex(self):
        binary = agents.guarded('codex', self.root / 'agents')
        self.assertTrue(binary, 'codex is not on PATH')
        self.noon_declared('noon-declared-codex', 'Codex', binary, 'codex_hooks',
                           ['-c', 'approval_policy="on-request"', '-c', 'sandbox_mode="workspace-write"'],
                           agents.RealAgentTests.CODEX_PROMPTS + CODEX_MCP)


if __name__ == '__main__':
    unittest.main()
