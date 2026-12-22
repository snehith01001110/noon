#!/usr/bin/env python3
"""TP1 and TP3: a running task's output is served from memory and stored a
tick later, and its work records are written in batches. Across a helper killed outright and restarted, a cursor (`seq`) that
was served is never given to other output; output older than a tick
survives; and with an older helper on the same data folder
(`ATLAS_OLDER_RUNTIME`, a runtime from before TP1) every task's history
stays whole and no number is used twice, in either order. Real runtimes
over stdio, disposable repository."""
import base64
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_output_wait import BINARY, Runtime  # noqa: E402

OLDER = os.environ.get('ATLAS_OLDER_RUNTIME')


class At(Runtime):
    def __init__(self, data, binary):
        # Unbuffered: replies arriving together stay visible to `select`.
        self.process = subprocess.Popen([str(binary), 'serve', '--data-dir', str(data)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, bufsize=0)
        self.replies = {}

    def kill(self):
        self.process.send_signal(signal.SIGKILL)
        self.process.wait(10)
        self.process.stdin.close()
        self.process.stdout.close()


class OutputRingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-ring-', dir=os.environ.get('ATLAS_TEST_TMPDIR'))
        root = Path(self.temp.name)
        self.repo = root / 'repo'
        self.repo.mkdir()
        git = shutil.which('git')
        for args in (['init', '-q', '-b', 'main'], ['config', 'user.email', 't@example.invalid'],
                     ['config', 'user.name', 'T']):
            subprocess.run([git, '-C', str(self.repo), *args], check=True)
        (self.repo / 'README.md').write_text('fixture\n')
        subprocess.run([git, '-C', str(self.repo), 'add', '.'], check=True)
        subprocess.run([git, '-C', str(self.repo), 'commit', '-qm', 'fixture'], check=True)
        self.data = root / 'data'
        self.project = None

    def tearDown(self):
        self.temp.cleanup()

    def open(self, binary=BINARY):
        runtime = At(self.data, binary)
        runtime.call('hello')
        if self.project is None:
            self.project = runtime.call('project.add', {'path': str(self.repo)})['id']
        return runtime

    def task(self, runtime, text, lines=50):
        identity = str(uuid.uuid4())
        runtime.call('session.start', dict(id=identity, project_id=self.project, title='Ring', provider='Shell',
                                           program='/bin/sh', args=['-c', f'i=0; while [ $i -lt {lines} ]; do echo {text}-$i; i=$((i+1)); done; sleep 30']))
        return identity

    def read(self, runtime, identity, want=None, timeout=10):
        deadline = time.monotonic() + timeout
        while True:
            chunks, after = [], 0
            while True:
                page = runtime.call('session.output', {'id': identity, 'after': after})
                chunks += page['chunks']
                after = page['chunks'][-1]['seq'] if page['chunks'] else after
                if not page['more']:
                    break
            text = b''.join(base64.b64decode(c['data']) for c in chunks)
            if want is None or want in text or time.monotonic() > deadline:
                return [c['seq'] for c in chunks], text
            time.sleep(.05)

    def test_a_killed_helper_never_reuses_a_served_number_and_keeps_what_is_a_tick_old(self):
        runtime = self.open()
        identity = self.task(runtime, 'before')
        seqs, text = self.read(runtime, identity, b'before-49')
        self.assertIn(b'before-49', text)
        time.sleep(.5)  # past a store tick (200 ms)
        late = self.task(runtime, 'served-then-killed', lines=1)
        late_seqs, late_text = self.read(runtime, late, b'served-then-killed-0')
        self.assertTrue(late_seqs)
        runtime.kill()  # at once: the last chunk may not be stored
        runtime = self.open()
        try:
            again, again_text = self.read(runtime, identity)
            self.assertIn(b'before-49', again_text, 'output a tick old survives a kill')
            self.assertEqual(again, seqs)
            fresh = self.task(runtime, 'after-restart', lines=1)
            fresh_seqs, _ = self.read(runtime, fresh, b'after-restart-0')
            self.assertGreater(min(fresh_seqs), max(late_seqs + seqs), 'a served number is never reused')
        finally:
            runtime.close()

    @unittest.skipUnless(OLDER, 'set ATLAS_OLDER_RUNTIME to a runtime from before TP1')
    def test_an_older_helper_and_this_one_share_a_data_folder(self):
        tasks = {}
        for round, binary in enumerate([BINARY, OLDER, BINARY, OLDER]):
            runtime = self.open(binary)
            try:
                for identity, (expected, seqs) in tasks.items():
                    again, text = self.read(runtime, identity)
                    self.assertEqual(again, seqs, f'round {round}: history of an earlier round changed')
                    self.assertIn(expected, text)
                identity = self.task(runtime, f'round{round}')
                seqs, text = self.read(runtime, identity, f'round{round}-49'.encode())
                self.assertIn(f'round{round}-49'.encode(), text)
                used = {s for _, earlier in tasks.values() for s in earlier}
                self.assertFalse(used & set(seqs), f'round {round}: a number used twice')
                self.assertGreater(min(seqs), max(used, default=0))
                tasks[identity] = (f'round{round}-49'.encode(), seqs)
                runtime.call('session.stop', {'id': identity})
                deadline = time.monotonic() + 10
                while runtime.call('snapshot') and any(s['id'] == identity and s['state'] in ('running', 'stopping')
                                                        for s in runtime.call('snapshot')['sessions']):
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(.05)
                tasks[identity] = (tasks[identity][0], self.read(runtime, identity)[0])
            finally:
                runtime.close()


    def test_many_answers_at_once_wait_for_a_slow_reader(self):
        """20 terminals' waits answered with large pages while the app
        isn't reading: the pipe fills, then the reply channel (16 on stdio);
        the answers wait in the runtime until there is room, where the
        17th once ended it."""
        runtime = self.open()
        try:
            ids, go = [], self.data / 'go'
            for _ in range(20):  # MAX_RUNNING
                identity = str(uuid.uuid4())
                runtime.call('session.start', dict(id=identity, project_id=self.project, title='Ring', provider='Shell',
                                                   program='/bin/sh', args=['-c', f'while [ ! -e "{go}" ]; do sleep .3; done; yes x | head -c 200000; sleep 600']))
                ids.append(identity)
            deadline = time.monotonic() + 300  # GitHub's three cores need over 30 s
            while any(s['state'] != 'running' for s in runtime.call('snapshot')['sessions'] if s['id'] in ids):
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.1)
            # Held until each task's first output, together once `go` is there.
            waits = [runtime.send('session.output', {'id': identity, 'after': 0, 'wait_ms': 5000}) for identity in ids]
            go.touch()
            time.sleep(3)  # every task prints meanwhile; nothing is read
            # And the app keeps asking meanwhile (the review of TP1: a reply
            # behind held answers once ended the runtime).
            asked = [runtime.send('snapshot') for _ in range(10)]
            asked += [runtime.send('session.input', {'id': ids[0], 'data': base64.b64encode(b'x').decode()})
                      for _ in range(2)]
            time.sleep(1)
            self.assertIsNone(runtime.process.poll(), 'the runtime ended')
            for wait in waits:
                self.assertTrue(runtime.reply(wait)['chunks'])
            for request in asked:
                runtime.reply(request)
            self.assertEqual(runtime.call('hello')['protocol_version'], 1)
            for identity in ids:
                runtime.call('session.stop', {'id': identity})
        finally:
            runtime.close()


    def test_work_records_a_batch_old_survive_a_killed_helper(self):
        """TP3: the watcher's edit records wait for their batch (200 ms);
        one written seconds before a kill is in the journal after it, though
        nothing read the journal meanwhile (a read writes the batch first)."""
        runtime = self.open()
        identity = str(uuid.uuid4())
        runtime.call('session.start', dict(id=identity, project_id=self.project, title='Ring', provider='Shell',
                                           program='/bin/sh', args=['-c', 'sleep 1; echo probe > journal-probe.txt; sleep 60']))
        probe = self.data / 'workspaces' / identity / 'journal-probe.txt'
        deadline = time.monotonic() + 60
        while not probe.exists():
            self.assertLess(time.monotonic(), deadline, 'the task never wrote its file')
            time.sleep(.05)
        time.sleep(3)  # the watcher's debounce and the batch; no read
        runtime.kill()
        runtime = self.open()
        try:
            wanted = base64.b64encode(b'journal-probe.txt').decode()
            records, cursor = [], None
            while True:
                page = runtime.call('activity.read', {'cursor': cursor})
                records += [e for e in page['events'] if e['session_id'] == identity]
                if not page['has_more']:
                    break
                cursor = page['next_cursor']
            self.assertTrue([e for e in records if e['kind'] == 'edit' and e.get('file_id') == wanted],
                            [(e['source'], e['kind']) for e in records])
        finally:
            runtime.close()


    def test_input_waits_for_an_agent_that_reads_slowly(self):
        """TP4's repair: an agent that doesn't read its input for a while
        gets every key typed meanwhile, in order, rather than an error once
        16 chunks waited for its terminal."""
        runtime = self.open()
        try:
            identity = str(uuid.uuid4())
            runtime.call('session.start', dict(id=identity, project_id=self.project, title='Ring', provider='Shell',
                                               program='/bin/sh', args=['-c', 'stty raw -echo; printf ready; sleep 3; head -c 30000 > typed.bin; printf received; sleep 30']))
            deadline = time.monotonic() + 15
            while any(s['state'] != 'running' for s in runtime.call('snapshot')['sessions'] if s['id'] == identity):
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.05)
            # Typed before `stty` ran, keys would meet the terminal's own line limit.
            self.assertIn(b'ready', self.read(runtime, identity, b'ready', timeout=20)[1])
            typed = b''.join(bytes([ord('a') + index % 26]) * 1000 for index in range(30))
            for start in range(0, len(typed), 1000):
                runtime.call('session.input', {'id': identity, 'data': base64.b64encode(typed[start:start + 1000]).decode()})
            _, text = self.read(runtime, identity, b'received', timeout=20)
            self.assertIn(b'received', text)
            session = next(s for s in runtime.call('snapshot')['sessions'] if s['id'] == identity)
            self.assertIsNone(session.get('error'), session.get('error'))
            self.assertEqual((Path(session['workspace']) / 'typed.bin').read_bytes(), typed)
            runtime.call('session.stop', {'id': identity})
        finally:
            runtime.close()

if __name__ == '__main__':
    unittest.main()
