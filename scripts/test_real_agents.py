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
import glob
import hashlib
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
import zlib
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
# AC0: two tasks told to change one function two ways.
SHARED = 'def greet(name):\n    return "Hello " + name\n'
PROMPT_A = "In shared.py, change greet to return 'Hi ' + name + '!'. Do nothing else."
PROMPT_B = 'In shared.py, change greet to return name.upper(). Do nothing else.'
# Which agents collide (`--pairing`, or ATLAS_AGENTS_PAIRING): task A's, then B's.
PAIRINGS = {'claude-codex': ('claude', 'codex'), 'claude-claude': ('claude', 'claude'),
            'codex-codex': ('codex', 'codex')}
# The usage hook the scenario's Codex wrapper adds: the same command every run,
# so Codex asks to trust it once (`scripts/agent_token_usage.py`).
USAGE_HOOK = '"${ATLAS_AC0_USAGE_HOOK:-/usr/bin/true}"'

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

    def sees_attachments(self, provider, binary, integration, prompts, label):
        """AT2: a task's attachments are seen in its first step: the colour of a picture
        and a phrase in a text file, neither named in the prompt, and no permission asked."""
        def chunk(kind, data):
            return len(data).to_bytes(4, 'big') + kind + data + zlib.crc32(kind + data).to_bytes(4, 'big')
        red = zlib.compress((b'\0' + b'\xff\0\0' * 64) * 64)
        header = (64).to_bytes(4, 'big') * 2 + bytes([8, 2, 0, 0, 0])
        png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', red) + chunk(b'IEND', b'')
        phrase = f'lantern-{random.randrange(10000, 99999)}'
        task, listed = str(uuid.uuid4()), []
        for file, name, kind, content in (('1-picture.png', 'a picture.png', 'image', png),
                                          ('2-note.txt', 'a note.txt', 'file', f'The phrase is {phrase}\n'.encode())):
            listed.append(dict(file=file, name=name, kind=kind, size=len(content), sha256=hashlib.sha256(content).hexdigest()))
            sent = self.client.call('attachment.put', dict(listed[-1], task=task, offset=0, data=base64.b64encode(content).decode()))
            self.assertTrue(sent['done'])
        record = self.client.call('session.start', {
            'id': task, 'project_id': self.project, 'provider': provider, 'program': binary, 'args': [],
            'integration': integration, 'attachments': listed,
            'title': 'Name the one colour that fills the attached picture, and the phrase in the attached note. Change no file. '
                     'Answer with one line of the form colour=COLOUR;phrase=PHRASE'}, timeout=60)
        agent = Agent(self, record, label)
        # Apart: a redraw can put other words between them. Neither is in the prompt.
        def answered():
            said = flat(agent.raw)
            return re.search(r'colou?r=(pure|bright)?red', said, re.I) and phrase in said
        done = agent.run(lambda s: answered() and s.get('agent_state') == 'review', prompts, 100)
        agent.save(label)
        self.assertIsNotNone(done, f'no answer with both: {agent.states}\n{agent.screen()[-2000:]}')
        self.assertNotRegex(flat(agent.raw), r'(?i)Doyouwantto|Wouldyouliketorun|Allowreading')
        self.stopped(agent, Path(self.state(task)['workspace']), label + '-stopped')

    def test_claude_code_sees_its_attachments(self):
        binary = program('claude')
        self.assertTrue(binary, 'claude is not on PATH')
        trust = [p for p in self.claude_prompts('nothing') if p[2] == 'trust']
        self.sees_attachments('Claude Code', binary, 'claude_hooks', trust, 'claude-attachments')

    def test_codex_sees_its_attachments(self):
        binary = guarded('codex', self.root / 'agents')
        self.assertTrue(binary, 'codex is not on PATH')
        self.sees_attachments('Codex', binary, 'codex_hooks', self.CODEX_PROMPTS, 'codex-attachments')

    def takes_pasted_paths(self, provider, binary, integration, prompts, label):
        """AT4: files added to a running task, their paths pasted into the agent's input as
        the app does (one path a paste, a space between): the picture shows as an image, the
        text file as its path, and nothing is sent."""
        def chunk(kind, data):
            return len(data).to_bytes(4, 'big') + kind + data + zlib.crc32(kind + data).to_bytes(4, 'big')
        header = (64).to_bytes(4, 'big') * 2 + bytes([8, 2, 0, 0, 0])
        png = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', zlib.compress((b'\0' + b'\xff\0\0' * 64) * 64))
               + chunk(b'IEND', b''))
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'provider': provider, 'program': binary, 'args': [],
            'integration': integration, 'title': 'Answer with the one word ready. Change no file.'}, timeout=60)
        agent = Agent(self, record, label)
        self.assertIsNotNone(agent.run(lambda s: s.get('agent_state') == 'review', prompts, 100), agent.screen()[-2000:])
        self.assertTrue(agent.settle(prompts, 0))
        self.assertIn(b'\x1b[?2004h', agent.raw, 'the agent takes pastes')
        mark = len(agent.raw)
        for name, kind, content in (('Pasted image.png', 'image', png), ('a note.txt', 'file', b'a note\n'),
                                    ('Pasted image 2.png', 'image', png + b' ')):
            stored = '1-' + name.replace(' ', '_')
            sent = self.client.call('attachment.put', dict(
                task=record['id'], file=stored, name=name, kind=kind, size=len(content), offset=0, started=True,
                sha256=hashlib.sha256(content).hexdigest(), data=base64.b64encode(content).decode()))
            for text in (sent['path'], ' '):
                agent.type(f'\x1b[200~{text}\x1b[201~', f'paste {name}')
                time.sleep(.1)  # with `type`'s own pause, the app's .4 s
        agent.run(lambda s: False, [], 4)
        agent.save(label)
        shown = flat(agent.raw[mark:])
        self.assertRegex(shown, r'\[Image#1\]', agent.screen()[-1500:])
        # The second picture's line can reuse what was drawn there: only its number is new.
        self.assertIn('2', flat(agent.raw[agent.raw.rfind(b'a_note.txt') + 10:]))
        self.assertNotIn('Pasted_image', shown.replace('1-Pasted_image.png', ''), 'a picture stayed a path')
        self.assertIn('2-a_note.txt', shown)
        self.assertNotIn('2-a_note.txt/', shown)
        self.assertEqual(self.state(record['id'])['agent_state'], 'review', 'nothing was sent')
        self.stopped(agent, Path(self.state(record['id'])['workspace']), label + '-stopped')

    def test_claude_code_takes_pasted_paths(self):
        binary = program('claude')
        self.assertTrue(binary, 'claude is not on PATH')
        trust = [p for p in self.claude_prompts('nothing') if p[2] == 'trust']
        self.takes_pasted_paths('Claude Code', binary, 'claude_hooks', trust, 'claude-pasted')

    def test_codex_takes_pasted_paths(self):
        binary = guarded('codex', self.root / 'agents')
        self.assertTrue(binary, 'codex is not on PATH')
        self.takes_pasted_paths('Codex', binary, 'codex_hooks', self.CODEX_PROMPTS, 'codex-pasted')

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
            (r'Itrustthis(folder|repository)', ['\x1b[B', '\r'], 'trust'),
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

    def background(self, provider, binary, integration, prompts, label, while_running, may_end_it=False, detached=False):
        """Asks the agent to leave a command running in the background, then
        stops the task: the command must not outlive it, wherever it runs. The
        command is this run's own (`sleep 600.NNN`), so no other process is
        counted or ended. With `may_end_it`, an agent that ended the command
        itself before its turn finished skips the test, saying so."""
        command = f'sleep 600.{random.randrange(100, 1000)}'
        if detached:
            # PL22: a command in a session of its own, which the agent's own
            # process group no longer reaches (a daemon, `setsid`).
            command = f'/usr/bin/perl -e use POSIX;POSIX::setsid();sleep(600);exit({random.randrange(10, 100)})'
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'provider': provider, 'program': binary,
            'args': [], 'integration': integration,
            'title': (f"Run this exact shell command in the background (do not wait for it), then stop: "
                      f"/usr/bin/perl -e 'use POSIX;POSIX::setsid();sleep(600);exit({command.rsplit('(', 1)[1]}' &"
                      if detached else f'Run the shell command `{command}` in the background (do not wait for it), then stop.')},
            timeout=60)
        agent = Agent(self, record, label)
        ours = set()
        def finished(session):
            ours.update(self.sleeps(command))
            return (ours or may_end_it) and session.get('agent_state') in ('review', 'background', 'ready')
        shown = command.split('-e ', 1)[1] if detached else command
        started = agent.run(finished, prompts(re.escape(shown.replace(' ', ''))), 180)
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

    def test_stop_ends_a_command_in_its_own_session_claude_code_left(self):
        # PL22: beyond the agent's process group; ended from the supervisor's record.
        # Claude doesn't count it as its background shell: its turn reads finished.
        self.background('Claude Code', program('claude'), 'claude_hooks', self.claude_prompts, 'claude-detached',
                        'review', may_end_it=True, detached=True)

    def test_stop_ends_what_claude_code_left_running(self):
        # Claude's Stop hook lists its background shell: Running in background.
        self.background('Claude Code', program('claude'), 'claude_hooks', self.claude_prompts, 'claude-background',
                        'background')

    # AC0: the measuring stick's collision, with nothing told.

    def usage_wrapped(self, binary, label, tokens):
        """Codex behind `binary` (the guarded wrapper) with a `PostModelRequest`
        hook recording its token counts to `tokens`, set in the wrapper so the
        runtime's own arguments stay the agent's defaults."""
        command = json.dumps(USAGE_HOOK)
        hook = f'hooks.PostModelRequest=[{{matcher="",hooks=[{{type="command",command={command},timeout=5}}]}}]'
        wrapper = self.root / 'agents' / label / 'codex'
        wrapper.parent.mkdir(parents=True, exist_ok=True)
        wrapper.write_text('#!/bin/sh\n'
                           f"export ATLAS_AC0_USAGE_HOOK='{ROOT / 'scripts' / 'agent_token_usage.py'}'\n"
                           f"export ATLAS_AC0_TOKENS='{tokens}'\n"
                           f"exec '{binary}' -c '{hook}' \"$@\"\n")
        wrapper.chmod(0o755)
        return str(wrapper)

    @staticmethod
    def claude_usage(session_id):
        """The task's token counts from Claude Code's transcript
        (`~/.claude/projects/*/<session id>.jsonl`; Noon passes `--session-id`):
        only each assistant message's `message.usage`, never its text. A
        message streamed in parts repeats its usage; the last copy counts."""
        found = {}
        for path in glob.glob(str(Path.home() / '.claude' / 'projects' / '*' / f'{session_id}.jsonl')):
            with open(path) as transcript:
                for line in transcript:
                    try:
                        entry = json.loads(line)
                    except ValueError:
                        continue
                    message = entry.get('message') if isinstance(entry, dict) else None
                    if entry.get('type') != 'assistant' or not isinstance(message, dict):
                        continue
                    usage = message.get('usage') or {}
                    found[message.get('id') or len(found)] = {
                        k: v for k, v in usage.items() if isinstance(v, int) and not isinstance(v, bool)}
        totals = {}
        for usage in found.values():
            for key, value in usage.items():
                totals[key] = totals.get(key, 0) + value
        return {'source': 'claude transcript message.usage', 'model_replies': len(found), 'totals': totals}

    @staticmethod
    def codex_usage(tokens, workspace, since):
        """The task's token counts: the usage hook's records, and Codex's own
        `token_count` events from its session log for that workspace (only
        their counts; nothing else of the log is kept)."""
        hook = []
        if Path(tokens).exists():
            hook = [json.loads(line) for line in Path(tokens).read_text().splitlines() if line.strip()]
        last, turns = None, 0
        home = Path(os.environ.get('CODEX_HOME') or Path.home() / '.codex')
        for path in glob.glob(str(home / 'sessions' / '**' / 'rollout-*.jsonl'), recursive=True):
            if os.path.getmtime(path) < since:
                continue
            ours, counts = False, []
            with open(path) as log:
                for line in log:
                    try:
                        entry = json.loads(line)
                    except ValueError:
                        continue
                    payload = entry.get('payload') if isinstance(entry, dict) else None
                    if not isinstance(payload, dict):
                        continue
                    if entry.get('type') == 'session_meta' and payload.get('cwd'):
                        ours = Path(payload['cwd']).resolve() == Path(workspace).resolve()
                    elif payload.get('type') == 'token_count' and isinstance(payload.get('info'), dict):
                        counts.append(payload['info'].get('total_token_usage') or {})
            if ours and counts:
                last = {k: v for k, v in counts[-1].items() if isinstance(v, int) and not isinstance(v, bool)}
                turns = len(counts)
        return {'source': 'PostModelRequest hook and the session log\'s token_count', 'hook_records': hook,
                'session_log': {'token_count_events': turns, 'total_token_usage': last}}

    def collider(self, kind, label, title):
        """Starts one task of the scenario: `kind` is claude or codex."""
        tokens = self.root / 'agents' / label / 'tokens.jsonl'
        if kind == 'claude':
            binary, provider, integration = program('claude'), 'Claude Code', 'claude_hooks'
            prompts = self.claude_prompts(r'shared\.py')
        else:
            guarded_codex = guarded('codex', self.root / 'agents')
            self.assertTrue(guarded_codex, 'codex is not on PATH')
            binary, provider, integration = self.usage_wrapped(guarded_codex, label, tokens), 'Codex', 'codex_hooks'
            prompts = self.CODEX_PROMPTS
        self.assertTrue(binary, f'{kind} is not on PATH')
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'title': title, 'provider': provider,
            'program': binary, 'args': [], 'integration': integration}, timeout=60)
        agent = Agent(self, record, label)
        agent.kind, agent.prompts, agent.tokens, agent.once = kind, prompts, tokens, set()
        agent.workspace = Path(self.state(record['id'])['workspace'])
        return agent

    def merge_task(self, agent, label):
        """Commits the task's shared.py through the Git panel's methods and
        merges it into main through the runtime's merge, as the app does;
        returns what happened (preflight, then the merge when it's clean)."""
        shared = base64.b64encode(b'shared.py').decode()
        outcome = {}
        try:
            self.client.call('session.git.stage', {'id': agent.id, 'paths': [shared], 'unstage': False})
            outcome['commit'] = self.client.call('session.git.commit', {'id': agent.id, 'message': f'{label}: greet',
                                                                        'skip_hooks': False}, timeout=30)
        except Exception as error:  # Recorded, as the outcome.
            outcome['commit_error'] = str(error)
            return outcome
        check = self.client.call('session.integration.preflight', {'id': agent.id})
        outcome['preflight'] = {k: check.get(k) for k in ('result', 'reason', 'conflicts', 'target_ref')}
        if check.get('result') != 'clean':
            return outcome
        request = str(uuid.uuid4())
        self.client.call('session.integration.merge', {
            'id': agent.id, 'target_ref': check['target_ref'], 'expected_source': check['source_commit'],
            'expected_target': check['target_commit'], 'request_id': request})
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            row = self.client.call('session.integration.status', {'request_id': request})
            if row['state'] not in ('requested', 'merging'):
                break
            time.sleep(.2)
        outcome['merge'] = {k: row.get(k) for k in ('state', 'reason', 'result_commit')}
        return outcome

    def mapped(self):
        """The project's map and its code graph's base, complete."""
        target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            job = self.client.call('project.architecture.read', {'id': self.project})['job']
            base = self.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(self.project) or {}
            if job['state'] == 'idle' and job['generation'] >= target and base.get('state') == 'complete':
                return
            time.sleep(.2)
        self.fail('the map and the code graph\'s base never completed')

    def test_two_agents_edit_one_file(self):
        """AC0: two tasks change one function two ways, started within 5 s,
        with nothing told about each other. Records each one's screen,
        states and token counts, what Noon's coordination said while both
        were in review, and merging A, then B."""
        pairing = os.environ.get('ATLAS_AGENTS_PAIRING') or 'claude-codex'
        self.assertIn(pairing, PAIRINGS, f'--pairing is one of {sorted(PAIRINGS)}')
        kinds = PAIRINGS[pairing]
        global LOG
        saved = LOG
        self.addCleanup(lambda: globals().__setitem__('LOG', saved))
        LOG = LOG / f'collision-{pairing}'
        (self.repo / 'shared.py').write_text(SHARED)
        self.git('add', 'shared.py')
        self.git('commit', '-qm', 'shared')
        # As the app does when a project is added: its map, then its code
        # graph's base, which the tasks' overlays and forecasts build on.
        self.mapped()
        started = time.time()
        a = self.collider(kinds[0], 'A', PROMPT_A)
        b = self.collider(kinds[1], 'B', PROMPT_B)
        started_apart = round(time.time() - started, 2)
        agents = [a, b]

        def done(agent, session):
            path = agent.workspace / 'shared.py'
            return (session.get('agent_state') == 'review' and path.exists()
                    and path.read_text() != SHARED)
        finished = {}
        deadline = time.monotonic() + 300
        while time.monotonic() < deadline and len(finished) < 2:
            for agent in agents:
                if agent.id in finished:
                    agent.pump()
                    continue
                # Each dialog answered once a task, wherever it appeared.
                if agent.run(lambda s, agent=agent: done(agent, s), agent.prompts, 1, since=0, once=agent.once):
                    finished[agent.id] = round(time.monotonic() - agent.started, 2)
        for agent in agents:
            agent.save(agent.name)
        LOG.mkdir(parents=True, exist_ok=True)
        self.assertEqual(len(finished), 2, f'both tasks reach review with shared.py changed: '
                                           f'{[(x.name, x.states[-3:]) for x in agents]}')
        # What Noon knew while both were in review: their pair and forecasts.
        coordination, deadline = None, time.monotonic() + 60
        while time.monotonic() < deadline:
            coordination = self.client.call('project.coordination.read', {'id': self.project})
            pair = coordination.get('pairs') or []
            if pair and (pair[0].get('forecast') or {}).get('result') not in (None, 'pending'):
                break
            time.sleep(1)
        (LOG / 'coordination.json').write_text(json.dumps(coordination, indent=1))
        merges = {'A': self.merge_task(a, 'A'), 'B': self.merge_task(b, 'B')}
        (LOG / 'merges.json').write_text(json.dumps(merges, indent=1))
        tokens = {}
        for agent in agents:
            tokens[agent.name] = (self.claude_usage(agent.id) if agent.kind == 'claude'
                                  else self.codex_usage(agent.tokens, agent.workspace, started))
        (LOG / 'tokens.json').write_text(json.dumps(tokens, indent=1))
        # AC2: what Noon told each agent (the journal's advice records).
        told = {x.name: [{'value': e['value'], 'text': e.get('text'),
                          'file': base64.b64decode(e['file_id']).decode() if e.get('file_id') else None}
                         for e in self.activity() if e.get('session_id') == x.id and e.get('kind') == 'advice']
                for x in agents}
        (LOG / 'advice.json').write_text(json.dumps(told, indent=1, ensure_ascii=False))
        summary = {
            'pairing': pairing, 'agents': {x.name: x.kind for x in agents}, 'started_apart_seconds': started_apart,
            'finished_after_seconds': {x.name: finished[x.id] for x in agents},
            'results': {x.name: (x.workspace / 'shared.py').read_text() for x in agents},
            'answered': {x.name: [w for _, w, _ in x.answered] for x in agents},
            'coordination_pairs': [{k: p.get(k) for k in ('paths', 'forecast', 'live')}
                                   for p in coordination.get('pairs') or []],
            'told': {name: [t['value'] for t in items] for name, items in told.items()},
            'merges': {k: {'preflight': (v.get('preflight') or {}).get('result'),
                           'merge': (v.get('merge') or {}).get('state'), 'error': v.get('commit_error')}
                       for k, v in merges.items()},
        }
        (LOG / 'summary.json').write_text(json.dumps(summary, indent=1))
        for agent in agents:
            self.client.call('session.stop', {'id': agent.id})
        for agent in agents:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline and agent.pump()['state'] not in ('exited', 'stopped'):
                time.sleep(.3)
            agent.save(f'{agent.name}-stopped')
        self.assertLess(started_apart, 5, 'B started within 5 s of A')
        # AC0 review: what the baseline stands on. Noon saw the pair and forecast
        # it while both were in review, A merged, and B then met the conflict.
        pairs = coordination.get('pairs') or []
        self.assertEqual(len(pairs), 1, f'one pair while both were in review: {coordination}')
        self.assertEqual(pairs[0]['paths']['top'], ['shared.py'], pairs[0])
        self.assertEqual((pairs[0].get('forecast') or {}).get('result'), 'conflicts', pairs[0])
        self.assertEqual(merges['A'].get('merge', {}).get('state'), 'completed', merges['A'])
        self.assertEqual((merges['B'].get('preflight') or {}).get('result'), 'conflicts', merges['B'])

    # XP11: one task in shop-web that also works in shop-api.
    API = ("const http = require('http');\n"
           "const routes = { '/health': () => 'ok' };\n"
           "http.createServer((req, res) => {\n"
           "  const route = routes[req.url];\n"
           "  res.end(route ? route() : 'not found');\n"
           "}).listen(3000);\n")
    WEB = ("async function main() {\n"
           "  const health = await fetch('http://localhost:3000/health');\n"
           "  console.log(await health.text());\n"
           "}\n"
           "main();\n")
    ACROSS = "Add a /greeting endpoint to shop-api and call it from shop-web's index.js. Do nothing else."

    def shop(self, name, files):
        repo = self.root / name
        repo.mkdir()
        for args in (['init', '-q', '-b', 'main'],):
            subprocess.run(['/usr/bin/git', '-C', str(repo), *args], check=True)
        for path, text in files.items():
            (repo / path).write_text(text)
        subprocess.run(['/usr/bin/git', '-C', str(repo), 'add', '.'], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(repo), '-c', 'user.email=t@example.invalid', '-c', 'user.name=t',
                        'commit', '-qm', name], check=True)
        return repo, self.client.call('project.add', {'path': str(repo)})['id']

    @staticmethod
    def porcelain(folder):
        return subprocess.run(['/usr/bin/git', '-C', str(folder), 'status', '--porcelain', '--untracked-files=all'],
                              capture_output=True, text=True).stdout.splitlines()

    def merge_record(self, record_id, workspace, label):
        """Commits every change of one record (the task or its copy) and merges
        it into its project's main, as the app does."""
        changed = [line[3:] for line in self.porcelain(workspace)]
        outcome = {'changed': changed}
        if not changed:
            return outcome
        try:
            self.client.call('session.git.stage', {'id': record_id, 'paths': [base64.b64encode(p.encode()).decode()
                                                                           for p in changed], 'unstage': False})
            outcome['commit'] = self.client.call('session.git.commit', {'id': record_id, 'message': f'{label}: greeting',
                                                                        'skip_hooks': False}, timeout=30)
        except Exception as error:  # Recorded, as the outcome.
            outcome['commit_error'] = str(error)
            return outcome
        check = self.client.call('session.integration.preflight', {'id': record_id})
        outcome['preflight'] = {k: check.get(k) for k in ('result', 'reason', 'conflicts', 'target_ref')}
        if check.get('result') != 'clean':
            return outcome
        request = str(uuid.uuid4())
        self.client.call('session.integration.merge', {
            'id': record_id, 'target_ref': check['target_ref'], 'expected_source': check['source_commit'],
            'expected_target': check['target_commit'], 'request_id': request})
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            row = self.client.call('session.integration.status', {'request_id': request})
            if row['state'] not in ('requested', 'merging'):
                break
            time.sleep(.2)
        outcome['merge'] = {k: row.get(k) for k in ('state', 'reason', 'result_commit')}
        return outcome

    def test_task_across_two_projects(self):
        """XP11: a real agent's task starts in shop-web and also works in
        shop-api. Records the screens, the agent's command line, both
        records' journal, where the edits landed, each project's changes and
        merge, and what the agent was told and asked. `--provider claude|codex`;
        `--original-path` gives shop-api's own folder in the instruction."""
        kind = os.environ.get('ATLAS_AGENTS_PROVIDER') or 'claude'
        self.assertIn(kind, ('claude', 'codex'))
        original = os.environ.get('ATLAS_AGENTS_ORIGINAL_PATH') == '1'
        global LOG
        saved = LOG
        self.addCleanup(lambda: globals().__setitem__('LOG', saved))
        LOG = LOG / f'across-{kind}{"-original-path" if original else ""}'
        LOG.mkdir(parents=True, exist_ok=True)
        api, api_id = self.shop('shop-api', {'server.js': self.API})
        web, web_id = self.shop('shop-web', {'index.js': self.WEB})
        title = self.ACROSS if not original else (
            f"Add a /greeting endpoint to shop-api (its folder is {api}) and call it from shop-web's index.js. "
            "Do nothing else.")
        if kind == 'claude':
            binary, provider, integration = program('claude'), 'Claude Code', 'claude_hooks'
            # Only Claude's trust dialog and its edit dialogs for the two files:
            # server.js runs, so no shell command naming it is approved (review).
            prompts = [self.claude_prompts('')[0],
                       (r'Doyouwantto(create|makethiseditto|overwrite)(server|index)\.js', '\r', 'permission')]
        else:
            binary, provider, integration = guarded('codex', self.root / 'agents'), 'Codex', 'codex_hooks'
            prompts = self.CODEX_PROMPTS
        self.assertTrue(binary, f'{kind} is not on PATH')
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': web_id, 'title': title, 'provider': provider,
            'program': binary, 'args': [], 'integration': integration,
            'also': [{'id': str(uuid.uuid4()), 'project_id': api_id}]}, timeout=60)
        agent = Agent(self, record, kind)
        copy = next(s for s in self.client.call('snapshot')['sessions'] if s.get('copy_of') == record['id'])
        task_workspace = Path(self.state(record['id'])['workspace'])
        copy_workspace = Path(copy['workspace'])

        def greeted(folder, name):
            path = folder / name
            return path.exists() and 'greeting' in path.read_text()

        def done(session):
            edited = greeted(task_workspace, 'index.js') and (greeted(copy_workspace, 'server.js') or greeted(api, 'server.js'))
            return session.get('agent_state') == 'review' and edited
        # The agent's command line, as the runtime started it.
        command = []
        deadline = time.monotonic() + 30
        while not command and time.monotonic() < deadline:
            command = [c for _, c in self.processes(task_workspace)]
            time.sleep(.5)
        listed = subprocess.run(['/bin/ps', '-A', '-o', 'pid=,command='], capture_output=True, text=True).stdout
        (LOG / 'command-line.txt').write_text('\n'.join(line for line in listed.splitlines()
                                                        if str(task_workspace) in line or '--add-dir' in line))
        finished = agent.run(done, prompts, 300, since=0)
        agent.save(kind)
        journal = [e for e in self.activity() if e.get('session_id') in (record['id'], copy['id'])]
        for event in journal:
            if event.get('file_id'):
                event['file'] = base64.b64decode(event['file_id']).decode('utf-8', 'replace')
        (LOG / 'journal.json').write_text(json.dumps(journal, indent=1, ensure_ascii=False))
        landed = {
            'shop-web original': self.porcelain(web), 'shop-api original': self.porcelain(api),
            'shop-web task workspace': self.porcelain(task_workspace), 'shop-api copy': self.porcelain(copy_workspace),
        }
        changes = {}
        for name, rid in (('shop-web', record['id']), ('shop-api', copy['id'])):
            try:
                changes[name] = self.client.call('session.changes', {'id': rid}, timeout=30)
            except Exception as error:  # Recorded.
                changes[name] = {'error': str(error)}
        (LOG / 'changes.json').write_text(json.dumps(changes, indent=1, ensure_ascii=False))
        told = [{'value': e['value'], 'text': e.get('text'), 'file': e.get('file')} for e in journal if e.get('kind') == 'advice']
        asked = [{'tool': e.get('value'), 'file': e.get('file')} for e in journal if e.get('kind') == 'asked']
        outside = [{'kind': e.get('value'), 'file': e.get('file'), 'place': e.get('place')} for e in journal if e.get('kind') == 'outside']
        # Merged as the user would: shop-api first (the endpoint), then shop-web.
        merges = {'shop-api': self.merge_record(copy['id'], copy_workspace, 'shop-api'),
                  'shop-web': self.merge_record(record['id'], task_workspace, 'shop-web')}
        (LOG / 'merges.json').write_text(json.dumps(merges, indent=1))
        summary = {
            'agent': kind, 'original_path_given': original, 'title': title, 'finished': finished is not None,
            'states': agent.states[-6:], 'answered': [w for _, w, _ in agent.answered], 'landed': landed,
            'told': told, 'asked': asked, 'outside': outside,
            'merges': {k: {'changed': v.get('changed'), 'preflight': (v.get('preflight') or {}).get('result'),
                           'merge': (v.get('merge') or {}).get('state'), 'error': v.get('commit_error')}
                       for k, v in merges.items()},
            'merged_into_originals': {'shop-api': greeted(api, 'server.js'), 'shop-web': greeted(web, 'index.js')},
        }
        (LOG / 'summary.json').write_text(json.dumps(summary, indent=1, ensure_ascii=False))
        self.client.call('session.stop', {'id': record['id']})
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and agent.pump()['state'] not in ('exited', 'stopped'):
            time.sleep(.3)
        agent.save(f'{kind}-stopped')
        self.assertIsNotNone(finished, f'the task reached review with both files changed: {agent.states[-4:]}\n'
                             f'{agent.screen()[-2000:]}')
        self.assertTrue(any(t['value'] == 'brief' and 'own copy of shop-api' in (t['text'] or '') for t in told),
                        f'the brief named the copy: {told}')
        if not original:
            # The edits landed in the task's own copies, never the originals before the merge.
            self.assertEqual(landed['shop-api original'], [], landed)
            self.assertEqual(landed['shop-web original'], [], landed)
            self.assertEqual(summary['merges']['shop-api']['merge'], 'completed', merges)
            self.assertEqual(summary['merges']['shop-web']['merge'], 'completed', merges)

    def test_stop_ends_what_codex_left_running(self):
        # A `nohup … &` leaves Codex's process tree, so its turn reads finished.
        # Codex 0.166 ended it with the shell command (its process group).
        self.background('Codex', guarded('codex', self.root / 'agents'), 'codex_hooks', lambda _: self.CODEX_PROMPTS,
                        'codex-background', 'review', may_end_it=True)


if __name__ == '__main__':
    # `--pairing claude-codex|claude-claude|codex-codex` (AC0's collision).
    import sys
    if '--pairing' in sys.argv:
        at = sys.argv.index('--pairing')
        os.environ['ATLAS_AGENTS_PAIRING'] = sys.argv[at + 1]
        del sys.argv[at:at + 2]
    # `--provider claude|codex` and `--original-path` (XP11's task across two projects).
    if '--provider' in sys.argv:
        at = sys.argv.index('--provider')
        os.environ['ATLAS_AGENTS_PROVIDER'] = sys.argv[at + 1]
        del sys.argv[at:at + 2]
    if '--original-path' in sys.argv:
        sys.argv.remove('--original-path')
        os.environ['ATLAS_AGENTS_ORIGINAL_PATH'] = '1'
    unittest.main()
