#!/usr/bin/env python3
"""WL4 and WL5: a removed task leaves nothing: folder, registration, ISO entry, branch,
settings, record. Confirmed with what it would lose, finished after an interruption, and
swept when it holds nothing. Disposable repositories with private data."""
from contextlib import closing
import json, os, sqlite3, subprocess, time, unittest, uuid
from pathlib import Path
import test_runtime as runtime
import test_auto_free as auto


class TaskRemoveTests(unittest.TestCase):
    setUp = auto.AutoFreeTests.setUp
    tearDown = auto.AutoFreeTests.tearDown
    ended = auto.AutoFreeTests.ended
    launch = auto.AutoFreeTests.launch
    state = auto.AutoFreeTests.state
    wait_state = auto.AutoFreeTests.wait_state
    git = auto.AutoFreeTests.git
    wgit = auto.AutoFreeTests.wgit
    iso = auto.AutoFreeTests.iso
    output = auto.AutoFreeTests.output
    restart = auto.AutoFreeTests.restart
    merged = auto.AutoFreeTests.merged
    status = auto.AutoFreeTests.status

    def look(self, s):
        found = self.ask('session.discard.preview', {'id': s['id']})
        self.assertEqual(found['id'], s['id'])
        return found['workspaces'][0]

    def ask(self, method, params):
        """As the app: asked again while the task is busy for a moment (a sweep's look)."""
        until = time.monotonic() + 20
        while True:
            self.client.counter += 1; number = str(self.client.counter)
            self.client.process.stdin.write(json.dumps(dict(version=1, id=number, method=method, params=params)).encode() + b'\n'); self.client.process.stdin.flush()
            answer = self.client.messages.get(timeout=30); self.assertEqual(answer['id'], number)
            if answer.get('error', {}).get('code') != 'busy' or time.monotonic() > until:
                self.last = answer
                self.assertTrue('result' in answer or method == 'session.discard', answer)
                return answer.get('result')
            time.sleep(.05)

    def discard(self, s, states=None, error=False):
        states = states or {w['session_id']: w['state'] for w in self.ask('session.discard.preview', {'id': s['id']})['workspaces']}
        result = self.ask('session.discard', {'id': s['id'], 'confirmed': True, 'states': states})
        if error:
            self.assertIn('error', self.last); return self.last['error']['message']
        self.assertNotIn('error', self.last); return result

    def rows(self, s):
        """Every row in the database that still names the task, but for the bare list of
        deleted ids (what appears at such a place is a stray, NL8)."""
        found = []
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            for (table,) in db.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall():
                for row in db.execute(f'SELECT * FROM {table}'):
                    if row[0] != 'removed_tasks' and any(s['id'] in str(v) for v in row):
                        found.append((table, str(row)[:120]))
        return found

    def assert_no_trace(self, s, seconds=20):
        def traces():
            left = []
            if Path(s['workspace']).exists(): left.append('folder')
            if s['id'] in self.git('worktree', 'list', '--porcelain'): left.append('registration')
            if (self.repo / '.git/worktrees' / s['id']).exists(): left.append('registration folder')
            if s['id'] in self.git('for-each-ref'): left.append('branch')
            if s['id'] in (self.repo / '.git/config').read_text(): left.append('branch settings')
            if (self.repo / '.git/logs/refs/heads/atlas' / s['id']).exists(): left.append('reflog')
            state = self.repo / '.git/atlas-iso/state.json'
            if state.exists() and s['id'] in state.read_text(): left.append('ISO entry')
            left += [str(p.relative_to(self.directory)) for p in self.directory.rglob(f'*{s["id"]}*')]
            return left + self.rows(s)
        until = time.monotonic() + seconds
        while (left := traces()) and time.monotonic() < until:
            time.sleep(.1)
        self.assertEqual(left, [])
        self.assertFalse((self.directory / 'removing').exists())

    def work(self, s):
        p = Path(s['workspace'])
        for i in range(3):
            (p / f'c{i}.txt').write_text('work'); self.wgit(s, 'add', f'c{i}.txt'); self.wgit(s, 'commit', '-qm', f'c{i}')
        (p / 'README.md').write_text('edited\n'); (p / 'new.txt').write_text('new\n')
        return p

    def test_the_loss_is_counted_and_everything_goes(self):
        self.assertIn('session_discard_v1', self.client.call('hello')['capabilities'])
        (self.repo / '.git/info/exclude').write_text('build/\n')
        s = self.ended('printf REMOVED_TASK_OUTPUT'); p = self.work(s)
        (p / '.claude').mkdir(); (p / '.claude/settings.local.json').write_text('{}'); (p / '.DS_Store').write_bytes(b'x')
        # Ignored output with a repository of its own, a read-only folder, a link out.
        outside = self.root / 'outside'; outside.mkdir(); (outside / 'keep').write_text('keep')
        fixture = p / 'build/fixture'; fixture.mkdir(parents=True); subprocess.run(['/usr/bin/git', 'init', '-q', str(fixture)], check=True)
        locked = p / 'build/locked'; locked.mkdir(); (locked / 'f').write_text('x'); os.chmod(locked, 0o500)
        os.symlink(outside, p / 'build/link')
        # As a push with an upstream leaves it.
        self.git('config', f'branch.{s["branch"]}.remote', 'origin')
        loss = self.look(s)
        self.assertEqual((loss['folder'], loss['commits'], loss['changed_files'], loss['untracked_files']), (True, 3, 1, 1), loss)
        self.assertTrue(p.exists(), 'a look changes nothing')
        other = self.ended('true')
        head = self.git('rev-parse', 'HEAD')
        answer = self.discard(s)
        self.assertTrue(answer['removed']); self.assertEqual(answer['notes'], [])
        self.assert_no_trace(s)
        # Nothing else did.
        self.assertEqual((outside / 'keep').read_text(), 'keep')
        self.assertTrue(Path(other['workspace']).exists()); self.assertIn(other['id'], self.git('for-each-ref'))
        self.assertEqual(self.state(other['id'])['state'], 'exited')
        self.assertEqual(self.git('rev-parse', 'HEAD'), head); self.git('fsck', '--no-progress')
        self.launch('true')

    def test_who_it_messaged_goes_too(self):
        s, other = self.ended('true'), self.ended('true'); self.client.close() if hasattr(self.client, 'close') else self.client.process.kill(); self.client.process.wait()
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            db.executemany('INSERT INTO agent_messages(sender,recipient,at) VALUES(?,?,1)', [(s['id'], other['id']), (other['id'], s['id'])]); db.commit()
        self.client = runtime.Client(self.directory); self.client.call('hello')
        self.discard(s); self.assert_no_trace(s)

    def test_commits_kept_elsewhere_are_not_counted_as_lost(self):
        s = self.ended('true'); self.work(s)
        self.git('update-ref', 'refs/remotes/origin/pushed', s['branch'])
        self.assertEqual(self.look(s)['commits'], 0)
        self.git('update-ref', '-d', 'refs/remotes/origin/pushed')
        # Commits made off the branch are counted too.
        self.wgit(s, 'checkout', '-q', '--detach'); self.wgit(s, 'commit', '-q', '--allow-empty', '-m', 'detached')
        self.assertEqual(self.look(s)['commits'], 4)

    def test_work_that_git_status_does_not_show_is_never_called_nothing(self):
        """The review's cases: hidden edits, an operation under way, a stash, submodules."""
        s = self.ended('true'); p = Path(s['workspace'])
        for hide, show in (('--assume-unchanged', '--no-assume-unchanged'), ('--skip-worktree', '--no-skip-worktree')):
            self.wgit(s, 'update-index', hide, 'README.md'); (p / 'README.md').write_text('hidden edit\n')
            self.assertIsNone(self.look(s)['changed_files'], hide)
            self.wgit(s, 'update-index', show, 'README.md'); self.assertEqual(self.look(s)['changed_files'], 1)
            self.wgit(s, 'checkout', '-q', '--', 'README.md')
        own = self.repo / '.git/worktrees' / s['id']
        (own / 'rebase-merge').mkdir(); (own / 'rebase-merge/autostash').write_text('x')
        loss = self.look(s); self.assertIsNone(loss['changed_files']); self.assertIsNone(loss['commits'])
        (own / 'rebase-merge/autostash').unlink(); (own / 'rebase-merge').rmdir()
        # A commit only the branch and a stash reach is lost with the branch.
        self.wgit(s, 'commit', '-q', '--allow-empty', '-m', 'only here'); (p / 'README.md').write_text('stashed\n'); self.wgit(s, 'stash')
        self.assertEqual(self.look(s)['commits'], 1)
        # A repository committed as a link: its own commits are only there.
        emb = p / 'emb'; subprocess.run(['/usr/bin/git', 'init', '-q', str(emb)], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(emb), '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', 'commit', '-q', '--allow-empty', '-m', 'x'], check=True)
        self.wgit(s, '-c', 'advice.addEmbeddedRepo=false', 'add', 'emb'); self.assertIsNone(self.look(s)['changed_files'])
        self.wgit(s, 'rm', '-qf', '--cached', 'emb'); subprocess.run(['/bin/rm', '-rf', str(emb)], check=True)
        self.assertEqual(self.look(s)['changed_files'], 0)
        # A submodule's repository is in the task's registration: unknown, and removable.
        library = self.root / 'library'; subprocess.run(['/usr/bin/git', 'init', '-q', str(library)], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(library), '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', 'commit', '-q', '--allow-empty', '-m', 'x'], check=True)
        self.wgit(s, '-c', 'protocol.file.allow=always', 'submodule', '--quiet', 'add', str(library), 'lib')
        self.wgit(s, 'commit', '-qm', 'submodule')
        loss = self.look(s); self.assertIsNone(loss['commits']); self.assertIsNone(loss['changed_files'])
        self.discard(s); self.assert_no_trace(s)

    def test_commits_whose_other_branch_goes_during_the_question_are_kept(self):
        s = self.ended('true'); self.work(s); self.git('update-ref', 'refs/remotes/origin/pushed', s['branch'])
        states = {s['id']: self.look(s)['state']}
        self.git('update-ref', '-d', 'refs/remotes/origin/pushed')
        self.assertIn('changed since', self.discard(s, states, error=True)); self.assertTrue(Path(s['workspace']).exists())
        # Fewer than they were told is no surprise.
        states = {s['id']: self.look(s)['state']}; self.git('update-ref', 'refs/remotes/origin/pushed', s['branch'])
        self.discard(s, states); self.git('update-ref', '-d', 'refs/remotes/origin/pushed'); self.assert_no_trace(s)

    def test_relative_registrations_go_too(self):
        s = self.ended('true'); pointer = self.repo / '.git/worktrees' / s['id'] / 'gitdir'
        pointer.write_text(os.path.relpath(Path(s['workspace']) / '.git', pointer.parent) + '\n')
        self.discard(s); self.assert_no_trace(s)

    def test_a_missing_project_is_said(self):
        s = self.ended('true'); away = self.repo.with_name('away'); self.repo.rename(away)
        try:
            self.assertIsNone(self.look(s)['commits']); notes = self.discard(s)['notes']
            self.assertIn("couldn't be found", notes[0]); self.assertFalse(Path(s['workspace']).exists())
        finally:
            away.rename(self.repo)

    def test_work_added_after_the_question_is_never_deleted(self):
        s = self.ended('true'); p = Path(s['workspace']); states = {s['id']: self.look(s)['state']}
        (p / 'late.txt').write_text('late')
        self.assertIn('changed since', self.discard(s, states, error=True))
        self.assertEqual((p / 'late.txt').read_text(), 'late'); self.assertFalse(self.state(s['id'])['archived'])
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM metadata WHERE key LIKE 'workspace_discard:%'").fetchone(), (0,))
        self.assertIn("wasn't looked at", self.discard(s, {'x': 'y'}, error=True))
        self.assertTrue(self.client.call('session.discard', {'id': s['id'], 'confirmed': False, 'states': states}, error=True))
        self.discard(s); self.assert_no_trace(s)

    def test_a_workspace_in_use_is_kept_and_another_repositorys_worktree_is_counted(self):
        running, _ = self.launch('sleep 600'); self.wait_state(running['id'], {'running'})
        self.assertIn('Stop the task', self.client.call('session.discard.preview', {'id': running['id']}, error=True))
        self.client.call('session.stop', {'id': running['id']})
        s = self.ended('true'); p = Path(s['workspace'])
        holder = subprocess.Popen(['/bin/sleep', '600'], cwd=p)
        try:
            self.assertIn('in use by sleep', self.discard(s, error=True)); self.assertTrue(p.exists())
        finally:
            holder.kill(); holder.wait()
        (self.repo / '.git/info/exclude').write_text('build/\n')
        outside = self.root / 'outside-repo'; subprocess.run(['/usr/bin/git', 'init', '-q', str(outside)], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(outside), '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', 'commit', '-q', '--allow-empty', '-m', 'x'], check=True)
        tree = p / 'build/tree'; subprocess.run(['/usr/bin/git', '-C', str(outside), 'worktree', 'add', '-q', str(tree)], check=True)
        (tree / 'work').write_text('uncommitted elsewhere')
        # NL4: its work is counted, nothing goes that wasn't, and its record goes with it.
        found = self.look(s); self.assertEqual((found['changed_files'], found['untracked_files'], found['commits']), (0, 1, 0))
        (tree / 'more').write_text('since'); self.assertIn('changed since', self.discard(s, {s['id']: found['state']}, error=True))
        self.assertEqual((tree / 'work').read_text(), 'uncommitted elsewhere')
        self.discard(s); self.assert_no_trace(s); self.assertFalse((outside / '.git/worktrees').exists())
        self.assertEqual(subprocess.run(['/usr/bin/git', '-C', str(outside), 'log', '--oneline'], capture_output=True, text=True, check=True).stdout.count('\n'), 1)

    def test_what_a_stopped_task_ran_may_still_be_ending(self):
        s = self.ended('true'); states = {s['id']: self.look(s)['state']}
        holder = subprocess.Popen(['/bin/sleep', '2'], cwd=s['workspace'])  # NL3: waited for, not refused
        try: self.discard(s, states)
        finally: holder.kill(); holder.wait()
        self.assert_no_trace(s)

    def test_a_missing_folder_or_broken_checkout_can_still_be_removed(self):
        s = self.ended('true'); self.work(s); subprocess.run(['/bin/rm', '-rf', s['workspace']], check=True)
        loss = self.look(s); self.assertEqual((loss['folder'], loss['commits'], loss['changed_files']), (False, 3, 0), loss)
        self.discard(s); self.assert_no_trace(s)
        s = self.ended('true'); (Path(s['workspace']) / '.git').unlink()
        loss = self.look(s); self.assertTrue(loss['folder']); self.assertIsNone(loss['changed_files']); self.assertIsNone(loss['commits'])
        self.discard(s); self.assert_no_trace(s)

    def test_a_removal_cut_short_is_finished_after_a_restart(self):
        s = self.ended('true'); p = self.work(s)
        states = {s['id']: self.look(s)['state']}
        key, value = 'workspace_discard:' + s['id'], json.dumps({'version': 1, 'states': states})
        # Killed right after the confirmation was recorded, and after the folder went.
        for renamed in (False, True):
            if renamed:
                s = self.ended('true'); p = self.work(s)
                key, value = 'workspace_discard:' + s['id'], json.dumps({'version': 1, 'states': {s['id']: self.look(s)['state']}})
            self.client.process.kill(); self.client.process.wait()
            with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
                db.execute('INSERT INTO metadata(key,value) VALUES(?,?)', (key, value)); db.commit()
            if renamed:
                (self.directory / 'removing').mkdir(); p.rename(self.directory / 'removing' / s['id'])
            self.client = runtime.Client(self.directory); self.client.call('hello')
            self.assert_no_trace(s)

    def test_each_task_gets_a_private_temp_directory_removed_with_its_workspace(self):
        first = self.ended('printf temporary > "$TMPDIR/result"; printf %s "$TMPDIR" > "$TMPDIR/alias"')
        other = self.ended('printf independent > "$TMPDIR/result"')
        task_temps = self.directory / 'task-temp'
        removed = task_temps / first['id']
        kept = task_temps / other['id']
        self.assertEqual((removed / 'result').read_text(), 'temporary')
        self.assertEqual((kept / 'result').read_text(), 'independent')
        self.assertEqual(removed.stat().st_mode & 0o777, 0o700)
        alias = Path((removed / 'alias').read_text())
        self.assertEqual(alias.resolve(), removed.resolve())
        holder = subprocess.Popen(['/bin/sleep', '60'], cwd=removed)
        try:
            problem = self.discard(first, error=True)
            self.assertIn('using this task', problem)
            self.assertTrue(Path(first['workspace']).exists())
            self.assertEqual((removed / 'result').read_text(), 'temporary')
        finally:
            holder.terminate()
            holder.wait(timeout=5)
        self.discard(first)
        self.assertFalse(removed.exists())
        self.assertFalse(alias.is_symlink())
        self.assertEqual((kept / 'result').read_text(), 'independent')
        self.merged(other)
        self.restart()
        self.assertTrue(auto.AutoFreeTests.gone(self, kept))

    def test_an_interrupted_temp_rename_is_completed_after_restart(self):
        task = self.ended('printf temporary > "$TMPDIR/result"')
        states = {task['id']: self.look(task)['state']}
        self.restart(ATLAS_TEST_DISCARD_DIE='task_temp_aside')
        with self.assertRaises(Exception):
            self.discard(task, states=states)
        self.client.process.wait(timeout=20)
        self.assertTrue((self.directory / 'removing' / f"temp-checking-{task['id']}").exists())
        self.restart()
        self.assert_no_trace(task)

    def test_provider_history_matches_the_workspace_even_after_restart(self):
        task = self.ended('true')
        other = self.ended('true')
        claude = self.root / 'claude-profile'
        codex = self.root / 'codex-profile'
        states = {task['id']: self.look(task)['state']}
        for session in (task, other):
            workspace = session['workspace']
            bucket = ''.join(c if c.isascii() and c.isalnum() else '-' for c in workspace)
            transcript = claude / 'projects' / bucket / f"{session['id']}.jsonl"
            transcript.parent.mkdir(parents=True)
            transcript.write_text(json.dumps({'type': 'user', 'cwd': workspace, 'sessionId': session['id']}) + '\n')
            # Lossy Claude bucket encoding is never proof by itself.
            if session == task:
                collision = transcript.with_name(f'{uuid.uuid4()}.jsonl')
                collision.write_text(
                    json.dumps({'type': 'user', 'cwd': workspace, 'sessionId': collision.stem,
                                'forkedFrom': {'sessionId': session['id']}}) + '\n'
                    + json.dumps({'type': 'user', 'cwd': workspace + '-other',
                                  'sessionId': collision.stem}) + '\n')
                sidecar = collision.with_suffix('')
                sidecar.mkdir()
                (sidecar / 'keep').write_text('outside task')
                orphan = collision.with_name(f'{collision.stem}.orphaned-123-abc.jsonl')
                orphan.write_text(json.dumps({'type': 'user', 'cwd': workspace,
                                              'sessionId': collision.stem}) + '\n')
            for directory in (codex / 'sessions/2026/12/25', codex / 'archived_sessions'):
                directory.mkdir(parents=True, exist_ok=True)
                (directory / f"rollout-{session['id']}.jsonl").write_text(
                    json.dumps({'type': 'session_meta', 'payload': {'cwd': workspace}}) + '\n')
        settings = claude / '.claude.json'
        settings.write_text(json.dumps({'keep': True, 'projects': {
            session['workspace']: {'accepted': True} for session in (task, other)
        }}))
        profiles = dict(CLAUDE_CONFIG_DIR=str(claude), CODEX_HOME=str(codex))
        self.restart(**profiles, ATLAS_TEST_DISCARD_DIE='agent_history_locked')
        with self.assertRaises(Exception):
            self.discard(task, states=states)
        self.client.process.wait(timeout=20)
        lock = claude / '.claude.json.lock'
        self.assertTrue(lock.is_dir())
        expired = time.time() - 60
        os.utime(lock, (expired, expired))
        self.restart(**profiles)
        self.assert_no_trace(task)
        self.assertFalse(lock.exists())
        self.assertEqual(json.loads(settings.read_text()), {
            'keep': True, 'projects': {other['workspace']: {'accepted': True}},
        })
        self.assertFalse(list(claude.rglob(f"{task['id']}.jsonl")))
        self.assertTrue(collision.is_file())
        self.assertFalse(orphan.exists())
        self.assertEqual((sidecar / "keep").read_text(), "outside task")
        self.assertEqual(len(list(claude.rglob(f"{other['id']}.jsonl"))), 1)
        self.assertFalse(list(codex.rglob(f"rollout-{task['id']}.jsonl")))
        self.assertEqual(len(list(codex.rglob(f"rollout-{other['id']}.jsonl"))), 2)

    def test_an_interrupted_removal_never_deletes_later_work(self):
        s = self.ended('true'); p = Path(s['workspace']); states = {s['id']: self.look(s)['state']}
        self.client.process.kill(); self.client.process.wait()
        (p / 'late.txt').write_text('late')
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            db.execute('INSERT INTO metadata(key,value) VALUES(?,?)', ('workspace_discard:' + s['id'], json.dumps({'version': 1, 'states': states}))); db.commit()
        self.client = runtime.Client(self.directory); self.client.call('hello'); time.sleep(2)
        self.assertEqual((p / 'late.txt').read_text(), 'late'); self.assertEqual(self.state(s['id'])['state'], 'exited')
        self.assertFalse([r for r in self.rows(s) if 'workspace_discard' in r[1]])

    def test_tasks_removed_by_older_versions_are_swept_unless_they_hold_work(self):
        gone = self.merged(self.ended('true')); subprocess.run(['/bin/rm', '-rf', gone['workspace']], check=True)
        clean = self.ended('true'); merged = self.merged(self.ended('true'))
        dirty = self.ended('true'); (Path(dirty['workspace']) / 'new.txt').write_text('new')
        held = self.ended('true'); self.work(held); subprocess.run(['/bin/rm', '-rf', held['workspace']], check=True)
        shown = self.ended('true')
        # A task whose workspace was never created.
        never = dict(self.state(shown['id'])); never.update(id='0f0f0f0f-0000-4000-8000-000000000001', state='failed', base_commit=None)
        never.update(workspace=str(self.directory / 'workspaces' / never['id']), branch='atlas/' + never['id'])
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            db.execute('INSERT INTO sessions(id,project_id,data) VALUES(?,?,?)', (never['id'], never['project_id'], json.dumps(never))); db.commit()
        for s in (gone, clean, merged, dirty, held, never):
            self.client.call('session.archive', {'id': s['id'], 'archived': True})
        # Whatever the setting: the user removed them.
        self.client.call('workspace.auto_free.set', {'days': 0})
        self.restart()
        for s in (gone, clean, merged, never):
            self.assert_no_trace(s, seconds=40)
        time.sleep(1.5)
        self.assertEqual((Path(dirty['workspace']) / 'new.txt').read_text(), 'new')
        self.assertIn(held['id'], self.git('for-each-ref')); self.assertTrue(self.state(held['id'])['archived'])
        self.assertTrue(Path(shown['workspace']).exists())
        # Both can be deleted once the user says so.
        for s in (dirty, held):
            self.discard(s); self.assert_no_trace(s)

    def pair(self, script, name='other', first=None):
        """A task and its copy in a second project; `first` is whose id sorts first."""
        other = self.root / name; other.mkdir()
        run = lambda where, *args: subprocess.check_output(['/usr/bin/git', '-C', str(where), '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', *args]).decode()
        run(other, 'init', '-q', '-b', 'main'); run(other, 'commit', '-q', '--allow-empty', '-m', 'x')
        project = self.client.call('project.add', {'path': str(other)})['id']; ids = [str(uuid.uuid4()), str(uuid.uuid4())]
        if first: ids.sort(reverse=first == 'copy')
        self.client.call('session.start', dict(id=ids[0], project_id=self.project, title='Both', provider='Shell', program='/bin/sh',
                                               args=['-c', script], also=[{'id': ids[1], 'project_id': project}]), timeout=60)
        return other, run, ids

    def test_a_copy_waits_with_its_task_after_a_quit(self):
        other, run, (task, copy) = self.pair('sleep 600'); self.wait_state(task, {'running'})
        s = self.state(copy); run(s['workspace'], 'commit', '-q', '--allow-empty', '-m', 'work'); run(other, 'merge', '-q', '--no-edit', s['branch'])
        self.restart(); time.sleep(2)
        self.assertTrue(Path(s['workspace']).exists()); self.assertTrue(Path(self.state(task)['workspace']).exists())

    def test_a_removed_tasks_copy_with_work_stays_until_it_is_deleted_with_it(self):
        other, run, (task, copy) = self.pair('true'); self.wait_state(task, {'exited'})
        both = self.state(task), self.state(copy); held = Path(both[1]['workspace']); (held / 'new.txt').write_text('new')
        subprocess.run(['/bin/rm', '-rf', both[0]['workspace']], check=True)
        self.client.call('session.archive', {'id': task, 'archived': True}); self.restart(); time.sleep(2)
        self.assertEqual((held / 'new.txt').read_text(), 'new')
        found = self.ask('session.discard.preview', {'id': task})['workspaces']
        self.assertEqual([(w['session_id'], w['untracked_files']) for w in found], [(task, 0), (copy, 1)])
        self.discard(both[0]); self.assert_no_trace(both[0]); self.assertFalse(held.exists())
        self.assertNotIn(copy, run(other, 'for-each-ref') + run(other, 'worktree', 'list')); self.assertEqual(self.rows(both[1]), [])


    def finished_row(self, task, wanted, seconds=20):
        """The task's row in Workspace Cleanup's list, once `wanted` holds for it."""
        deadline = time.time() + seconds
        while True:
            row = next((r for r in self.client.call('workspace.auto_free.get', {})['tasks'] if r['session_id'] == task), None)
            if wanted(row): return row
            self.assertLess(time.time(), deadline, f'never as wanted: {row}'); time.sleep(.1)

    def test_a_removed_tasks_copy_without_a_folder_still_says_what_it_holds(self):
        other, run, (task, copy) = self.pair('true'); self.wait_state(task, {'exited'})
        both = self.state(task), self.state(copy); held = both[1]['workspace']
        (Path(held) / 'w').write_text('w'); run(held, 'add', 'w'); run(held, 'commit', '-q', '-m', 'work')
        for s in both: subprocess.run(['/bin/rm', '-rf', s['workspace']], check=True)
        self.client.call('session.archive', {'id': task, 'archived': True}); self.restart()
        row = self.finished_row(task, lambda r: r and r['commits'] == 1); self.assertTrue(row['asks'], row); self.assertNotEqual(row['code'], 'busy')
        self.assertIn(both[1]['branch'], run(other, 'for-each-ref'))
        # Merged by the user: both go by themselves.
        run(other, 'merge', '-q', '--no-edit', both[1]['branch']); self.restart(); self.finished_row(task, lambda r: r is None)
        self.assertNotIn(copy, run(other, 'for-each-ref') + run(other, 'worktree', 'list'))

    def test_a_removed_projects_task_does_not_ask_about_an_empty_copy(self):
        # Whichever of the two is freed first.
        pairs = [self.pair('true', name=f'other {first}', first=first) for first in ('task', 'copy')]
        for _, _, (task, copy) in pairs: self.wait_state(task, {'exited'})
        self.client.call('project.remove', {'id': self.project}); self.restart(); deadline = time.time() + 30
        while any(self.rows({'id': each}) for _, _, ids in pairs for each in ids):
            self.assertFalse(any(r['asks'] for r in self.client.call('workspace.auto_free.get', {})['tasks'])); self.assertLess(time.time(), deadline, 'a task stays'); time.sleep(.1)
        for other, run, ids in pairs:
            for each in ids: self.assertNotIn(each, run(other, 'for-each-ref') + run(other, 'worktree', 'list') + self.git('for-each-ref'))
        self.assertEqual(self.client.call('workspace.auto_free.get', {})['tasks'], [])

    def test_a_freed_copy_whose_branch_is_used_elsewhere_stops_nothing(self):
        other, run, (task, copy) = self.pair('true'); self.wait_state(task, {'exited'}); s = self.state(copy)
        run(s['workspace'], 'commit', '-q', '--allow-empty', '-m', 'work'); run(other, 'merge', '-q', '--no-edit', s['branch'])
        run(s['workspace'], 'switch', '-q', '--detach'); mine = self.root / 'mine'; run(other, 'worktree', 'add', '-q', mine, s['branch'])
        self.restart(); deadline = time.time() + 20
        while Path(s['workspace']).exists() or (self.directory / 'removing').exists(): self.assertLess(time.time(), deadline); time.sleep(.1)
        time.sleep(.5); run(mine, 'commit', '-q', '--allow-empty', '-m', 'mine'); subprocess.run(['/bin/rm', '-rf', self.state(task)['workspace']], check=True)
        self.client.call('project.remove', {'id': self.project}); self.restart()
        while self.rows({'id': task}) or self.rows({'id': copy}): self.assertLess(time.time(), deadline + 20, 'the task stays'); time.sleep(.1)
        self.assertIn('mine', run(mine, 'log', '--format=%s'))


if __name__ == '__main__':
    unittest.main()
