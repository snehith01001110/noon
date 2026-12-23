#!/usr/bin/env python3
"""NL5: every finished task whose workspace is still here is listed with what it holds,
removed ones too, and nothing is kept of the others; disposable repositories, private
data."""
from contextlib import closing
import os, sqlite3, subprocess, time, unittest, uuid
from pathlib import Path
import test_auto_free as free


class FinishedTasksTests(unittest.TestCase):
    for name in ('setUp', 'tearDown', 'ended', 'launch', 'state', 'wait_state', 'git', 'wgit', 'iso', 'output', 'build_output',
                 'restart', 'merged', 'gone', 'status', 'kind', 'assert_freed'):
        locals()[name] = vars(free.AutoFreeTests)[name]
    del name

    def row(self, s, seconds=20, **expected):
        """The task's row, once it says what is expected."""
        until = time.monotonic() + seconds; row = None
        while time.monotonic() < until:
            row = next((t for t in self.status()['tasks'] if t['session_id'] == s['id']), None)
            if row and all(row[k] == v for k, v in expected.items()): return row
            time.sleep(.05)
        self.fail(f'expected {expected}: {row}')

    def metadata(self):
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            return dict(db.execute('SELECT key,value FROM metadata'))

    def work(self, s, name='mine.txt'):
        (Path(s['workspace']) / name).write_text('work\n'); self.wgit(s, 'add', name); self.wgit(s, 'commit', '-qm', name)

    def drop(self, s):
        self.client.call('session.archive', {'id': s['id'], 'archived': True})

    def delete(self, s):
        seen = self.client.call('session.discard.preview', {'id': s['id']})
        self.client.call('session.discard', {'id': s['id'], 'confirmed': True, 'states': {w['session_id']: w['state'] for w in seen['workspaces']}})

    def test_a_removed_task_with_work_is_listed_until_the_user_decides(self):
        s = self.ended('kept'); self.work(s); (Path(s['workspace']) / 'open.txt').write_text('x')
        quiet = self.ended('nothing'); self.drop(s); self.drop(quiet); self.restart()
        row = self.row(s, removed=True, asks=True, commits=1, files=1, code='workspace_dirty')
        self.assertGreater(row['bytes'], 0); self.assertEqual((row['kept'], row['deleting']), (False, False)); self.assertTrue(row['title'] and row['project'])
        self.assertTrue(self.gone(Path(quiet['workspace'])))
        # A restart knows it without looking again.
        self.restart(ATLAS_TEST_AUTO_FREE_START_MS='600000')
        self.assertEqual(self.row(s, asks=True)['bytes'], row['bytes'])
        # Kept as it is until somebody works there; other branches moving is nothing new.
        self.client.call('workspace.auto_free.keep', {'id': s['id'], 'keep': True}); self.row(s, asks=False, kept=True)
        self.git('branch', 'elsewhere', s['branch']); self.restart(); self.row(s, commits=0, asks=False, kept=True)
        (Path(s['workspace']) / 'more.txt').write_text('x'); self.row(s, asks=True, kept=False, files=2)
        self.client.call('workspace.auto_free.keep', {'id': s['id'], 'keep': True}); self.client.call('workspace.auto_free.keep', {'id': s['id'], 'keep': False})
        self.row(s, asks=True, kept=False)
        self.delete(s)
        self.assertEqual(self.status()['tasks'], [])
        self.assertEqual([k for k in self.metadata() if s['id'] in k or quiet['id'] in k], [])

    def test_removing_a_project_asks_nothing_about_tasks_that_go(self):
        # With the release's half an hour between two looks at a task.
        slow = dict(ATLAS_TEST_AUTO_FREE_RELOOK_MS=str(30 * 60 * 1000)); idle, held = self.ended('idle'), self.ended('held'); self.work(held)
        self.restart(3, **slow); self.row(idle, code='no_commits', asks=True); self.row(held, asks=True)
        self.client.call('project.remove', {'id': self.project}); until = time.monotonic() + 20
        self.assertEqual([t for t in self.status()['tasks'] if t['asks']], [])
        while not self.gone(Path(idle['workspace']), 0) and time.monotonic() < until:
            self.assertFalse(any(t['asks'] for t in self.status()['tasks'] if t['session_id'] == idle['id'])); time.sleep(.05)
        self.row(held, asks=True, commits=1)
        while (listed := [t['session_id'] for t in self.status()['tasks']]) != [held['id']]:  # the record goes after the folder
            self.assertLess(time.monotonic(), until, listed); time.sleep(.05)

    def test_a_removed_task_without_a_starting_commit_is_listed(self):
        held, empty = self.ended('held'), self.ended('empty'); self.work(held)
        for s in (held, empty): self.drop(s)
        self.client.close()
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db, db:
            db.execute("UPDATE sessions SET data=json_set(data,'$.base_commit',null,'$.resumes',1)")
        self.restart(); self.row(held, removed=True, asks=True, commits=1); self.assertTrue(self.gone(Path(empty['workspace']))); self.delete(held)
        self.assertEqual(self.status()['tasks'], [])

    def test_a_freed_and_removed_task_leaves_nothing_and_holds_up_nobody(self):
        first, dirty = self.merged(self.ended('first')), self.merged(self.ended('dirty')); note = Path(dirty['workspace']) / 'open.txt'; note.write_text('x')
        self.restart(); self.assert_freed(first); self.row(dirty, code='workspace_dirty'); self.drop(first); note.unlink()
        self.assert_freed(dirty); self.assertEqual([k for k in self.metadata() if first['id'] in k], [])

    def test_a_task_still_in_the_list_asks_after_a_day(self):
        s = self.ended('mine'); self.work(s); idle = self.ended('idle'); self.restart()
        self.row(s, asks=False, code='unmerged_commits', removed=False); self.row(idle, asks=False, code='no_commits')
        self.restart(offset_days=1.5); self.row(s, asks=True); self.row(idle, asks=True)

    def test_a_removed_tasks_squashed_branch_goes_without_its_folder(self):
        s = self.ended('squash'); self.work(s); lost = self.ended('work'); self.work(lost, 'lost.txt')
        self.git('merge', '-q', '--squash', s['branch']); self.git('commit', '-qm', 'squashed')
        import shutil
        for each in (s, lost): shutil.rmtree(each['workspace']); self.drop(each)
        self.restart()
        until = time.monotonic() + 20
        while time.monotonic() < until and s['id'] in self.git('for-each-ref'): time.sleep(.05)
        self.assertNotIn(s['id'], self.git('for-each-ref')); self.assertNotIn(s['id'], self.git('worktree', 'list', '--porcelain'))
        self.row(lost, asks=True, commits=1, code='unmerged_commits'); self.assertIn(lost['branch'], self.git('for-each-ref'))
        until = time.monotonic() + 20
        while time.monotonic() < until and any(s['id'] in k for k in self.metadata()): time.sleep(.05)
        self.assertEqual([k for k in self.metadata() if s['id'] in k], [])

    def test_a_project_removed_leaves_only_the_tasks_with_work(self):
        s = self.ended('held'); self.work(s); done = self.merged(self.ended('done'))
        self.client.call('project.remove', {'id': s['project_id']}); self.restart()
        self.assertTrue(self.gone(Path(done['workspace']))); self.row(s, removed=True, asks=True, commits=1)
        self.delete(s)
        until = time.monotonic() + 20
        while time.monotonic() < until and self.metadata().get(f'removed_project:{s["project_id"]}'): time.sleep(.05)
        self.assertEqual([k for k in self.metadata() if s['project_id'] in k], []); self.assertFalse((self.repo / '.git/atlas-iso').exists())

    @unittest.skipIf(os.geteuid() == 0, 'root writes to a read-only folder')
    def test_a_removal_that_stops_partway_says_so_until_it_is_finished(self):
        s = self.ended('stuck'); self.work(s); self.restart(); records = self.repo / '.git/worktrees'; records.chmod(0o500)
        try:
            with self.assertRaisesRegex(Exception, 'tries again by itself'): self.delete(s)
            self.assertFalse(Path(s['workspace']).exists()); self.row(s, deleting=True, asks=False, removed=True)
        finally: records.chmod(0o700)
        self.restart(); until = time.monotonic() + 20
        while time.monotonic() < until and self.status()['tasks']: time.sleep(.05)
        self.assertEqual(self.status()['tasks'], []); self.assertNotIn(s['id'], self.git('for-each-ref') + self.git('worktree', 'list'))

    def test_a_workspace_the_user_freed_is_no_longer_listed(self):
        s = self.merged(self.ended('freed')); self.restart(report=False); self.row(s); head = self.wgit(s, 'rev-parse', 'HEAD').strip()
        request = {'version': 2, 'request_id': str(uuid.uuid4()), 'confirmed': True, 'session_id': s['id'], 'workspace': s['workspace'], 'branch': s['branch'],
                   'base_commit': s['base_commit'], 'expected_head': head, 'target_ref': 'refs/heads/main', 'expected_target': self.git('rev-parse', 'main').strip()}
        self.client.call('session.workspace.cleanup.commit', {'request': request, 'external_writers_closed': True}); self.assertEqual(self.status()['tasks'], [])

    def test_what_cannot_be_read_is_not_called_nothing(self):
        s = self.ended('hidden'); self.work(s); self.wgit(s, 'update-index', '--assume-unchanged', 'README.md'); (Path(s['workspace']) / 'README.md').write_text('mine')
        self.drop(s); self.restart(); self.row(s, asks=True, code='unreadable', commits=None, files=None)

    def test_what_is_staged_in_a_workspace_moved_away_is_work(self):
        s = self.ended('moved'); away = self.root / 'mine'; Path(s['workspace']).rename(away); (away / 'st').write_text('x')
        subprocess.run(['git', '-C', str(away), 'add', 'st'], check=True); self.drop(s); self.restart(); self.row(s, asks=True, files=1)
        self.assertEqual(subprocess.run(['git', '-C', str(away), 'status', '--porcelain'], check=True, capture_output=True, text=True).stdout, 'A  st\n')

    @unittest.skipUnless(os.uname().sysname == 'Darwin', 'chflags')
    def test_a_freeing_refused_for_a_day_asks(self):
        s = self.merged(self.ended('fixed')); subprocess.run(['chflags', 'uchg', s['workspace']], check=True)
        try:
            self.restart(); self.row(s, code='busy', asks=False); self.restart(offset_days=1.5); self.row(s, code='stuck', asks=True)
        finally: subprocess.run(['chflags', 'nouchg', s['workspace']])

    def test_what_earlier_versions_left_of_gone_tasks_is_cleared(self):
        s = self.merged(self.ended('done')); self.restart(); self.assert_freed(s)
        self.client.close(); gone = '00000000-0000-4000-8000-00000000abcd'
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            for key in (f'auto_free_merged:{gone}', f'worktree_identity:{gone}', f'auto_free_merged:{s["id"]}', 'auto_free_other'):
                db.execute('INSERT INTO metadata(key,value) VALUES(?,?)', (key, '1 x'))
            db.commit()
        self.restart(); left = self.metadata()
        self.assertEqual([k for k in left if gone in k or k == f'auto_free_merged:{s["id"]}'], [])
        self.assertIn('auto_free_other', left); self.assertIn(f'workspace_freed:{s["id"]}', left); self.assertIn(f'worktree_identity:{s["id"]}', left)


if __name__ == '__main__':
    unittest.main()
