#!/usr/bin/env python3
"""T1: the user's own terminals (`terminal.*`) against a real runtime: a shell in a
project's checkout or a task's workspace, its output (waited polls answered when it
prints), input, resize, exit, close and shutdown ending what runs in it, the limits,
and that a terminal is never a task. The debug runtime runs /bin/sh instead of the
login shell (`ATLAS_TERMINAL_SHELL`), so no user profile is read.
"""
import base64
import json
import os
from pathlib import Path
import time
import unittest
import uuid

import test_runtime as runtime


def gone(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except PermissionError:
        return False
    return False


@unittest.skipUnless(runtime.BINARY.parts[-2] == 'debug', 'needs the debug runtime\'s ATLAS_TERMINAL_SHELL')
class TerminalTests(unittest.TestCase):
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def setUp(self):
        os.environ['ATLAS_TERMINAL_SHELL'] = '/bin/sh'
        try:
            runtime.RuntimeTests.setUp(self)
        finally:
            del os.environ['ATLAS_TERMINAL_SHELL']

    def tearDown(self):
        runtime.RuntimeTests.tearDown(self)

    def open(self, identity, root=None, **options):
        return self.client.call('terminal.open', dict(id=identity, root=root or {'project': self.project}, **options))

    def type(self, identity, text):
        self.client.call('terminal.input', dict(id=identity, data=base64.b64encode(text.encode()).decode()))

    def text(self, identity, after=0):
        out, cursor = [], after
        while True:
            page = self.client.call('terminal.output', dict(id=identity, after=cursor))
            for chunk in page['chunks']:
                out.append(base64.b64decode(chunk['data']).decode(errors='replace'))
                cursor = chunk['seq']
            if not page['more']:
                return ''.join(out), page

    def wait_text(self, identity, wanted, seconds=10):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            text, page = self.text(identity)
            if wanted in text:
                return text
            time.sleep(0.05)
        self.fail(f'{wanted!r} never printed: {text!r}')

    def wait_ended(self, identity, seconds=10):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            page = self.client.call('terminal.output', dict(id=identity, after=0))
            if page['ended']:
                return page
            time.sleep(0.05)
        self.fail('the shell never ended')

    def test_a_terminal_in_the_projects_folder_runs_reads_input_and_resizes(self):
        hello = self.client.call('hello')
        self.assertIn('terminals_v1', hello['capabilities'])
        self.assertEqual(self.client.call('terminal.list'), {'terminals': [], 'running': 0, 'limit': 16})
        opened = self.open('t-one', cols=100, rows=30)
        self.assertEqual((opened['id'], opened['root'], opened['ended']), ('t-one', {'project': self.project}, False))
        self.assertEqual(Path(opened['folder']), self.repo)
        self.assertIsInstance(opened['pid'], int)
        self.type('t-one', 'pwd; stty size; echo "env:${ATLAS_TERMINAL_SHELL}:$TERM:$TERM_PROGRAM"\n')
        # Noon's own variables never reach the shell (the typed line's echo holds `env:${…`).
        text = self.wait_text('t-one', 'env::xterm-256color:Noon')
        self.assertIn(str(self.repo), text)
        self.assertIn('30 100', text)
        self.client.call('terminal.resize', dict(id='t-one', cols=132, rows=40))
        self.type('t-one', 'stty size\n')
        self.wait_text('t-one', '40 132')
        listed = self.client.call('terminal.list')
        self.assertEqual([t['id'] for t in listed['terminals']], ['t-one'])
        self.assertEqual(listed['running'], 1)
        # A terminal is never a task: the snapshot doesn't list it.
        self.assertEqual(self.client.call('snapshot')['sessions'], [])

    def test_a_waited_poll_is_answered_when_the_shell_prints_or_its_wait_ends(self):
        self.open('t-wait')
        self.wait_text('t-wait', '$')
        _, page = self.text('t-wait')
        cursor = page['chunks'][-1]['seq'] if page['chunks'] else 0
        # Nothing printed: the reply waits, at most 5 s whatever was asked.
        started = time.monotonic()
        quiet = self.client.call('terminal.output', dict(id='t-wait', after=cursor, wait_ms=60_000), timeout=20)
        self.assertEqual(quiet['chunks'], [])
        self.assertGreater(time.monotonic() - started, 4.5)
        self.assertLess(time.monotonic() - started, 7)
        # Printed meanwhile: answered at once with it.
        frame = dict(version=1, id='held', method='terminal.output', params=dict(id='t-wait', after=cursor, wait_ms=4000))
        self.client.process.stdin.write(json.dumps(frame).encode() + b'\n'); self.client.process.stdin.flush()
        time.sleep(0.2)
        started = time.monotonic()
        self.client.counter += 1
        typed = dict(version=1, id=str(self.client.counter), method='terminal.input',
                     params=dict(id='t-wait', data=base64.b64encode(b'echo hi\n').decode()))
        self.client.process.stdin.write(json.dumps(typed).encode() + b'\n'); self.client.process.stdin.flush()
        replies = {}
        while 'held' not in replies or str(self.client.counter) not in replies:
            message = self.client.messages.get(timeout=5)
            replies[message['id']] = message
        self.assertLess(time.monotonic() - started, 2)
        self.assertTrue(replies['held']['result']['chunks'], replies['held'])

    def test_exit_close_and_shutdown_end_what_runs(self):
        self.open('t-exit')
        self.type('t-exit', 'exit 7\n')
        page = self.wait_ended('t-exit')
        self.assertEqual((page['ended'], page['exit_code']), (True, 7))
        self.assertEqual(self.client.call('terminal.list')['running'], 0)
        self.client.call('terminal.input', dict(id='t-exit', data='eA=='), error=True)
        # A waited poll on an ended terminal answers at once.
        started = time.monotonic()
        self.client.call('terminal.output', dict(id='t-exit', after=10**9, wait_ms=4000))
        self.assertLess(time.monotonic() - started, 1)
        self.client.call('terminal.close', dict(id='t-exit'))
        self.client.call('terminal.output', dict(id='t-exit', after=0), error=True)
        # Close hangs up the shell and what runs in front of it.
        shell = self.open('t-close')['pid']
        self.type('t-close', 'echo "start""ed"; sleep 300\n')
        self.wait_text('t-close', 'started')
        self.client.call('terminal.close', dict(id='t-close'))
        deadline = time.monotonic() + 5
        while not gone(shell) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(gone(shell), 'the shell outlived its close')
        # Shutdown hangs up every terminal.
        pids = [self.open(f't-down-{n}')['pid'] for n in range(3)]
        for n in range(3):
            self.type(f't-down-{n}', 'sleep 300\n')
        time.sleep(0.3)
        self.client.close()
        deadline = time.monotonic() + 5
        while not all(gone(pid) for pid in pids) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(all(gone(pid) for pid in pids), 'a shell outlived the runtime')
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        self.assertEqual(self.client.call('terminal.list')['terminals'], [])

    def test_a_tasks_workspace_and_the_requests_bounds(self):
        session, _ = self.launch('sleep 120')
        running = self.wait_state(session['id'], {'running'})
        opened = self.open('t-task', root={'session': session['id']})
        self.assertEqual(Path(opened['folder']), Path(running['workspace']))
        self.type('t-task', 'echo "at:$(pwd)"\n')
        self.wait_text('t-task', 'at:' + running['workspace'])
        self.assertEqual([s['id'] for s in self.client.call('snapshot')['sessions']], [session['id']])
        for root in ({'project': 'missing'}, {'session': 'missing'}):
            self.client.call('terminal.open', dict(id='t-bad', root=root), error=True)
        for identity in ('', 'has space', 'a/b', 'x' * 129):
            self.client.call('terminal.open', dict(id=identity, root={'project': self.project}), error=True)
        self.assertIn('already open', self.client.call('terminal.open', dict(id='t-task', root={'project': self.project}), error=True))
        self.client.call('terminal.open', dict(id='t-x', root={'project': self.project}, surprise=1), error=True)
        for method in ('terminal.input', 'terminal.resize', 'terminal.close', 'terminal.output'):
            params = {'id': 'missing', 'data': 'eA==', 'cols': 80, 'rows': 24}
            params = {k: v for k, v in params.items() if k == 'id' or (k == 'data') == (method == 'terminal.input')
                      and (k in ('cols', 'rows')) == (method == 'terminal.resize')}
            self.client.call(method, params, error=True)
        # At most 16 shells run; closing one makes room.
        for n in range(15):
            self.open(f't-many-{n}')
        self.assertIn('at most 16', self.client.call('terminal.open', dict(id='t-17', root={'project': self.project}), error=True))
        self.client.call('terminal.close', dict(id='t-many-0'))
        self.open('t-17')
        self.assertEqual(self.client.call('terminal.list')['running'], 16)

    def test_a_shutdown_asked_if_idle_leaves_running_terminals_alone(self):
        self.open('t-idle')
        refused = self.client.call('shutdown', {'if_idle': True})
        self.assertEqual(refused, {'stopped': False, 'reason': 'terminals_running', 'count': 1})
        self.type('t-idle', 'echo still''here\n')
        self.wait_text('t-idle', 'stillhere')
        self.client.call('terminal.close', dict(id='t-idle'))
        self.assertEqual(self.client.call('shutdown', {'if_idle': True}), {'stopped': True})
        self.client.process.stdin.close()
        self.client.process.wait(timeout=5)
        self.client = runtime.Client(self.directory)
        self.client.call('hello')

    def test_a_workspace_isnt_freed_from_under_its_terminal(self):
        session, _ = self.launch('printf done')
        ended = self.wait_state(session['id'], {'exited'})
        workspace = Path(ended['workspace'])
        self.open('t-held', root={'session': session['id']})
        preview = self.client.call('session.workspace.cleanup.preview', {'id': session['id'], 'target_ref': 'refs/heads/main'})
        self.assertTrue(preview['eligible'], preview)
        request = dict(version=2, request_id=str(uuid.uuid4()), confirmed=True, session_id=session['id'],
                       workspace=ended['workspace'], branch=ended['branch'], base_commit=ended['base_commit'],
                       expected_head=preview['workspace_head'], target_ref=preview['target_ref'],
                       expected_target=preview['target_commit'])
        refusal = self.client.call('session.workspace.cleanup.commit', {'request': request, 'external_writers_closed': True},
                                   error=True, timeout=35)
        self.assertIn('A terminal is open in this workspace', refusal)
        self.assertTrue(workspace.is_dir())
        # Closed, the same cleanup frees it.
        self.client.call('terminal.close', dict(id='t-held'))
        request['request_id'] = str(uuid.uuid4())
        self.client.call('session.workspace.cleanup.commit', {'request': request, 'external_writers_closed': True}, timeout=35)
        self.assertFalse(workspace.exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
