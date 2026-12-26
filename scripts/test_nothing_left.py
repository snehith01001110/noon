#!/usr/bin/env python3
"""NL9: whichever way a task ends, and whatever happens meanwhile, nothing of it is left:
scripts/leftover_audit.py finds nothing in Noon's data folder or the user's repository.

Each ending (ENDINGS) runs beside each trouble, and some with the runtime killed at each
step of a removal (`workspace_discard::step`). Disposable repositories, private data."""
from contextlib import closing
import json, os, shutil, signal, sqlite3, subprocess, threading, time, unittest, uuid
from pathlib import Path
import leftover_audit
import test_attachments as attached
import test_auto_free as free
import test_finished_tasks as finished
import test_runtime as runtime

FAST = dict(ATLAS_TEST_LEFTOVERS_EVERY_MS='300', ATLAS_TEST_AUTO_FREE_IN_USE_MS='100')


class NothingLeftTests(unittest.TestCase):
    for name in ('tearDown', 'ended', 'launch', 'state', 'wait_state', 'git', 'wgit', 'iso', 'output', 'build_output', 'gone', 'status', 'kind'):
        locals()[name] = vars(free.AutoFreeTests)[name]
    for name in ('row', 'work', 'drop', 'delete', 'metadata'):
        locals()[name] = vars(finished.FinishedTasksTests)[name]
    del name
    files = 40  # tracked, and ten times as many ignored

    def setUp(self):
        free.AutoFreeTests.setUp(self)
        (self.repo / '.gitignore').write_text('build/\n'); self.git('add', '.gitignore'); self.git('commit', '-qm', 'ignore')

    def restart(self, **more):
        free.AutoFreeTests.restart(self, **FAST | more)

    def task(self, commits=True):
        """An ended task with files, build output and, unless told, a commit."""
        s = self.ended('true'); p = Path(s['workspace']); (p / 'build/deep').mkdir(parents=True)
        for n in range(self.files * 10): (p / f'build/deep/{n}.o').write_text('x')
        os.link(p / 'build/deep/0.o', p / 'build/linked.o')
        if commits:
            (p / 'src').mkdir()
            for n in range(self.files): (p / f'src/{s["id"][:8]}-{n}.txt').write_text(f'{n}\n')
            self.wgit(s, 'add', 'src'); self.wgit(s, 'commit', '-qm', 'work')
        self.git('config', f'branch.{s["branch"]}.remote', 'origin')
        return s

    def left(self):
        projects = [self.repo] if self.repo.exists() else []
        return leftover_audit.leftovers(self.directory, projects)

    def nothing(self, seconds=40):
        until = time.monotonic() + seconds
        while found := self.left():
            if time.monotonic() > until: self.fail(json.dumps([found, self.status().get('tasks')], indent=1))
            time.sleep(.2)
        self.git('fsck', '--connectivity-only', '--no-progress'); self.assertEqual(self.git('status', '--porcelain'), '')

    # How a task ends: what the user does, once it has ended.
    def merged(self): self.patiently('merge', '-q', '--no-edit', self.s['branch'])
    def squashed(self): self.patiently('merge', '-q', '--squash', self.s['branch']); self.patiently('commit', '-qm', 'squashed')
    def patiently(self, *arguments):
        """Git's own index lock can be the `git status` beside it."""
        for left in range(50, -1, -1):
            try: return self.git(*arguments)
            except subprocess.CalledProcessError as error:
                if not left or b'index.lock' not in error.output: raise
                time.sleep(.05)
    def removed(self): self.asked(lambda: self.delete(self.s))
    def removed_with_work(self):
        self.work(self.s); (Path(self.s['workspace']) / 'open.txt').write_text('x'); self.asked(lambda: self.delete(self.s))
    def hidden(self): self.drop(self.s)
    def project_removed(self): self.client.call('project.remove', {'id': self.project})
    ENDINGS = dict(merged=True, squashed=True, removed=False, removed_with_work=True, hidden=False, project_removed=False)

    def asked(self, delete, seconds=30):
        """The user asks again while something uses the workspace, or the runtime was killed."""
        until = time.monotonic() + seconds
        while True:
            try: return delete()
            except Exception:
                time.sleep(.2)
                if self.client.process.poll() is not None: return  # killed
                if not any(t['id'] == self.s['id'] for t in self.client.call('snapshot')['sessions']): return
                if time.monotonic() > until: raise

    # What happens meanwhile.
    def quiet(self): return lambda: None
    def meanwhile(self, action):
        stop, failed = threading.Event(), []
        def run():
            while not stop.is_set():
                try: action()
                except Exception as error: failed.append(error); return
        thread = threading.Thread(target=run); thread.start()
        def end(): stop.set(); thread.join(); self.assertEqual(failed, [])
        return end
    def commits(self):
        other = self.other
        return self.meanwhile(lambda: self.wgit(other, 'commit', '-q', '--allow-empty', '-m', 'moving'))
    def fetches(self):
        away = self.root / 'away'; subprocess.run(['git', 'clone', '-q', '--bare', str(self.repo), str(away)], check=True); self.git('remote', 'add', 'origin', str(away))
        def fetch(): subprocess.run(['git', '-C', str(away), 'branch', '-f', f'b{time.monotonic_ns()}', 'main'], check=True); self.git('fetch', '-q', 'origin')
        return self.meanwhile(fetch)
    def statuses(self):
        def status(): os.utime(self.repo / 'README.md'); self.git('status'); time.sleep(.01)
        return self.meanwhile(status)
    def nested(self):
        self.wgit(self.s, 'worktree', 'add', '-q', '--detach', str(Path(self.s['workspace']) / 'build/base')); return lambda: None
    def held(self):
        holder = subprocess.Popen(['/bin/sleep', '600'], cwd=self.s['workspace'])
        def let_go(): holder.kill(); holder.wait()
        timer = threading.Timer(3, let_go); timer.start()
        return lambda: timer.join()

    def over(self, ending):
        """The task is marked freed and has no branch, or it is gone: not only unseen."""
        if ending in ('merged', 'squashed'):
            return f'workspace_freed:{self.s["id"]}' in self.metadata() and not self.git('for-each-ref', 'refs/heads/' + self.s['branch'])
        return not any(t['id'] == self.s['id'] for t in self.client.call('snapshot')['sessions'])

    def play(self, ending, trouble='quiet', die=None):
        self.s = self.task(self.ENDINGS[ending])
        # Another task goes on, unless its project goes.
        self.other = None if ending == 'project_removed' else self.ended('true')
        self.restart(**dict(ATLAS_TEST_DISCARD_DIE=die) if die else {})
        end = getattr(self, trouble)()
        try:
            getattr(self, ending)()
            if die:
                self.client.process.wait(timeout=40); self.assertEqual(self.client.process.returncode, -signal.SIGABRT); self.restart()
            until = time.monotonic() + 40
            while any(self.s['id'] in str(found) for found in self.left()) or Path(self.s['workspace']).exists() or not self.over(ending):
                if time.monotonic() > until: self.fail(json.dumps([self.left(), self.status().get('tasks')], indent=1))
                time.sleep(.2)
        finally: end()
        if self.other: self.s = self.other; self.asked(lambda: self.delete(self.other))
        self.nothing()

    # Each ending beside each trouble, and killed at each step. Written out: run_suites.py
    # reads the names here.
    def test_merged_while_quiet(self): self.play('merged', 'quiet')
    def test_merged_while_commits(self): self.play('merged', 'commits')
    def test_merged_while_fetches(self): self.play('merged', 'fetches')
    def test_merged_while_statuses(self): self.play('merged', 'statuses')
    def test_merged_while_nested(self): self.play('merged', 'nested')
    def test_merged_while_held(self): self.play('merged', 'held')
    def test_merged_killed_at_aside(self): self.play('merged', 'nested', 'aside')
    def test_merged_killed_at_renamed(self): self.play('merged', 'nested', 'renamed')
    def test_merged_killed_at_index(self): self.play('merged', 'nested', 'index')
    def test_merged_killed_at_record(self): self.play('merged', 'nested', 'record')
    def test_merged_killed_at_records(self): self.play('merged', 'nested', 'records')
    def test_merged_killed_at_entry(self): self.play('merged', 'nested', 'entry')
    def test_merged_killed_at_branch(self): self.play('merged', 'nested', 'branch')
    def test_merged_killed_at_database(self): self.play('merged', 'nested', 'database')
    def test_merged_killed_at_files(self): self.play('merged', 'nested', 'files')
    def test_squashed_while_quiet(self): self.play('squashed', 'quiet')
    def test_squashed_while_commits(self): self.play('squashed', 'commits')
    def test_squashed_while_fetches(self): self.play('squashed', 'fetches')
    def test_squashed_while_statuses(self): self.play('squashed', 'statuses')
    def test_squashed_while_nested(self): self.play('squashed', 'nested')
    def test_squashed_while_held(self): self.play('squashed', 'held')
    def test_removed_while_quiet(self): self.play('removed', 'quiet')
    def test_removed_while_commits(self): self.play('removed', 'commits')
    def test_removed_while_fetches(self): self.play('removed', 'fetches')
    def test_removed_while_statuses(self): self.play('removed', 'statuses')
    def test_removed_while_nested(self): self.play('removed', 'nested')
    def test_removed_while_held(self): self.play('removed', 'held')
    def test_removed_killed_at_aside(self): self.play('removed', 'nested', 'aside')
    def test_removed_killed_at_renamed(self): self.play('removed', 'nested', 'renamed')
    def test_removed_killed_at_index(self): self.play('removed', 'nested', 'index')
    def test_removed_killed_at_record(self): self.play('removed', 'nested', 'record')
    def test_removed_killed_at_records(self): self.play('removed', 'nested', 'records')
    def test_removed_killed_at_entry(self): self.play('removed', 'nested', 'entry')
    def test_removed_killed_at_branch(self): self.play('removed', 'nested', 'branch')
    def test_removed_killed_at_database(self): self.play('removed', 'nested', 'database')
    def test_removed_killed_at_files(self): self.play('removed', 'nested', 'files')
    def test_removed_with_work_while_quiet(self): self.play('removed_with_work', 'quiet')
    def test_removed_with_work_while_commits(self): self.play('removed_with_work', 'commits')
    def test_removed_with_work_while_fetches(self): self.play('removed_with_work', 'fetches')
    def test_removed_with_work_while_statuses(self): self.play('removed_with_work', 'statuses')
    def test_removed_with_work_while_nested(self): self.play('removed_with_work', 'nested')
    def test_removed_with_work_while_held(self): self.play('removed_with_work', 'held')
    def test_hidden_while_quiet(self): self.play('hidden', 'quiet')
    def test_hidden_while_commits(self): self.play('hidden', 'commits')
    def test_hidden_while_fetches(self): self.play('hidden', 'fetches')
    def test_hidden_while_statuses(self): self.play('hidden', 'statuses')
    def test_hidden_while_nested(self): self.play('hidden', 'nested')
    def test_hidden_while_held(self): self.play('hidden', 'held')
    def test_project_removed_while_quiet(self): self.play('project_removed', 'quiet')
    def test_project_removed_while_fetches(self): self.play('project_removed', 'fetches')
    def test_project_removed_while_statuses(self): self.play('project_removed', 'statuses')
    def test_project_removed_while_nested(self): self.play('project_removed', 'nested')
    def test_project_removed_while_held(self): self.play('project_removed', 'held')
    def test_project_removed_killed_at_aside(self): self.play('project_removed', 'nested', 'aside')
    def test_project_removed_killed_at_renamed(self): self.play('project_removed', 'nested', 'renamed')
    def test_project_removed_killed_at_index(self): self.play('project_removed', 'nested', 'index')
    def test_project_removed_killed_at_record(self): self.play('project_removed', 'nested', 'record')
    def test_project_removed_killed_at_records(self): self.play('project_removed', 'nested', 'records')
    def test_project_removed_killed_at_entry(self): self.play('project_removed', 'nested', 'entry')
    def test_project_removed_killed_at_branch(self): self.play('project_removed', 'nested', 'branch')
    def test_project_removed_killed_at_database(self): self.play('project_removed', 'nested', 'database')
    def test_project_removed_killed_at_files(self): self.play('project_removed', 'nested', 'files')

    def test_a_creation_that_was_killed(self):
        """As soon as it has made each thing: the task, its record in Git, its folder, its files."""
        # Enough files that the checkout takes a moment.
        (self.repo / 'many').mkdir()
        for n in range(3000): (self.repo / f'many/{n}.txt').write_text(f'{n}\n')
        self.git('add', 'many'); self.git('commit', '-qm', 'many')
        for step in ('task', 'record', 'folder', 'files'):
            with self.subTest(step=step):
                identity = str(uuid.uuid4()); at = self.directory / 'workspaces' / identity
                with closing(sqlite3.connect(f'file:{self.directory / "atlas.sqlite3"}?mode=ro', uri=True)) as db:
                    made = dict(task=lambda: db.execute('SELECT 1 FROM sessions WHERE id=?', (identity,)).fetchone(), folder=at.exists, files=(at / 'README.md').exists,
                                record=lambda: any(identity in f.read_text() for f in (self.repo / '.git/worktrees').glob('*/gitdir')))[step]
                    self.assertFalse(made()); self.client.process.stdin.write(json.dumps(dict(version=1, id='x', method='session.start', params=dict(
                        id=identity, project_id=self.project, title='Killed', provider='Shell', program='/bin/sh', args=['-c', 'sleep 600']))).encode() + b'\n')
                    self.client.process.stdin.flush(); until = time.monotonic() + 20
                    while not made(): self.assertLess(time.monotonic(), until, 'never made')
                    self.client.process.kill()
                self.client.process.wait(); self.restart()
                if any(t['id'] == identity for t in self.client.call('snapshot')['sessions']):
                    self.s = self.state(identity); self.asked(lambda: self.delete(self.s))
                self.nothing()

    def attached_then_killed(self, die):
        """AT1: with its workspace go its temporary folder and the files the user attached."""
        at = attached.AttachmentTests; fake = self.root / 'claude'; fake.write_text(attached.options.FAKE_CLAUDE); fake.chmod(0o700)
        a = at.attachment(self, 1, 'a file.txt', b'text'); identity = str(uuid.uuid4())
        self.assertTrue(at.put(self, identity, a, b'text', 0)['done'])
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='x', provider='Claude Code', program=str(fake),
                                               args=[], integration='claude_hooks', attachments=[a]))
        self.wait_state(identity, {'running'}); self.s = self.state(identity); folder = self.directory / 'task-temp' / identity
        self.assertEqual((folder / 'attachments' / a['file']).read_bytes(), b'text')
        self.client.call('session.stop', {'id': identity}); self.wait_state(identity, {'stopped', 'exited'})
        self.restart(ATLAS_TEST_DISCARD_DIE=die); self.asked(lambda: self.delete(self.s))
        self.client.process.wait(timeout=40); self.restart()
        until = time.monotonic() + 40
        while any(t['id'] == identity for t in self.client.call('snapshot')['sessions']): self.assertLess(time.monotonic(), until); time.sleep(.2)
        self.assertFalse(folder.exists()); self.nothing()
    def test_attachments_killed_at_task_temp_aside(self): self.attached_then_killed('task_temp_aside')
    def test_attachments_killed_at_database(self): self.attached_then_killed('database')
    def test_attachments_killed_at_files(self): self.attached_then_killed('files')

    def test_a_project_folder_that_was_away(self):
        self.s = self.task(); self.git('merge', '-q', '--no-edit', self.s['branch']); away = self.repo.with_name('away'); self.repo.rename(away)
        self.restart(); self.delete(self.s); self.assertFalse(Path(self.s['workspace']).exists()); away.rename(self.repo); self.nothing()

    def test_a_data_folder_deleted_by_hand(self):
        """The next Noon has another data folder: the first one's records stay the first's."""
        self.s = self.task(); self.client.close(); shutil.rmtree(self.directory); self.client = runtime.Client(self.directory); self.client.call('hello')
        self.project = self.client.call('project.add', {'path': str(self.repo)})['id']; self.restart()
        self.s = self.row({'id': self.s['id']}, asks=True); self.assertEqual(self.s['commits'], 1); self.delete({'id': self.s['session_id']}); self.nothing()

    def test_erasing_everything(self):
        tasks = [self.task(), self.task(False)]; self.work(tasks[1]); self.restart()
        for s in tasks: self.delete(s)
        self.assertTrue(self.client.call('atlas.erase', {})['erased']); self.nothing()

    def test_a_very_large_ignored_folder_with_hard_links(self):
        self.s = self.task(); at = Path(self.s['workspace']) / 'build/large'; first = at / 'first'; first.mkdir(parents=True)
        for n in range(300): (first / f'{n}.o').write_text('x')
        def fill(part):
            for folder in range(part, 1000, 8):
                (at / str(folder)).mkdir()
                for n in range(300): os.link(first / f'{n}.o', at / f'{folder}/{n}.o')
        fillers = [threading.Thread(target=fill, args=(part,)) for part in range(8)]
        for each in fillers: each.start()
        for each in fillers: each.join()
        self.merged(); self.restart(); self.nothing(seconds=150)


if __name__ == '__main__':
    unittest.main()
