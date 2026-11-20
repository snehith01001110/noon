#!/usr/bin/env python3
"""TP0: `runtime.health` (capability `runtime_health_v1`) says where the
control loop's time went: each request's and task event's wait in the
loop's queue, each turn, each commit of the loop's connection, and a probe
of the data folder (its file system, fsyncs and locks). A debug runtime's
`ATLAS_TEST_COMMIT_DELAY_MS` makes every commit as slow as a slow disk's
fsync, which is how the terminal sprint reproduces a network home folder.
Real runtime over stdio, disposable repository."""
import base64
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_output_wait import BINARY, Runtime  # noqa: E402


class SlowRuntime(Runtime):
    """A runtime whose commits each take `delay_ms` longer (debug builds)."""

    def __init__(self, data, delay_ms=0):
        environment = dict(os.environ)
        environment.pop('ATLAS_TEST_COMMIT_DELAY_MS', None)
        if delay_ms:
            environment['ATLAS_TEST_COMMIT_DELAY_MS'] = str(delay_ms)
        self.process = subprocess.Popen([str(BINARY), 'serve', '--data-dir', str(data)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, env=environment)
        self.replies = {}


class RuntimeHealthTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-health-', dir=os.environ.get('ATLAS_TEST_TMPDIR'))
        self.root = Path(self.temp.name)
        self.repo = self.root / 'repo'
        self.repo.mkdir()
        git = shutil.which('git')
        for args in (['init', '-q', '-b', 'main'], ['config', 'user.email', 't@example.invalid'],
                     ['config', 'user.name', 'T']):
            subprocess.run([git, '-C', str(self.repo), *args], check=True)
        (self.repo / 'README.md').write_text('fixture\n')
        subprocess.run([git, '-C', str(self.repo), 'add', '.'], check=True)
        subprocess.run([git, '-C', str(self.repo), 'commit', '-qm', 'fixture'], check=True)
        self.runtimes = []

    def tearDown(self):
        for runtime in self.runtimes:
            runtime.close()
        self.temp.cleanup()

    def open(self, delay_ms=0, name='data'):
        runtime = SlowRuntime(self.root / name, delay_ms)
        self.runtimes.append(runtime)
        self.assertIn('runtime_health_v1', runtime.call('hello')['capabilities'])
        project = runtime.call('project.add', {'path': str(self.repo)})['id']
        return runtime, project

    def start(self, runtime, project, command):
        identity = str(uuid.uuid4())
        runtime.call('session.start', dict(id=identity, project_id=project, title='Health',
                                           provider='Shell', program='/bin/sh', args=['-c', command]))
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            session = next(s for s in runtime.call('snapshot')['sessions'] if s['id'] == identity)
            if session['state'] != 'preparing':
                return identity
            time.sleep(.05)
        self.fail('never started')

    def type_and_time(self, runtime, identity, count=10):
        """Echo times in ms, as the app waits for them (`wait_ms`)."""
        time.sleep(.5)
        after = 0
        while True:
            page = runtime.call('session.output', {'id': identity, 'after': after})
            after = page['chunks'][-1]['seq'] if page['chunks'] else after
            if not page['more']:
                break
        timings = []
        for index in range(count):
            waiting = runtime.send('session.output', {'id': identity, 'after': after, 'wait_ms': 3000})
            time.sleep(.1)
            sent = time.monotonic()
            runtime.call('session.input', {'id': identity, 'data': base64.b64encode(f'k{index}\n'.encode()).decode()})
            page = runtime.reply(waiting)
            timings.append((time.monotonic() - sent) * 1000)
            self.assertIn(f'got:k{index}'.encode(), b''.join(base64.b64decode(c['data']) for c in page['chunks']))
            after = page['chunks'][-1]['seq']
        return timings

    def test_health_reports_the_queue_turns_commits_and_the_data_folder(self):
        runtime, project = self.open()
        identity = self.start(runtime, project, "stty -echo 2>/dev/null; while read line; do printf 'got:%s\\n' \"$line\"; done")
        runtime.call('runtime.health', {'reset': True})
        self.type_and_time(runtime, identity, count=5)
        health = runtime.call('runtime.health')
        for series in ('request_queue', 'event_queue', 'turns', 'tails', 'relaxed_commits'):
            self.assertGreater(health[series]['count'], 0, series)
            self.assertIsNotNone(health[series]['p95_ms'], series)
        self.assertIn('commits', health)
        deadline = time.monotonic() + 10
        while health['data_folder'].get('state') == 'running' and time.monotonic() < deadline:
            time.sleep(.1)
            health = runtime.call('runtime.health')
        folder = health['data_folder']
        self.assertNotIn('error', folder, folder)
        self.assertEqual(len(folder['fsync_ms']), 5)
        self.assertEqual(len(folder['lock_ms']), 5)
        self.assertTrue(folder['filesystem'])
        self.assertFalse((self.root / 'data' / 'health-probe.tmp').exists())
        runtime.call('session.stop', {'id': identity})

    def test_an_echo_never_waits_for_a_slow_commit(self):
        """TP1: output is served from memory and stored a tick later in a
        commit that doesn't fsync, so 60 ms commits (a slow disk) leave the
        echo as fast as on a fast disk (before TP1: 17 ms became 87 ms)."""
        command = "stty -echo 2>/dev/null; while read line; do printf 'got:%s\\n' \"$line\"; done"
        fast, fast_project = self.open(name='fast')
        fast_echo = self.type_and_time(fast, self.start(fast, fast_project, command))
        slow, slow_project = self.open(delay_ms=60, name='slow')
        slow.call('runtime.health', {'reset': True})
        slow_echo = self.type_and_time(slow, self.start(slow, slow_project, command))
        health = slow.call('runtime.health')
        print(f'echo median {statistics.median(fast_echo):.1f} ms (fast disk), '
              f'{statistics.median(slow_echo):.1f} ms (60 ms commits); synced commits {health["commits"]["count"]}, '
              f'relaxed {health["relaxed_commits"]["count"]}')
        self.assertLess(statistics.median(slow_echo), 45, slow_echo)
        # Task-state records still sync (TP3); no keystroke's echo does.
        self.assertLess(health['commits']['count'], len(slow_echo), 'typing makes no synced commit')
        self.assertGreater(health['relaxed_commits']['count'], 0, 'the output is stored')

    def test_typing_beside_working_agents_on_a_slow_disk(self):
        """Four agents with 30 ms commits: two redrawing their screens (as
        Claude Code and Codex do) and two writing files in their workspaces.
        Before TP1 each batch of their output was a synced commit on the
        loop, and before TP3 each file they wrote; the loop fell behind."""
        runtime, project = self.open(delay_ms=30)
        redraw = "while :; do printf '\\033[H\\033[2J'; seq 1 30; sleep 0.03; done"
        writer = "i=0; while :; do i=$((i+1)); echo $i > noisy-$i.txt; printf 'wrote %s\\n' $i; sleep 0.1; done"
        noisy = [self.start(runtime, project, redraw if index % 2 == 0 else writer) for index in range(4)]
        echo = self.start(runtime, project, "stty -echo 2>/dev/null; while read line; do printf 'got:%s\\n' \"$line\"; done")
        time.sleep(1)
        runtime.call('runtime.health', {'reset': True})
        started = time.monotonic()
        timings = self.type_and_time(runtime, echo, count=10)
        health = runtime.call('runtime.health')
        seconds = time.monotonic() - started
        print(f'echo p50 {statistics.median(timings):.1f} ms, max {max(timings):.1f} ms beside 4 working agents; '
              f'synced commits {health["commits"]["count"] / seconds:.1f}/s, relaxed {health["relaxed_commits"]["count"] / seconds:.1f}/s; '
              f'request queue p95 {health["request_queue"]["p95_ms"]} ms')
        self.assertLess(statistics.median(timings), 60, timings)
        self.assertLess(health['commits']['count'] / seconds, 2, health['commits'])
        # The sprint's bar: output stored 5 times a second and the work
        # records' batches (TP3) at most as often.
        self.assertLessEqual(health['relaxed_commits']['count'] / seconds, 10, health['relaxed_commits'])
        for identity in noisy + [echo]:
            runtime.call('session.stop', {'id': identity})


if __name__ == '__main__':
    unittest.main()
