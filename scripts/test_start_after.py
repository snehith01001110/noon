#!/usr/bin/env python3
"""PA5 (PARALLEL_SPRINT.md): a task that starts after another is merged.
Real runtime, real merges, stand-in tasks (shell programs).

- A waiting task is listed in the snapshot and starts by itself once the
  task it waits for is merged, on the branch as it is then (its base is the
  merge commit).
- An awaited task stopped without a merge leaves it waiting, with a reason;
  start now and cancel work at any time.
- Two waiting tasks start in the order they were made.
- A waiting task survives a runtime restart, and starts at the next merge."""
import json
import sqlite3
import subprocess
import time
import unittest
import uuid

import parallel_fixture as fixture
import test_parallel_scenario as scenario
import test_runtime as runtime


class StartAfterTests(scenario.ParallelScenarioTests):
    # Only this file's tests.
    for _name in [n for n in dir(scenario.ParallelScenarioTests) if n.startswith('test_')]:
        locals()[_name] = None
    del _name

    def launch_params(self, title):
        return {'id': str(uuid.uuid4()), 'project_id': self.project, 'title': title, 'provider': 'Shell',
                'program': '/bin/sh', 'args': ['-c', 'sleep 600']}

    def wait_for(self, after, title):
        start = self.launch_params(title)
        record = self.client.call('session.after.create', {'start': start, 'after': after['id']})
        self.assertEqual((record['id'], record['state']), (start['id'], 'waiting'), record)
        return start['id']

    def waiting(self):
        return {w['id']: w for w in self.client.call('snapshot').get('waiting', [])}

    def sessions(self):
        return {s['id']: s for s in self.client.call('snapshot')['sessions']}

    def merged_a(self):
        a = self.start_shell()
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        self.commit(a, 'A')
        return a

    def test_a_waiting_task_starts_on_the_merge(self):
        self.assertIn('start_after_v1', self.client.call('hello')['capabilities'])
        a = self.merged_a()
        first = self.wait_for(a, 'Receipt, after A')
        second = self.wait_for(a, 'Second, after A')
        self.assertEqual(list(self.waiting()), [first, second])
        self.assertNotIn(first, self.sessions())
        merged = self.merge(a)
        self.until(lambda: all(self.sessions().get(t, {}).get('state') == 'running' for t in (first, second)),
                   'the waiting tasks started', 60)
        self.assertEqual(self.waiting(), {})
        tasks = self.sessions()
        # Started on the branch as it is after the merge, in creation order.
        for task in (first, second):
            self.assertEqual(tasks[task]['base_commit'], merged, tasks[task])
        self.assertLessEqual(tasks[first]['created_at'], tasks[second]['created_at'])
        head = subprocess.run(['git', '-C', tasks[first]['workspace'], 'rev-parse', 'HEAD'],
                              capture_output=True, text=True, check=True).stdout.strip()
        self.assertEqual(head, merged)

    def test_an_awaited_task_ended_unmerged_leaves_it_waiting_and_says_why(self):
        a = self.merged_a()
        waiting = self.wait_for(a, 'After A')
        self.finished(a)
        record = self.waiting()[waiting]
        self.assertEqual(record['state'], 'waiting')
        self.assertIn('ended without being merged', record['reason'])
        self.assertNotIn(waiting, self.sessions())
        # Start now: it starts at once, on the branch as it is.
        started = self.client.call('session.after.start', {'id': waiting})
        self.assertEqual(started['id'], waiting)
        self.assertIn(waiting, self.sessions())
        self.assertEqual(self.waiting(), {})

    def test_cancel(self):
        a = self.merged_a()
        waiting = self.wait_for(a, 'After A')
        self.client.call('session.after.cancel', {'id': waiting})
        self.assertEqual(self.waiting(), {})
        self.merge(a)
        time.sleep(1)
        self.assertNotIn(waiting, self.sessions())

    def test_a_waiting_task_is_refused_for_another_project_or_a_task_id_in_use(self):
        a = self.merged_a()
        start = self.launch_params('After A')
        start['id'] = a['id']
        with self.assertRaises(Exception):
            self.client.call('session.after.create', {'start': start, 'after': a['id']})
        with self.assertRaises(Exception):
            self.client.call('session.after.create', {'start': self.launch_params('x'), 'after': str(uuid.uuid4())})
        # The same request again is the same waiting task.
        start = self.launch_params('After A')
        one = self.client.call('session.after.create', {'start': start, 'after': a['id']})
        two = self.client.call('session.after.create', {'start': start, 'after': a['id']})
        self.assertEqual(one, two)

    def test_a_request_that_could_never_start_is_refused_at_once(self):
        a = self.start_shell()
        for wrong, said in (({'args': ['x' * 9000]}, 'invalid command arguments'),
                            ({'agent_options': ['--model', 'x']}, 'Agent options are for'),
                            ({'title': 'x' * 2_000_000}, 'task instructions'),
                            ({'surprise': 1}, 'surprise')):
            start = {**self.launch_params('After A'), **wrong}
            with self.assertRaisesRegex(Exception, said):
                self.client.call('session.after.create', {'start': start, 'after': a['id']})
        self.assertEqual(self.waiting(), {})

    def test_a_waiting_task_survives_a_restart(self):
        a = self.merged_a()
        waiting = self.wait_for(a, 'After A')
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.assertIn(waiting, self.waiting())
        self.assertNotIn(waiting, self.sessions())
        # The awaited task (ended with the runtime) is merged now: it starts.
        merged = self.merge(a)
        self.until(lambda: self.sessions().get(waiting, {}).get('state') == 'running', 'the waiting task started', 60)
        self.assertEqual(self.sessions()[waiting]['base_commit'], merged)


class StartAfterRepairTests(StartAfterTests):
    for _name in [n for n in dir(StartAfterTests) if n.startswith('test_')]:
        locals()[_name] = None
    del _name

    def test_only_a_merge_after_the_waiter_was_made_counts(self):
        """PA5 review: A merged once and still working doesn't release a new
        waiter; A's next merge does."""
        a = self.merged_a()
        first = self.merge(a)
        waiting = self.wait_for(a, 'After A again')
        time.sleep(1)
        self.assertNotIn(waiting, self.sessions())
        self.assertIn(waiting, self.waiting())
        fixture.write(a['workspace'], {'shop/extra.py': 'EXTRA = 1\n'})
        self.commit(a, 'A again')
        second = self.merge(a)
        self.assertNotEqual(first, second)
        self.until(lambda: self.sessions().get(waiting, {}).get('state') == 'running', 'the waiter started', 60)
        self.assertEqual(self.sessions()[waiting]['base_commit'], second)

    def test_a_start_a_stop_interrupted_starts_at_the_next_start(self):
        a = self.merged_a()
        waiting = self.wait_for(a, 'After A')
        self.client.close()
        database = sqlite3.connect(self.directory / 'atlas.sqlite3')
        key = f'start_after:{waiting}'
        record = json.loads(database.execute('SELECT value FROM metadata WHERE key=?', (key,)).fetchone()[0])
        record['state'] = 'starting'
        database.execute('UPDATE metadata SET value=? WHERE key=?', (json.dumps(record), key))
        database.commit()
        database.close()
        self.client = runtime.Client(self.directory)
        self.until(lambda: waiting in self.sessions(), 'the interrupted start', 30)
        self.assertNotIn(waiting, self.waiting())

    def test_the_draft_a_waiter_starts_from_isnt_offered(self):
        """PA5b review: the draft a waiting task will start from isn't listed
        as a draft to launch; cancelled, it is again."""
        a = self.merged_a()
        draft = {'id': str(uuid.uuid4()), 'project_id': self.project, 'title': 'After A', 'provider': 'Shell'}
        self.client.call('draft.save', draft)
        start = dict(self.launch_params('After A'), draft_id=draft['id'])
        self.client.call('session.after.create', {'start': start, 'after': a['id']})
        drafts = lambda: [d['id'] for d in self.client.call('snapshot')['drafts']]
        self.assertNotIn(draft['id'], drafts())
        self.client.call('session.after.cancel', {'id': start['id']})
        self.assertIn(draft['id'], drafts())

    def test_a_failed_start_now_stays_waiting_with_its_error(self):
        a = self.merged_a()
        start = self.launch_params('After A')
        start['program'] = '/nowhere/agent'
        self.client.call('session.after.create', {'start': start, 'after': a['id']})
        with self.assertRaises(Exception):
            self.client.call('session.after.start', {'id': start['id']})
        record = self.waiting()[start['id']]
        self.assertEqual(record['state'], 'waiting')
        self.assertIn('installed executable', record['error'])


if __name__ == '__main__':
    unittest.main()
