#!/usr/bin/env python3
"""RG3: the runtime's standard error, which the app keeps as Logs/runtime.log,
has one line for each task's start, end and failure and a lost supervisor,
never its instructions or terminal output. Real isolated runtime, disposable
repositories; no provider."""
import json
import os
import signal
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime
import test_workspace_ownership as ownership


class RuntimeLogTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    git_fault = ownership.OwnershipTests.git_fault

    def start(self, command, title='SECRET_TITLE: fix the thing\nwith a SECRET_DETAIL'):
        return self.client.call('session.start', dict(
            id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Shell',
            program='/bin/sh', args=['-c', command]))

    def logged(self, needle, timeout=5):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            text = self.client.diagnostic_text()
            if needle in text:
                return text
            time.sleep(.02)
        self.fail(f'{needle!r} not logged: {self.client.diagnostic_text()!r}')

    def test_a_task_that_runs_and_ends_is_logged_without_its_text(self):
        self.assertIn('atlas-runtime ', self.logged(f' serving, process {self.client.process.pid}'))
        record = self.start('printf SECRET_OUTPUT; exit 3')
        self.wait_state(record['id'], {'exited'})
        self.logged(f'session {record["id"]}: started (Shell)')
        text = self.logged(f'session {record["id"]}: exited with exit code 3')
        stopped = self.start('printf ready; sleep 30')
        self.wait_state(stopped['id'], {'running'})
        self.client.call('session.stop', {'id': stopped['id']})
        self.wait_state(stopped['id'], {'stopped'})
        text = self.logged(f'session {stopped["id"]}: stopped with exit code')
        self.assertNotIn('SECRET', text)

    def test_a_launch_that_fails_is_logged(self):
        with self.git_fault('exit 57'):
            record = self.start('printf never')
            session = self.wait_state(record['id'], {'failed'})
            text = self.logged(f'session {record["id"]}: failed: ')
        self.assertIn(session['error'].splitlines()[0][:40], text)
        self.assertNotIn('SECRET', text)

    def test_a_lost_supervisor_is_logged(self):
        record = self.start('printf ready; sleep 30')
        self.wait_state(record['id'], {'running'})
        children = subprocess.run(['pgrep', '-P', str(self.client.process.pid)], capture_output=True, text=True).stdout.split()
        supervisors = [int(pid) for pid in children if subprocess.run(
            ['ps', '-p', pid, '-o', 'command='], capture_output=True, text=True).stdout.strip() == str(runtime.BINARY) + ' supervise']
        self.assertEqual(len(supervisors), 1)
        agents = [int(pid) for pid in subprocess.run(['pgrep', '-P', str(supervisors[0])], capture_output=True, text=True).stdout.split()]
        os.kill(supervisors[0], signal.SIGKILL)
        for pid in agents:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        self.wait_state(record['id'], {'interrupted'})
        self.logged(f'session {record["id"]}: its terminal supervisor disconnected')
        self.logged(f'session {record["id"]}: interrupted: Terminal supervisor disconnected')

    def test_the_runtime_stops_its_tasks_cleanly_when_the_app_vanishes(self):
        """The app crashing or being stopped closes the runtime's stdin, stdout
        and stderr at once; its log lines must not stop the shutdown (RG3 review)."""
        self.client.close()
        process = subprocess.Popen([str(runtime.BINARY), 'serve', '--data-dir', str(self.directory)],
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        counter = 0

        def call(method, params):
            nonlocal counter
            counter += 1
            process.stdin.write(json.dumps(dict(version=1, id=str(counter), method=method, params=params)).encode() + b'\n')
            process.stdin.flush()
            while True:
                reply = json.loads(process.stdout.readline())
                if reply['id'] == str(counter):
                    self.assertNotIn('error', reply, reply)
                    return reply['result']
        try:
            call('hello', {})
            record = call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project, title='Vanishing app',
                                                provider='Shell', program='/bin/sh', args=['-c', 'printf ready; sleep 30']))
            deadline = time.monotonic() + 10
            while next(s for s in call('snapshot', {})['sessions'] if s['id'] == record['id'])['state'] != 'running':
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.05)
            # Nobody reads stderr from here on: its next line meets a closed pipe.
            for stream in (process.stderr, process.stdout, process.stdin):
                stream.close()
            self.assertEqual(process.wait(timeout=15), 0)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait(timeout=5)
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        ended = self.state(record['id'])
        self.assertEqual((ended['state'], ended['attention']), ('stopped', False), ended)


if __name__ == '__main__':
    unittest.main()
