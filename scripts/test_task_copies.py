#!/usr/bin/env python3
"""XP6: a task started with `also` gets one record, one workspace, one branch and
one baseline per extra project, all prepared before its agent starts and sharing
its state; a task without `also` is unchanged. Real runtime, disposable
repositories, private app data; failures, kills and restarts keep every
workspace."""
import fcntl
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime

NOT_THE_TASK = 'This workspace belongs to another task'


class TaskCopiesTests(unittest.TestCase):
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    wait_all_started = runtime.RuntimeTests.wait_all_started

    def setUp(self):
        runtime.RuntimeTests.setUp(self)
        self.projects = {'a': self.project}
        self.repos = {'a': self.repo}
        for name in ('b', 'c', 'd'):
            repo = self.root / f'repo-{name}'
            repo.mkdir()
            self.run_git(repo, 'init', '-q', '-b', 'main')
            (repo / 'README.md').write_text(f'{name}\n')
            self.run_git(repo, 'add', '.')
            self.run_git(repo, 'commit', '-qm', name)
            self.repos[name] = repo
            self.projects[name] = self.client.call('project.add', {'path': str(repo)})['id']
        self.marker = self.root / 'started'

    def run_git(self, repo, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(repo), '-c', 'user.email=t@example.invalid',
                                        '-c', 'user.name=t', *args], stderr=subprocess.STDOUT).decode().strip()

    def until(self, condition, what, seconds=20):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if condition():
                return
            time.sleep(.05)
        self.fail('timed out waiting for ' + what)

    def start(self, project='a', also=(), seconds=60, task_id=None, error=False):
        args = dict(id=task_id or str(uuid.uuid4()), project_id=self.projects[project], title='Work across\nprojects',
                    provider='Shell', program='/bin/sh',
                    args=['-c', f'pwd >> {self.marker}; sleep {seconds}'])
        if also:
            args['also'] = [{'id': str(uuid.uuid4()), 'project_id': self.projects[p]} for p in also]
        return self.client.call('session.start', args, error=error, timeout=60), args

    def sessions(self):
        return {s['id']: s for s in self.client.call('snapshot')['sessions']}

    def copies(self, task):
        """In the order the copies were made."""
        with sqlite3.connect(self.directory / 'atlas.sqlite3') as db:
            order = [r[0] for r in db.execute('SELECT id FROM sessions ORDER BY rowid')]
        found = [s for s in self.sessions().values() if s.get('copy_of') == task['id']]
        return sorted(found, key=lambda s: order.index(s['id']))

    def started_in(self):
        return self.marker.read_text().splitlines() if self.marker.exists() else []

    def test_a_task_and_its_copies_are_prepared_then_its_agent_starts_once(self):
        self.assertIn('task_copies_v1', self.client.call('hello')['capabilities'])
        task, args = self.start(also=('b', 'c'))
        self.wait_state(task['id'], {'running'})
        copies = self.copies(task)
        self.assertEqual([c['project_id'] for c in copies], [self.projects['b'], self.projects['c']])
        self.assertEqual([c['id'] for c in copies], [a['id'] for a in args['also']])
        for copy, name in zip(copies, ('b', 'c')):
            workspace = Path(copy['workspace'])
            self.assertEqual(workspace, self.directory / 'workspaces' / copy['id'])
            self.assertEqual(copy['branch'], f"atlas/{copy['id']}")
            self.assertEqual(self.run_git(workspace, 'rev-parse', '--abbrev-ref', 'HEAD'), copy['branch'])
            self.assertEqual(copy['base_commit'], self.run_git(self.repos[name], 'rev-parse', 'HEAD'))
            self.assertEqual((copy['state'], copy['title'], copy['args']), ('running', 'Work across', []))
            self.assertNotIn('effective_prompt', copy)
            inspected = self.client.call('session.workspace.inspect', {'id': copy['id']})
            self.assertEqual(inspected['kind'], 'retained', inspected)  # owned and verified; no process of its own
            self.assertIn('Stop the session', self.client.call('session.workspace.cleanup.preview', {'id': copy['id']}, error=True))
        # The agent's process started once, in A's workspace, after C was prepared.
        self.until(lambda: self.started_in(), 'the agent')
        self.assertEqual(self.started_in(), [str(Path(task['workspace']).resolve())])
        # Requests only a task's process takes refuse a copy.
        for method, params in [('session.input', {'data': 'eA=='}), ('session.stop', {}), ('session.resize', {'rows': 10, 'cols': 10}),
                               ('session.interrupt', {}), ('session.output', {}), ('session.resume', {})]:
            self.assertIn(NOT_THE_TASK, self.client.call(method, dict(params, id=copies[0]['id']), error=True), method)
        # Its project can't be removed while the copy runs.
        self.assertIn('running', self.client.call('project.remove', {'id': self.projects['b']}, error=True).lower())
        # Stop: the task and its copies stop together.
        self.client.call('session.stop', {'id': task['id']})
        self.wait_state(task['id'], {'stopped'})
        self.until(lambda: all(c['state'] == 'stopped' for c in self.copies(task)), 'the copies stopped')
        self.assertTrue(all(not c['attention'] for c in self.copies(task)))
        # Only the task's process state is journaled.
        events = self.client.call('activity.read', {'limit': 128})['events']
        self.assertFalse([e for e in events if e['session_id'] in {c['id'] for c in copies} and e['kind'] == 'process_state'])
        # Idempotent with the same copies; another set is another launch.
        self.assertEqual(self.client.call('session.start', args)['id'], task['id'])
        self.assertIn('different launch', self.client.call('session.start', dict(args, also=args['also'][:1]), error=True))

    def test_a_launch_is_validated_before_anything_is_saved(self):
        def refused(also, message, **change):
            before = set(self.sessions())
            args = dict(id=str(uuid.uuid4()), project_id=self.projects['a'], title='x', provider='Shell', program='/bin/sh',
                        args=['-c', 'true'], also=also, **change)
            self.assertIn(message, self.client.call('session.start', args, error=True))
            self.assertEqual(set(self.sessions()), before)
            self.assertFalse((self.directory / 'workspaces').exists() and any((self.directory / 'workspaces').iterdir()))
        one = lambda p: {'id': str(uuid.uuid4()), 'project_id': self.projects[p]}
        refused([one('b')] * 9, 'at most 8')
        refused([one('b'), one('b')], 'named once')
        refused([one('a')], 'named once')
        refused([{'id': str(uuid.uuid4()), 'project_id': str(uuid.uuid4())}], 'Add this project')
        # B's repository replaced before the start: refused, nothing created.
        self.run_git(self.repos['b'], 'init', '-q', '--separate-git-dir', str(self.root / 'elsewhere.git'))
        subprocess.run(['/bin/rm', '-rf', str(self.repos['b'] / '.git')])
        self.run_git(self.repos['b'], 'init', '-q', '-b', 'main')
        before = set(self.sessions())
        args = dict(id=str(uuid.uuid4()), project_id=self.projects['a'], title='x', provider='Shell', program='/bin/sh',
                    args=['-c', 'true'], also=[one('b')])
        self.client.call('session.start', args, error=True)
        self.assertEqual(set(self.sessions()), before)

    def test_a_copy_that_fails_fails_its_task_and_keeps_every_workspace(self):
        task_id, b_id, c_id = (str(uuid.uuid4()) for _ in range(3))
        # C's workspace folder is taken: its creation fails after A's and B's.
        (self.directory / 'workspaces').mkdir(parents=True, exist_ok=True)
        (self.directory / 'workspaces' / c_id).write_text('in the way\n')
        args = dict(id=task_id, project_id=self.projects['a'], title='x', provider='Shell', program='/bin/sh',
                    args=['-c', f'pwd >> {self.marker}; sleep 30'],
                    also=[{'id': b_id, 'project_id': self.projects['b']}, {'id': c_id, 'project_id': self.projects['c']}])
        self.client.call('session.start', args)
        self.wait_state(task_id, {'failed'})
        task = self.state(task_id)
        self.assertTrue(task['error'].startswith('Couldn\'t prepare repo-c: '), task['error'])
        sessions = self.sessions()
        self.assertEqual((sessions[b_id]['state'], sessions[c_id]['state']), ('failed', 'failed'))
        self.assertTrue(Path(task['workspace']).is_dir() and Path(sessions[b_id]['workspace']).is_dir())
        for kept in (task_id, b_id):
            self.assertIn(self.client.call('session.workspace.inspect', {'id': kept})['kind'], {'retained', 'active'})
        self.assertEqual(self.started_in(), [], 'no agent started')
        self.assertEqual((self.directory / 'workspaces' / c_id).read_text(), 'in the way\n')

    def test_copies_are_prepared_together(self):
        # PL2: each copy's checkout holds its own project's lock, so they go at once:
        # each one's filter waits for the other's to start, and says when it never did.
        alone = self.root / 'alone'
        for name, other in (('b', 'c'), ('c', 'b')):
            repo = self.repos[name]
            script = self.root / f'filter-{name}.sh'
            script.write_text(f'touch "{self.root}/began-{name}"\nn=0\n'
                              f'while [ ! -e "{self.root}/began-{other}" ]; do\n'
                              f'  n=$((n + 1)); [ $n -gt 200 ] && {{ echo {name} >> "{alone}"; break; }}; sleep .1\ndone\ncat\n')
            self.run_git(repo, 'config', 'filter.slow.smudge', f'sh "{script}"')
            self.run_git(repo, 'config', 'filter.slow.clean', 'cat')
            (repo / '.gitattributes').write_text('slow.txt filter=slow\n')
            (repo / 'slow.txt').write_text('slow checkout\n')
            self.run_git(repo, 'add', '.gitattributes', 'slow.txt')
            self.run_git(repo, 'commit', '-qm', 'slow checkout')
        task, _ = self.start(also=('b', 'c'))
        self.wait_all_started([task], 60)
        self.assertTrue((self.root / 'began-b').exists() and (self.root / 'began-c').exists(), 'the filters never ran')
        self.assertFalse(alone.exists(), 'a copy was prepared only after the other')
        self.assertTrue(all(c['base_commit'] for c in self.copies(task)))
        self.client.call('session.stop', {'id': task['id']})
        self.wait_state(task['id'], {'stopped'})

    def test_tasks_with_copies_in_opposite_orders_both_start(self):
        one, _ = self.start(also=('b', 'c'))
        two, _ = self.start(project='d', also=('c', 'b'))
        for task in (one, two):
            self.wait_state(task['id'], {'running'})
            self.assertTrue(all(c['state'] == 'running' for c in self.copies(task)))

    def test_copies_are_not_counted_as_running_tasks(self):
        # Eight tasks with two copies each, then plain tasks up to the 20 running.
        tasks = [self.start(also=('b', 'c'), seconds=900)[0] for _ in range(8)]
        tasks += [self.start(project='d', seconds=900)[0] for _ in range(12)]
        self.wait_all_started(tasks, 300)
        self.assertEqual(sum(1 for s in self.sessions().values() if s.get('copy_of')), 16)
        self.assertIn('20', self.start(project='d', error=True)[0])
        for task in tasks:
            self.client.call('session.stop', {'id': task['id']})

    def restart(self):
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        self.client.close()
        self.client = runtime.Client(self.directory)

    def test_a_runtime_killed_at_any_point_keeps_every_record_and_workspace(self):
        # During a copy's preparation: C's lock held, so its creation waits.
        warm, _ = self.start(project='c', seconds=0)
        self.wait_state(warm['id'], {'exited'})
        lock_path = Path(self.run_git(self.repos['c'], 'rev-parse', '--path-format=absolute', '--git-common-dir')) / 'atlas-operation.lock'
        self.assertTrue(lock_path.exists())
        with open(lock_path, 'rb') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            task, _ = self.start(also=('b', 'c'))
            self.until(lambda: task['id'] in (self.client.call('snapshot').get('queued') or []), 'the copy waiting for C')
            # PL2: B is prepared beside C (each its own project's lock).
            self.until(lambda: (self.copies(task) or [{}])[0].get('base_commit'), "B's workspace")
            self.restart()
        records = [self.sessions()[task['id']]] + self.copies(task)
        self.assertEqual([r['state'] for r in records], ['interrupted'] * 3)
        self.assertTrue(Path(records[0]['workspace']).is_dir() and Path(records[1]['workspace']).is_dir())
        for record in records[:2]:
            self.client.call('session.workspace.inspect', {'id': record['id']})
        # After the launch: every record interrupted, workspaces kept.
        running, _ = self.start(project='d', also=('b',))
        self.wait_state(running['id'], {'running'})
        self.restart()
        states = {s['id']: s['state'] for s in self.sessions().values() if s['id'] == running['id'] or s.get('copy_of') == running['id']}
        self.assertEqual(set(states.values()), {'interrupted'})
        self.assertEqual(len(states), 2)

    def test_stopping_a_task_whose_own_checkout_waits_keeps_the_runtime(self):
        # Review blocker: Stop while the task's own checkout waits for its lock.
        warm, _ = self.start(seconds=0)
        self.wait_state(warm['id'], {'exited'})
        lock_path = Path(self.run_git(self.repos['a'], 'rev-parse', '--path-format=absolute', '--git-common-dir')) / 'atlas-operation.lock'
        with open(lock_path, 'rb') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            task, _ = self.start(also=('b',))
            self.until(lambda: task['id'] in (self.client.call('snapshot').get('queued') or []), 'the task waiting for A')
            self.client.call('session.stop', {'id': task['id']})
            self.assertEqual(self.state(task['id'])['state'], 'interrupted')
        time.sleep(1.5)
        self.assertIsNone(self.client.process.poll(), 'the runtime is still running')
        self.assertEqual(self.state(task['id'])['state'], 'interrupted')
        self.assertEqual([c['state'] for c in self.copies(task)], ['interrupted'])
        self.assertEqual(self.started_in(), [str(Path(warm['workspace']).resolve())], 'only the warm-up task ran')
        # Its slot is free again: another task starts and runs.
        other, _ = self.start(project='d')
        self.wait_state(other['id'], {'running'})

    def test_a_copy_merges_and_is_cleaned_up_as_a_workspace(self):
        task, _ = self.start(also=('b',), seconds=0)
        self.wait_state(task['id'], {'exited'})
        copy = self.copies(task)[0]
        workspace = Path(copy['workspace'])
        (workspace / 'feature.txt').write_text('from the copy\n')
        self.run_git(workspace, 'add', 'feature.txt')
        self.run_git(workspace, 'commit', '-qm', 'work in b')
        # PL24: the user's name for the task is the copy's merge subject too.
        self.client.call('session.rename', {'id': task['id'], 'title': 'Fix the login bug'})
        check = self.client.call('session.integration.preflight', {'id': copy['id']})
        params = dict(id=copy['id'], target_ref=check['target_ref'], expected_source=check['source_commit'],
                      expected_target=check['target_commit'], request_id=str(uuid.uuid4()))
        self.client.call('session.integration.merge', params)
        self.until(lambda: self.client.call('session.integration.status', {'request_id': params['request_id']})['state']
                   not in ('requested', 'merging'), 'the merge', 60)
        self.assertEqual(self.client.call('session.integration.status', {'request_id': params['request_id']})['state'], 'completed')
        self.assertEqual((self.repos['b'] / 'feature.txt').read_text(), 'from the copy\n')
        self.assertEqual(self.run_git(self.repos['b'], 'log', '-1', '--format=%s').strip(),
                         'Merge Noon task "Fix the login bug" into main')
        preview = self.client.call('session.workspace.cleanup.preview', {'id': copy['id'], 'target_ref': 'refs/heads/main'})
        self.assertTrue(preview['eligible'], preview)
        copy = self.sessions()[copy['id']]
        request = dict(version=2, request_id=str(uuid.uuid4()), confirmed=True, session_id=copy['id'], workspace=copy['workspace'],
                       branch=copy['branch'], base_commit=copy['base_commit'], expected_head=preview['workspace_head'],
                       target_ref=preview['target_ref'], expected_target=preview['target_commit'])
        self.client.call('session.workspace.cleanup.commit', {'request': request, 'external_writers_closed': True}, timeout=35)
        self.assertFalse(workspace.exists())
        self.assertNotIn(copy['branch'], self.run_git(self.repos['b'], 'branch', '--list'))
        self.assertTrue(Path(task['workspace']).is_dir())

    def test_a_task_without_copies_is_unchanged(self):
        task, args = self.start(seconds=0)
        self.wait_state(task['id'], {'exited'})
        with sqlite3.connect(self.directory / 'atlas.sqlite3') as db:
            stored = json.loads(db.execute('SELECT data FROM sessions WHERE id=?', (task['id'],)).fetchone()[0])
        self.assertNotIn('copy_of', stored)
        self.assertEqual(set(stored) - {'base_commit', 'exit_code', 'error', 'attention'},
                         {'id', 'project_id', 'title', 'provider', 'program', 'args', 'workspace', 'branch', 'state',
                          'created_at', 'archived', 'draft_id', 'integration', 'agent_state',
                          # PL7: when it ended.
                          'ended_at'})
        self.assertEqual(self.copies(task), [])



class TaskCopiesLifeTests(TaskCopiesTests):
    """XP7: resume, delete, archive, erase and removal treat a task and its
    copies as one, and nothing is lost when they are interrupted."""

    def claude(self, also=('b', 'c')):
        folder = self.root / 'stand-in'
        folder.mkdir(exist_ok=True)
        program = folder / 'claude'
        program.write_text('#!/bin/sh\n'
                           'if [ "$1" = "--version" ]; then echo "2.1.325 (Claude Code)"; exit 0; fi\n'
                           f'printf "%s\\n" "$@" >> "{folder}/args"\n'
                           'exec sleep 600\n')
        program.chmod(0o755)
        args = dict(id=str(uuid.uuid4()), project_id=self.projects['a'], title='Work across projects', provider='Claude Code',
                    program=str(program), args=[], integration='claude_hooks',
                    also=[{'id': str(uuid.uuid4()), 'project_id': self.projects[p]} for p in also])
        task = self.client.call('session.start', args, timeout=60)
        self.wait_state(task['id'], {'running'})
        self.client.call('session.stop', {'id': task['id']})
        self.wait_state(task['id'], {'stopped'})
        return task

    def clean(self, session):
        preview = self.client.call('session.workspace.cleanup.preview', {'id': session['id'], 'target_ref': 'refs/heads/main'})
        self.assertTrue(preview['eligible'], preview)
        session = self.sessions()[session['id']]
        request = dict(version=2, request_id=str(uuid.uuid4()), confirmed=True, session_id=session['id'],
                       workspace=session['workspace'], branch=session['branch'], base_commit=session['base_commit'],
                       expected_head=preview['workspace_head'], target_ref=preview['target_ref'],
                       expected_target=preview['target_commit'])
        self.client.call('session.workspace.cleanup.commit', {'request': request, 'external_writers_closed': True}, timeout=35)

    def test_resume_takes_every_copy_still_there(self):
        task = self.claude()
        b, c = self.copies(task)
        self.client.call('session.resume', {'id': task['id']})
        self.wait_state(task['id'], {'running'})
        self.assertEqual([x['state'] for x in self.copies(task)], ['running', 'running'])
        self.client.call('session.stop', {'id': task['id']})
        self.wait_state(task['id'], {'stopped'})
        # One copy cleaned up since: the task resumes with the rest.
        self.clean(c)
        self.client.call('session.resume', {'id': task['id']})
        self.wait_state(task['id'], {'running'})
        states = {x['id']: x['state'] for x in self.copies(task)}
        self.assertEqual((states[b['id']], states[c['id']]), ('running', 'stopped'))
        # Killed while resumed: every record still there interrupted, the cleaned one untouched.
        self.restart()
        states = {x['id']: x['state'] for x in self.copies(task)}
        self.assertEqual((self.state(task['id'])['state'], states[b['id']], states[c['id']]), ('interrupted', 'interrupted', 'stopped'))
        self.client.call('session.resume', {'id': task['id']})
        self.wait_state(task['id'], {'running'})
        self.client.call('session.stop', {'id': task['id']})
        self.wait_state(task['id'], {'stopped'})
        # The cleaned copy's project folder moved since: the task resumes all the same
        # (XP10 review: its brief needs only the name).
        moved = Path(str(self.repos['c']) + '-moved')
        subprocess.run(['/bin/mv', str(self.repos['c']), str(moved)], check=True)
        try:
            self.client.call('session.resume', {'id': task['id']})
            self.wait_state(task['id'], {'running'})
            self.client.call('session.stop', {'id': task['id']})
            self.wait_state(task['id'], {'stopped'})
        finally:
            subprocess.run(['/bin/mv', str(moved), str(self.repos['c'])], check=True)
        # A copy whose workspace folder was replaced: refused, naming it; nothing changed.
        workspace = Path(b['workspace'])
        subprocess.run(['/bin/mv', str(workspace), str(workspace) + '-moved'], check=True)
        workspace.mkdir()
        message = self.client.call('session.resume', {'id': task['id']}, error=True)
        self.assertIn('Your copy of repo-b can', message)
        self.assertEqual(self.state(task['id'])['state'], 'stopped')
        self.assertEqual(self.sessions()[b['id']]['state'], 'stopped')

    def test_a_copy_lives_on_its_projects_map_and_a_removed_project_stays_removed(self):
        # A copy holds its project's live overlay from the task's first start (review major).
        project = self.projects['b']
        (self.repos['b'] / 'src').mkdir()
        (self.repos['b'] / 'src/app.js').write_text('export const app = 1;\n')
        self.run_git(self.repos['b'], 'add', '-A')
        self.run_git(self.repos['b'], 'commit', '-qm', 'source')
        target = self.client.call('project.architecture.refresh', {'id': project})['generation']
        self.until(lambda: (j := self.client.call('project.architecture.read', {'id': project})['job'])['state'] == 'idle'
                   and j['generation'] >= target, 'the map', 120)
        self.until(lambda: (self.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(project) or {}).get('state')
                   == 'complete', 'the code graph', 120)
        running, _ = self.start(also=('b',))
        self.wait_state(running['id'], {'running'})
        live_copy = self.copies(running)[0]
        (Path(live_copy['workspace']) / 'src/new.js').write_text('export const fresh = 2;\n')
        self.until(lambda: live_copy['id'] in {s['session'] for s in self.client.call('project.map.live', {'id': project})['sessions']},
                   'the copy on its project\'s live map', 30)
        self.client.call('session.stop', {'id': running['id']})
        self.wait_state(running['id'], {'stopped'})
        task = self.claude(also=('b',))
        copy = self.copies(task)[0]
        # B removed while the task is stopped: resuming can't bring its copy back.
        self.client.call('project.remove', {'id': self.projects['b']})
        message = self.client.call('session.resume', {'id': task['id']}, error=True)
        self.assertIn('Your copy of', message)
        self.assertIn('removed from Noon', message)
        self.assertEqual((self.state(task['id'])['state'], self.sessions()[copy['id']]['state']), ('stopped', 'stopped'))

    def test_a_task_is_deleted_with_its_copies_or_not_at_all(self):
        task = self.claude(also=('b',))
        copy = self.copies(task)[0]
        # The copy has unmerged commits: the task's delete is refused, naming it.
        workspace = Path(copy['workspace'])
        (workspace / 'work.txt').write_text('unmerged\n')
        self.run_git(workspace, 'add', 'work.txt')
        self.run_git(workspace, 'commit', '-qm', 'work')
        self.clean(task)
        message = self.client.call('session.delete', {'id': task['id']}, error=True)
        self.assertIn('its copy of repo-b', message)
        self.assertEqual(set(self.sessions()) >= {task['id'], copy['id']}, True)
        # Its work merged and cleaned: both go together.
        check = self.client.call('session.integration.preflight', {'id': copy['id']})
        params = dict(id=copy['id'], target_ref=check['target_ref'], expected_source=check['source_commit'],
                      expected_target=check['target_commit'], request_id=str(uuid.uuid4()))
        self.client.call('session.integration.merge', params)
        self.until(lambda: self.client.call('session.integration.status', {'request_id': params['request_id']})['state']
                   not in ('requested', 'merging'), 'the merge', 60)
        self.clean(copy)
        self.client.call('session.delete', {'id': task['id']})
        self.assertFalse({task['id'], copy['id']} & set(self.sessions()))

    def test_archive_erase_and_orphans(self):
        task = self.claude(also=('b',))
        copy = self.copies(task)[0]
        self.client.call('session.archive', {'id': task['id'], 'archived': True})
        self.assertTrue(self.sessions()[copy['id']]['archived'])
        self.client.call('session.archive', {'id': task['id'], 'archived': False})
        self.assertFalse(self.sessions()[copy['id']]['archived'])
        # Erase lists the copies' workspaces with the task's.
        pending = {p['id'] for p in self.client.call('atlas.erase', {'check': True})['pending']}
        self.assertTrue({task['id'], copy['id']} <= pending)
        # A copy whose task's record is gone (or whose copy_of an older runtime
        # dropped) is an ordinary ended session.
        self.client.process.kill(); self.client.process.wait(timeout=5); self.client.close()
        with sqlite3.connect(self.directory / 'atlas.sqlite3') as db:
            data = json.loads(db.execute('SELECT data FROM sessions WHERE id=?', (copy['id'],)).fetchone()[0])
            data.pop('copy_of')
            db.execute('UPDATE sessions SET data=? WHERE id=?', (json.dumps(data), copy['id']))
        self.client = runtime.Client(self.directory)
        self.client.call('session.output', {'id': copy['id']})
        self.assertNotIn('copy_of', self.sessions()[copy['id']])
        self.clean(copy)
        self.client.call('session.delete', {'id': copy['id']})
        self.assertIn(task['id'], self.sessions())


class TaskCopiesReachTests(TaskCopiesLifeTests):
    """XP8: the agent reaches its copies (working folders, the copies in its
    environment) and every touch and write there is recorded under the copy."""

    def stand_in_running(self, also=('b',)):
        folder = self.root / 'stand-in'
        folder.mkdir(exist_ok=True)
        program = folder / 'claude'
        program.write_text('#!/bin/sh\n'
                           'if [ "$1" = "--version" ]; then echo "2.1.325 (Claude Code)"; exit 0; fi\n'
                           f'printf "%s\\n" "$@" > "{folder}/args"\n'
                           f'env > "{folder}/env.part" && /bin/mv "{folder}/env.part" "{folder}/env"\n'
                           'exec sleep 600\n')
        program.chmod(0o755)
        args = dict(id=str(uuid.uuid4()), project_id=self.projects['a'], title='Work across projects', provider='Claude Code',
                    program=str(program), args=[], integration='claude_hooks',
                    also=[{'id': str(uuid.uuid4()), 'project_id': self.projects[p]} for p in also] if also else [])
        if not also:
            args.pop('also')
        task = self.client.call('session.start', args, timeout=60)
        self.wait_state(task['id'], {'running'})
        self.until(lambda: (folder / 'env').exists() and (folder / 'args').exists(), 'the stand-in')
        argv = (folder / 'args').read_text().splitlines()
        env = dict(line.split('=', 1) for line in (folder / 'env').read_text().splitlines() if '=' in line)
        return task, argv, env, folder

    def hook(self, task, argv, env, payload):
        variables = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_')}
        variables.update({k: env[k] for k in env if k.startswith('ATLAS_')})
        endpoint = Path(argv[argv.index('--plugin-dir') + 1]) / 'events.sock'
        out = subprocess.run([str(runtime.BINARY), 'claude-event', str(endpoint), task['id'], task['workspace']],
                             input=json.dumps(dict(payload, session_id=task['id'])), capture_output=True, text=True,
                             timeout=10, env=variables)
        self.assertEqual((out.returncode, out.stderr), (0, ''))

    def records(self, session_id):
        return [e for e in self.client.call('activity.read', {'limit': 128})['events'] if e['session_id'] == session_id]

    def test_the_agent_gets_its_copies_and_its_work_there_is_the_copys(self):
        task, argv, env, folder = self.stand_in_running()
        copy = self.copies(task)[0]
        workspace = Path(copy['workspace']).resolve()
        # Working folders before `--` (the option takes several, so `--` ends it).
        self.assertEqual(argv[argv.index('--add-dir') + 1], copy['workspace'])
        self.assertLess(argv.index('--add-dir'), argv.index('--'))
        copies = json.loads(env['ATLAS_TASK_COPIES'])
        self.assertEqual([(c['session_id'], c['project_id'], c['name'], c['folder']) for c in copies],
                         [(copy['id'], self.projects['b'], 'repo-b', str(self.repos['b'].resolve()))])
        self.assertEqual(env.get('CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD'), '1')
        own = Path(task['workspace']).resolve()
        tool = lambda name, call, tool_input: {'hook_event_name': 'PostToolUse', 'tool_name': name, 'tool_use_id': call,
                                               'tool_input': tool_input, 'tool_response': {'success': True}, 'cwd': str(own)}
        self.hook(task, argv, env, tool('Read', 'r1', {'file_path': str(workspace / 'README.md')}))
        self.hook(task, argv, env, tool('Edit', 'e1', {'file_path': str(workspace / 'README.md')}))
        self.hook(task, argv, env, tool('Bash', 's1', {'command': f'cat {workspace}/README.md'}))
        # B's own folder is still XP4's `outside`.
        self.hook(task, argv, env, tool('Read', 'o1', {'file_path': str(self.repos['b'] / 'README.md')}))
        readme = __import__('base64').b64encode(b'README.md').decode()
        self.until(lambda: len([e for e in self.records(copy['id']) if e['source'] == 'claude_hooks']) >= 3, 'the copy records')
        kinds = [(e['kind'], e.get('file_id')) for e in self.records(copy['id']) if e['source'] == 'claude_hooks']
        self.assertEqual(kinds, [('read', readme), ('edit', readme), ('read', readme)])
        self.assertTrue(all(e['project_id'] == self.projects['b'] for e in self.records(copy['id'])))
        self.until(lambda: any(e['kind'] == 'outside' for e in self.records(task['id'])), 'the outside record')
        outside = [e for e in self.records(task['id']) if e['kind'] == 'outside']
        self.assertEqual([e['place'] for e in outside], [{'project': self.projects['b'], 'checkout': 'folder'}])
        self.assertEqual(self.client.call('snapshot')['last_touches'][copy['id']]['file_id'], readme)
        # Any program's write in the copy's workspace is the copy's.
        (workspace / 'written.txt').write_text('by a program\n')
        written = __import__('base64').b64encode(b'written.txt').decode()
        self.until(lambda: any(e['source'] == 'workspace_watch' and e.get('file_id') == written for e in self.records(copy['id'])),
                   'the copy\'s write')
        self.assertFalse(any(e.get('file_id') == written for e in self.records(task['id'])))
        # Resume passes the copies again, before `--resume`.
        self.client.call('session.stop', {'id': task['id']})
        self.wait_state(task['id'], {'stopped'})
        self.client.call('session.resume', {'id': task['id']})
        self.wait_state(task['id'], {'running'})
        self.until(lambda: '--resume' in (folder / 'args').read_text().splitlines(), 'the resumed stand-in')
        resumed = (folder / 'args').read_text().splitlines()
        self.assertEqual(resumed[resumed.index('--add-dir') + 1], copy['workspace'])
        self.assertLess(resumed.index('--add-dir'), resumed.index('--resume'))
        self.client.call('session.stop', {'id': task['id']})

    def test_a_copys_git_writes_and_saves_wait_for_its_tasks_turn(self):
        import base64
        import hashlib
        task, argv, env, _ = self.stand_in_running()
        copy = self.copies(task)[0]
        workspace = Path(copy['workspace'])
        original = (workspace / 'README.md').read_bytes()
        (workspace / 'README.md').write_text('changed in the copy\n')
        readme = base64.b64encode(b'README.md').decode()
        self.hook(task, argv, env, {'hook_event_name': 'UserPromptSubmit', 'prompt': '', 'cwd': task['workspace']})
        self.until(lambda: self.sessions()[task['id']].get('agent_state') == 'working', 'the working turn')
        for reply in [self.client.call('session.git.stage', dict(id=copy['id'], paths=[readme], unstage=False)),
                      self.client.call('session.git.discard', dict(id=copy['id'], confirmed=True, paths=[readme])),
                      self.client.call('files.write', dict(root={'session': copy['id']}, id=readme,
                                                           base64=base64.b64encode(b'mine\n').decode(),
                                                           expected_digest=hashlib.sha256(b'changed in the copy\n').hexdigest()),
                                       timeout=30)]:
            self.assertEqual((reply.get('result'), reply.get('reason')), ('refused', 'agent_working'), reply)
        self.assertEqual((workspace / 'README.md').read_text(), 'changed in the copy\n')
        self.hook(task, argv, env, {'hook_event_name': 'Stop', 'cwd': task['workspace']})
        self.until(lambda: self.sessions()[task['id']].get('agent_state') != 'working', 'the finished turn')
        self.assertEqual(self.client.call('session.git.stage', dict(id=copy['id'], paths=[readme], unstage=False))['changed'], 1)
        self.assertNotEqual(original, b'')
        self.client.call('session.stop', {'id': task['id']})

    def test_a_task_without_copies_has_neither_the_folders_nor_the_variables(self):
        task, argv, env, _ = self.stand_in_running(also=())
        self.assertNotIn('--add-dir', argv)
        self.assertNotIn('ATLAS_TASK_COPIES', env)
        self.assertNotIn('CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD', env)
        self.client.call('session.stop', {'id': task['id']})


class TaskCopiesToldTests(TaskCopiesReachTests):
    """XP10: what the agent is told about its copies: the brief's line per copy,
    a note about a copy's file from that project's facts (naming the other task),
    and one note when it edits a project's own folder."""

    def stand_in(self, name, project, also=()):
        folder = self.root / name
        folder.mkdir(exist_ok=True)
        program = folder / 'claude'
        program.write_text('#!/bin/sh\n'
                           'if [ "$1" = "--version" ]; then echo "2.1.325 (Claude Code)"; exit 0; fi\n'
                           f'printf "%s\\n" "$@" > "{folder}/args"\n'
                           f'env > "{folder}/env.part" && /bin/mv "{folder}/env.part" "{folder}/env"\n'
                           'exec sleep 600\n')
        program.chmod(0o755)
        args = dict(id=str(uuid.uuid4()), project_id=self.projects[project], title=f'Task {name}', provider='Claude Code',
                    program=str(program), args=[], integration='claude_hooks')
        if also:
            args['also'] = [{'id': str(uuid.uuid4()), 'project_id': self.projects[p]} for p in also]
        task = self.client.call('session.start', args, timeout=60)
        self.wait_state(task['id'], {'running'})
        self.until(lambda: (folder / 'env').exists() and (folder / 'args').exists(), 'the stand-in')
        argv = (folder / 'args').read_text().splitlines()
        env = dict(line.split('=', 1) for line in (folder / 'env').read_text().splitlines() if '=' in line)
        return task, argv, env

    def said(self, task, argv, env, payload):
        variables = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_')}
        variables.update({k: env[k] for k in env if k.startswith('ATLAS_')})
        endpoint = Path(argv[argv.index('--plugin-dir') + 1]) / 'events.sock'
        out = subprocess.run([str(runtime.BINARY), 'claude-event', str(endpoint), task['id'], task['workspace']],
                             input=json.dumps(dict(payload, session_id=task['id'])), capture_output=True, text=True,
                             timeout=10, env=variables)
        self.assertEqual((out.returncode, out.stderr), (0, ''))
        return json.loads(out.stdout)['hookSpecificOutput']['additionalContext'] if out.stdout.strip() else ''

    def test_the_agent_is_told_where_its_copies_are_and_who_works_there(self):
        task, argv, env = self.stand_in('one', 'a', also=('b',))
        copy = self.copies(task)[0]
        workspace = Path(copy['workspace']).resolve()
        other, other_argv, other_env = self.stand_in('two', 'b')
        own = Path(task['workspace']).resolve()
        tool = lambda event, name, call, tool_input, cwd=own: {
            'hook_event_name': event, 'tool_name': name, 'tool_use_id': call, 'tool_input': tool_input,
            'tool_response': {'success': True}, 'cwd': str(cwd)}
        # The brief: B's other task, then where the copy is and its original.
        brief = self.said(task, argv, env, {'hook_event_name': 'SessionStart', 'source': 'startup', 'cwd': str(own)})
        self.assertIn(f'you also have your own copy of repo-b at {copy["workspace"]} '
                      f'(its original is at {self.repos["b"].resolve()}). Work in the copy: Noon reviews and merges it.', brief)
        # B's other task edits README.md in its own workspace: reading the copy's README.md says so.
        other_workspace = Path(other['workspace']).resolve()
        self.said(other, other_argv, other_env, tool('PreToolUse', 'Edit', 'e0', {'file_path': str(other_workspace / 'README.md')},
                                                     other_workspace))
        self.said(other, other_argv, other_env, tool('PostToolUse', 'Edit', 'e0', {'file_path': str(other_workspace / 'README.md')},
                                                     other_workspace))
        note = ''
        deadline = time.time() + 10
        while not note and time.time() < deadline:
            note = self.said(task, argv, env, tool('PostToolUse', 'Read', f'r{time.time()}', {'file_path': str(workspace / 'README.md')}))
            time.sleep(0.2)
        # Named as the user sees it (the one-name change, November 19).
        self.assertIn('“Task two” (Claude Code)', note)
        self.assertIn(' README.md ', note)
        # Within ten minutes: nothing more about it.
        self.assertEqual(self.said(task, argv, env, tool('PostToolUse', 'Read', 'r2', {'file_path': str(workspace / 'README.md')})), '')
        # XP11: a shell edit of the copy, then a server run in a subshell, is told
        # before it runs, as an Edit is.
        (other_workspace / 'api.js').write_text('one\n')
        for event in ('PreToolUse', 'PostToolUse'):
            self.said(other, other_argv, other_env, tool(event, 'Edit', 'e1', {'file_path': str(other_workspace / 'api.js')},
                                                         other_workspace))
        command = (f"cd {workspace.parent}\nsed -i '' 's/one/two/' {workspace.name}/api.js\n"
                   f"(cd {workspace.name} && node server.js) &")
        note = ''
        deadline = time.time() + 10
        while not note and time.time() < deadline:
            note = self.said(task, argv, env, tool('PreToolUse', 'Bash', f'b{time.time()}', {'command': command}))
            time.sleep(0.2)
        self.assertIn('“Task two” (Claude Code)', note)
        self.assertIn(' api.js ', note)
        # An edit in B's own folder: once, naming the copy.
        edit = tool('PostToolUse', 'Edit', 'o1', {'file_path': str(self.repos['b'] / 'README.md')})
        self.assertEqual(self.said(task, argv, env, edit),
                         f"Noon: README.md is in repo-b's original folder. Your copy is at {copy['workspace']}; "
                         "changes here aren't reviewed or merged with this task.")
        self.assertEqual(self.said(task, argv, env, dict(edit, tool_use_id='o2')), '')
        # Its own project's folder: its own workspace is its copy (XP10 review).
        own_edit = tool('PostToolUse', 'Edit', 'o4', {'file_path': str(self.repos['a'] / 'README.md')})
        self.assertIn(f"'s original folder. Your copy is at {task['workspace']}; "
                      "changes here aren't reviewed or merged with this task.", self.said(task, argv, env, own_edit))
        # A read there says nothing.
        self.assertEqual(self.said(task, argv, env, tool('PostToolUse', 'Read', 'o3', {'file_path': str(self.repos['b'] / 'README.md')})), '')
        for t in (task, other):
            self.client.call('session.stop', {'id': t['id']})

    def test_noon_tools_answer_about_a_copys_files_and_project(self):
        task, argv, env = self.stand_in('three', 'a', also=('b',))
        copy = self.copies(task)[0]
        mcp = subprocess.Popen([str(runtime.BINARY), 'mcp', '--data-dir', str(self.directory), '--project', self.projects['a'],
                                '--session', task['id'], '--agent', 'claude'],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        def call(index, name, arguments):
            mcp.stdin.write(json.dumps({'jsonrpc': '2.0', 'id': index, 'method': 'tools/call',
                                        'params': {'name': name, 'arguments': arguments}}) + '\n')
            mcp.stdin.flush()
            return json.loads(mcp.stdout.readline())['result']
        try:
            mcp.stdin.write(json.dumps({'jsonrpc': '2.0', 'id': 0, 'method': 'initialize',
                                        'params': {'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 't', 'version': '1'}}}) + '\n')
            mcp.stdin.flush()
            mcp.stdout.readline()
            status = call(1, 'noon_status', {})
            self.assertFalse(status.get('isError'), status)
            self.assertIn(f'In your copy of repo-b ({copy["workspace"]})', status['content'][0]['text'])
            in_copy = call(2, 'noon_file', {'path': str(Path(copy['workspace']) / 'README.md')})
            self.assertFalse(in_copy.get('isError'), in_copy)
            elsewhere = call(3, 'noon_file', {'path': '/nowhere/README.md'})
            self.assertTrue(elsewhere.get('isError'), elsewhere)
        finally:
            mcp.stdin.close()
            mcp.wait(timeout=10)
        self.client.call('session.stop', {'id': task['id']})


for _name in [n for n in vars(TaskCopiesLifeTests) if n.startswith('test_')]:
    setattr(TaskCopiesReachTests, _name, None)
    setattr(TaskCopiesToldTests, _name, None)
for _name in [n for n in vars(TaskCopiesReachTests) if n.startswith('test_')]:
    setattr(TaskCopiesToldTests, _name, None)

# Each class's own cases run once.
for _name in [n for n in vars(TaskCopiesTests) if n.startswith('test_')]:
    setattr(TaskCopiesLifeTests, _name, None)
    setattr(TaskCopiesReachTests, _name, None)
    setattr(TaskCopiesToldTests, _name, None)

if __name__ == '__main__':
    unittest.main()
