#!/usr/bin/env python3
"""NL2: what cleanups of earlier versions left half done finishes by itself, in
disposable Git repositories with private data.

Up to 0.6.0 a cleanup deleted a workspace in place and kept a journal; anything
that moved in the repository stopped it partway, for good. These tests leave the
workspace as such a deletion did and write its journal while no runtime runs.
"""
from contextlib import closing
import json, os, shutil, sqlite3, time, unittest, uuid
from pathlib import Path
import test_auto_free as auto

FILES = ['a/deep/x.txt', 'deep/one/a.txt', 'deep/one/b.txt', 'kept/two.txt']
STOPPED = [
    {'phase': 'Deleting', 'manifest_digest': '0' * 64},
    {'phase': 'Uncertain', 'reason': 'Original Git reference/index/configuration evidence changed; retained'},
    {'phase': 'Readmitting', 'reason': 'interrupted'},
]


class FinishCleanupTests(auto.AutoFreeTests):
    def task(self):
        """A finished task whose work, some tracked files, is merged."""
        s = self.ended('true'); p = Path(s['workspace'])
        for name in FILES:
            (p / name).parent.mkdir(parents=True, exist_ok=True); (p / name).write_text(f'{s["id"]} {name}\n')
        self.wgit(s, 'add', '.'); self.wgit(s, 'commit', '-qm', 'files')
        self.git('merge', '-q', '--no-edit', s['branch'])
        return s

    def journal(self, tasks):
        """Writes each task's journal, as 0.6.0 left it, and starts this version."""
        self.client.close()
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db, db:
            for s, phase in tasks:
                head = self.git('rev-parse', s['branch'])
                record = {'version': 1, 'phase': phase, 'request': {
                    'version': 2, 'request_id': str(uuid.uuid4()), 'confirmed': True, 'session_id': s['id'],
                    'workspace': s['workspace'], 'branch': s['branch'], 'base_commit': s['base_commit'],
                    'expected_head': head, 'target_ref': 'refs/heads/main', 'expected_target': head}}
                db.execute('INSERT INTO metadata(key,value) VALUES(?,?)', ('workspace_cleanup:' + s['id'], json.dumps(record)))
        self.restart()

    def half(self, s):
        for name in FILES[:3]: (Path(s['workspace']) / name).unlink()
        shutil.rmtree(Path(s['workspace']) / 'deep/one')

    def records(self):
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            return [k for (k,) in db.execute("SELECT key FROM metadata WHERE key LIKE 'workspace_cleanup:%' OR key LIKE 'workspace_interrupted:%'")]

    def kept_because(self, s, seconds=20):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            for kept in self.status()['kept']:
                if kept['session_id'] == s['id']: return kept['reason']
            time.sleep(.05)
        self.fail(f'never looked at: {self.status()}')

    def test_a_half_deleted_workspace_goes_whatever_the_setting(self):
        self.client.call('workspace.auto_free.set', {'days': 0})
        tasks = [(self.task(), phase) for phase in STOPPED]
        for s, _ in tasks: self.half(s)
        self.journal(tasks)
        for s, _ in tasks: self.assert_freed(s)
        self.assertEqual(self.records(), [])
        self.assertEqual({f['session_id'] for f in self.status()['freed']}, {s['id'] for s, _ in tasks})

    def test_build_output_whose_ignore_file_noon_deleted_is_not_work(self):
        # The old deletion took a root .gitignore before the folders it names.
        tasks = []
        for mine in (False, True):
            s = self.ended('true'); p = Path(s['workspace']); (p / '.gitignore').write_text('target/\n'); (p / 'work.txt').write_text(s['id'])
            self.wgit(s, 'add', '.'); self.wgit(s, 'commit', '-qm', 'files'); self.git('merge', '-q', '--no-edit', s['branch'])
            (p / 'target').mkdir(); (p / 'target/a.o').write_text('x'); (p / '.gitignore').unlink(); (p / 'work.txt').unlink()
            if mine: (p / 'new.txt').write_text('mine\n')
            tasks.append((s, STOPPED[1])); self.git('rm', '-q', '.gitignore', 'work.txt'); self.git('commit', '-qm', 'next')
        self.journal(tasks); self.assert_freed(tasks[0][0])
        self.assertEqual(self.kept_because(tasks[1][0]), 'it has 1 uncommitted file')
        self.assertEqual((Path(tasks[1][0]['workspace']) / 'new.txt').read_text(), 'mine\n')

    def test_one_that_holds_work_is_kept_and_noons_deletions_are_not_counted(self):
        edited, committed = self.task(), self.task()
        self.half(edited); (Path(edited['workspace']) / FILES[3]).write_text('mine\n'); (Path(edited['workspace']) / 'new.txt').write_text('mine\n')
        (Path(committed['workspace']) / 'late.txt').write_text('mine\n')
        self.wgit(committed, 'add', 'late.txt'); self.wgit(committed, 'commit', '-qm', 'late'); self.half(committed)
        self.journal([(edited, STOPPED[1]), (committed, STOPPED[0])])
        self.assertEqual(self.kept_because(edited), 'it has 2 uncommitted files')
        self.assertIn('not merged into main', self.kept_because(committed))
        self.assertEqual((Path(edited['workspace']) / FILES[3]).read_text(), 'mine\n')
        self.assertTrue((Path(committed['workspace']) / 'late.txt').exists())
        status = self.client.call('session.workspace.cleanup.status', {'id': edited['id']})
        self.assertEqual(status['kind'], 'needs_attention'); self.assertIn('remove the task', status['message'])
        # Remove says what it holds, without the files Noon deleted, and takes it whole.
        asked = self.client.call('session.discard.preview', {'id': edited['id']})['workspaces'][0]
        self.assertEqual((asked['changed_files'], asked['untracked_files'], asked['commits']), (1, 1, 0))
        self.client.call('session.discard', {'id': edited['id'], 'confirmed': True, 'states': {edited['id']: asked['state']}}, timeout=60)
        self.assertFalse(Path(edited['workspace']).exists()); self.assertNotIn(edited['id'], self.git('for-each-ref'))
        # Its work merged since, the other one goes by itself.
        self.git('merge', '-q', '--no-edit', committed['branch']); self.restart(); self.assert_freed(committed)

    def test_deleted_files_of_a_whole_workspace_are_still_changes(self):
        s = self.task(); self.half(s); self.restart()
        self.assertEqual(self.kept_because(s), 'it has 3 uncommitted files'); self.assertTrue((Path(s['workspace']) / FILES[3]).exists())

    def test_a_folder_already_gone_or_emptied_leaves_nothing(self):
        gone, emptied, finder, forgetting, files_only = (self.task() for _ in range(5))
        for s in (gone, forgetting, files_only): shutil.rmtree(s['workspace'])
        for s in (emptied, finder):  # the deletion took everything, its Git link last
            for child in Path(s['workspace']).iterdir(): shutil.rmtree(child) if child.is_dir() else child.unlink()
        (Path(finder['workspace']) / '.DS_Store').write_bytes(b'Finder settings')
        self.journal([(gone, STOPPED[0]), (emptied, STOPPED[1]), (finder, STOPPED[1]),
                      (forgetting, {'phase': 'Forgetting', 'removed_file_bytes': 9}),
                      (files_only, {'phase': 'Completed', 'outcome': {'kind': 'Removed'}})])
        for s in (gone, emptied, finder, forgetting, files_only): self.assert_freed(s)
        self.assertEqual(self.records(), [])

    def test_files_in_a_folder_without_its_git_link_are_kept(self):
        s = self.task(); (Path(s['workspace']) / '.git').unlink(); self.journal([(s, STOPPED[1])])
        self.assertIn("couldn't read", self.kept_because(s)); self.assertTrue((Path(s['workspace']) / FILES[0]).exists())

    def test_finished_and_not_begun_records_are_what_they_say(self):
        self.client.call('workspace.auto_free.set', {'days': 0})
        noted, asked, kept = (self.task() for _ in range(3))
        self.git('worktree', 'remove', '--force', '--force', noted['workspace'])
        self.journal([
            (noted, {'phase': 'Completed', 'outcome': {'kind': 'RemovedAll', 'removed_file_bytes': 9, 'branch_retained': 'it is checked out'}}),
            (asked, {'phase': 'Requested'}), (kept, {'phase': 'Completed', 'outcome': {'kind': 'Retained', 'reason': 'x'}})])
        said = self.client.call('session.workspace.cleanup.status', {'id': noted['id']})
        self.assertEqual(said['kind'], 'removed'); self.assertIn('it is checked out', said['message'])
        for s in (asked, kept):
            self.assertEqual(self.kind(s), 'not_requested'); self.assertTrue((Path(s['workspace']) / FILES[0]).exists())
        self.assertEqual(self.records(), [])

    def test_a_half_deleted_workspace_isnt_resumed(self):
        s = self.task(); self.half(s); (Path(s['workspace']) / 'new.txt').write_text('mine\n'); self.journal([(s, STOPPED[1])])
        self.assertTrue(self.client.call('session.resume', {'id': s['id']}, error=True)); self.assertEqual(self.kind(s), 'needs_attention')


if __name__ == '__main__':
    # Its own tests only, not the ones it inherits.
    names = [n for n in vars(FinishCleanupTests) if n.startswith('test_')]
    result = unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite(FinishCleanupTests(n) for n in names))
    raise SystemExit(not result.wasSuccessful())
