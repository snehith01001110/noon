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

    def restart(self, offset_days=0, report=True):
        self.client.close()
        env = dict(os.environ, ATLAS_TEST_AUTO_FREE_START_MS='0', ATLAS_TEST_AUTO_FREE_EVERY_MS='100', ATLAS_TEST_AUTO_FREE_RELOOK_MS='0',
                   ATLAS_TEST_NOW_OFFSET_MS=str(offset_days * DAY_MS))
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

    def test_off_until_chosen_and_the_days_count_from_when_it_was_merged(self):
        self.assertIn('auto_free_v1', self.client.call('hello')['capabilities'])
        # What Noon recognises: a dependency folder and Finder's file.
        (self.repo / '.git/info/exclude').write_text('node_modules/\n')
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        (p / 'node_modules/pkg').mkdir(parents=True); (p / 'node_modules/pkg/index.js').write_text('x' * 5000)
        (p / '.DS_Store').write_bytes(b'finder')
        self.restart()
        status = self.looked([s['id']])
        self.assertIsNone(status['days'])
        self.assertEqual((status['can_free'], status['freed']), (1, []))
        self.assertGreater(status['finished_bytes'], 0)
        time.sleep(1)
        self.assertTrue(p.exists(), 'never freed before the user chooses')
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
        # An ignored file Noon doesn't recognise.
        s = self.merged(self.ended('true')); (Path(s['workspace']) / 'dev.sqlite').write_text('data'); tasks['unknown'] = s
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
        expect = {'unknown': 'dev.sqlite', 'no_commits': 'no commits', 'in_use': 'in use by sleep',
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

    @unittest.skipIf(os.geteuid() == 0, 'root deletes inside a read-only folder')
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
            time.sleep(1)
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

    # MG12b: freed by default once told, and at the worktree limit at once.

    def quiet(self, **more):
        """A runtime whose scheduler doesn't look by itself: only a start at the limit does."""
        self.client.close()
        self.client = runtime.Client(self.directory, env=dict(os.environ, **more))
        self.client.call('hello')
        self.client.call('workspace.auto_free.unsaved', {'sessions': []})

    def held(self, s):
        """Waits until the freeing of `s` is held between its look and its commit."""
        hold = self.directory / 'auto-free-hold'
        until = time.monotonic() + 20
        while time.monotonic() < until and not hold.exists():
            time.sleep(.02)
        self.assertTrue(hold.exists())
        return hold

    def fill(self, room=0):
        """Other worktrees of the project, up to iso-code's limit of 20 but `room`."""
        # The project's own folder isn't counted.
        count = lambda: self.git('worktree', 'list', '--porcelain').count('worktree ') - 1
        for n in range(20 - room - count()):
            self.git('worktree', 'add', '-q', '--detach', str(self.root / f'other-{n}'))
        self.assertEqual(count(), 20 - room)

    def failed(self, s):
        self.wait_state(s['id'], {'failed'})
        return self.state(s['id'])['error']

    def test_unset_means_three_days_from_a_day_after_being_told(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        self.restart(); status = self.looked([s['id']])
        self.assertEqual((status['days'], status['default_days'], status['told']), (None, 3, False))
        self.restart(offset_days=30); time.sleep(1.5)
        self.assertTrue(p.exists(), 'never before the app told the user')
        # Told on day 30, long after its merge: the first freeing still waits a day.
        self.assertTrue(self.client.call('workspace.auto_free.told')['told'])
        time.sleep(1.5)
        self.assertTrue(p.exists())
        self.assertIsNone(self.status()['days'], 'being told chooses nothing')
        self.assertIn('unknown', self.client.call('workspace.auto_free.nothing', error=True))
        self.restart(offset_days=32)
        self.assertTrue(self.gone(p), self.status())
        # A merge of now waits its own three days.
        late = self.merged(self.ended('true')); q = Path(late['workspace'])
        self.looked([late['id']]); time.sleep(1.5)
        self.assertTrue(q.exists())
        # A stored "never" stays never.
        self.client.call('workspace.auto_free.set', {'days': 0})
        self.restart(offset_days=60); time.sleep(1.5)
        self.assertTrue(q.exists())

    def test_a_start_at_the_limit_frees_the_oldest_that_may_go(self):
        running, _ = self.launch('sleep 600'); self.wait_state(running['id'], {'running'})
        kept = self.merged(self.ended('true'))  # the oldest, but it holds a file of the user's
        (Path(kept['workspace']) / 'notes.txt').write_text('mine\n')
        changing = self.merged(self.ended('true'))  # changes while it is checked
        old = self.merged(self.ended('true')); new = self.merged(self.ended('true'))
        self.client.call('session.stop', {'id': running['id']}); self.wait_state(running['id'], {'stopped'})
        self.quiet(ATLAS_TEST_AUTO_FREE_HOLD=changing['id'])
        self.fill()
        # Not told yet: the start fails as it always did, and nothing goes.
        error = self.failed(self.launch('true')[0])
        self.assertIn('Too many task workspaces.', error)
        self.client.call('workspace.auto_free.told')
        started, _ = self.launch('true')
        until = time.monotonic() + 30
        while time.monotonic() < until and not (Path(changing['workspace']) / 'late.txt').exists():
            if (self.directory / 'auto-free-hold').exists():
                self.assertEqual(self.client.call('snapshot')['starting'].get(started['id']), 'room')
                (Path(changing['workspace']) / 'late.txt').write_text('late\n')
                (self.directory / 'auto-free-hold').unlink()
            time.sleep(.02)
        self.wait_state(started['id'], {'exited'})
        self.assertFalse(Path(old['workspace']).exists())
        for s in (kept, changing, new):
            self.assertTrue(Path(s['workspace']).exists())
        self.assertEqual((Path(changing['workspace']) / 'late.txt').read_text(), 'late\n')
        freed = self.status()['freed']
        self.assertEqual([(f['session_id'], f['for_task']) for f in freed], [(old['id'], started['id'])])

    def test_two_starts_at_the_limit_free_one_workspace_each(self):
        tasks = [self.merged(self.ended('true')) for _ in range(3)]
        self.quiet(); self.client.call('workspace.auto_free.told'); self.fill()
        starts = [self.launch('sleep 600')[0] for _ in range(2)]
        for s in starts:
            self.wait_state(s['id'], {'running'}, )
        self.assertEqual([Path(t['workspace']).exists() for t in tasks], [False, False, True])
        self.assertEqual({f['for_task'] for f in self.status()['freed']}, {s['id'] for s in starts})
        for s in starts:
            self.client.call('session.stop', {'id': s['id']})

    def test_at_the_limit_the_users_own_choice_holds_and_the_error_says_what_can_go(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        self.restart(); self.looked([s['id']])
        self.client.call('workspace.auto_free.told'); self.fill()
        for days in (0, 7):
            self.client.call('workspace.auto_free.set', {'days': days})
            # A look refused because a start was at work is put right by the next look.
            until = time.monotonic() + 30
            while 'Ready' not in (error := self.failed(self.launch('true')[0])) and time.monotonic() < until:
                time.sleep(.3)
            self.assertIn('Too many task workspaces.', error)
            self.assertIn(f'Ready to be freed: “{s["title"]}”.', error)
            self.assertTrue(p.exists())

    def test_at_the_limit_with_nothing_to_free_or_stopped_while_it_waits(self):
        kept = self.merged(self.ended('true')); (Path(kept['workspace']) / 'notes.txt').write_text('mine\n')
        self.quiet(); self.client.call('workspace.auto_free.told'); self.fill()
        error = self.failed(self.launch('true')[0])
        self.assertIn('Too many task workspaces.', error); self.assertNotIn('Ready', error)
        self.assertTrue((Path(kept['workspace']) / 'notes.txt').exists())
        (Path(kept['workspace']) / 'notes.txt').unlink()
        self.quiet(ATLAS_TEST_AUTO_FREE_HOLD=kept['id'])
        waiting, _ = self.launch('true')
        hold = self.held(kept)
        self.client.call('session.stop', {'id': waiting['id']})
        self.assertEqual(self.state(waiting['id'])['state'], 'interrupted')
        hold.unlink(); time.sleep(3)
        self.assertTrue(Path(kept['workspace']).exists(), 'nothing is freed for a stopped start')
        # The next one frees it.
        after, _ = self.launch('true'); self.held(kept).unlink(); self.wait_state(after['id'], {'exited'})
        self.assertFalse(Path(kept['workspace']).exists())
        self.assertEqual(self.state(waiting['id'])['state'], 'interrupted')

    def test_a_choice_or_an_unsaved_file_during_the_freeing_keeps_the_workspace(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        self.quiet(ATLAS_TEST_AUTO_FREE_HOLD=s['id']); self.client.call('workspace.auto_free.told'); self.fill()
        for method, params in (('unsaved', {'sessions': [s['id']]}), ('set', {'days': 0})):
            started, _ = self.launch('true'); hold = self.held(s)
            self.client.call('workspace.auto_free.' + method, params)
            hold.unlink()
            self.assertIn('Too many task workspaces.', self.failed(started))
            self.assertTrue(p.exists(), method)
            self.assertEqual(self.client.call('session.workspace.cleanup.status', {'id': s['id']})['kind'], 'not_requested')
            self.client.call('workspace.auto_free.unsaved', {'sessions': []})
        self.assertEqual(self.status()['freed'], [])

    def test_a_freeing_called_off_at_the_last_moment_leaves_the_task_free_to_go_on(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        self.quiet(ATLAS_TEST_AUTO_FREE_HOLD_LAST=s['id']); self.client.call('workspace.auto_free.told'); self.fill()
        started, _ = self.launch('true'); hold = self.held(s)
        self.client.call('session.stop', {'id': started['id']}); hold.unlink(); time.sleep(2)
        self.assertTrue(p.exists())
        status = lambda: self.client.call('session.workspace.cleanup.status', {'id': s['id']})['kind']
        self.assertEqual(status(), 'not_requested', 'no cleanup is left pending')
        after, _ = self.launch('true'); self.held(s).unlink(); self.wait_state(after['id'], {'exited'})
        self.assertFalse(p.exists(), 'and it can still be freed later')

    def test_above_the_limit_nothing_is_freed_for_a_start_that_would_still_fail(self):
        tasks = [self.merged(self.ended('true')) for _ in range(2)]
        self.quiet(); self.client.call('workspace.auto_free.told'); self.fill()
        for n in range(2):  # the user's own, past the limit
            self.git('worktree', 'add', '-q', '--detach', str(self.root / f'mine-{n}'))
        self.assertIn('already has 22', self.failed(self.launch('true')[0]))
        self.assertTrue(all(Path(t['workspace']).exists() for t in tasks))
        # One added after the start was turned away, before its turn's freeing.
        self.git('worktree', 'remove', str(self.root / 'mine-0')); self.git('worktree', 'remove', str(self.root / 'mine-1'))
        self.launch('true'); self.assertTrue(self.gone(Path(tasks[0]['workspace'])))
        self.assertTrue(Path(tasks[1]['workspace']).exists())


if __name__ == '__main__':
    unittest.main()
