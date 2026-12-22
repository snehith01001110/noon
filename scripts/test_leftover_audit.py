#!/usr/bin/env python3
"""NL0: scripts/leftover_audit.py finds each thing a task can leave, says nothing of what
a listed task or the user still has, and writes nothing. Made-up folders only."""
import json, os, sqlite3, subprocess, tempfile, unittest, uuid
from contextlib import closing
from pathlib import Path
import leftover_audit as audit


class LeftoverAuditTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix='leftover-test-'); self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.data, self.repo, self.home, self.tmp = (self.root / n for n in ('state', 'a project', 'home', 'tmp'))
        for each in (self.data / 'workspaces', self.repo, self.home / '.claude/projects', self.home / '.codex/sessions/2026', self.tmp):
            each.mkdir(parents=True)
        self.git('init', '-q', '-b', 'main'); self.git('config', 'user.name', 't'); self.git('config', 'user.email', 't@example.invalid')
        self.git('commit', '-q', '--allow-empty', '-m', 'fixture')
        self.db(['CREATE TABLE sessions(id TEXT, project_id TEXT, data TEXT)', 'CREATE TABLE projects(id TEXT, name TEXT, path TEXT)',
                 'CREATE TABLE metadata(key TEXT, value TEXT)'])
        self.db([('INSERT INTO projects VALUES(?,?,?)', ('p', 'p', str(self.repo)))])

    def git(self, *arguments):
        return subprocess.check_output(['git', '-C', str(self.repo), *arguments], stderr=subprocess.STDOUT).decode()

    def db(self, statements):
        with closing(sqlite3.connect(self.data / 'atlas.sqlite3')) as db:
            for each in statements:
                db.execute(*(each if isinstance(each, tuple) else (each,)))
            db.commit()

    def task(self, state='exited', archived=False, record=True):
        """A task with all it can have, as Noon and its agent leave it."""
        i = str(uuid.uuid4()); path = self.data / 'workspaces' / i
        self.git('worktree', 'add', '-q', '-b', f'atlas/{i}', str(path)); self.git('worktree', 'lock', str(path))
        self.git('config', f'branch.atlas/{i}.remote', 'origin')
        home = self.repo / '.git/atlas-iso'; home.mkdir(exist_ok=True); (self.repo / '.git/atlas-operation.lock').touch()
        state_file = home / 'state.json'; iso = json.loads(state_file.read_text()) if state_file.exists() else {'active_worktrees': {}}
        iso['active_worktrees'][f'atlas/{i}'] = {'path': str(path)}; state_file.write_text(json.dumps(iso))
        name = audit.encoded(path)
        (self.home / '.claude/projects' / name).mkdir(); (self.tmp / name).mkdir()
        about = self.home / '.claude.json'; known = json.loads(about.read_text()) if about.exists() else {'projects': {}}
        known['projects'][str(path)] = {}; about.write_text(json.dumps(known))
        (self.home / f'.codex/sessions/2026/rollout-{i}.jsonl').write_text(json.dumps({'payload': {'cwd': str(path)}}) + '\n{"more":1}\n')
        (self.data / 'stop-marks').mkdir(exist_ok=True); (self.data / 'stop-marks' / i).touch()
        self.db([('INSERT INTO metadata VALUES(?,?)', (f'auto_free_merged:{i}', '1 abc'))])
        if record:
            self.db([('INSERT INTO sessions VALUES(?,?,?)', (i, 'p', json.dumps({'state': state, 'archived': archived})))])
        return i

    def look(self):
        return audit.leftovers(self.data, home=self.home, temporary=[self.tmp])

    def kinds(self):
        return sorted(each['kind'] for each in self.look())

    def snapshot(self):
        return {str(p): (p.lstat().st_mtime_ns, p.lstat().st_size) for p in [self.root, *self.root.rglob('*')]}

    WHOLE = sorted(['workspace', 'worktree record', 'branch', 'ISO entry', 'Claude Code history', 'Claude Code entry', 'Codex history', 'agent temporary folder'])

    def test_what_a_listed_task_and_the_user_have_is_no_leftover(self):
        self.assertEqual(self.look(), [])
        self.task('running'); self.task()
        (self.tmp / 'atlas-git-Ab12Cd').mkdir()  # the running task's
        self.git('branch', 'atlas/mine'); self.git('config', 'branch.main.remote', 'origin'); self.git('worktree', 'add', '-q', '-b', 'side', str(self.root / 'side'))
        (self.home / '.claude/projects' / audit.encoded(self.repo)).mkdir(); (self.data / 'workspaces/.DS_Store').touch()
        self.assertEqual(self.look(), [])

    def test_a_removed_task_and_one_without_a_record_leave_everything(self):
        i = self.task(archived=True)
        self.assertEqual(self.kinds(), sorted(self.WHOLE + ['record']))
        self.db([('DELETE FROM sessions WHERE id=?', (i,))])
        self.assertEqual(self.kinds(), sorted(self.WHOLE + ['task file', 'stored setting']))
        # Another task's workspace keeps Noon's own files; without one they are left.
        self.git('worktree', 'unlock', str(self.data / 'workspaces' / i)); self.git('worktree', 'remove', str(self.data / 'workspaces' / i))
        (self.repo / '.git/atlas-iso/state.json').write_text('{"active_worktrees": {}}')
        self.assertEqual(self.kinds().count("Noon's own file"), 2)
        self.task(); self.assertNotIn("Noon's own file", self.kinds())
        # Its branch gone too, only the settings a push wrote are left.
        self.git('update-ref', '-d', f'refs/heads/atlas/{i}'); kinds = self.kinds()
        self.assertIn('branch settings', kinds); self.assertNotIn('branch', kinds)

    def test_a_freed_task_keeps_its_record_alone(self):
        i = self.task(); self.db([('INSERT INTO metadata VALUES(?,?)', (f'workspace_cleanup:{i}', json.dumps({'phase': {'phase': 'Completed'}})))])
        self.assertEqual(self.kinds(), self.WHOLE)

    def test_what_did_not_finish(self):
        i, j = self.task(), self.task()
        self.db([('INSERT INTO metadata VALUES(?,?)', (f'workspace_cleanup:{i}', json.dumps({'phase': {'phase': 'Uncertain', 'reason': 'Git changed'}}))),
                 ('INSERT INTO metadata VALUES(?,?)', (f'workspace_discard:{j}', '{}'))])
        (self.data / 'removing' / j).mkdir(parents=True); (self.repo / 'src').mkdir(); (self.repo / 'src/.noon-write-x1').touch()
        found = {each['kind']: each['why'] for each in self.look()}
        self.assertEqual(set(found), {'unfinished cleanup', 'unfinished removal', 'files being deleted', 'unfinished save'})
        self.assertEqual(found['unfinished cleanup'], 'Git changed')

    def test_an_agents_own_worktree_and_files_beside_the_workspaces(self):
        i = self.task(archived=True); self.git('worktree', 'add', '-q', '--detach', str(self.data / 'workspaces' / i / 'target/base'))
        (self.data / 'workspaces/target').mkdir(); (self.data / 'workspaces/run.log').touch()
        for name in ('atlas-hooks-Ab12Cd', 'noon-feedback-1'): (self.tmp / name).mkdir()
        self.assertEqual(self.kinds(), sorted(self.WHOLE + ['record', "worktree record of an agent's", 'stray file', 'stray file', 'temporary folder', 'temporary folder']))

    def test_a_missing_folder_and_a_missing_project(self):
        i = self.task(); subprocess.run(['/bin/rm', '-rf', str(self.data / 'workspaces' / i)], check=True)
        self.assertEqual([(e['kind'], e['why']) for e in self.look()], [('worktree record', 'its folder is gone')])
        self.repo.rename(self.root / 'away'); self.assertEqual(self.kinds(), ['unreadable project'])

    def test_it_writes_nothing(self):
        self.task(archived=True); (self.repo / 'new.txt').touch(); before = self.snapshot(); self.look(); self.assertEqual(self.snapshot(), before)
        # A runtime killed with its journal still there: read from a copy.
        db = sqlite3.connect(self.data / 'atlas.sqlite3'); self.addCleanup(db.close)
        db.execute('PRAGMA journal_mode=WAL'); db.execute('DELETE FROM sessions'); db.commit()
        dead = self.root / 'dead'; dead.mkdir(); (dead / 'workspaces').mkdir()
        for end in ('', '-wal'): (dead / f'atlas.sqlite3{end}').write_bytes((self.data / f'atlas.sqlite3{end}').read_bytes())
        before = self.snapshot(); found = audit.Audit(dead); self.assertEqual(found.tasks, {}); self.assertEqual(self.snapshot(), before)

    def test_the_command(self):
        command = ['python3', str(Path(audit.__file__)), '--data', str(self.data)]
        self.assertEqual(subprocess.run(command, capture_output=True).returncode, 0)
        self.task(archived=True); ran = subprocess.run([*command, '--json'], capture_output=True)
        self.assertEqual(ran.returncode, 1); self.assertIn('workspace', {e['kind'] for e in json.loads(ran.stdout)})
        (self.data / 'atlas.sqlite3').write_text('not a database, and long enough to be read as one' * 9)
        self.assertEqual(subprocess.run(command, capture_output=True).returncode, 2)


if __name__ == '__main__':
    unittest.main()
