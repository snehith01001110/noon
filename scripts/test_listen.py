#!/usr/bin/env python3
"""SH1: a runtime that outlives its connection. `serve --listen` keeps its
tasks when its client leaves and serves the next one with their output;
the newest client wins (the displaced one reads `replaced`); `attach` starts
the runtime when needed and relays to it; `--no-start` without one exits 90;
a runtime with no client and nothing running exits after its idle time;
`shutdown {if_idle}` stops nothing that runs; another user's connection is
refused. Real runtime, disposable repository, private data folder."""
import json
import os
import pwd
import shutil
import signal
import socket
import subprocess
import tempfile
import time
import unittest
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BINARY = Path(os.environ.get('ATLAS_RUNTIME', ROOT / 'Runtime/target/debug/atlas-runtime'))


class Attached:
    """One client: an `attach` process speaking the protocol on its stdio."""

    def __init__(self, data, start=True, env=None):
        self.process = subprocess.Popen(
            [str(BINARY), 'attach', '--data-dir', str(data), '--start' if start else '--no-start'],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env={**os.environ, **(env or {})})

    def line(self, timeout=10):
        deadline = time.monotonic() + timeout
        os.set_blocking(self.process.stdout.fileno(), True)
        import select
        while time.monotonic() < deadline:
            ready, _, _ = select.select([self.process.stdout], [], [], .1)
            if ready:
                text = self.process.stdout.readline()
                if not text:
                    return None
                return json.loads(text)
        raise TimeoutError('no reply')

    def call(self, method, params=None, error=False):
        identity = str(uuid.uuid4())
        self.process.stdin.write((json.dumps(
            {'version': 1, 'id': identity, 'method': method, 'params': params or {}}) + '\n').encode())
        self.process.stdin.flush()
        while True:
            reply = self.line()
            if reply is None:
                raise EOFError('the runtime closed the connection')
            if reply.get('id') == identity:
                if error:
                    return reply['error']['message']
                if 'error' in reply:
                    raise AssertionError(reply['error'])
                return reply['result']

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait(5)
        for stream in (self.process.stdin, self.process.stdout, self.process.stderr):
            stream.close()


def runtime_pids(data):
    """`serve --listen` processes for this data folder."""
    out = subprocess.run(['ps', '-eo', 'pid=,args='], capture_output=True, text=True).stdout
    return [int(line.split()[0]) for line in out.splitlines()
            if f'serve --data-dir {data} --listen' in line]


class ListenTests(unittest.TestCase):
    def setUp(self):
        # /tmp, not ATLAS_TEST_TMPDIR: a socket path must stay under macOS's
        # 104 bytes, and a Noon task's workspace is deep (review of SH1).
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-listen-', dir='/tmp')
        self.root = Path(self.temp.name).resolve()
        self.data = self.root / 'data'
        self.repo = self.root / 'repo'
        self.repo.mkdir()
        for args in (['init', '-q', '-b', 'main'], ['config', 'user.email', 't@example.invalid'],
                     ['config', 'user.name', 'T']):
            self.git(*args)
        (self.repo / 'README.md').write_text('fixture\n')
        self.git('add', 'README.md')
        self.git('commit', '-qm', 'fixture')
        self.clients = []

    def tearDown(self):
        for client in self.clients:
            client.close()
        for pid in runtime_pids(self.data):
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + 10
        while runtime_pids(self.data) and time.monotonic() < deadline:
            time.sleep(.05)
        self.temp.cleanup()

    def git(self, *args):
        return subprocess.check_output([shutil.which('git'), '-C', str(self.repo), *args]).decode()

    def attach(self, **options):
        client = Attached(self.data, **options)
        self.clients.append(client)
        return client

    def state(self, client, identity):
        return next(s for s in client.call('snapshot')['sessions'] if s['id'] == identity)

    def wait_state(self, client, identity, states, timeout=15):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            session = self.state(client, identity)
            if session['state'] in states:
                return session
            time.sleep(.1)
        self.fail(f'{identity} never reached {states}: {session}')

    def counter_task(self, client):
        project = client.call('project.add', {'path': str(self.repo)})['id']
        identity = str(uuid.uuid4())
        client.call('session.start', dict(
            id=identity, project_id=project, title='Counter', provider='Shell',
            program='/bin/sh', args=['-c', 'i=0; while true; do i=$((i+1)); echo tick-$i; sleep 1; done']))
        self.wait_state(client, identity, {'running'})
        return identity

    def output(self, client, identity):
        text, after = b'', 0
        while True:
            page = client.call('session.output', {'id': identity, 'after': after})
            for chunk in page['chunks']:
                import base64
                text += base64.b64decode(chunk['data'])
                after = chunk['seq']
            if not page.get('more'):
                return text.decode(errors='replace')

    def test_a_task_outlives_its_client_and_the_next_one_reads_its_output(self):
        first = self.attach()
        hello = first.call('hello')
        self.assertIn('serve_listen_v1', hello['capabilities'])
        # Rust's name for the OS: `macos` on a Mac, `linux` on a host.
        expected = {'darwin': 'macos'}.get(os.uname().sysname.lower(), os.uname().sysname.lower())
        self.assertEqual(hello['host']['os'], expected)
        self.assertTrue(hello['build'])
        identity = self.counter_task(first)
        first.close()
        time.sleep(3)
        second = self.attach()
        self.assertEqual(self.wait_state(second, identity, {'running'})['state'], 'running')
        deadline = time.monotonic() + 5
        while 'tick-4' not in self.output(second, identity) and time.monotonic() < deadline:
            time.sleep(.2)
        self.assertIn('tick-4', self.output(second, identity))
        self.assertEqual(len(runtime_pids(self.data)), 1)
        second.call('session.stop', {'id': identity})
        self.wait_state(second, identity, {'stopped'})

    def test_the_newest_client_wins(self):
        first = self.attach()
        first.call('hello')
        second = self.attach()
        second.call('hello')
        displaced = first.line()
        self.assertEqual(displaced['error']['code'], 'replaced')
        self.assertIsNone(first.line())
        self.assertIn('protocol_version', second.call('hello'))

    def test_attach_without_start_finds_no_runtime(self):
        client = self.attach(start=False)
        self.assertEqual(client.process.wait(10), 90)
        self.assertFalse(runtime_pids(self.data))

    def test_two_starts_at_once_share_one_runtime(self):
        clients = [self.attach() for _ in range(2)]
        for process in (c.process for c in clients):
            process.stdin.write(b'{"version":1,"id":"h","method":"hello","params":{}}\n')
            process.stdin.flush()
        time.sleep(2)
        self.assertEqual(len(runtime_pids(self.data)), 1)
        # Both reached the one runtime; the later connection displaced the other.
        lines = [[], []]
        for index, client in enumerate(clients):
            while (reply := client.line(timeout=2)) is not None:
                lines[index].append(reply)
                if reply.get('id') == 'h' and client.process.poll() is None:
                    break
        codes = [next((r['error']['code'] for r in got if 'error' in r), None) for got in lines]
        self.assertEqual(sorted(codes, key=str), [None, 'replaced'], lines)

    def test_an_idle_runtime_exits_and_a_busy_one_stays(self):
        client = self.attach(env={'ATLAS_IDLE_EXIT_SECS': '2'})
        identity = self.counter_task(client)
        message = client.call('shutdown', {'if_idle': True})
        self.assertEqual(message, {'stopped': False, 'reason': 'tasks_running', 'count': 1})
        client.close()
        time.sleep(4)
        self.assertEqual(len(runtime_pids(self.data)), 1, 'exited with a task running')
        client = self.attach()
        client.call('session.stop', {'id': identity})
        self.wait_state(client, identity, {'stopped'})
        client.close()
        deadline = time.monotonic() + 15
        while runtime_pids(self.data) and time.monotonic() < deadline:
            time.sleep(.1)
        self.assertFalse(runtime_pids(self.data), 'an idle runtime kept running')
        log = (self.data / 'Logs/runtime.log').read_text()
        self.assertIn('no client and nothing running; exiting', log)

    def test_shutdown_stops_tasks_and_the_runtime(self):
        client = self.attach()
        identity = self.counter_task(client)
        self.assertEqual(client.call('shutdown')['stopped'], True)
        deadline = time.monotonic() + 10
        while runtime_pids(self.data) and time.monotonic() < deadline:
            time.sleep(.05)
        self.assertFalse(runtime_pids(self.data))
        again = self.attach()
        self.assertIn(self.state(again, identity)['state'], {'stopped', 'interrupted'})

    def test_logs_tail_reads_the_runtime_log(self):
        client = self.attach()
        text = client.call('logs.tail', {'bytes': 4096})['text']
        self.assertIn('serving, process', text)

    def test_a_stale_socket_is_replaced(self):
        self.data.mkdir(mode=0o700)
        stale = socket.socket(socket.AF_UNIX)
        stale.bind(str(self.data / 'control.sock'))
        stale.close()
        self.assertIn('protocol_version', self.attach().call('hello'))

    @unittest.skipUnless(os.geteuid() == 0, 'needs root to connect as another user')
    def test_another_user_is_refused(self):
        self.attach().call('hello')
        nobody = pwd.getpwnam('nobody')
        os.chmod(self.root, 0o755)
        os.chmod(self.data, 0o755)
        os.chmod(self.data / 'control.sock', 0o777)
        probe = subprocess.run(
            ['python3', '-c', 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); '
             's.sendall(b\'{"version":1,"id":"x","method":"hello","params":{}}\\n\'); s.settimeout(3); '
             'print(repr(s.recv(100)))', str(self.data / 'control.sock')],
            user=nobody.pw_uid, group=nobody.pw_gid, capture_output=True, text=True, timeout=15)
        self.assertNotIn('protocol_version', probe.stdout + probe.stderr)
        self.assertIn('refused a connection from another user',
                      (self.data / 'Logs/runtime.log').read_text())


if __name__ == '__main__':
    unittest.main(verbosity=2)
