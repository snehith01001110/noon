#!/usr/bin/env python3
"""PL13: merged workspaces freed without a click, only under every rule, in disposable
repositories with private data. The scheduler's pace is shortened for tests (debug
builds: ATLAS_TEST_AUTO_FREE_START_MS, ATLAS_TEST_AUTO_FREE_EVERY_MS) and the clock
moved (ATLAS_TEST_NOW_OFFSET_MS) for the day count."""
import os, subprocess, time, unittest
from pathlib import Path
import test_runtime as runtime
import test_workspace_cleanup_full as full

DAY_MS = 24 * 60 * 60 * 1000


class AutoFreeTests(unittest.TestCase):
    setUp = full.FullCleanupTests.setUp
    tearDown = full.FullCleanupTests.tearDown
    ended = full.FullCleanupTests.ended
    launch = full.FullCleanupTests.launch
    state = full.FullCleanupTests.state
    wait_state = full.FullCleanupTests.wait_state
    git = full.FullCleanupTests.git
    wgit = full.FullCleanupTests.wgit
    iso = full.FullCleanupTests.iso
    output = full.FullCleanupTests.output
    build_output = full.FullCleanupTests.build_output

    def restart(self, offset_days=0, report=True, **more):
        self.client.close()
        env = dict(os.environ, ATLAS_TEST_AUTO_FREE_START_MS='0', ATLAS_TEST_AUTO_FREE_EVERY_MS='100', ATLAS_TEST_AUTO_FREE_RELOOK_MS='0',
                   ATLAS_TEST_NOW_OFFSET_MS=str(int(offset_days * DAY_MS)), **more)
        self.client = runtime.Client(self.directory, env=env)
        self.client.call('hello')
        if report:  # the app says which workspaces hold unsaved files (none)
            self.client.call('workspace.auto_free.unsaved', {'sessions': []})

    def merged(self, s, name=None):
        """A commit in the task, merged into main (a merge commit, so several can be)."""
        name = name or f'work-{s["id"][:8]}.txt'
        (Path(s['workspace']) / name).write_text('work\n')
        self.wgit(s, 'add', name); self.wgit(s, 'commit', '-qm', f'task: {name}')
        self.git('merge', '-q', '--no-edit', s['branch'])
        return s

    def gone(self, path, seconds=20):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline and path.exists():
            time.sleep(.1)
        return not path.exists()

    def held(self):
        """Waits until a freeing is held (ATLAS_TEST_AUTO_FREE_HOLD, or _LAST: right before
        its first removal); removing the file lets it go on."""
        hold = self.directory / 'auto-free-hold'
        until = time.monotonic() + 20
        while time.monotonic() < until and not hold.exists():
            time.sleep(.02)
        self.assertTrue(hold.exists())
        return hold

    def status(self):
        return self.client.call('workspace.auto_free.get')

    def looked(self, ids, seconds=20):
        """Waits until every task in `ids` was looked at (its standing is known)."""
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            status = self.status()
            known = {k['session_id'] for k in status['kept']} | {f['session_id'] for f in status['freed']}
            if status['finished'] >= len(ids) and (status['can_free'] + len(known & set(ids))) >= len(ids):
                return status
            time.sleep(.1)
        self.fail(f'not looked at: {self.status()}')

    def test_merged_work_goes_at_once_with_its_ignored_files(self):
        # WL3, the default. Ignored files go: a fixture repository, an unknown folder.
        (self.repo / '.git/info/exclude').write_text('build/\n*.sqlite\n')
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        fixture = p / 'build/fixtures/repo'; fixture.mkdir(parents=True); subprocess.run(['/usr/bin/git', 'init', '-q', str(fixture)], check=True)
        (p / 'dev.sqlite').write_text('data')
        kept = self.ended('true')  # no commits: the user may come back to it
        self.restart()
        self.assertTrue(self.status()['at_once']); self.assertIsNone(self.status()['days'])
        self.assertTrue(self.gone(p), self.status())
        self.looked([kept['id']]); self.assertTrue(Path(kept['workspace']).exists())
        until = time.monotonic() + 20
        while time.monotonic() < until and not self.status()['freed']:
            time.sleep(.1)
        self.assertNotIn(s['branch'], self.git('branch', '--list', 'atlas/*'))
        self.assertEqual(self.state(s['id'])['state'], 'exited')  # its record stays in the list

    def test_a_projects_leftover_submodule_folder_keeps_nothing(self):
        s = self.merged(self.ended('true')); (self.repo / '.git/modules/lib').mkdir(parents=True)
        self.restart(); self.assertTrue(self.gone(Path(s['workspace'])), self.status())

    def test_a_task_ended_by_quitting_can_be_resumed_for_a_day(self):
        s, _ = self.launch('sleep 600'); self.wait_state(s['id'], {'running'}); s = self.state(s['id'])
        self.merged(s); p = Path(s['workspace'])
        self.restart(); time.sleep(2)  # the runtime quits with its agent running
        self.assertIn(self.state(s['id'])['state'], ('stopped', 'interrupted')); self.assertTrue(p.exists())
        self.restart(offset_days=1.1)
        self.assertTrue(self.gone(p), self.status())

    def test_days_wait_and_count_from_when_it_was_merged(self):
        self.assertIn('auto_free_v1', self.client.call('hello')['capabilities'])
        # What Noon recognises: a dependency folder and Finder's file.
        (self.repo / '.git/info/exclude').write_text('node_modules/\n')
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        (p / 'node_modules/pkg').mkdir(parents=True); (p / 'node_modules/pkg/index.js').write_text('x' * 5000)
        (p / '.DS_Store').write_bytes(b'finder')
        self.client.call('workspace.auto_free.set', {'days': 0})
        self.restart()
        status = self.looked([s['id']])
        self.assertEqual((status['days'], status['at_once']), (0, False))
        self.assertEqual((status['can_free'], status['freed']), (1, []))
        self.assertGreater(status['finished_bytes'], 0)
        time.sleep(1)
        self.assertTrue(p.exists(), 'never means never')
        # Chosen: 3 days; merged (first seen) just now, so not yet.
        self.client.call('workspace.auto_free.set', {'days': 3})
        time.sleep(1.5)
        self.assertTrue(p.exists())
        self.assertIn('days', self.client.call('workspace.auto_free.set', {'days': 2}, error=True))
        # Two days later: still not.
        self.restart(offset_days=2); time.sleep(1.5)
        self.assertTrue(p.exists())
        # Four days later, but the app hasn't said which files are unsaved: not yet.
        self.restart(offset_days=4, report=False); time.sleep(1.5)
        self.assertTrue(p.exists(), 'nothing is freed before the app reports')
        # Once it has: freed, its branch with it (merged by ancestry), listed.
        self.client.call('workspace.auto_free.unsaved', {'sessions': []})
        self.assertTrue(self.gone(p), self.status())
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline and not self.status()['freed']:
            time.sleep(.1)
        freed = self.status()['freed']
        self.assertEqual([f['session_id'] for f in freed], [s['id']])
        self.assertNotIn(s['branch'], self.git('branch', '--list', 'atlas/*'))
        self.assertEqual(self.client.call('session.workspace.cleanup.status', {'id': s['id']})['kind'], 'removed')
        self.git('fsck', '--no-progress')
        # Never: nothing more.
        self.client.call('workspace.auto_free.set', {'days': 0})
        self.assertEqual(self.status()['days'], 0)

    def test_each_rule_alone_keeps_its_workspace(self):
        (self.repo / '.git/info/exclude').write_text('*.sqlite\nnode_modules/\n')
        tasks = {}
        # Each has merged work, and one thing that keeps it.
        # Uncommitted, untracked, an unmerged commit.
        s = self.merged(self.ended('true')); (Path(s['workspace']) / 'README.md').write_text('changed\n'); tasks['uncommitted'] = s
        s = self.merged(self.ended('true')); (Path(s['workspace']) / 'new.txt').write_text('new\n'); tasks['untracked'] = s
        s = self.ended('true'); p = Path(s['workspace']); (p / 'work.txt').write_text('work\n')
        self.wgit(s, 'add', 'work.txt'); self.wgit(s, 'commit', '-qm', 'unmerged work'); tasks['unmerged'] = s
        # Open and unsaved in Noon (the app says so).
        tasks['unsaved'] = self.merged(self.ended('true'))
        # No commits at all: nothing was merged (a conversation, a task to come back to).
        tasks['no_commits'] = self.ended('true')
        # A process working in it (a terminal, a dev server).
        tasks['in_use'] = self.merged(self.ended('true'))
        holder = subprocess.Popen(['/bin/sleep', '600'], cwd=tasks['in_use']['workspace'])
        self.addCleanup(lambda: (holder.kill(), holder.wait()))
        # One that may go, as the control: node_modules is known.
        s = self.ended('true'); (Path(s['workspace']) / 'node_modules/x').mkdir(parents=True)
        (Path(s['workspace']) / 'package.json').write_text('{}')
        tasks['control'] = self.merged(s, 'package.json')
        self.client.call('workspace.auto_free.set', {'days': 1})
        self.client.call('workspace.auto_free.unsaved', {'sessions': [tasks['unsaved']['id']]})
        self.restart(report=False)
        self.client.call('workspace.auto_free.unsaved', {'sessions': [tasks['unsaved']['id']]})
        self.looked([t['id'] for t in tasks.values()], seconds=40)
        # The merged ones noted as merged (a look the cleanup's safeguards refused
        # notes nothing; the next one does).
        until = time.monotonic() + 60
        while time.monotonic() < until and self.status()['can_free'] < 3:  # unsaved, in_use, control
            time.sleep(.2)
        self.assertEqual(self.status()['can_free'], 3, self.status())
        self.restart(offset_days=2, report=False)
        self.client.call('workspace.auto_free.unsaved', {'sessions': [tasks['unsaved']['id']]})
        # A running agent is never stopped for it (started in this runtime).
        running, _ = self.launch('sleep 600'); self.wait_state(running['id'], {'running'})
        deadline = time.monotonic() + 40
        while time.monotonic() < deadline and Path(tasks['control']['workspace']).exists():
            time.sleep(.1)
        self.assertFalse(Path(tasks['control']['workspace']).exists(), f'the control is freed: {self.status()}')
        # Each one's verdict in this runtime (a look is about a second: it hashes; a
        # freeing refused by the cleanup's own safeguards is tried again).
        expect = {'no_commits': 'no commits', 'in_use': 'in use by sleep',
                  'uncommitted': '', 'untracked': '', 'unmerged': ''}
        def kept_now():
            return {k['session_id']: k['reason'] for k in self.status()['kept']}
        until = time.monotonic() + 90
        while time.monotonic() < until:
            kept = kept_now()
            if all(tasks[n]['id'] in kept and e in kept[tasks[n]['id']] for n, e in expect.items()):
                break
            time.sleep(.2)
        kept = kept_now()
        named = {n: kept.get(t['id']) for n, t in tasks.items()}
        for n, e in expect.items():
            self.assertIn(e, kept.get(tasks[n]['id'], f'<{n} never kept>'), named)
        for name, s in tasks.items():
            if name != 'control':
                self.assertTrue(Path(s['workspace']).exists(), f'{name} kept')
        self.assertEqual(self.state(running['id'])['state'], 'running')
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline and not self.status()['freed']:
            time.sleep(.1)
        self.assertEqual([f['session_id'] for f in self.status()['freed']], [tasks['control']['id']])
        self.client.call('session.stop', {'id': running['id']})

    @unittest.skipIf(os.geteuid() == 0, 'root removes a read-only folder anyway')
    def test_an_interrupted_freeing_needs_attention_and_is_never_retried(self):
        s = self.ended('true'); p = Path(s['workspace'])
        (p / 'locked').mkdir(); (p / 'locked/two.txt').write_text('x')
        self.wgit(s, 'add', 'locked'); self.wgit(s, 'commit', '-qm', 'locked folder')
        self.git('merge', '-q', '--ff-only', s['branch'])
        os.chmod(p / 'locked', 0o500)
        try:
            self.client.call('workspace.auto_free.set', {'days': 1})
            self.restart(); self.looked([s['id']])
            self.restart(offset_days=2)
            # It stops with a record (needs attention, or its intent recorded) and is
            # never tried again by itself: the scheduler takes only workspaces with none.
            deadline = time.monotonic() + 30
            kind = lambda: self.client.call('session.workspace.cleanup.status', {'id': s['id']})['kind']
            while time.monotonic() < deadline and (kind() == 'not_requested' or self.client.call('workspace.auto_free.get')['finished'] == 0):
                time.sleep(.1)
            while time.monotonic() < deadline and s['id'] not in {k['session_id'] for k in self.status()['kept']}:
                time.sleep(.1)  # still being recorded
            first = kind()
            self.assertIn(first, ('needs_attention', 'requested'))
            time.sleep(1.5)
            self.assertEqual(kind(), first)
            self.assertTrue((p / 'locked/two.txt').exists())
            self.assertEqual(self.status()['freed'], [])
        finally:
            os.chmod(p / 'locked', 0o755)

    def test_new_commits_after_a_merge_start_the_days_again(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        self.client.call('workspace.auto_free.set', {'days': 3})
        self.restart(); self.looked([s['id']])
        # Two days on, the task gets more work (resumed): not merged, so the days stop.
        self.restart(offset_days=2)
        (p / 'more.txt').write_text('more\n'); self.wgit(s, 'add', 'more.txt'); self.wgit(s, 'commit', '-qm', 'more')
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline and s['id'] not in {k['session_id'] for k in self.status()['kept']}:
            time.sleep(.1)
        self.git('merge', '-q', '--no-edit', s['branch'])
        while time.monotonic() < deadline and self.status()['can_free'] < 1:
            time.sleep(.1)
        self.assertEqual(self.status()['can_free'], 1)
        # Four days after the first merge is two after the second: kept.
        self.restart(offset_days=4); time.sleep(1.5)
        self.assertTrue(p.exists(), 'counted from the latest merge')
        self.restart(offset_days=6)
        self.assertTrue(self.gone(p), 'three days after the latest merge')

    def test_a_choice_or_an_unsaved_file_during_the_freeing_keeps_the_workspace(self):
        for hold in ('ATLAS_TEST_AUTO_FREE_HOLD', 'ATLAS_TEST_AUTO_FREE_HOLD_LAST'):
            s = self.merged(self.ended('true')); p = Path(s['workspace']); self.restart(**{hold: s['id']})
            for method, params, back in (('unsaved', {'sessions': [s['id']]}, {'sessions': []}),
                                         ('set', {'days': 0}, {'at_once': True})):
                held = self.held(); self.client.call('workspace.auto_free.' + method, params)
                held.unlink(); time.sleep(1.5)
                self.assertTrue(p.exists(), (hold, method)); self.assertNotIn(s['id'], str(self.status()['freed']))
                self.assertEqual(self.client.call('session.workspace.cleanup.status', {'id': s['id']})['kind'],
                                 'not_requested', 'no cleanup is left pending')
                self.client.call('workspace.auto_free.' + method, back)
            self.held().unlink()  # wanted again: tried again, and freed
            self.assertTrue(self.gone(p), self.status())


if __name__ == '__main__':
    unittest.main()
