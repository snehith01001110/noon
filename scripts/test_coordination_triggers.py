#!/usr/bin/env python3
"""LM4: a running task's worktree changes reach the code graph's indexer as
deltas (`activity.read`'s `codegraph` counts them per project): once when the
task starts, then a moment after it writes, at most one per second or three
under a steady stream; a Git commit in the task lists it again; an ended task's
writes don't reach it. Real runtime, real PTY sessions, real files."""
import base64
import hashlib
import time
import unittest
from pathlib import Path

import test_runtime as runtime
import test_git_activity as git_activity
import test_workspace_watch as workspace_watch


class CoordinationTriggerTests(unittest.TestCase):
    setUp_runtime = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    launch = runtime.RuntimeTests.launch
    wait_output = runtime.RuntimeTests.wait_output
    events = git_activity.GitActivityTests.events
    command = git_activity.GitActivityTests.command
    wait_event = git_activity.GitActivityTests.wait_event
    start_shell = workspace_watch.WorkspaceWatchTests.start_shell

    def setUp(self):
        self.setUp_runtime()
        (self.repo/'src').mkdir()
        (self.repo/'src/app.js').write_text("import { b } from './b';\n")
        (self.repo/'src/b.js').write_text('export const b = 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        # A map, then its code graph: the project is followed.
        target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
        self.until(lambda: (j := self.client.call('project.architecture.read', {'id': self.project})['job'])['state'] == 'idle'
                   and j['generation'] >= target, 'the map', 120)
        self.until(lambda: (self.status() or {}).get('state') == 'complete', 'the base', 120)

    def status(self):
        return self.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(self.project)

    def deltas(self):
        return (self.status() or {}).get('deltas', 0)

    def until(self, predicate, message, timeout=10):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(.05)
        self.fail(f'timed out waiting for {message}')

    def test_writes_reach_the_indexer_debounced_and_ended_tasks_stop(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        # Listed once it settles (2 s after it starts).
        self.until(lambda: self.deltas() >= 1, 'the first listing', 8)
        time.sleep(1.5)
        settled = self.deltas()
        self.assertEqual(settled, 1, 'one listing at the start')
        # A write: one delta within the latency cap (watcher window + 1 s quiet).
        written = time.monotonic()
        (workspace/'src/new.js').write_text('export const n = 1;\n')
        self.until(lambda: self.deltas() > settled, 'a delta after a write', 6)
        self.assertLess(time.monotonic() - written, 4.5)
        time.sleep(1.5)
        after_write = self.deltas()
        # A steady stream for 4 s: deltas at most every 3 s, not one per write.
        for index in range(40):
            (workspace/'src/app.js').write_text(f"import {{ b }} from './b';\n// {index}\n")
            time.sleep(.1)
        time.sleep(2)
        stream = self.deltas() - after_write
        self.assertGreaterEqual(stream, 1)
        self.assertLessEqual(stream, 3, f'{stream} deltas for 40 writes')
        # A commit in the task lists it again.
        before = self.deltas()
        self.command(session, 'git add -A && git commit -qm wip')
        self.until(lambda: self.deltas() > before, 'a listing after the commit', 8)
        # Ended: its writes no longer reach the indexer.
        self.client.call('session.input', {'id': session['id'], 'data': base64.b64encode(b'exit 0\n').decode()})
        self.wait_state(session['id'], {'exited', 'stopped'})
        time.sleep(2)
        ended = self.deltas()
        (workspace/'src/late.js').write_text('late\n')
        time.sleep(4)
        self.assertEqual(self.deltas(), ended, 'an ended task hears nothing')

    def test_after_a_restart_an_ended_task_hears_saves_and_git_panel_writes(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        self.client.call('session.input', {'id': session['id'], 'data': base64.b64encode(b'exit 0\n').decode()})
        self.wait_state(session['id'], {'exited', 'stopped'})
        # Noon reopens: the task is known from its retained workspace.
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
        self.until(lambda: (j := self.client.call('project.architecture.read', {'id': self.project})['job'])['state'] == 'idle'
                   and j['generation'] >= target, 'the map', 120)
        self.until(lambda: (self.status() or {}).get('state') == 'complete', 'the base', 120)
        # The base lists it once (a new base lists every task of the project).
        self.until(lambda: self.deltas() >= 1, 'the listing after the base', 8)
        time.sleep(1.5)
        before = self.deltas()
        # The user's save in the ended task.
        previous = (workspace / 'src/b.js').read_bytes()
        path_id = base64.b64encode(b'src/b.js').decode()
        reply = self.client.call('files.write', dict(root={'session': session['id']}, id=path_id,
                                 base64=base64.b64encode(b'export const b = 2;\n').decode(),
                                 expected_digest=hashlib.sha256(previous).hexdigest()), timeout=30)
        self.assertEqual(reply['result'], 'written', reply)
        self.until(lambda: self.deltas() > before, 'a delta after the save', 6)
        time.sleep(1.5)
        before = self.deltas()
        # A Git panel discard in it.
        self.client.call('session.git.discard', dict(id=session['id'], paths=[path_id], confirmed=True))
        self.until(lambda: self.deltas() > before, 'a delta after the discard', 6)


if __name__ == '__main__':
    unittest.main()
