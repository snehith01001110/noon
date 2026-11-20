#!/usr/bin/env python3
"""Owned noisy terminals must finish even when their parent cannot read output."""
from contextlib import closing
import base64
import json
import os
import shlex
import signal
import sqlite3
import subprocess
import time
import unittest

import test_runtime as runtime


class TerminalShutdownTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def tearDown(self):
        self.client.close()
        result = self._outcome.result
        failed = any(test is self for test, _ in result.failures + result.errors)
        if failed:
            self.temp._finalizer.detach()
            print('Retained failed terminal shutdown fixture:', self.root, flush=True)
        else:
            self.temp.cleanup()

    def noisy(self):
        marker = self.root / 'owned-child.pid'
        command = ('trap "" TERM; printf "%s" "$$" > ' + shlex.quote(str(marker))
                   + '; while :; do printf "ATLAS_NOISY_TERMINAL_OUTPUT"; done')
        return marker, command

    def pid(self, marker):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if marker.exists():
                value = marker.read_text().strip()
                if value.isdecimal():
                    return int(value)
            time.sleep(.01)
        self.fail('owned child did not write a complete fixture PID')

    def assert_gone(self, pid, timeout=3):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            result = subprocess.run(['ps', '-p', str(pid), '-o', 'pid=,ppid=,stat=,command='],
                                    capture_output=True, text=True)
            if not result.stdout.strip():
                return
            time.sleep(.02)
        self.fail('Owned process remains: ' + result.stdout)

    def supervised(self):
        session, _ = self.launch('true')
        session = self.wait_state(session['id'], {'exited'})
        self.client.close()
        with closing(sqlite3.connect('file:' + str(self.directory / 'atlas.sqlite3')
                                    + '?mode=ro', uri=True)) as db:
            metadata = {key: json.loads(value) for key, value in
                        db.execute('SELECT key,value FROM metadata')
                        if key.startswith(('repository_identity:', 'worktree_identity:'))}
        identity = metadata['repository_identity:' + self.project]
        iso = json.loads((self.repo / '.git/atlas-iso/state.json').read_text())
        marker, command = self.noisy()
        session.update(program='/bin/sh', args=['-c', command],
                       repository_identity=identity,
                       worktree_identity=metadata['worktree_identity:' + session['id']],
                       git_common_dir=identity['common']['path'],
                       atlas_owner_record=iso['active_worktrees'][session['branch']]['atlas_owner'])
        process = subprocess.Popen([str(runtime.BINARY), 'supervise'], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            process.stdin.write(json.dumps(session).encode() + b'\n')
            process.stdin.flush()
            # Poll before readline so a broken startup cannot hang the test harness.
            import select
            self.assertTrue(select.select([process.stdout], [], [], 5)[0])
            self.assertEqual(json.loads(process.stdout.readline())['kind'], 'started')
            return process, self.pid(marker)
        except BaseException:
            self.finish_probe(process)
            raise

    def finish_probe(self, process):
        if process.poll() is None:
            # This Popen is the exact private supervisor created by this test.
            process.terminate()
            process.wait(timeout=3)
        for stream in (process.stdin, process.stdout, process.stderr):
            if not stream.closed:
                stream.close()

    def test_broken_output_reaps_noisy_child(self):
        process, child = self.supervised()
        try:
            process.stdout.close()
            process.stdin.close()
            process.wait(timeout=4)
            self.assert_gone(child)
        finally:
            self.finish_probe(process)

    def test_parent_eof_reaps_child_while_output_remains_saturated(self):
        process, child = self.supervised()
        try:
            time.sleep(.2)
            process.stdin.close()
            # Keep stdout open and deliberately unread: the independent watchdog
            # must complete its exact child before output delivery resumes.
            self.assert_gone(child, timeout=2.5)
            process.stdout.close()
            process.wait(timeout=4)
        finally:
            self.finish_probe(process)

    def test_invalid_control_with_undeliverable_output_reaps_child(self):
        process, child = self.supervised()
        try:
            process.stdin.write(b'{"kind":"input","data":"invalid-base64"}\n')
            process.stdin.flush()
            time.sleep(.15)
            process.stdout.close()
            process.wait(timeout=4)
            self.assert_gone(child)
        finally:
            self.finish_probe(process)

    def test_runtime_crash_reaps_noisy_supervisor_and_preserves_history(self):
        marker, command = self.noisy()
        session, _ = self.launch(command)
        running = self.wait_state(session['id'], {'running'})
        child = self.pid(marker)
        children = subprocess.run(['pgrep', '-P', str(self.client.process.pid)],
                                  capture_output=True, text=True)
        supervisors = []
        for value in children.stdout.split():
            command_line = subprocess.run(['ps', '-p', value, '-o', 'command='],
                                          capture_output=True, text=True).stdout.strip()
            if command_line == str(runtime.BINARY) + ' supervise':
                supervisors.append(int(value))
        self.assertEqual(len(supervisors), 1)
        deadline = time.monotonic() + 3
        # A live producer may always outrun a helper that drains until empty.
        # Poll one bounded page so the original deadline remains reachable.
        while True:
            page = self.client.call('session.output', {'id': session['id'], 'after': 0})
            output = b''.join(base64.b64decode(chunk['data']) for chunk in page['chunks'])
            if b'ATLAS_NOISY_TERMINAL_OUTPUT' in output:
                break
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.02)
        # TP1: output is stored a tick (200 ms) after it is served; a helper
        # killed outright loses at most that.
        time.sleep(.5)
        self.client.process.kill()
        self.client.process.wait(timeout=3)
        try:
            self.assert_gone(child, timeout=3)
            self.assert_gone(supervisors[0], timeout=3)
        finally:
            # A failing-before probe may retain an exact private supervisor.
            if subprocess.run(['ps', '-p', str(supervisors[0]), '-o', 'command='],
                              capture_output=True, text=True).stdout.strip() == str(runtime.BINARY) + ' supervise':
                os.kill(supervisors[0], signal.SIGTERM)
                self.assert_gone(supervisors[0], timeout=3)
                self.assert_gone(child, timeout=3)
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        after = self.state(session['id'])
        self.assertEqual(after['state'], 'interrupted')
        for key in ('id', 'project_id', 'workspace', 'branch', 'base_commit', 'created_at'):
            self.assertEqual(after[key], running[key])
        self.assertIn(b'ATLAS_NOISY_TERMINAL_OUTPUT', self.output(session['id']))
        self.assertEqual(self.git('status', '--porcelain'), '')


if __name__ == '__main__':
    unittest.main()
