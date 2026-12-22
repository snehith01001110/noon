#!/usr/bin/env python3
"""SH7: `session.output` with `wait_ms` (capability `output_wait_v1`) waits
for output after its cursor: a keystroke's echo comes back as soon as it is
stored (about the 40 ms output batch), a task that prints nothing gets an
empty page when the wait ends, a task that ended (or a reply with output
already there) is answered at once, and other requests are served while a
reply waits. Real runtime over stdio, disposable repository."""
import base64
import json
import os
import select
import shutil
import subprocess
import tempfile
import time
import unittest
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BINARY = Path(os.environ.get('ATLAS_RUNTIME', ROOT / 'Runtime/target/debug/atlas-runtime'))


class Runtime:
    unread = b''  # the start of a reply whose end hasn't come
    def __init__(self, data):
        self.process = subprocess.Popen([str(BINARY), 'serve', '--data-dir', str(data)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL)
        self.replies = {}

    def send(self, method, params=None):
        identity = str(uuid.uuid4())
        self.process.stdin.write((json.dumps({'version': 1, 'id': identity, 'method': method,
                                              'params': params or {}}) + '\n').encode())
        self.process.stdin.flush()
        return identity

    def reply(self, identity, timeout=10):
        deadline = time.monotonic() + timeout
        while identity not in self.replies:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError(identity)
            ready, _, _ = select.select([self.process.stdout], [], [], remaining)
            if ready:
                # Past Python's buffer: a second reply read with the first would hide from select.
                data = os.read(self.process.stdout.fileno(), 1 << 16)
                if not data:
                    raise EOFError
                *lines, self.unread = (self.unread + data).split(b'\n')
                for line in lines:
                    message = json.loads(line)
                    self.replies[message['id']] = message
        message = self.replies.pop(identity)
        if 'error' in message:
            raise AssertionError(message['error'])
        return message['result']

    def call(self, method, params=None):
        return self.reply(self.send(method, params))

    def close(self):
        try:
            self.call('shutdown')
        finally:
            self.process.stdin.close()
            self.process.wait(10)
            self.process.stdout.close()


class OutputWaitTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-wait-', dir=os.environ.get('ATLAS_TEST_TMPDIR'))
        root = Path(self.temp.name)
        repo = root / 'repo'
        repo.mkdir()
        git = shutil.which('git')
        for args in (['init', '-q', '-b', 'main'], ['config', 'user.email', 't@example.invalid'],
                     ['config', 'user.name', 'T']):
            subprocess.run([git, '-C', str(repo), *args], check=True)
        (repo / 'README.md').write_text('fixture\n')
        subprocess.run([git, '-C', str(repo), 'add', '.'], check=True)
        subprocess.run([git, '-C', str(repo), 'commit', '-qm', 'fixture'], check=True)
        self.runtime = Runtime(root / 'data')
        self.assertIn('output_wait_v1', self.runtime.call('hello')['capabilities'])
        self.project = self.runtime.call('project.add', {'path': str(repo)})['id']

    def tearDown(self):
        self.runtime.close()
        self.temp.cleanup()

    def start(self, command):
        identity = str(uuid.uuid4())
        self.runtime.call('session.start', dict(id=identity, project_id=self.project, title='Wait',
                                                provider='Shell', program='/bin/sh', args=['-c', command]))
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            session = next(s for s in self.runtime.call('snapshot')['sessions'] if s['id'] == identity)
            if session['state'] not in ('preparing',):
                return identity
            time.sleep(.05)
        self.fail('never started')

    def drain(self, identity):
        after = 0
        while True:
            page = self.runtime.call('session.output', {'id': identity, 'after': after})
            for chunk in page['chunks']:
                after = chunk['seq']
            if not page['more']:
                return after

    def test_an_echo_comes_back_as_soon_as_it_is_stored(self):
        identity = self.start("stty -echo 2>/dev/null; printf ready; while read line; do printf 'got:%s\\n' \"$line\"; done")
        time.sleep(.5)
        after = self.drain(identity)
        timings = []
        for index in range(5):
            waiting = self.runtime.send('session.output', {'id': identity, 'after': after, 'wait_ms': 3000})
            time.sleep(.2)  # the reply is held, not answered empty
            self.assertNotIn(waiting, self.runtime.replies)
            sent = time.monotonic()
            self.runtime.call('session.input', {'id': identity, 'data': base64.b64encode(f'k{index}\n'.encode()).decode()})
            page = self.runtime.reply(waiting)
            timings.append(time.monotonic() - sent)
            text = b''.join(base64.b64decode(c['data']) for c in page['chunks'])
            self.assertIn(f'got:k{index}'.encode(), text)
            after = page['chunks'][-1]['seq']
        print(f"echo after input: {[round(t * 1000) for t in timings]} ms")
        # The 40 ms output batch and the 50 ms control tick, not the 3 s wait.
        self.assertLess(max(timings), .5, timings)
        self.runtime.call('session.stop', {'id': identity})

    def test_a_streaming_task_keeps_its_output_batch_while_polled(self):
        # Review of SH7: a tight wait_ms loop mustn't store every chunk.
        identity = self.start('i=0; while [ $i -lt 2000 ]; do printf x; i=$((i+1)); sleep 0.002; done; sleep 30')
        after, pages, started = 0, 0, time.monotonic()
        while time.monotonic() - started < 3:
            page = self.runtime.call('session.output', {'id': identity, 'after': after, 'wait_ms': 2000})
            for chunk in page['chunks']:
                after = chunk['seq']
                pages += 1
        rate = pages / (time.monotonic() - started)
        print(f'stored chunks per second while polled: {rate:.0f}')
        self.assertLess(rate, 35)
        self.runtime.call('session.stop', {'id': identity})

    def test_a_quiet_task_gets_an_empty_page_when_the_wait_ends(self):
        identity = self.start('printf ready; sleep 30')
        time.sleep(.5)
        after = self.drain(identity)
        started = time.monotonic()
        waiting = self.runtime.send('session.output', {'id': identity, 'after': after, 'wait_ms': 800})
        # Other requests are served meanwhile.
        self.assertIn('sessions', self.runtime.call('snapshot'))
        page = self.runtime.reply(waiting)
        elapsed = time.monotonic() - started
        self.assertEqual(page['chunks'], [])
        self.assertGreaterEqual(elapsed, .75)
        self.assertLess(elapsed, 2)
        # Stop answers a waiting reply without waiting for its end.
        waiting = self.runtime.send('session.output', {'id': identity, 'after': after, 'wait_ms': 5000})
        started = time.monotonic()
        self.runtime.call('session.stop', {'id': identity})
        self.runtime.reply(waiting)
        self.assertLess(time.monotonic() - started, 4)

    def test_an_ended_task_and_existing_output_are_answered_at_once(self):
        identity = self.start('printf done')
        deadline = time.monotonic() + 10
        while next(s for s in self.runtime.call('snapshot')['sessions'] if s['id'] == identity)['state'] == 'running':
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        started = time.monotonic()
        page = self.runtime.call('session.output', {'id': identity, 'after': 0, 'wait_ms': 5000})
        self.assertLess(time.monotonic() - started, 1)
        self.assertIn(b'done', b''.join(base64.b64decode(c['data']) for c in page['chunks']))
        after = page['chunks'][-1]['seq']
        started = time.monotonic()
        self.assertEqual(self.runtime.call('session.output', {'id': identity, 'after': after, 'wait_ms': 5000})['chunks'], [])
        self.assertLess(time.monotonic() - started, 1)


if __name__ == '__main__':
    unittest.main(verbosity=2)
