#!/usr/bin/env python3
"""CL8: finishing a Workspace Cleanup interrupted while deleting, in
disposable Git repositories with private data.

A deletion is interrupted for real: a read-only tracked folder makes the
removal fail after its first unlinks (journal phase Uncertain); a runtime
killed mid-deletion leaves the same files with phase Deleting, which the
tests write while the runtime is stopped. Finishing never deletes a file.
"""
from contextlib import closing
import json, os, shutil, sqlite3, unittest
from pathlib import Path
import test_runtime as runtime
import test_workspace_cleanup_full as full

DELETED = ['a/deep/x.txt', 'deep/one/a.txt', 'deep/one/b.txt']

class FinishCleanupTests(unittest.TestCase):
    setUp = full.FullCleanupTests.setUp
    ended = full.FullCleanupTests.ended
    launch = full.FullCleanupTests.launch
    state = full.FullCleanupTests.state
    wait_state = full.FullCleanupTests.wait_state
    git = full.FullCleanupTests.git
    wgit = full.FullCleanupTests.wgit
    iso = full.FullCleanupTests.iso
    output = full.FullCleanupTests.output
    call_commit = full.FullCleanupTests.call_commit
    request_for = full.FullCleanupTests.request_for
    entry = full.FullCleanupTests.entry
    bookkeeping = full.FullCleanupTests.bookkeeping

    def tearDown(self):
        # Read-only fixture folders must not stop the temporary tree's removal.
        for folder in self.root.rglob('*'):
            if folder.is_dir() and not folder.is_symlink():
                os.chmod(folder, 0o755)
        full.FullCleanupTests.tearDown(self)

    def tracked(self):
        files = {name: ('content of %s\n' % name).encode() for name in DELETED + ['locked/two.txt']}
        for name, content in files.items():
            (self.repo/name).parent.mkdir(parents=True, exist_ok=True)
            (self.repo/name).write_bytes(content)
        self.git('add', '.')
        if self.git('status', '--porcelain'):
            self.git('commit', '-qm', 'tracked folders')
        return files

    def interrupted(self):
        """A merged task whose cleanup stopped after its first unlinks."""
        files = self.tracked()
        s = self.ended(); p = Path(s['workspace'])
        os.chmod(p/'locked', 0o500)
        _, r = self.request_for(s)
        answer = self.call_commit(r)
        self.assertEqual(answer['kind'], 'needs_attention', answer)
        for name in DELETED:
            self.assertFalse((p/name).exists(), name)
        self.assertFalse((p/'deep/one').exists())
        self.assertTrue((p/'locked/two.txt').exists()); self.assertTrue((p/'.git').is_file())
        return s, r, files

    def journal(self, s):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            row = db.execute('SELECT value FROM metadata WHERE key=?', ('workspace_cleanup:'+s['id'],)).fetchone()
        return row[0] if row else None

    def status(self, s):
        return self.client.call('session.workspace.cleanup.status', {'id': s['id']})

    def finish(self, s, error=False):
        return self.client.call('session.workspace.cleanup.finish', {'id': s['id'], 'confirmed': True}, error=error, timeout=60)

    def restart(self):
        self.client.close(); self.client = runtime.Client(self.directory); self.client.call('hello')

    def assert_whole(self, s, files):
        p = Path(s['workspace'])
        for name, content in files.items():
            self.assertEqual((p/name).read_bytes(), content, name)
        self.assertEqual((p/'README.md').read_text(), 'fixture\n')
        self.assertEqual([x for x in p.rglob('.noon-restore-*')], [])
        self.assertEqual(self.wgit(s, 'status', '--porcelain'), '')

    def clean_normally(self, s):
        os.chmod(Path(s['workspace'])/'locked', 0o755)
        a, r = self.request_for(s)
        self.assertEqual(self.call_commit(r)['kind'], 'removed')
        self.assertFalse(Path(s['workspace']).exists())
        self.assertNotIn(s['branch'], self.git('branch', '--list', 'atlas/*'))

    def assert_erasable(self):
        self.assertEqual(self.client.call('atlas.erase', {'check': True})['pending'], [])
        answer = self.client.call('atlas.erase', {}); self.assertTrue(answer['erased'], answer)
        self.assertEqual(self.bookkeeping(), []); self.assertEqual(self.git('branch', '--list', 'atlas/*'), '')

    def test_interrupted_after_its_first_unlinks_is_put_back_then_cleaned_up_normally(self):
        self.assertIn('workspace_cleanup_finish_v1', self.client.call('hello')['capabilities'])
        s, r, files = self.interrupted()
        status = self.status(s)
        self.assertEqual(status['kind'], 'needs_attention'); self.assertTrue(status['finishable'], status)
        # Today's dead end: no retry, no deletion of the task, erase blocked.
        self.assertIn('separate recovery', self.call_commit(r, error=True))
        self.assertIn('Clean up', self.client.call('session.delete', {'id': s['id']}, error=True))
        self.assertFalse(self.client.call('atlas.erase', {})['erased'])
        self.assertIn('confirm', self.client.call('session.workspace.cleanup.finish', {'id': s['id'], 'confirmed': False}, error=True).lower())
        # Removing the task from the list first doesn't block finishing.
        self.client.call('session.archive', {'id': s['id'], 'archived': True})
        refs = self.git('show-ref'); entry = self.entry(s)
        answer = self.finish(s)
        self.assertEqual(answer['kind'], 'readmitted', answer); self.assertEqual(answer['restored_files'], len(DELETED))
        self.assert_whole(s, files)
        self.assertIsNone(self.journal(s)); self.assertEqual(self.status(s)['kind'], 'not_requested')
        self.assertEqual(self.git('show-ref'), refs); self.assertEqual(self.entry(s), entry)
        self.assertIn(s['workspace'], self.git('worktree', 'list', '--porcelain'))
        self.assertIn('no interrupted cleanup', self.finish(s, error=True))
        self.clean_normally(s)
        self.assertEqual(self.finish(s)['kind'], 'completed')
        self.client.call('session.delete', {'id': s['id']})
        self.assert_erasable()

    def test_a_task_with_a_cleanup_record_keeps_its_name(self):
        # PL7 review: a rename would change the bytes the journal compares, so an
        # interrupted cleanup could never be finished: the rename is refused and
        # finishing still works; a cleaned-up task keeps its name too.
        s, r, files = self.interrupted()
        self.assertIn('cleanup record', self.client.call('session.rename', {'id': s['id'], 'title': 'Mine'}, error=True))
        self.assertNotIn('user_title', self.state(s['id']))
        self.assertEqual(self.finish(s)['kind'], 'readmitted')
        renamed = self.client.call('session.rename', {'id': s['id'], 'title': 'Mine'})
        self.assertEqual(renamed['user_title'], 'Mine')
        self.client.call('session.rename', {'id': s['id'], 'title': ''})
        self.clean_normally(s)
        self.assertIn('cleanup record', self.client.call('session.rename', {'id': s['id'], 'title': 'Later'}, error=True))

    def test_a_deletion_stopped_by_a_killed_runtime_is_finished_the_same_way(self):
        s, r, files = self.interrupted()
        self.client.close()
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            key = 'workspace_cleanup:'+s['id']
            journal = json.loads(db.execute('SELECT value FROM metadata WHERE key=?', (key,)).fetchone()[0])
            self.assertEqual(journal['phase']['phase'], 'Uncertain')
            journal['phase'] = {'phase': 'Deleting', 'manifest_digest': '0'*64}
            db.execute('UPDATE metadata SET value=? WHERE key=?', (json.dumps(journal), key))
        self.client = runtime.Client(self.directory); self.client.call('hello')
        status = self.status(s)
        self.assertEqual(status['kind'], 'needs_attention'); self.assertTrue(status['finishable'])
        self.assertIn('interrupted while deleting', status['message'])
        self.assertIn('separate recovery', self.call_commit(r, error=True))
        self.assertEqual(self.finish(s)['kind'], 'readmitted')
        self.assert_whole(s, files); self.clean_normally(s)

    def test_a_folder_already_gone_is_forgotten_like_a_completed_cleanup(self):
        s, _, _ = self.interrupted()
        os.chmod(Path(s['workspace'])/'locked', 0o755); shutil.rmtree(s['workspace'])
        self.assertTrue(self.client.call('atlas.erase', {'check': True})['pending'])
        answer = self.finish(s)
        self.assertEqual(answer['kind'], 'removed', answer); self.assertTrue(answer['branch_deleted'], answer)
        self.assertNotIn(s['workspace'], self.git('worktree', 'list', '--porcelain'))
        self.assertFalse((self.repo/'.git/worktrees'/Path(s['workspace']).name).exists())
        self.assertIsNone(self.entry(s)); self.assertNotIn(s['branch'], self.git('branch', '--list', 'atlas/*'))
        self.assertEqual(self.status(s)['kind'], 'removed')
        again = self.finish(s); self.assertEqual(again['kind'], 'completed'); self.assertFalse(again['mutation_performed'])
        # A folder the deletion left empty (its Git link gone too) goes the same way.
        t, _, _ = self.interrupted()
        p = Path(t['workspace']); os.chmod(p/'locked', 0o755)
        for child in p.iterdir():
            shutil.rmtree(child) if child.is_dir() else child.unlink()
        self.assertEqual(self.finish(t)['kind'], 'removed'); self.assertFalse(p.exists())
        self.assertIsNone(self.entry(t))
        for task in (s, t):
            self.client.call('session.delete', {'id': task['id']})
        self.assert_erasable()

    def test_a_different_folder_at_the_workspace_path_is_refused_and_nothing_changes(self):
        s, _, files = self.interrupted()
        p = Path(s['workspace']); moved = self.root/'moved'
        os.rename(p, moved); p.mkdir(); (p/'mine.txt').write_text('not the workspace')
        def evidence():
            with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
                rows = db.execute('SELECT * FROM metadata ORDER BY 1').fetchall()
            return (rows, self.git('show-ref'), self.git('worktree', 'list', '--porcelain'),
                    (self.iso/'state.json').read_bytes(), sorted(str(x) for x in p.rglob('*')),
                    sorted(str(x) for x in moved.rglob('*')))
        before = evidence()
        self.assertIn("isn't the one Noon was cleaning up", self.finish(s, error=True))
        self.assertEqual(evidence(), before); self.assertEqual((p/'mine.txt').read_text(), 'not the workspace')
        # Files in the original folder without its Git link can't be put back:
        # the refusal names what it found.
        shutil.rmtree(p); os.rename(moved, p); (p/'.git').rename(self.root/'link')
        before = evidence()
        message = self.finish(s, error=True)
        self.assertIn('holds 4 items', message)
        for name in ('README.md', 'a', 'deep', 'locked'):
            self.assertIn(name, message)
        self.assertNotIn('were added', message)
        self.assertEqual(evidence(), before); self.assertEqual(self.status(s)['kind'], 'needs_attention')
        # The original folder back where it was: finished as usual.
        (self.root/'link').rename(p/'.git')
        self.assertEqual(self.finish(s)['kind'], 'readmitted'); self.assert_whole(s, files)

    def test_a_folder_left_with_only_finders_file_is_forgotten(self):
        # Finder writes .DS_Store while a window shows the folder; the deletion
        # then removes every manifest entry and stops at the leftover.
        for keep_link in (False, True):
            with self.subTest(keep_link=keep_link):
                s, _, _ = self.interrupted()
                p = Path(s['workspace']); os.chmod(p/'locked', 0o755)
                for child in p.iterdir():
                    if keep_link and child.name == '.git': continue
                    shutil.rmtree(child) if child.is_dir() else child.unlink()
                (p/'.DS_Store').write_bytes(b'Finder settings')
                answer = self.finish(s)
                self.assertEqual(answer['kind'], 'removed', answer); self.assertTrue(answer['branch_deleted'])
                self.assertFalse(p.exists()); self.assertIsNone(self.entry(s))
                self.assertNotIn(s['workspace'], self.git('worktree', 'list', '--porcelain'))
                self.assertEqual(self.status(s)['kind'], 'removed')
                self.client.call('session.delete', {'id': s['id']})
        # A .DS_Store that isn't a plain file is named, and nothing changes.
        s, _, _ = self.interrupted()
        p = Path(s['workspace']); os.chmod(p/'locked', 0o755)
        for child in p.iterdir():
            shutil.rmtree(child) if child.is_dir() else child.unlink()
        (p/'.DS_Store').mkdir(); (p/'.DS_Store/inside').write_text('kept')
        journal = self.journal(s)
        message = self.finish(s, error=True)
        self.assertIn('.DS_Store', message); self.assertIn('holds 1 item', message)
        self.assertEqual((p/'.DS_Store/inside').read_text(), 'kept'); self.assertEqual(self.journal(s), journal)
        shutil.rmtree(p/'.DS_Store')
        self.assertEqual(self.finish(s)['kind'], 'removed')
        self.client.call('session.delete', {'id': s['id']})
        self.assert_erasable()

    def test_an_interrupted_finish_is_finished_again(self):
        s, _, files = self.interrupted()
        p = Path(s['workspace'])
        os.chmod(p/'deep', 0o500)
        self.assertTrue(self.finish(s, error=True))
        self.assertEqual((p/'a/deep/x.txt').read_bytes(), files['a/deep/x.txt'])
        self.assertFalse((p/'deep/one').exists())
        self.assertEqual(json.loads(self.journal(s))['phase']['phase'], 'Readmitting')
        status = self.status(s)
        self.assertEqual(status['kind'], 'needs_attention'); self.assertTrue(status['finishable'])
        self.assertIn("didn't complete", status['message'])
        self.restart()
        os.chmod(p/'deep', 0o755)
        answer = self.finish(s)
        self.assertEqual(answer['kind'], 'readmitted'); self.assertEqual(answer['restored_files'], 2)
        self.assert_whole(s, files); self.clean_normally(s)

if __name__ == '__main__':
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(FinishCleanupTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    raise SystemExit(not result.wasSuccessful())
