#!/usr/bin/env python3
"""AG-R1: real Claude Code and Codex through a private runtime, launched exactly
as the app launches them (`session.start` with `integration`), in a disposable
repository with private app data. Opt-in: `ATLAS_REAL_AGENTS=1` (it uses the
user's own login and costs a few cents a run); `verify.sh agents` runs it.

Each agent gets one small prompt. The test answers its trust and permission
prompts by typing, as a person would, records every state the runtime reports
and the activity it observed, and keeps a transcript under
`build/Agents/<run>/` (`ATLAS_AGENTS_LOG`).

Typing into a real agent is kept from changing the user's machine:
- Codex starts through a wrapper whose PATH begins with stand-in `npm`, `bun`,
  `pnpm`, `yarn` and `brew` that refuse and record (`update-attempts.txt`), so
  a key that lands on an update offer can't install through a package manager
  (a Codex from its standalone installer updates through `curl`, which only
  the next rules stop);
- an update offer is answered with Esc, never Enter;
- a prompt is typed only once the agent has drawn its own screen after a
  Resume, gone quiet, and shows no dialog's footer, and Enter follows only once
  the typed text is on screen;
- a permission dialog is answered only for what the test asked for.
Trusting a folder or Noon's hooks is saved in the agent's own settings, as in
the app; Noon's hooks are the same for every runtime build (AG-R4a), so their
trust here and in the app is one (see DEVELOPMENT, the agents tier)."""
import base64
import json
import os
from pathlib import Path
import random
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
# CSI, OSC, charset designations (`ESC ( B`), other two-byte escapes
# (`ESC 7`, `ESC 8`, `ESC =`), shift in/out, bell and carriage returns.
ANSI = re.compile(rb'\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()*+][ -~]|\x1b[ -~]|[\x07\x0e\x0f\r]')
# A dialog still asking (its footer): no prompt is typed while one shows.
FOOTERS = re.compile(r'entercontinue|enterconfirm|entertoconfirm|escskip|escquit|esctocancel|Entertoselect', re.I)
PROMPT = 'Create a file named hello.txt whose only content is the word hello. Do nothing else.'

# Launched as from Finder: nothing of the session this test may run in (an
# agent's own markers change what a child agent does).
for _name in list(os.environ):
    if _name.startswith(('CLAUDECODE', 'CLAUDE_CODE_', 'GIT_TRACE2')) or _name in ('ATLAS_SESSION_ID',):
        del os.environ[_name]


def program(name):
    return shutil.which(name) or ''


def flat(data):
    """What a TUI printed, without escapes or whitespace (it draws spaces as
    cursor moves)."""
    return re.sub(r'\s+', '', ANSI.sub(b'', data).decode('utf-8', 'replace'))


def guarded(name, folder):
    """`name` started with stand-in package managers first on its PATH: an
    update an agent offers (Codex runs `npm install -g @openai/codex`) fails
    and is recorded instead of changing the user's installation."""
    real = program(name)
    if not real:
        return ''
    stubs = folder / 'stubs'
    stubs.mkdir(parents=True, exist_ok=True)
    log = folder / 'update-attempts.txt'
    for manager in ('npm', 'bun', 'pnpm', 'yarn', 'brew'):
        stub = stubs / manager
        stub.write_text(f'#!/bin/sh\nprintf \'%s %s\\n\' "{manager}" "$*" >> \'{log}\'\nexit 1\n')
        stub.chmod(0o755)
    wrapper = folder / 'bin' / name
    wrapper.parent.mkdir(parents=True, exist_ok=True)
    wrapper.write_text(f'#!/bin/sh\nPATH=\'{stubs}\':"$PATH" exec \'{real}\' "$@"\n')
    wrapper.chmod(0o755)
    return str(wrapper)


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

    def run(self, until, prompts, seconds, since=None, once=None):
        """Pumps until `until(session)` holds, answering each dialog whose text
        appears in what the agent printed since `since` (default: from now
        on) and since that dialog was last answered; each at most once in
        `once` (a TUI redraws a dialog, also after it is answered)."""
        start = len(self.raw) if since is None else since
        once = set() if once is None else once
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            session = self.pump()
            for pattern, keys, why in prompts:
                if why in once:
                    continue
                if re.search(pattern, flat(self.raw[max(self.answered_at.get(why, 0), start):]), re.I):
                    time.sleep(.5)
                    self.type(keys, why)
                    once.add(why)
                    time.sleep(1)
                    self.pump()
                    self.answered_at[why] = len(self.raw)
            if until(session):
                return session
            time.sleep(.2)
        return None

    def settle(self, prompts, since, quiet=3, seconds=60):
        """Answers dialogs until the agent prints nothing for `quiet` seconds;
        false while the newest output after the last answer still shows a
        dialog's footer."""
        once = set()
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            before = len(self.raw)
            self.run(lambda s: False, prompts, quiet, since, once)
            if len(self.raw) == before:
                last = max([since, *self.answered_at.values()])
                return not FOOTERS.search(flat(self.raw[last:]))
        return False

    def submit(self, text, why, prompts, since):
        """Types a prompt as a person would: once the agent's own screen is up
        after `since` (not only the runtime's Resume marker), quiet and
        without a dialog; Enter only once the text shows."""
        drawn = self.run(lambda s: len(flat(self.raw[since:])) > 400, prompts, 60, since)
        self.test.assertIsNotNone(drawn, f'the agent drew no screen: {flat(self.raw[since:])[-400:]}')
        self.test.assertTrue(self.settle(prompts, since), f'a dialog is still up: {flat(self.raw[since:])[-600:]}')
        mark = len(self.raw)
        self.type(text, why)
        deadline = time.monotonic() + 10
        tail = flat(text.encode())[-12:]
        while tail not in flat(self.raw[mark:]) and time.monotonic() < deadline:
            time.sleep(.3)
            self.pump()
        self.test.assertIn(tail, flat(self.raw[mark:]), 'the typed prompt never showed')
        self.type('\r', why + ' (Enter)')

    def save(self, label):
        LOG.mkdir(parents=True, exist_ok=True)
        (LOG / f'{label}.screen.txt').write_text(self.screen())
        (LOG / f'{label}.json').write_text(json.dumps({'states': self.states, 'answered': self.answered}, indent=1))


@unittest.skipUnless(REAL, 'real agents: set ATLAS_REAL_AGENTS=1 (uses your own login)')
class RealAgentTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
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
        """Resume continues the task's conversation (its first prompt is on the
        resumed screen), and the next prompt, typed as a person would, is
        worked on and observed (Working, then Review)."""
        resumed_at = len(agent.raw)
        self.client.call('session.resume', {'id': agent.id}, timeout=60)
        # Its ending differs from the first prompt's, which the resumed screen shows.
        agent.submit('Now create a file named hi.txt whose only content is the word hi. That is all.',
                     'next prompt', prompts, resumed_at)
        shown = flat(agent.raw[resumed_at:])
        self.assertIn(flat(PROMPT.encode()), shown, 'the resumed screen shows the earlier conversation')
        mark = len(agent.states)
        done = agent.run(lambda s: (workspace / 'hi.txt').exists() and s.get('agent_state') == 'review'
                         and 'working' in [x[2] for x in agent.states[mark:]], prompts, 150)
        agent.save(label)
        self.assertIsNotNone(done, f'the resumed task did not work on its next prompt: {agent.states[mark - 1:]}\n'
                             f'{agent.screen()[-1500:]}')

    def in_order(self, agent, *expected):
        """The states Noon showed include `expected` (agent state, attention or
        None for either) in this order."""
        position = 0
        for _, _, agent_state, attention in agent.states:
            want = expected[position]
            if agent_state == want[0] and (want[1] is None or attention == want[1]):
                position += 1
                if position == len(expected):
                    return
        self.fail(f'states not in order {expected}: {agent.states}')

    def tearDown(self):
        attempts = self.root / 'agents' / 'update-attempts.txt'
        tried = attempts.read_text() if attempts.exists() else ''
        if tried:
            (LOG / 'update-attempts.txt').write_text(tried)
        runtime.RuntimeTests.tearDown(self)
        self.assertEqual(tried, '', 'an agent tried to update or install something')

    def on_the_map(self, agent, file_id):
        """AG-R4b: the agent stands on the file it wrote: the runtime's last
        touch (AG-R2), which places its token on the map."""
        touch = self.client.call('snapshot', {}).get('last_touches', {}).get(agent.id) or {}
        # The write, or a read or search the agent made after it (later in the journal).
        written = max(e['seq'] for e in self.edits(agent.id, 'workspace_watch') if e['file_id'] == file_id)
        self.assertTrue(touch.get('file_id') == file_id or (touch.get('kind') in ('read', 'search') and touch.get('seq', 0) > written),
                        f'its last touch: {touch}')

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
        prompts = self.claude_prompts(r'(hello|hi)\.txt')
        workspace = Path(self.state(record['id'])['workspace'])
        done = agent.run(lambda s: (workspace / 'hello.txt').exists() and s.get('agent_state') == 'review',
                         prompts, 180)
        agent.save('claude')
        (LOG / 'claude.activity.json').write_text(json.dumps(self.activity(), indent=1))
        self.assertIsNotNone(done, f'no hello.txt and a finished turn: {agent.states}\n{agent.screen()[-2000:]}')
        self.assertEqual((workspace / 'hello.txt').read_text().strip(), 'hello')
        # What Noon showed: Needs input while the trust prompt waited, then
        # Working, then Review with the change.
        self.in_order(agent, ('connecting', True), ('working', None), ('review', None))
        self.assertEqual(agent.states[-1][2], 'review')
        # The hooks reported the tool (and its edit, for Claude's own file
        # tools), and the watcher saw the write.
        hello = base64.b64encode(b'hello.txt').decode()
        tools = [e['value'] for e in self.activity() if e.get('session_id') == agent.id
                 and (e['source'], e['kind']) == ('claude_hooks', 'tool_started')]
        self.assertTrue(tools, 'the hooks reported the tool')
        if set(tools) & {'Write', 'Edit', 'MultiEdit'}:
            self.assertTrue(any(e['file_id'] == hello for e in self.edits(agent.id, 'claude_hooks')), 'the hook edit')
        self.assertTrue(any(e['file_id'] == hello for e in self.edits(agent.id, 'workspace_watch')), 'the watched write')
        self.on_the_map(agent, hello)
        self.stopped(agent, workspace, 'claude-stopped')
        # The folder is trusted now: Resume asks nothing.
        self.resumes(agent, workspace, prompts, 'claude-resumed')
        self.stopped(agent, workspace, 'claude-final')

    # Codex 0.162-0.166: trust for the repository root, "Trust and continue"
    # selected; then Noon's hooks to review when they're new to this runtime
    # ("Review hooks" selected; until they're trusted Noon can't observe
    # Codex). An update offer (on Resume) has "Update now" selected: Esc,
    # whichever of its words were drawn.
    CODEX_PROMPTS = [(r'Trustthisfolder\?|Trustandcontinue', '\r', 'trust'),
                     (r'Trustallandcontinue|hooksareneworchanged', ['\x1b[B', '\r'], 'hooks'),
                     (r'Updatenow|Skipuntilnextversion|Updateavailable.{0,80}Skip', '\x1b', 'update')]

    @staticmethod
    def claude_prompts(expected):
        """Claude's trust dialog ("No, exit" selected), and its permission
        dialogs only for what the test asked: a file or command matching
        `expected` (in default mode Enter would approve anything)."""
        return [
            (r'Itrustthisfolder', ['\x1b[B', '\r'], 'trust'),
            # The dialog's own body: the command under "Bash command" (the
            # user's prompt line above names it too).
            (rf'Doyouwantto(create|makethiseditto|overwrite){expected}|Bashcommand[^?]{{0,200}}{expected}[^?]{{0,300}}Doyouwanttoproceed\?',
             '\r', 'permission'),
        ]

    def test_codex_works_stops_and_resumes_through_noon(self):
        binary = guarded('codex', self.root / 'agents')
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
        self.in_order(agent, ('connecting', True), ('working', None), ('review', None))
        # Codex's hooks report its turn (and a shell command, when it used
        # one); the watcher reports the write.
        events = [e for e in self.activity() if e.get('session_id') == agent.id and e.get('source') == 'codex_hooks']
        states = [e['value'] for e in events if e['kind'] == 'provider_state']
        self.assertTrue({'working', 'review'} <= set(states), states)
        if 'Ran' in flat(agent.raw):
            self.assertTrue(any(e['kind'] == 'tool_started' for e in events), 'the shell command')
        hello = base64.b64encode(b'hello.txt').decode()
        self.assertTrue(any(e['file_id'] == hello for e in self.edits(agent.id, 'workspace_watch')), 'the watched write')
        self.on_the_map(agent, hello)
        self.stopped(agent, workspace, 'codex-stopped')
        self.resumes(agent, workspace, self.CODEX_PROMPTS, 'codex-resumed')
        self.stopped(agent, workspace, 'codex-final')

    @staticmethod
    def sleeps(command):
        """Processes whose whole command line is `command`: the agent's own
        argv, which holds the prompt, never matches."""
        listed = subprocess.run(['/bin/ps', '-A', '-o', 'pid=,command='], capture_output=True, text=True).stdout
        return {int(line.split(None, 1)[0]) for line in listed.splitlines()
                if len(line.split(None, 1)) == 2 and line.split(None, 1)[1].strip() == command}

    def background(self, provider, binary, integration, prompts, label, while_running, may_end_it=False):
        """Asks the agent to leave a command running in the background, then
        stops the task: the command must not outlive it, wherever it runs. The
        command is this run's own (`sleep 600.NNN`), so no other process is
        counted or ended. With `may_end_it`, an agent that ended the command
        itself before its turn finished skips the test, saying so."""
        command = f'sleep 600.{random.randrange(100, 1000)}'
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'provider': provider, 'program': binary,
            'args': [], 'integration': integration,
            'title': f'Run the shell command `{command}` in the background (do not wait for it), then stop.'},
            timeout=60)
        agent = Agent(self, record, label)
        ours = set()
        def finished(session):
            ours.update(self.sleeps(command))
            return (ours or may_end_it) and session.get('agent_state') in ('review', 'background', 'ready')
        started = agent.run(finished, prompts(re.escape(command.replace(' ', ''))), 180)
        agent.save(label)
        if may_end_it and started and not self.sleeps(command):
            # Its screen says it ran the command ("Ran nohup sleep 600.NNN …"),
            # not only the prompt naming it.
            ran = re.search(r'Ran.{0,40}' + re.escape(command.replace(' ', '')), flat(agent.raw)) is not None
            (LOG / f'{label}.ended-by-agent.json').write_text(json.dumps({'ran': ran, 'seen': sorted(ours)}))
            self.assertTrue(ran, f'{provider} never ran `{command}`: {agent.screen()[-1500:]}')
            self.skipTest(f'{provider} ran `{command}` in the background, but it wasn\'t running once its turn '
                          f'finished (seen running: {sorted(ours)}): nothing for Stop to end')
        try:
            self.assertIsNotNone(started, f'no background {command}: {agent.states}\n{agent.screen()[-1500:]}')
            self.assertTrue(ours, f'{command} never ran')
            shown = self.state(agent.id).get('agent_state')
            (LOG / f'{label}.while-running.json').write_text(json.dumps({'agent_state': shown, 'pids': sorted(ours)}))
            self.assertEqual(shown, while_running, 'what Noon shows while the command runs')
            self.client.call('session.stop', {'id': agent.id})
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                session = agent.pump()
                if not (ours & self.sleeps(command)) and session['state'] in ('exited', 'stopped'):
                    break
                time.sleep(.3)
            agent.save(f'{label}-stopped')
            self.assertIn(self.state(agent.id)['state'], ('exited', 'stopped'), agent.states)
            self.assertEqual(sorted(ours & self.sleeps(command)), [], 'the background command outlived Stop')
        finally:
            for pid in ours & self.sleeps(command):
                os.kill(pid, 15)

    def test_stop_ends_what_claude_code_left_running(self):
        # Claude's Stop hook lists its background shell: Running in background.
        self.background('Claude Code', program('claude'), 'claude_hooks', self.claude_prompts, 'claude-background',
                        'background')

    def test_stop_ends_what_codex_left_running(self):
        # A `nohup … &` leaves Codex's process tree, so its turn reads finished.
        # Codex 0.166 ended it with the shell command (its process group).
        self.background('Codex', guarded('codex', self.root / 'agents'), 'codex_hooks', lambda _: self.CODEX_PROMPTS,
                        'codex-background', 'review', may_end_it=True)


if __name__ == '__main__':
    unittest.main()
