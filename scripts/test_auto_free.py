#!/usr/bin/env python3
"""PL13: merged workspaces freed without a click, only under every rule, in disposable
repositories with private data. The scheduler's pace is shortened for tests (debug
builds: ATLAS_TEST_AUTO_FREE_START_MS, ATLAS_TEST_AUTO_FREE_EVERY_MS) and the clock
moved (ATLAS_TEST_NOW_OFFSET_MS) for the day count."""
import os, time, unittest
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

    def restart(self, offset_days=0):
        self.client.close()
        env = dict(os.environ, ATLAS_TEST_AUTO_FREE_START_MS='0', ATLAS_TEST_AUTO_FREE_EVERY_MS='100',
                   ATLAS_TEST_NOW_OFFSET_MS=str(offset_days * DAY_MS))
        self.client = runtime.Client(self.directory, env=env)
        self.client.call('hello')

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
        s = self.ended('true'); p = Path(s['workspace'])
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
        # Four days later: freed, its branch with it (merged by ancestry), listed.
        self.restart(offset_days=4)
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline and p.exists():
            time.sleep(.1)
        self.assertFalse(p.exists())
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
        # An ignored file Noon doesn't recognise.
        s = self.ended('true'); (Path(s['workspace']) / 'dev.sqlite').write_text('data'); tasks['unknown'] = s
        # Uncommitted, untracked, an unmerged commit.
        s = self.ended('true'); (Path(s['workspace']) / 'README.md').write_text('changed\n'); tasks['uncommitted'] = s
        s = self.ended('true'); (Path(s['workspace']) / 'new.txt').write_text('new\n'); tasks['untracked'] = s
        s = self.ended('true'); p = Path(s['workspace']); (p / 'work.txt').write_text('work\n')
        self.wgit(s, 'add', 'work.txt'); self.wgit(s, 'commit', '-qm', 'unmerged work'); tasks['unmerged'] = s
        # Open and unsaved in Noon (the app says so).
        s = self.ended('true'); tasks['unsaved'] = s
        # One that may go, as the control: node_modules is known.
        s = self.ended('true'); (Path(s['workspace']) / 'node_modules/x').mkdir(parents=True)
        (Path(s['workspace']) / 'package.json').write_text('{}')
        self.wgit(s, 'add', 'package.json'); self.wgit(s, 'commit', '-qm', 'pkg')
        # (Committed, so it would be unmerged: merge it into main.)
        self.git('merge', '-q', '--ff-only', s['branch']); tasks['control'] = s
        self.client.call('workspace.auto_free.set', {'days': 1})
        self.client.call('workspace.auto_free.unsaved', {'sessions': [tasks['unsaved']['id']]})
        self.restart()
        self.client.call('workspace.auto_free.unsaved', {'sessions': [tasks['unsaved']['id']]})
        self.looked([t['id'] for t in tasks.values()], seconds=40)
        self.restart(offset_days=2)
        self.client.call('workspace.auto_free.unsaved', {'sessions': [tasks['unsaved']['id']]})
        # A running agent is never stopped for it (started in this runtime).
        running, _ = self.launch('sleep 600'); self.wait_state(running['id'], {'running'})
        deadline = time.monotonic() + 40
        while time.monotonic() < deadline and Path(tasks['control']['workspace']).exists():
            time.sleep(.1)
        self.assertFalse(Path(tasks['control']['workspace']).exists(), 'the control is freed')
        time.sleep(2)  # every candidate has had more looks
        for name, s in tasks.items():
            if name == 'control':
                continue
            self.assertTrue(Path(s['workspace']).exists(), f'{name} kept')
        self.assertEqual(self.state(running['id'])['state'], 'running')
        kept = {k['session_id']: k['reason'] for k in self.status()['kept']}
        self.assertIn('dev.sqlite', kept[tasks['unknown']['id']])
        while time.monotonic() < deadline and not self.status()['freed']:
            time.sleep(.1)
        self.assertEqual([f['session_id'] for f in self.status()['freed']], [tasks['control']['id']])
        self.client.call('session.stop', {'id': running['id']})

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


if __name__ == '__main__':
    unittest.main()
