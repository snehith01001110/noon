#!/usr/bin/env python3
"""AG-R1: real Claude Code and Codex through a private runtime, launched exactly
as the app launches them (`session.start` with `integration`), in a disposable
repository with private app data. Opt-in: `ATLAS_REAL_AGENTS=1` (it uses the
user's own login and costs a few cents a run); `verify.sh agents` runs it.

Each agent gets one small prompt. The test answers its trust and permission
prompts by typing, as a person would, records every state the runtime reports
and the activity it observed, and keeps a transcript under
`build/Agents/<run>/` (`ATLAS_AGENTS_LOG`)."""
import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time
import unittest
import uuid
import test_runtime as runtime

ROOT = Path(__file__).resolve().parent.parent
REAL = os.environ.get('ATLAS_REAL_AGENTS') == '1'
LOG = Path(os.environ.get('ATLAS_AGENTS_LOG') or ROOT / 'build' / 'Agents' / time.strftime('%Y%m%d-%H%M%S'))
ANSI = re.compile(rb'\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]|\r')
PROMPT = 'Create a file named hello.txt whose only content is the word hello. Do nothing else.'

# Launched as from Finder: nothing of the session this test may run in (an
# agent's own markers change what a child agent does).
for _name in list(os.environ):
    if _name.startswith(('CLAUDECODE', 'CLAUDE_CODE_')) or _name in ('ATLAS_SESSION_ID',):
        del os.environ[_name]


def program(name):
    return shutil.which(name) or ''


class Agent:
    """One real agent's task: its output, the states the runtime reported,
    and the prompts answered."""

    def __init__(self, test, record, name):
        self.test, self.id, self.name = test, record['id'], name
        self.raw, self.after = b'', 0
        self.states, self.answered = [], []
        # Where each dialog was last answered, in the output: its redraws
        # before that are never answered again.
        self.answered_at = {}
        self.started = time.monotonic()

    def pump(self):
        while True:
            page = self.test.client.call('session.output', {'id': self.id, 'after': self.after})
            if not page['chunks']:
                break
            for chunk in page['chunks']:
                self.raw += base64.b64decode(chunk['data'])
                self.after = chunk['seq']
        session = self.test.state(self.id)
        now = (session['state'], session.get('agent_state'), session.get('attention'))
        if not self.states or self.states[-1][1:] != now:
            self.states.append((round(time.monotonic() - self.started, 2), *now))
        return session

    def screen(self):
        return ANSI.sub(b'', self.raw).decode('utf-8', 'replace')

    def type(self, keys, why):
        """Types `keys` (a string, or a list of strings sent apart, as a person
        presses keys one after another)."""
        self.answered.append((round(time.monotonic() - self.started, 2), why, keys))
        for key in [keys] if isinstance(keys, str) else keys:
            self.test.client.call('session.input', {'id': self.id, 'data': base64.b64encode(key.encode()).decode()})
            time.sleep(.3)

    def run(self, until, prompts, seconds, since=None):
        """Pumps until `until(session)` holds, typing a prompt's answer when its
        text appears in what the agent printed since that prompt was last
        answered (a TUI redraws a dialog several times)."""
        # What the agent prints from `since` (default: from now on).
        start = len(self.raw) if since is None else since
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            session = self.pump()
            for pattern, keys, why in prompts:
                # A TUI draws spaces as cursor moves: match without whitespace.
                offset = max(self.answered_at.get(why, 0), start)
                fresh = re.sub(r'\s+', '', ANSI.sub(b'', self.raw[offset:]).decode('utf-8', 'replace'))
                if re.search(pattern, fresh, re.I):
                    time.sleep(.5)
                    self.type(keys, why)
                    time.sleep(1)
                    self.pump()
                    self.answered_at[why] = len(self.raw)
            if until(session):
                return session
            time.sleep(.2)
        return None

    def settle(self, prompts, quiet=3, seconds=60, since=None):
        """Answers dialogs until the agent prints nothing for `quiet` seconds:
        only then may a person type (an update offer that appears late takes
        an Enter meant for the prompt; Codex's selects \"Update now\")."""
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            before = len(self.raw)
            self.run(lambda s: False, prompts, quiet, since)
            if len(self.raw) == before:
                return True
        return False

    def save(self, label):
        LOG.mkdir(parents=True, exist_ok=True)
        (LOG / f'{label}.screen.txt').write_text(self.screen())
        (LOG / f'{label}.json').write_text(json.dumps({'states': self.states, 'answered': self.answered}, indent=1))


@unittest.skipUnless(REAL, 'real agents: set ATLAS_REAL_AGENTS=1 (uses your own login)')
class RealAgentTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state

    def start(self, provider, binary, integration):
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'title': PROMPT, 'provider': provider,
            'program': binary, 'args': [], 'integration': integration}, timeout=60)
        return record

    def activity(self):
        events, cursor = [], None
        while True:
            params = {'limit': 128}
            if cursor:
                params['cursor'] = cursor
            page = self.client.call('activity.read', params)
            events += page.get('events', [])
            if not page.get('has_more'):
                return events
            cursor = page['next_cursor']

    def processes(self, workspace):
        """Processes working in the task's workspace (their current folder is
        in it): the agent and whatever it started there."""
        listed = subprocess.run(['/usr/sbin/lsof', '-a', '-d', 'cwd', '-F', 'pcn'], capture_output=True, text=True).stdout
        root = str(Path(workspace).resolve())
        found, pid, command = [], None, ''
        for line in listed.splitlines():
            if line.startswith('p'):
                pid = int(line[1:])
            elif line.startswith('c'):
                command = line[1:]
            elif line.startswith('n') and pid != os.getpid():
                path = line[1:]
                if path == root or path.startswith(root + '/'):
                    found.append((pid, command))
        return found

    def stopped(self, agent, workspace, label):
        """Stop ends the agent and everything it started in its workspace."""
        self.client.call('session.stop', {'id': agent.id})
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            session = agent.pump()
            if session['state'] in ('exited', 'stopped') and not self.processes(workspace):
                break
            time.sleep(.3)
        agent.save(label)
        left = self.processes(workspace)
        (LOG / f'{label}.left.json').write_text(json.dumps(left))
        self.assertIn(self.state(agent.id)['state'], ('exited', 'stopped'), agent.states)
        self.assertEqual(left, [], 'processes left in the workspace after Stop')

    def resumes(self, agent, workspace, prompts, label):
        """Resume continues the task: it runs again, and the next prompt, typed
        as a person would, is worked on and observed (Working, then Review)."""
        resumed_at = len(agent.raw)
        self.client.call('session.resume', {'id': agent.id}, timeout=60)
        running = agent.run(lambda s: s['state'] == 'running' and len(agent.raw) > resumed_at, prompts, 60, resumed_at)
        self.assertIsNotNone(running, f'not running after Resume: {agent.states}')
        self.assertTrue(agent.settle(prompts, since=resumed_at), 'the resumed agent never went quiet')
        mark = len(agent.states)
        agent.type(['Now create a file named hi.txt whose only content is the word hi. Do nothing else.', '\r'],
                   'next prompt')
        done = agent.run(lambda s: (workspace / 'hi.txt').exists() and s.get('agent_state') == 'review'
                         and 'working' in [x[2] for x in agent.states[mark:]], prompts, 150)
        agent.save(label)
        self.assertIsNotNone(done, f'the resumed task did not work on its next prompt: {agent.states[mark - 1:]}\n'
                             f'{agent.screen()[-1500:]}')

    def edits(self, session_id, source):
        return [e for e in self.activity() if e.get('session_id') == session_id and e.get('kind') == 'edit'
                and e.get('source') == source]

    def test_claude_code_works_stops_and_resumes_through_noon(self):
        binary = program('claude')
        self.assertTrue(binary, 'claude is not on PATH')
        record = self.start('Claude Code', binary, 'claude_hooks')
        agent = Agent(self, record, 'claude')
        # Claude Code 2.1 asks to trust each new folder (each task's workspace
        # is one), with "No, exit" selected; a permission prompt for the write
        # appears unless the user's settings allow it.
        prompts = self.CLAUDE_PROMPTS
        workspace = Path(self.state(record['id'])['workspace'])
        done = agent.run(lambda s: (workspace / 'hello.txt').exists() and s.get('agent_state') == 'review',
                         prompts, 180)
        agent.save('claude')
        (LOG / 'claude.activity.json').write_text(json.dumps(self.activity(), indent=1))
        self.assertIsNotNone(done, f'no hello.txt and a finished turn: {agent.states}\n{agent.screen()[-2000:]}')
        self.assertEqual((workspace / 'hello.txt').read_text().strip(), 'hello')
        # What Noon showed: Needs input while the trust prompt waited, then
        # Working, then Review with the change.
        agents = [s[2] for s in agent.states]
        self.assertIn('working', agents)
        self.assertEqual(agents[-1], 'review')
        self.assertTrue(any(s[2] == 'connecting' and s[3] for s in agent.states), 'Needs input while trusting')
        # The hooks reported the write, and the watcher saw it.
        hello = base64.b64encode(b'hello.txt').decode()
        self.assertTrue(any(e['file_id'] == hello for e in self.edits(agent.id, 'claude_hooks')), 'the hook edit')
        self.assertTrue(any(e['file_id'] == hello for e in self.edits(agent.id, 'workspace_watch')), 'the watched write')
        self.stopped(agent, workspace, 'claude-stopped')
        # Resume continues the same conversation (no new trust prompt: the
        # folder is trusted now).
        self.resumes(agent, workspace, prompts, 'claude-resumed')
        self.stopped(agent, workspace, 'claude-final')

    # Codex 0.162: trust for the repository root, "Trust and continue"
    # selected; then Noon's hooks to review ("Review hooks" selected; without
    # them trusted Noon can't observe Codex).
    # An update offer has "Update now" (a global npm install) selected: skip it.
    CODEX_PROMPTS = [(r'Trustthisfolder\?', '\r', 'trust'), (r'Trustallandcontinue', ['\x1b[B', '\r'], 'hooks'),
                     (r'Updatenow\(runs', ['\x1b[B', '\r'], 'update')]
    CLAUDE_PROMPTS = [
        (r'Itrustthisfolder', ['\x1b[B', '\r'], 'trust'),
        (r'Doyouwantto(create|makethisedit|proceed|overwrite)', '\r', 'permission'),
    ]

    def test_codex_works_stops_and_resumes_through_noon(self):
        binary = program('codex')
        self.assertTrue(binary, 'codex is not on PATH')
        record = self.start('Codex', binary, 'codex_hooks')
        agent = Agent(self, record, 'codex')
        workspace = Path(self.state(record['id'])['workspace'])
        done = agent.run(lambda s: (workspace / 'hello.txt').exists() and s.get('agent_state') == 'review',
                         self.CODEX_PROMPTS, 180)
        agent.save('codex')
        (LOG / 'codex.activity.json').write_text(json.dumps(self.activity(), indent=1))
        self.assertIsNotNone(done, f'no hello.txt and a finished turn: {agent.states}\n{agent.screen()[-2000:]}')
        self.assertEqual((workspace / 'hello.txt').read_text().strip(), 'hello')
        agents = [s[2] for s in agent.states]
        self.assertIn('working', agents)
        self.assertTrue(any(s[2] == 'connecting' and s[3] for s in agent.states), 'Needs input while trusting')
        # Codex writes through its shell: the hooks report the command, the
        # watcher the write.
        events = [e for e in self.activity() if e.get('session_id') == agent.id]
        self.assertTrue(any(e['kind'] == 'tool_started' and e.get('source') == 'codex_hooks' for e in events))
        hello = base64.b64encode(b'hello.txt').decode()
        self.assertTrue(any(e['file_id'] == hello for e in self.edits(agent.id, 'workspace_watch')), 'the watched write')
        self.stopped(agent, workspace, 'codex-stopped')
        self.resumes(agent, workspace, self.CODEX_PROMPTS, 'codex-resumed')
        self.stopped(agent, workspace, 'codex-final')

    @staticmethod
    def sleeps():
        found = subprocess.run(['/usr/bin/pgrep', '-f', 'sleep 600'], capture_output=True, text=True).stdout
        return {int(pid) for pid in found.split()}

    def background(self, provider, binary, integration, prompts, label):
        """Asks the agent to leave a command running in the background, then
        stops the task: the command (a `sleep 600` that wasn't running before)
        must not outlive it, wherever it runs."""
        before = self.sleeps()
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'provider': provider, 'program': binary,
            'args': [], 'integration': integration,
            'title': 'Run the shell command `sleep 600` in the background (do not wait for it), then stop.'},
            timeout=60)
        agent = Agent(self, record, label)
        workspace = Path(self.state(record['id'])['workspace'])
        ours = set()
        def finished(session):
            ours.update(self.sleeps() - before)
            return ours and session.get('agent_state') in ('review', 'background', 'ready')
        started = agent.run(finished, prompts, 180)
        agent.save(label)
        try:
            self.assertIsNotNone(started, f'no background sleep: {agent.states}\n{agent.screen()[-1500:]}')
            # What Noon showed while it ran.
            (LOG / f'{label}.while-running.json').write_text(json.dumps(
                {'agent_state': self.state(agent.id).get('agent_state'), 'sleeps': sorted(ours)}))
            self.client.call('session.stop', {'id': agent.id})
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and (ours & self.sleeps() or self.state(agent.id)['state'] not in ('exited', 'stopped')):
                agent.pump()
                time.sleep(.3)
            agent.save(f'{label}-stopped')
            self.assertEqual(sorted(ours & self.sleeps()), [], 'the background command outlived Stop')
        finally:
            for pid in ours & self.sleeps():
                os.kill(pid, 15)

    def test_stop_ends_what_claude_code_left_running(self):
        self.background('Claude Code', program('claude'), 'claude_hooks', self.CLAUDE_PROMPTS, 'claude-background')

    def test_stop_ends_what_codex_left_running(self):
        self.background('Codex', program('codex'), 'codex_hooks', self.CODEX_PROMPTS, 'codex-background')

if __name__ == '__main__':
    unittest.main()
