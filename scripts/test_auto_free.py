#!/usr/bin/env python3
"""PL13: merged workspaces freed without a click, only under every rule, in disposable
repositories with private data. The scheduler's pace is shortened for tests (debug
builds: ATLAS_TEST_AUTO_FREE_START_MS, ATLAS_TEST_AUTO_FREE_EVERY_MS) and the clock
moved (ATLAS_TEST_NOW_OFFSET_MS) for the day count."""
from contextlib import closing
import json, os, sqlite3, subprocess, threading, time, unittest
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

    def restart(self, offset_days=0, report=True, **more):
        self.client.close()
        env = dict(os.environ, ATLAS_TEST_AUTO_FREE_START_MS='0', ATLAS_TEST_AUTO_FREE_EVERY_MS='100', ATLAS_TEST_AUTO_FREE_RELOOK_MS='0',
                   ATLAS_TEST_NOW_OFFSET_MS=str(int(offset_days * DAY_MS))) | more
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

    def held(self):
        """Waits until a freeing is held (ATLAS_TEST_AUTO_FREE_HOLD, or _LAST: right before
        its first removal); removing the file lets it go on."""
        hold = self.directory / 'auto-free-hold'
        until = time.monotonic() + 20
        while time.monotonic() < until and not hold.exists():
            time.sleep(.02)
        self.assertTrue(hold.exists())
        return hold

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

    def test_merged_work_goes_at_once_with_its_ignored_files(self):
        # WL3, the default. Ignored files go: a fixture repository, an unknown folder.
        (self.repo / '.git/info/exclude').write_text('build/\n*.sqlite\n')
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        fixture = p / 'build/fixtures/repo'; fixture.mkdir(parents=True); subprocess.run(['/usr/bin/git', 'init', '-q', str(fixture)], check=True)
        (p / 'dev.sqlite').write_text('data')
        kept = self.ended('true')  # no commits: the user may come back to it
        self.restart()
        self.assertTrue(self.status()['at_once']); self.assertIsNone(self.status()['days'])
        self.assertTrue(self.gone(p), self.status())
        self.looked([kept['id']]); self.assertTrue(Path(kept['workspace']).exists())
        until = time.monotonic() + 20
        while time.monotonic() < until and not self.status()['freed']:
            time.sleep(.1)
        self.assertNotIn(s['branch'], self.git('branch', '--list', 'atlas/*'))
        self.assertEqual(self.state(s['id'])['state'], 'exited')  # its record stays in the list

    def test_a_freed_task_can_be_renamed_and_stays_freed(self):
        s = self.merged(self.ended('true'))
        self.restart()
        self.assertTrue(self.gone(Path(s['workspace'])))
        until = time.monotonic() + 20
        while time.monotonic() < until and s['id'] not in [f['session_id'] for f in self.status()['freed']]:
            time.sleep(.05)
        self.assertEqual(self.client.call('session.rename', {'id': s['id'], 'title': 'Login fix'})['user_title'], 'Login fix')
        self.assertIn(s['id'], [f['session_id'] for f in self.status()['freed']])
        self.restart()
        task = next(x for x in self.client.call('snapshot')['sessions'] if x['id'] == s['id'])
        self.assertEqual(task['user_title'], 'Login fix')
        self.assertIn(s['id'], [f['session_id'] for f in self.status()['freed']])

    def test_a_projects_leftover_submodule_folder_keeps_nothing(self):
        s = self.merged(self.ended('true')); (self.repo / '.git/modules/lib').mkdir(parents=True)
        self.restart(); self.assertTrue(self.gone(Path(s['workspace'])), self.status())

    def test_a_task_ended_by_quitting_can_be_resumed_for_a_day(self):
        s, _ = self.launch('sleep 600'); self.wait_state(s['id'], {'running'}); s = self.state(s['id'])
        self.merged(s); p = Path(s['workspace'])
        self.restart(); time.sleep(2)  # the runtime quits with its agent running
        self.assertIn(self.state(s['id'])['state'], ('stopped', 'interrupted')); self.assertTrue(p.exists())
        self.restart(offset_days=1.1)
        self.assertTrue(self.gone(p), self.status())

    def test_days_wait_and_count_from_when_it_was_merged(self):
        self.assertIn('auto_free_v1', self.client.call('hello')['capabilities'])
        # What Noon recognises: a dependency folder and Finder's file.
        (self.repo / '.git/info/exclude').write_text('node_modules/\n')
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        (p / 'node_modules/pkg').mkdir(parents=True); (p / 'node_modules/pkg/index.js').write_text('x' * 5000)
        (p / '.DS_Store').write_bytes(b'finder')
        self.client.call('workspace.auto_free.set', {'days': 0})
        self.restart()
        status = self.looked([s['id']])
        self.assertEqual((status['days'], status['at_once']), (0, False))
        self.assertEqual((status['can_free'], status['freed']), (1, []))
        self.assertGreater(status['finished_bytes'], 0)
        time.sleep(1)
        self.assertTrue(p.exists(), 'never means never')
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
        expect = {'no_commits': 'no commits', 'in_use': 'in use by sleep',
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

    def kind(self, s):
        return self.client.call('session.workspace.cleanup.status', {'id': s['id']})['kind']

    def assert_freed(self, s, seconds=30, state='exited'):
        """Its folder, registration, ISO entry, branch and files being deleted are gone;
        its record stays."""
        until = time.monotonic() + seconds
        while time.monotonic() < until and (self.kind(s) != 'removed' or (self.directory / 'removing').exists()):
            time.sleep(.05)
        self.assertEqual(self.kind(s), 'removed', self.status())
        self.assertFalse(Path(s['workspace']).exists()); self.assertFalse((self.directory / 'removing').exists())
        for where in (self.git('worktree', 'list', '--porcelain'), self.git('for-each-ref'), ''.join(p.read_text() for p in (self.repo / '.git').glob('atlas-iso/state.json'))):
            self.assertNotIn(s['id'], where)
        self.assertEqual(self.state(s['id'])['state'], state)

    def test_a_read_only_folder_stops_nothing(self):
        s = self.ended('true'); p = Path(s['workspace'])
        (p / 'locked').mkdir(); (p / 'locked/two.txt').write_text('x')
        self.wgit(s, 'add', 'locked'); self.wgit(s, 'commit', '-qm', 'locked folder')
        self.git('merge', '-q', '--ff-only', s['branch']); os.chmod(p / 'locked', 0o500)
        self.restart(); self.assert_freed(s)

    def test_the_repository_moving_meanwhile_stops_nothing(self):
        """NL1: what other agents and the user do in the repository while a workspace is
        freed (0.6.0's successor stopped partway, and left it half deleted for good)."""
        (self.repo / '.git/info/exclude').write_text('build/\n')
        tasks = []
        for n in range(3):
            s = self.ended('true'); p = Path(s['workspace']); (p / f'src{n}').mkdir(); (p / 'build').mkdir()
            for i in range(1500): (p / f'src{n}/{i}.txt').write_text(f'{n} {i}\n')
            for i in range(3000): (p / f'build/{i}.o').write_text('x')
            self.wgit(s, 'add', f'src{n}'); self.wgit(s, 'commit', '-qm', f'src{n}'); self.git('merge', '-q', '--no-edit', s['branch'])
            tasks.append(s)
        self.restart()
        busy, moves = threading.Event(), [0]
        def move():
            while not busy.is_set():
                (self.repo / 'moving.txt').write_text(str(moves[0])); self.git('add', 'moving.txt'); self.git('commit', '-qm', 'moving')
                self.git('status'); self.git('branch', '-f', 'elsewhere'); moves[0] += 1
                if moves[0] % 10 == 0: self.git('pack-refs', '--all')
        mover = threading.Thread(target=move); mover.start(); self.addCleanup(lambda: (busy.set(), mover.join()))
        for s in tasks: self.assert_freed(s, seconds=90)
        busy.set(); mover.join(); self.assertGreater(moves[0], 5)
        # Git's own packing (gc --auto, behind so many commits) takes loose objects away
        # under a running fsck; what is really missing is missing the next time too.
        for left in (2, 1, 0):
            try: self.git('fsck', '--no-progress'); break
            except subprocess.CalledProcessError:
                if not left: raise
                time.sleep(2)
        self.assertEqual({f['session_id'] for f in self.status()['freed']}, {s['id'] for s in tasks})

    def cut_short(self, s, renamed):
        """As a freeing whose runtime was killed: its intent recorded, its folder still there
        or already renamed away."""
        self.client.process.kill(); self.client.process.wait()
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            intent = {'version': 1, 'states': {}, 'free': {'target': 'refs/heads/main', 'bytes': 4096, 'by_itself': True}}
            db.execute('INSERT INTO metadata(key,value) VALUES(?,?)', ('workspace_discard:' + s['id'], json.dumps(intent))); db.commit()
        if renamed:
            (self.directory / 'removing').mkdir(); Path(s['workspace']).rename(self.directory / 'removing' / s['id'])

    def test_a_freeing_cut_short_is_finished_or_forgotten(self):
        self.client.call('workspace.auto_free.set', {'days': 0})
        s = self.merged(self.ended('true')); self.cut_short(s, renamed=True)
        self.restart(); self.assert_freed(s)  # begun: finished whatever the setting
        self.assertEqual([f['session_id'] for f in self.status()['freed']], [s['id']])
        # Not begun: nobody confirmed it, so it is looked at afresh (never, here).
        s = self.merged(self.ended('true')); self.cut_short(s, renamed=False)
        self.restart(); self.looked([s['id']]); time.sleep(1)
        self.assertTrue(Path(s['workspace']).exists()); self.assertEqual(self.kind(s), 'not_requested')
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM metadata WHERE key LIKE 'workspace_discard:%'").fetchone(), (0,))

    def test_finishing_a_freeing_never_deletes_a_branch_with_work(self):
        self.client.call('workspace.auto_free.set', {'days': 0})
        s = self.merged(self.ended('true')); self.cut_short(s, renamed=True)
        self.git('update-ref', 'refs/heads/' + s['branch'], self.git('commit-tree', '-p', s['branch'], '-m', 'late', s['branch'] + '^{tree}'))
        self.restart(); until = time.monotonic() + 20
        while time.monotonic() < until and self.kind(s) != 'removed': time.sleep(.05)
        said = self.client.call('session.workspace.cleanup.status', {'id': s['id']})
        self.assertEqual(said['kind'], 'removed'); self.assertIn('nowhere else', said['message']); self.assertIn(s['branch'], self.git('for-each-ref'))

    def reason(self, s, contains, seconds=20):
        until = time.monotonic() + seconds; said = None
        while time.monotonic() < until:
            said = {k['session_id']: k['reason'] for k in self.status()['kept']}.get(s['id'])
            if said and contains in said: return
            time.sleep(.05)
        self.fail(f'{contains!r} was never the reason: {said!r}, {self.status()}')

    def test_a_file_saved_or_committed_right_before_the_folder_goes_is_kept(self):
        # After everything was judged, before the rename: the last moment there is.
        for commit in (False, True):
            s = self.merged(self.ended('true')); p = Path(s['workspace'])
            self.restart(ATLAS_TEST_AUTO_FREE_HOLD_LAST=s['id']); held = self.held()
            (p / 'saved.txt').write_text('mine\n')
            if commit: self.wgit(s, 'add', 'saved.txt'); self.wgit(s, 'commit', '-qm', 'late')
            held.unlink(); self.reason(s, 'not merged' if commit else 'uncommitted file')
            self.assertEqual((p / 'saved.txt').read_text(), 'mine\n'); self.assertFalse((self.directory / 'removing').exists())
            self.assertIn(str(p), self.git('worktree', 'list', '--porcelain')); self.assertEqual(self.wgit(s, 'rev-parse', '--show-toplevel'), str(p.resolve()))

    def test_a_folder_a_killed_runtime_was_still_judging_comes_back(self):
        self.client.call('workspace.auto_free.set', {'days': 0})
        s = self.merged(self.ended('true')); p = Path(s['workspace']); (p / 'saved.txt').write_text('mine\n')
        self.client.process.kill(); self.client.process.wait()
        (self.directory / 'removing').mkdir(); p.rename(self.directory / 'removing' / ('checking-' + s['id']))
        (p / 'build').mkdir(parents=True); (p / 'build/log').write_text('theirs\n')  # a program wrote at its old place meanwhile
        self.restart(); self.assertEqual((p / 'saved.txt').read_text(), 'mine\n'); self.assertFalse((self.directory / 'removing').exists())
        self.assertEqual([f.read_text() for f in p.glob('written-during-cleanup-*/build/log')], ['theirs\n'])
        self.reason(s, '2 uncommitted files'); self.assertEqual(self.wgit(s, 'rev-parse', '--show-toplevel'), str(p.resolve()))

    def test_noons_own_programs_never_keep_a_workspace(self):
        # Another process of the runtime's program, as an agent's `mcp` still ending.
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        own = subprocess.Popen([str(runtime.BINARY), 'mcp', '--data-dir', str(self.directory), '--project', self.project, '--session', s['id']], cwd=p, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)
        self.addCleanup(lambda: (own.stdin.close(), own.kill(), own.wait()))
        time.sleep(.5); self.assertIsNone(own.poll(), 'it runs'); self.restart(); self.assert_freed(s)

    def test_another_runtime_with_its_data_in_the_workspace_keeps_it(self):
        # What an agent working on Noon can leave: a runtime of its own, its data in an ignored folder.
        (self.repo / '.git/info/exclude').write_text('build/\n')
        s = self.merged(self.ended('true')); data = Path(s['workspace']) / 'build/data'; data.mkdir(parents=True, mode=0o700)
        other = runtime.Client(data); self.addCleanup(other.close); other.call('hello')
        self.restart(ATLAS_TEST_AUTO_FREE_IN_USE_MS='500'); self.reason(s, 'in use by atlas-runtime'); self.assertTrue((data / 'atlas.sqlite3').exists())
        other.close(); self.assert_freed(s)

    def test_gits_file_watcher_is_asked_to_end(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        if subprocess.run(['/usr/bin/git', '-C', str(p), 'fsmonitor--daemon', 'start'], capture_output=True).returncode:
            self.skipTest('this Git has no file watcher here')
        self.addCleanup(lambda: subprocess.run(['/usr/bin/git', '-C', str(p), 'fsmonitor--daemon', 'stop'], capture_output=True) if p.exists() else None)
        self.restart(); self.assert_freed(s)

    def test_a_workspace_in_use_goes_soon_after_the_program_ends(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace']); holder = subprocess.Popen(['/bin/sleep', '600'], cwd=p)
        self.addCleanup(lambda: (holder.kill(), holder.wait()))
        self.restart(ATLAS_TEST_AUTO_FREE_RELOOK_MS='600000', ATLAS_TEST_AUTO_FREE_IN_USE_MS='500')
        self.reason(s, 'in use by sleep'); self.assertTrue(p.exists()); holder.kill(); holder.wait(); self.assert_freed(s)

    def test_a_workspace_in_use_isnt_looked_at_again_at_every_turn(self):
        # It ended and was merged a moment ago, which is news once, not at every turn.
        s = self.merged(self.ended('true')); holder = subprocess.Popen(['/bin/sleep', '600'], cwd=s['workspace'])
        self.addCleanup(lambda: (holder.kill(), holder.wait()))
        self.restart(ATLAS_TEST_AUTO_FREE_RELOOK_MS='1800000', ATLAS_TEST_AUTO_FREE_IN_USE_MS='300000')
        self.reason(s, 'in use by sleep'); holder.kill(); holder.wait(); time.sleep(3)
        self.assertTrue(Path(s['workspace']).exists(), 'its next look is in five minutes')

    def test_a_repository_made_in_a_tracked_folder_is_work(self):
        s = self.ended('true'); p = Path(s['workspace']); (p / 'tool/src').mkdir(parents=True); (p / 'tool/src/a.txt').write_text('a\n')
        self.wgit(s, 'add', 'tool'); self.merged(s)
        for args in (['init', '-q'], ['add', '.'], ['-c', 'user.name=T', '-c', 'user.email=t@t', 'commit', '-qm', 'inner']):
            subprocess.run(['/usr/bin/git', '-C', str(p / 'tool'), *args], check=True)
        self.assertEqual(self.wgit(s, 'status', '--porcelain'), '')  # Git says nothing of it
        self.restart(); self.reason(s, 'the folder tool in it is a repository of its own'); self.assertTrue((p / 'tool/.git').exists())

    def nested(self, s, folder='target/wip/base', *more):
        """As tempo's agent did: a worktree of the same repository in an ignored folder."""
        (self.repo / '.git/info/exclude').write_text('target/\nbuild/\n'); tree = Path(s['workspace']) / folder
        self.wgit(s, 'worktree', 'add', '-q', *(more or ('--detach',)), str(tree)); return tree

    def test_a_worktree_made_inside_goes_with_its_workspace(self):
        s = self.ended('true'); tree = self.nested(s); other = self.nested(s, 'made', '-b', 'side'); self.merged(s)
        self.assertEqual(self.git('worktree', 'list').count(str(s['workspace'])), 3); (tree / 'edited.txt').write_text('only here\n')
        self.restart(); self.reason(s, '1 uncommitted file'); (tree / 'edited.txt').unlink(); (other / 'edited.txt').write_text('only here\n')
        self.reason(s, '1 uncommitted file'); (other / 'edited.txt').unlink()
        self.assert_freed(s); self.assertFalse((self.repo / '.git/worktrees').exists()); self.assertIn('refs/heads/side', self.git('for-each-ref'))

    def test_a_commit_only_a_worktree_inside_has_is_work(self):
        s = self.ended('true'); tree = self.nested(s); self.merged(s); inner = lambda *a: subprocess.run(['/usr/bin/git', '-C', str(tree), *a], check=True)
        (tree / 'only.txt').write_text('only here\n'); inner('add', 'only.txt'); inner('commit', '-qm', 'detached')
        self.restart(); self.reason(s, 'a worktree inside it has commits'); self.assertTrue(tree.exists())
        # Its folder deleted by hand, the commit is still only in its record.
        subprocess.run(['/bin/rm', '-r', str(tree)], check=True); self.reason(s, 'a worktree inside it has commits'); time.sleep(1); self.assertTrue(Path(s['workspace']).exists())
        self.git('branch', 'rescued', (self.repo / '.git/worktrees/base/HEAD').read_text().strip()); self.assert_freed(s); self.assertFalse((self.repo / '.git/worktrees').exists())

    def test_a_file_saved_in_a_worktree_inside_at_the_last_moment_is_kept(self):
        s = self.ended('true'); tree = self.nested(s); self.merged(s)
        self.restart(ATLAS_TEST_AUTO_FREE_HOLD_LAST=s['id']); held = self.held(); (tree / 'saved.txt').write_text('mine\n'); held.unlink()
        self.reason(s, 'uncommitted file'); self.assertEqual((tree / 'saved.txt').read_text(), 'mine\n'); self.assertEqual(self.git('worktree', 'list').count(str(s['workspace'])), 2)

    def test_a_squash_or_rebase_merge_counts(self):
        squashed, rebased, moved, reverted = (self.ended('true') for _ in range(4))
        for s in (squashed, rebased, moved, reverted):
            for n in (1, 2):
                (Path(s['workspace']) / f'{s["id"][:8]}.txt').write_text(f'{n}\n'); self.wgit(s, 'add', '.'); self.wgit(s, 'commit', '-qm', f'step {n}')
        self.git('merge', '-q', '--squash', squashed['branch']); self.git('commit', '-qm', 'squashed')
        self.git('cherry-pick', f'{rebased["base_commit"]}..{rebased["branch"]}')
        # Merged, then changed on main: its lines aren't there as they were, so Noon can't tell.
        self.git('merge', '-q', '--squash', moved['branch']); self.git('commit', '-qm', 'squashed'); (self.repo / f'{moved["id"][:8]}.txt').write_text('else\n'); self.git('commit', '-qam', 'else')
        # Undone by the agent itself: merged nowhere.
        self.wgit(reverted, 'rm', '-q', f'{reverted["id"][:8]}.txt'); self.wgit(reverted, 'commit', '-qm', 'undone')
        self.restart(); self.assert_freed(squashed); self.assert_freed(rebased)
        for s in (moved, reverted): self.reason(s, 'not merged into main'); self.assertTrue(Path(s['workspace']).exists())

    def unfinished(self, change):
        """As a runtime killed while Git wrote the workspace of a new task: no agent ran in it."""
        for n in range(40): (self.repo / f'f{n}.txt').write_text(f'{n}\n')
        self.git('add', '.'); self.git('commit', '-qm', 'files'); s = self.ended('true'); p = Path(s['workspace']); record = self.repo / '.git/worktrees' / s['id']
        self.client.process.kill(); self.client.process.wait()
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            data = json.loads(db.execute('SELECT data FROM sessions WHERE id=?', (s['id'],)).fetchone()[0]) | {'state': 'failed', 'base_commit': None, 'error': 'killed'}
            db.execute('UPDATE sessions SET data=? WHERE id=?', (json.dumps(data), s['id'])); db.execute('DELETE FROM output WHERE session_id=?', (s['id'],))
            db.execute("DELETE FROM events WHERE session_id=? AND state='running'", (s['id'],)); db.commit()
        for n in range(20, 40): (p / f'f{n}.txt').unlink()
        (record / 'index').rename(record / 'index.lock'); (record / 'locked').write_text('initializing'); change(p)
        return s

    def test_a_creation_that_failed_leaves_nothing(self):
        s = self.unfinished(lambda p: None); self.restart(); self.assert_freed(s, state='failed')

    def test_a_file_put_into_a_failed_creation_is_work(self):
        s = self.unfinished(lambda p: (p / 'mine.txt').write_text('mine\n')); self.restart()
        self.reason(s, '1 uncommitted file'); self.assertTrue((Path(s['workspace']) / 'mine.txt').exists())

    def test_a_deep_ignored_folder_keeps_nothing(self):
        s = self.merged(self.ended('true')); (self.repo / '.git/info/exclude').write_text('build/\n'); deep = Path(s['workspace']) / 'build'
        for _ in range(8): deep = deep / '/'.join(['d'] * 20); deep.mkdir(parents=True)
        self.restart(); self.assert_freed(s)

    def test_a_tasks_own_branch_is_not_where_it_is_merged(self):
        s = self.ended('true'); p = Path(s['workspace']); (p / 'work.txt').write_text('work\n')
        self.wgit(s, 'add', 'work.txt'); self.wgit(s, 'commit', '-qm', 'unmerged')
        self.git('checkout', '-q', '--ignore-other-worktrees', s['branch'])
        self.restart(); self.reason(s, 'not merged into main'); self.assertTrue(p.exists())

    def test_a_worktree_the_user_locked_is_kept(self):
        s = self.merged(self.ended('true')); p = Path(s['workspace'])
        self.git('worktree', 'unlock', str(p)); self.git('worktree', 'lock', '--reason', 'keep, mine', str(p))
        self.restart(); self.reason(s, 'you locked it'); self.assertTrue(p.exists())
        self.git('worktree', 'unlock', str(p)); self.assert_freed(s)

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

    def test_a_choice_or_an_unsaved_file_during_the_freeing_keeps_the_workspace(self):
        for hold in ('ATLAS_TEST_AUTO_FREE_HOLD', 'ATLAS_TEST_AUTO_FREE_HOLD_LAST'):
            s = self.merged(self.ended('true')); p = Path(s['workspace']); self.restart(**{hold: s['id']})
            for method, params, back in (('unsaved', {'sessions': [s['id']]}, {'sessions': []}),
                                         ('set', {'days': 0}, {'at_once': True})):
                held = self.held(); self.client.call('workspace.auto_free.' + method, params)
                held.unlink(); time.sleep(1.5)
                self.assertTrue(p.exists(), (hold, method)); self.assertNotIn(s['id'], str(self.status()['freed']))
                self.assertEqual(self.client.call('session.workspace.cleanup.status', {'id': s['id']})['kind'],
                                 'not_requested', 'no cleanup is left pending')
                self.client.call('workspace.auto_free.' + method, back)
            self.held().unlink()  # wanted again: tried again, and freed
            self.assertTrue(self.gone(p), self.status())


if __name__ == '__main__':
    unittest.main()
