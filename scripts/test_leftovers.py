#!/usr/bin/env python3
"""NL7: nothing of Noon stays in a user's repository once no task needs it, also what a
task without a record left; what somebody else made is left alone. Disposable
repositories, private data."""
from contextlib import closing
import hashlib, json, sqlite3, subprocess, time, unittest, uuid
from pathlib import Path
import test_auto_free as free
import test_finished_tasks as finished


class LeftoversTests(unittest.TestCase):
    for name in ('setUp', 'tearDown', 'ended', 'launch', 'state', 'wait_state', 'git', 'wgit', 'iso', 'output', 'build_output',
                 'restart', 'merged', 'gone', 'status', 'kind', 'assert_freed'):
        locals()[name] = vars(free.AutoFreeTests)[name]
    for name in ('row', 'metadata', 'work', 'drop', 'delete'):
        locals()[name] = vars(finished.FinishedTasksTests)[name]
    del name

    def until(self, wanted, what, seconds=20):
        end = time.monotonic() + seconds
        while not wanted():
            self.assertLess(time.monotonic(), end, what); time.sleep(.05)

    def ours(self):
        """What of Noon's is in the repository."""
        common = self.repo / '.git'
        return [n for n in ('atlas-iso', 'atlas-operation.lock') if (common / n).exists()] + [l for l in (
            self.git('for-each-ref', '--format=%(refname)', 'refs/heads/atlas/') + '\n' + (common / 'config').read_text()).splitlines() if 'atlas/' in l] \
            + [p.name for p in (common / 'worktrees').glob('*')]

    def forget(self, *tasks):
        """Their records are gone, as after a data folder was deleted by hand."""
        self.client.close()
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db, db:
            for s in tasks:
                for table in ('events', 'activity', 'output', 'output_status'):
                    db.execute(f'DELETE FROM {table} WHERE session_id=?', (s['id'],))
                db.execute('DELETE FROM sessions WHERE id=?', (s['id'],))

    def test_noons_files_go_with_the_last_workspace_and_come_back(self):
        one, two = self.merged(self.ended('one')), self.ended('two'); self.restart(); self.assert_freed(one)
        self.assertIn('atlas-iso', self.ours()); self.merged(two); self.assert_freed(two); self.until(lambda: self.ours() == [], self.ours())
        self.assertTrue(Path(self.ended('three')['workspace']).is_dir())

    def test_what_a_task_without_a_record_left_goes_or_is_asked_about(self):
        done, held, bare, there = (self.ended(n) for n in ('done', 'held', 'bare', 'there'))
        self.merged(done); self.work(held); (Path(there['workspace']) / 'open.txt').write_text('x')
        for s in (done, held, bare): subprocess.run(['/bin/rm', '-rf', s['workspace']], check=True)
        self.git('config', f'branch.{done["branch"]}.remote', 'origin'); self.git('config', 'branch.atlas/' + str(uuid.uuid4()) + '.remote', 'origin')
        self.forget(done, held, bare, there); self.restart()
        row = self.row(held, removed=True, asks=True, commits=1); self.assertEqual(row['title'], 'mine.txt'); self.row(there, removed=True, asks=True, files=1)
        self.until(lambda: not [l for l in self.ours() if done['id'] in l or bare['id'] in l or 'branch "' in l], 'something stays')
        self.until(lambda: {t['session_id'] for t in self.status()['tasks']} == {held['id'], there['id']}, 'the list')
        self.delete(held); self.delete(there); self.assertEqual(self.ours(), []); self.assertEqual(self.status()['tasks'], [])
        # Nothing comes back.
        self.restart(ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); time.sleep(2); self.assertEqual((self.ours(), self.status()['tasks']), ([], []))

    def test_what_isnt_noons_is_left_alone(self):
        s = self.ended('here'); names = [f'atlas/{uuid.uuid4()}' for _ in range(4)]; remote, used, other, moved = names
        self.git('config', 'remote.origin.url', str(self.root / 'away')); self.git('config', 'remote.origin.fetch', '+refs/heads/*:refs/remotes/origin/*')
        self.git('update-ref', f'refs/remotes/origin/{remote}', 'main'); self.git('branch', '-q', '--track', remote, f'refs/remotes/origin/{remote}')
        # Another Noon's workspace, and one whose agent went to another branch.
        self.git('worktree', 'add', '-q', '-b', used, str(self.root / 'other data' / 'workspaces' / used[6:]), 'main')
        self.git('worktree', 'add', '-q', '-b', 'side', str(self.root / 'other data' / 'workspaces' / moved[6:]), 'main'); self.git('branch', moved, self.git('rev-parse', 'main').strip())
        state = self.repo / '.git/atlas-iso/state.json'; held = json.loads(state.read_text())
        entry = dict(next(iter(held['active_worktrees'].values())), path=str(self.root / 'other data' / 'workspaces' / moved[6:]), branch=moved, session_uuid=str(uuid.uuid4())); entry.pop('atlas_owner')
        held['active_worktrees'][moved] = entry; state.write_text(json.dumps(held))
        self.git('switch', '-q', '-c', other); self.git('branch', 'atlas/notes')
        self.restart(ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); time.sleep(3)
        listed = self.git('for-each-ref', '--format=%(refname:short)', 'refs/heads/atlas/').split()
        self.assertEqual(sorted(listed), sorted([*names, 'atlas/notes', s['branch']])); self.assertEqual({t['session_id'] for t in self.status()['tasks']}, {s['id']})
        self.git('switch', '-q', 'main'); self.merged(s); self.assert_freed(s); time.sleep(1); self.assertIn('atlas-iso', self.ours())

    def test_a_freed_tasks_branch_that_was_in_use_goes_later(self):
        s = self.merged(self.ended('shared')); self.wgit(s, 'switch', '-q', '--detach'); away = self.root / 'mine'
        self.git('worktree', 'add', '-q', str(away), s['branch']); self.restart(); self.assert_freed_but_branch(s)
        self.git('worktree', 'remove', str(away)); self.restart(); self.until(lambda: self.ours() == [], 'the branch stays')

    def assert_freed_but_branch(self, s):
        self.until(lambda: self.gone(Path(s['workspace'])) and f'workspace_freed:{s["id"]}' in self.metadata(), 'not freed')
        self.assertIn(s['branch'], self.git('for-each-ref'))

    def test_strays_in_the_workspaces_folder_go_after_a_day_without_tasks(self):
        s = self.ended('here'); at = self.directory / 'workspaces'; old = at / str(uuid.uuid4()); quick = dict(ATLAS_TEST_LEFTOVERS_EVERY_MS='200')
        def stray():
            for p in (at / 'target/debug', old / 'build', at / 'clone'): p.mkdir(parents=True)
            (at / 'target/debug/app').write_text('x'); (at / 'suite.log').write_text('x'); subprocess.run(['git', 'init', '-q', at / 'clone'], check=True)
        self.restart(2, **quick); busy, _ = self.launch('exec sleep 600'); self.wait_state(busy['id'], {'running'}); stray()
        names = lambda: sorted(p.name for p in at.iterdir()); before = names(); time.sleep(2); self.assertEqual(names(), before)
        self.client.call('session.stop', {'id': busy['id']})
        self.until(lambda: names() == sorted(['clone', s['id'], busy['id']]) and not (self.directory / 'removing').exists(), 'strays stay')
        # Not yet a day old.
        self.restart(**quick); (at / 'suite.log').write_text('x'); time.sleep(1.5); self.assertTrue((at / 'suite.log').exists())

    def test_an_interrupted_saves_file_goes_at_the_next_start(self):
        s = self.ended('save'); folder = Path(s['workspace']); names = [folder / f'.noon-write-{n}' for n in ('half', 'theirs')]
        self.client.close(); notes = self.directory / 'saving'; notes.mkdir(); new = hashlib.sha256(b'new').hexdigest()
        for path, stage in zip(names, ('writing', 'swapping')):
            path.write_text('ne'); (notes / str(uuid.uuid4())).write_bytes(b'\0'.join([stage.encode(), new.encode(), b'', str(path).encode()]))
        self.restart(); self.assertEqual([p.exists() for p in names], [False, True]); self.assertFalse(notes.exists())


if __name__ == '__main__':
    unittest.main()
