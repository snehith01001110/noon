#!/usr/bin/env python3
"""NL7: nothing of Noon stays in a user's repository once no task needs it, also what a
task without a record left; what somebody else made is left alone. Disposable
repositories, private data."""
from contextlib import closing
import hashlib, json, shutil, sqlite3, subprocess, time, unittest, uuid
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
        # A branch with nothing else says nothing of whose it is.
        self.git('branch', other := f'atlas/{uuid.uuid4()}')
        self.git('config', f'branch.{done["branch"]}.remote', 'origin'); self.git('config', 'branch.atlas/' + str(uuid.uuid4()) + '.remote', 'origin')
        self.forget(done, held, bare, there); self.restart()
        row = self.row(held, removed=True, asks=True, commits=1, code='away'); self.assertEqual(row['title'], 'mine.txt'); self.row(there, removed=True, asks=True, files=1)
        # Their folders may only be away: nothing goes unasked.
        for s in (done, bare): self.row(s, removed=True, asks=True, commits=0, code='away')
        time.sleep(1); self.assertEqual({t['session_id'] for t in self.status()['tasks']}, {s['id'] for s in (done, held, bare, there)})
        for s in (done, held, bare, there): self.assertIn(s['branch'], self.git('for-each-ref')); self.delete(s)
        self.assertEqual(self.ours(), [f'refs/heads/{other}']); self.git('branch', '-D', other); self.assertEqual(self.status()['tasks'], [])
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

    def test_a_data_folder_set_aside_finds_its_workspace_again(self):
        s = self.ended('mine'); (Path(s['workspace']) / 'open.txt').write_text('x'); self.client.close(); aside = self.directory.with_name('aside'); self.directory.rename(aside)
        self.client = free.runtime.Client(self.directory); self.client.call('hello'); self.client.call('project.add', {'path': str(self.repo)})
        self.restart(ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); self.row(s, removed=True, asks=True, code='away'); time.sleep(1.5); self.client.close()
        subprocess.run(['/bin/rm', '-rf', self.directory], check=True); aside.rename(self.directory); self.restart()
        self.assertEqual(self.wgit(s, 'status', '--porcelain'), '?? open.txt'); self.row(s, code='workspace_dirty')

    def test_a_freed_tasks_branch_somebody_took_over_is_theirs(self):
        """Checked out again from the remote; and kept when freed, then moved, or being rebased."""
        fast = dict(ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); again, moved, rebased = (self.ended(n) for n in ('again', 'moved', 'rebased'))
        away = self.root / 'away'; subprocess.run(['git', 'init', '-q', '--bare', away], check=True); self.git('remote', 'add', 'origin', str(away))
        for s in (again, moved, rebased): self.work(s, f'{s["id"]}.txt')
        for s in (moved, rebased): self.wgit(s, 'switch', '-q', '--detach'); self.git('worktree', 'add', '-q', str(self.root / s['id']), s['branch'])
        for s in (again, moved, rebased): self.git('merge', '-q', '--no-edit', s['branch'])
        self.git('push', '-q', 'origin', again['branch']); self.restart()
        for s in (again, moved, rebased): self.until(lambda: self.gone(Path(s['workspace'])) and f'workspace_freed:{s["id"]}' in self.metadata(), 'not freed')
        self.git('fetch', '-q', 'origin'); self.git('branch', '-q', '--track', again['branch'], 'origin/' + again['branch'])
        at = lambda s, *a: subprocess.run(['git', '-C', self.root / s['id'], *a], capture_output=True, text=True)
        at(moved, 'commit', '-q', '--allow-empty', '-m', 'mine'); self.git('merge', '-q', '--no-edit', moved['branch']); at(moved, 'switch', '-q', '--detach')
        at(rebased, '-c', "sequence.editor=printf 'break\\n' >", 'rebase', '-i', 'HEAD~1'); self.assertEqual(at(rebased, 'symbolic-ref', '-q', 'HEAD').returncode, 1)
        self.restart(**fast); time.sleep(2.5); refs = self.git('for-each-ref', 'refs/heads/')
        for s in (again, moved, rebased): self.assertIn(s['branch'], refs)
        self.assertEqual(self.status()['tasks'], []); at(rebased, 'rebase', '--continue'); at(rebased, 'switch', '-q', '--detach')

    def test_another_noons_kept_branch_is_left_alone(self):
        theirs = free.runtime.Client(self.root / 'other data'); theirs.call('hello'); project = theirs.call('project.add', {'path': str(self.repo)})['id']; identity = str(uuid.uuid4())
        theirs.call('session.start', dict(id=identity, project_id=project, title='Theirs', provider='Shell', program='/bin/sh', args=['-c', 'true'])); branch = f'atlas/{identity}'
        self.until(lambda: next(s for s in theirs.call('snapshot')['sessions'] if s['id'] == identity)['state'] == 'exited', 'runs'); at = self.root / 'other data/workspaces' / identity
        subprocess.run(['git', '-C', at, 'switch', '-q', '--detach'], check=True); mine = self.root / 'mine'; self.git('worktree', 'add', '-q', str(mine), branch)
        seen = theirs.call('session.discard.preview', {'id': identity}); theirs.call('session.discard', {'id': identity, 'confirmed': True, 'states': {w['session_id']: w['state'] for w in seen['workspaces']}}); theirs.close()
        self.git('worktree', 'remove', str(mine)); self.restart(ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); time.sleep(2); self.assertIn(branch, self.git('for-each-ref')); self.assertEqual(self.status()['tasks'], [])

    def left_in_use(self, name):
        """Removed while its branch, with a commit of its own, was checked out elsewhere."""
        s = self.ended(name); self.work(s, f'{name}.txt'); mine = self.root / name
        self.wgit(s, 'switch', '-q', '--detach'); self.git('worktree', 'add', '-q', str(mine), s['branch'])
        self.delete(s); self.assertIn(s['id'], self.metadata()['left_behind']); return s, mine

    def test_a_branch_left_behind_is_theirs_once_they_go_on_with_it(self):
        """Also after Noon listed it; one nobody went on with goes when the user says so."""
        away = self.root / 'away'; subprocess.run(['git', 'init', '-q', '--bare', away], check=True); self.git('remote', 'add', 'origin', str(away))
        (s, mine), (idle, other) = self.left_in_use('gone on'), self.left_in_use('idle')
        for at in (mine, other): self.git('worktree', 'remove', str(at))
        fast = dict(ATLAS_TEST_LEFTOVERS_EVERY_MS='200', ATLAS_TEST_AUTO_FREE_RELOOK_MS='200'); self.restart(**fast)
        for each in (s, idle): self.row(each, removed=True, asks=True, commits=1)
        self.git('switch', '-q', s['branch']); self.git('commit', '-q', '--allow-empty', '-m', 'on'); self.git('push', '-qu', 'origin', s['branch']); tip = self.git('rev-parse', 'HEAD'); self.git('switch', '-q', 'main')
        self.until(lambda: [t['session_id'] for t in self.status()['tasks']] == [idle['id']], 'still listed'); self.restart(**fast); time.sleep(1.5)
        self.assertEqual(self.git('rev-parse', s['branch']), tip); self.assertIn(f'branch "{s["branch"]}"', (self.repo / '.git/config').read_text())
        self.until(lambda: s['id'] not in self.metadata()['left_behind'], 'its note'); self.delete(idle); self.assertNotIn(idle['branch'], self.git('for-each-ref'))

    def test_a_project_added_again_still_has_what_was_left(self):
        s, mine = self.left_in_use('left'); self.git('merge', '-q', '--no-edit', s['branch']); self.client.call('project.remove', {'id': self.project})
        self.git('worktree', 'remove', str(mine)); self.project = self.client.call('project.add', {'path': str(self.repo)})['id']
        self.restart(ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); self.until(lambda: self.ours() == [], 'something stays'); self.until(lambda: self.metadata()['left_behind'] == '{}', 'its note')

    def test_an_iso_state_this_version_doesnt_know_stays_as_it_is(self):
        """Another Noon's entry in a state of a later version; and a file without its version."""
        state = self.repo / '.git/atlas-iso/state.json'; one, two, kept = (self.ended(n) for n in ('one', 'two', 'kept')); good = state.read_text()
        def refused(s, change):
            held = json.loads(good); change(held); state.write_text(text := json.dumps(held)); self.delete(s); self.assertEqual(state.read_text(), text); self.assertTrue(self.gone(Path(s['workspace'])))
        def later(held):
            identity = str(uuid.uuid4()); entry = dict(held['active_worktrees'][one['branch']], path=str(self.root / 'other data/workspaces' / identity), branch=f'atlas/{identity}', session_uuid=str(uuid.uuid4()), state='Paused')
            entry.pop('atlas_owner'); held['active_worktrees'][entry['branch']] = entry
        refused(one, later); refused(two, lambda held: held.pop('schema_version')); self.assertTrue(Path(kept['workspace']).is_dir())

    def assert_freed_but_branch(self, s):
        self.until(lambda: self.gone(Path(s['workspace'])) and f'workspace_freed:{s["id"]}' in self.metadata(), 'not freed')
        self.assertIn(s['branch'], self.git('for-each-ref'))

    def test_strays_in_the_workspaces_folder_go_after_a_day_without_tasks(self):
        s, gone = self.ended('here'), self.ended('gone'); at = self.directory / 'workspaces'; old = Path(gone['workspace']); self.delete(gone); quick = dict(ATLAS_TEST_LEFTOVERS_EVERY_MS='200')
        def stray():
            for p in (at / 'target/debug', old / 'build', at / 'clone'): p.mkdir(parents=True)
            (at / 'target/debug/app').write_text('x'); (at / 'suite.log').write_text('x'); subprocess.run(['git', 'init', '-q', at / 'clone'], check=True)
        self.restart(2, **quick); busy, _ = self.launch('exec sleep 600'); self.wait_state(busy['id'], {'running'}); stray()
        names = lambda: sorted(p.name for p in at.iterdir()); before = names(); time.sleep(2); self.assertEqual(names(), before)
        self.client.call('session.stop', {'id': busy['id']})
        self.until(lambda: names() == sorted(['clone', s['id'], busy['id']]) and not (self.directory / 'removing').exists(), 'strays stay')
        # Not yet a day old.
        self.restart(**quick); (at / 'suite.log').write_text('x'); time.sleep(1.5); self.assertTrue((at / 'suite.log').exists())

    def test_a_workspace_that_lost_its_record_and_its_link_is_no_stray(self):
        """Its uncommitted file is asked about; so it is when its project isn't in Noon."""
        s, alone = self.ended('lost'), self.ended('alone'); files = [Path(t['workspace']) / 'open.txt' for t in (s, alone)]
        for t, f in zip((s, alone), files): f.write_text('x'); (f.parent / '.git').unlink()
        subprocess.run(['/bin/rm', '-rf', self.repo / '.git/worktrees' / alone['id']], check=True); self.git('update-ref', '-d', f'refs/heads/{alone["branch"]}')
        state = self.repo / '.git/atlas-iso/state.json'; held = json.loads(state.read_text()); held['active_worktrees'].pop(alone['branch']); state.write_text(json.dumps(held))
        self.forget(s, alone); self.restart(3, ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); self.row(s, removed=True, asks=True); time.sleep(1.5)
        for f in files: self.assertEqual(f.read_text(), 'x')

    def test_a_program_that_runs_from_a_stray_keeps_it(self):
        at = self.directory / 'workspaces/venv/bin'; at.mkdir(parents=True); shutil.copy(free.runtime.BINARY, at / 'server')
        server = subprocess.Popen([at / 'server', 'serve', '--data-dir', self.root / 'its own'], cwd='/', stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try: self.restart(2, ATLAS_TEST_LEFTOVERS_EVERY_MS='200'); time.sleep(2); self.assertTrue((at / 'server').exists())
        finally: server.kill(); server.wait(); server.stdin.close()
        self.until(lambda: not at.exists(), 'it stays')

    def test_an_interrupted_saves_file_goes_at_the_next_start(self):
        s = self.ended('save'); folder = Path(s['workspace']); names = [folder / f'.noon-write-{n}' for n in ('half', 'theirs')]
        self.client.close(); notes = self.directory / 'saving'; notes.mkdir(); new = hashlib.sha256(b'new').hexdigest()
        for path, stage in zip(names, ('writing', 'swapping')):
            path.write_text('ne'); (notes / str(uuid.uuid4())).write_bytes(b'\0'.join([stage.encode(), new.encode(), b'', str(path).encode()]))
        self.restart(); self.assertEqual([p.exists() for p in names], [False, True]); self.assertFalse(notes.exists())


if __name__ == '__main__':
    unittest.main()
