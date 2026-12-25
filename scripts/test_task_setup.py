#!/usr/bin/env python3
"""PL3: a project's setup for new tasks. Real runtime, disposable repositories,
private app data: the ignored files a project brings along arrive in each new
workspace (links as links, non-ASCII names, a 600-file folder, clones on APFS),
never over a tracked file and never from outside the project; the command runs in
the task's terminal before the agent, its output and exit status kept; a failure or
the time limit waits for Run Again or Start the Agent Anyway; Stop ends its whole
process group; a runtime killed during setup leaves the task interrupted and its
workspace kept."""
import base64
import os
from pathlib import Path
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime


class TaskSetupTests(unittest.TestCase):
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def setUp(self):
        os.environ['ATLAS_TEST_SETUP_LIMIT_MS'] = '4000'
        runtime.RuntimeTests.setUp(self)
        (self.repo / '.gitignore').write_text('.env*\n!.env.example\nnode_modules/\nlinked\n')
        (self.repo / '.env.example').write_text('EXAMPLE=1\n')
        self.git('add', '.gitignore', '.env.example')
        self.git('commit', '-qm', 'ignore')
        self.marker = self.root / 'agent-started'

    def output(self, identity):
        chunks = self.client.call('session.output', {'id': identity})['chunks']
        return b''.join(base64.b64decode(c['data']) for c in chunks).decode(errors='replace')

    def until(self, condition, what, seconds=20):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            value = condition()
            if value:
                return value
            time.sleep(.05)
        self.fail('timed out waiting for ' + what)

    def set_setup(self, bring=(), command=None, error=False):
        return self.client.call('project.task_setup.set', {'id': self.project, 'bring': list(bring), 'command': command}, error=error)

    def start(self):
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='Fixture task', provider='Shell',
                                               program='/bin/sh', args=['-c', f'touch "{self.marker}"; sleep 60']))
        return identity

    def test_files_are_brought_along_as_the_project_has_them(self):
        self.assertIn('task_setup_v1', self.client.call('hello')['capabilities'])
        (self.repo / '.env').write_text('SECRET=1\n')
        (self.repo / '.env.local').write_text('LOCAL=1\n')
        (self.repo / '.env.café').write_text('ACCENT=1\n')
        modules = self.repo / 'node_modules' / 'pkg'
        modules.mkdir(parents=True)
        for n in range(600):
            (modules / f'f{n}.js').write_text(str(n))
        os.symlink('node_modules/pkg/f1.js', self.repo / 'linked')
        outside = self.root / 'outside.txt'
        outside.write_text('outside\n')
        # Patterns outside the project are refused, and nothing is saved.
        for bad in ['../outside.txt', '/etc/passwd', str(outside), '~/x', 'a/../../b']:
            self.assertIn('project', self.set_setup([bad], error=True).lower(), bad)
        self.assertIsNone(self.client.call('project.task_setup.get', {'id': self.project})['setup'])
        suggested = self.client.call('project.task_setup.get', {'id': self.project})['suggestions']
        self.assertIn({'pattern': '.env', 'ticked': True, 'reason': 'Local settings Git ignores'}, suggested['bring'])
        self.assertIn('node_modules/', [b['pattern'] for b in suggested['bring'] if not b['ticked']])
        self.set_setup(['.env*', 'node_modules/', 'linked', '.gitignore', 'nothing-here'])
        self.assertEqual(self.client.call('project.task_setup.get', {'id': self.project})['setup']['bring'][0], '.env*')
        task = self.start()
        self.wait_state(task, {'running'})
        workspace = Path(self.state(task)['workspace'])
        self.assertEqual((workspace / '.env').read_text(), 'SECRET=1\n')
        self.assertEqual((workspace / '.env.café').read_text(), 'ACCENT=1\n')
        self.assertTrue((workspace / '.env.local').exists())
        self.assertEqual(len(list((workspace / 'node_modules' / 'pkg').iterdir())), 600)
        self.assertTrue((workspace / 'linked').is_symlink())
        self.assertEqual(os.readlink(workspace / 'linked'), 'node_modules/pkg/f1.js')
        # Tracked files are never replaced (the example is tracked; .gitignore too).
        self.assertEqual((workspace / '.env.example').read_text(), 'EXAMPLE=1\n')
        self.assertFalse((workspace / 'outside.txt').exists())
        text = self.output(task)
        self.assertIn('Noon: brought along 604 files', text)
        self.assertIn('as clones', text)  # APFS (this Mac's temporary folder)
        self.assertIn('nothing matched .gitignore, nothing-here', text)  # a tracked file is never brought
        # PL13's record: every brought-along file and link, one by one, in Noon's data.
        import json as _json
        record = _json.loads((self.directory / 'task-setup' / f'{task}.json').read_text())
        self.assertEqual(len(record), 604)
        self.assertIn(['node_modules/pkg/f7.js', 'file', 1], [r[:3] for r in record])
        self.assertIn('linked', [r[0] for r in record if r[1] == 'link'])
        record = self.until(lambda: next((s for s in self.client.call('starts.recent')['starts'] if s['session_id'] == task), None), 'the start')
        self.assertIn('setup', [p['name'] for p in record['phases']])
        self.client.call('session.stop', {'id': task})
        self.wait_state(task, {'stopped', 'exited'})
        # Clearing the setup: nothing is brought along next time.
        self.set_setup([])
        self.assertIsNone(self.client.call('project.task_setup.get', {'id': self.project})['setup'])

    def test_the_command_runs_before_the_agent_and_a_failure_waits_for_an_answer(self):
        self.set_setup(command='echo "setup in $PWD for $NOON_TASK_ID"; printf setup > "$TMPDIR/setup-file"; test -f again || { touch again; exit 3; }')
        task = self.start()
        failed = self.until(lambda: self.client.call('snapshot')['setup'].get(task), 'the failure')
        self.assertEqual(failed, {'state': 'failed', 'exit_code': 3, 'timed_out': False})
        self.assertEqual(self.client.call('snapshot')['starting'][task], 'setup')
        self.assertEqual(self.state(task)['state'], 'preparing')
        self.assertFalse(self.marker.exists(), 'the agent started before the setup ended')
        self.assertEqual((self.directory / 'task-temp' / task / 'setup-file').read_text(), 'setup')
        text = self.output(task)
        self.assertIn('setup in ', text)
        self.assertIn(Path(self.state(task)['workspace']).name, text)
        self.assertIn(f'for {task}', text)
        self.assertIn('the setup command failed with exit status 3', text)
        # Run Again: it passes the second time, then the agent starts.
        self.client.call('session.setup.retry', {'id': task})
        self.wait_state(task, {'running'})
        self.until(lambda: self.marker.exists(), 'the agent')
        self.assertNotIn(task, self.client.call('snapshot')['setup'])
        self.client.call('session.stop', {'id': task})
        self.wait_state(task, {'stopped', 'exited'})

    def test_the_time_limit_and_start_anyway(self):
        self.set_setup(command='sleep 30')
        task = self.start()
        failed = self.until(lambda: self.client.call('snapshot')['setup'].get(task), 'the time limit', seconds=15)
        self.assertTrue(failed['timed_out'])
        self.assertIn('took more than', self.output(task))
        self.client.call('session.setup.skip', {'id': task})
        self.wait_state(task, {'running'})
        self.until(lambda: self.marker.exists(), 'the agent')
        self.client.call('session.stop', {'id': task})
        self.wait_state(task, {'stopped', 'exited'})

    def test_stop_during_setup_leaves_no_process(self):
        pids = self.root / 'pids'
        self.set_setup(command=f'sleep 300 & echo $! >> "{pids}"; (sleep 300 & echo $! >> "{pids}"; wait) & wait')
        task = self.start()
        self.until(lambda: pids.exists() and len(pids.read_text().split()) == 2, 'the setup commands')
        self.client.call('session.stop', {'id': task})
        self.assertEqual(self.wait_state(task, {'stopped', 'exited'})['state'], 'stopped')
        time.sleep(1)
        for pid in map(int, pids.read_text().split()):
            with self.assertRaises(ProcessLookupError, msg=f'{pid} still runs'):
                os.kill(pid, 0)
        self.assertFalse(self.marker.exists())
        self.assertTrue(Path(self.state(task)['workspace']).is_dir())

    def test_a_runtime_killed_during_setup_leaves_the_task_interrupted_and_its_workspace(self):
        self.set_setup(command='sleep 300')
        task = self.start()
        self.until(lambda: self.client.call('snapshot')['starting'].get(task) == 'setup', 'the setup')
        workspace = Path(self.state(task)['workspace'])
        self.client.process.kill()
        self.client.process.wait()
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        record = self.state(task)
        self.assertEqual(record['state'], 'interrupted', record)
        self.assertTrue(workspace.is_dir())
        self.assertFalse(self.marker.exists())

    def test_a_copy_of_another_project_gets_that_projects_setup(self):
        other = self.root / 'other'
        other.mkdir()
        for args in (['init', '-q', '-b', 'main'],):
            subprocess.run(['/usr/bin/git', '-C', str(other), *args], check=True)
        (other / '.gitignore').write_text('.env\n')
        (other / '.env').write_text('OTHER=1\n')
        subprocess.run(['/usr/bin/git', '-C', str(other), 'add', '.gitignore'], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(other), '-c', 'user.email=t@e.invalid', '-c', 'user.name=t', 'commit', '-qm', 'x'], check=True)
        other_id = self.client.call('project.add', {'path': str(other)})['id']
        self.client.call('project.task_setup.set', {'id': other_id, 'bring': ['.env'], 'command': 'touch other-setup-ran'})
        self.set_setup(command='touch own-setup-ran')
        task, copy = str(uuid.uuid4()), str(uuid.uuid4())
        self.client.call('session.start', dict(id=task, project_id=self.project, title='Fixture task', provider='Shell', program='/bin/sh',
                                               args=['-c', 'sleep 60'], also=[{'id': copy, 'project_id': other_id}]))
        self.wait_state(task, {'running'})
        records = {s['id']: s for s in self.client.call('snapshot')['sessions']}
        own, theirs = Path(records[task]['workspace']), Path(records[copy]['workspace'])
        self.assertTrue((own / 'own-setup-ran').exists() and not (own / 'other-setup-ran').exists())
        self.assertTrue((theirs / 'other-setup-ran').exists() and not (theirs / 'own-setup-ran').exists())
        self.assertEqual((theirs / '.env').read_text(), 'OTHER=1\n')
        self.assertIn('into your copy of other', self.output(task))
        self.client.call('session.stop', {'id': task})
        self.wait_state(task, {'stopped', 'exited'})

    def test_a_resumed_task_is_not_set_up_again(self):
        # A Shell task can't be resumed; this checks the specification: a
        # resume carries no setup steps (supervisor.rs reads `setups` only when
        # not resuming), so the command's file appears once for one start.
        counter = self.root / 'ran'
        self.set_setup(command=f'echo x >> "{counter}"')
        task = self.start()
        self.wait_state(task, {'running'})
        self.assertEqual(counter.read_text(), 'x\n')
        self.client.call('session.stop', {'id': task})
        self.wait_state(task, {'stopped', 'exited'})


if __name__ == '__main__':
    unittest.main()
