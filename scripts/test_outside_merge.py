#!/usr/bin/env python3
"""OG1 (OUTSIDE_GIT_SPRINT.md): a task merged into its project's branch outside
Noon (`git merge --ff-only atlas/<id>` in the project's own folder, as agents
land their work by hand) is merged for Noon. Real runtime, real Git, stand-in
tasks (`test_parallel_scenario`'s).

- The landing is a completed row of the merge journal, `outside:<task>:<commit>`,
  and the task reads merged; 20 landings, each recorded within 5 s.
- Another running task is told at its next prompt and its next read of a merged
  file, in the words Noon's own merge gives, once.
- A task waiting for it (PA5) starts on the result.
- OG2: a task that then takes main itself (`git merge main` in its workspace)
  isn't told of the merge it has; one that doesn't is, once. MG4: also when its
  Git isn't traced, and ten idle tasks start no Git.
- The user's own commit, Noon's own merge (one row, its own) and a reset add no
  such row. MG7: a commit, a pull or a branch no task landed is told once as the
  branch's own move, from a table of its own.
- A landing made while the runtime was stopped is recorded at the next start.
- The released runtime (0.4.3, built once from its commit into
  build/upgrade-runtimes/, or `ATLAS_RELEASED_RUNTIME`) reads the rows."""
import os

# OG1's first look waits 10 s after a runtime starts; these tests look at once.
os.environ.setdefault('ATLAS_TEST_LANDED_START_MS', '0')
import json
import shutil
import socket
import sqlite3
import statistics
import subprocess
import tempfile
import time
import unittest
import uuid
from contextlib import closing
from pathlib import Path

import parallel_fixture as fixture
import test_parallel_scenario as scenario
import test_runtime as runtime
import test_start_after as after
import test_git_activity as git_activity


RELEASED_COMMIT = '801a05e3'  # Noon 0.4.3, RC18


def released_runtime():
    """The 0.4.3 runtime, built once from its commit (as `pre_context_runtime`)."""
    given = os.environ.get('ATLAS_RELEASED_RUNTIME')
    if given:
        return Path(given)
    cache = runtime.ROOT / 'build' / 'upgrade-runtimes' / f'release-0.4.3-{RELEASED_COMMIT}-{runtime.UPGRADE_PLATFORM}'
    binary = cache / 'atlas-runtime'
    if binary.exists():
        return binary
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    if subprocess.run(['/usr/bin/git', '-C', str(runtime.ROOT), 'cat-file', '-e', RELEASED_COMMIT + '^{commit}'],
                      env=env, capture_output=True).returncode != 0:
        return None
    cache.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache.parent) as work:
        source = Path(work) / 'src'
        source.mkdir()
        archive = subprocess.run(['/usr/bin/git', '-C', str(runtime.ROOT), 'archive', RELEASED_COMMIT, 'Runtime'],
                                 env=env, capture_output=True, check=True).stdout
        subprocess.run(['tar', '-x', '-C', str(source)], input=archive, check=True)
        build = ['cargo', 'build', '--locked', '--offline', '--manifest-path', str(source / 'Runtime' / 'Cargo.toml')]
        built = subprocess.run(build, env=dict(env, CARGO_TARGET_DIR=str(Path(work) / 'target')),
                               capture_output=True, text=True)
        if built.returncode != 0:
            raise RuntimeError(f'building the 0.4.3 runtime failed; set ATLAS_RELEASED_RUNTIME.\n{built.stderr[-2000:]}')
        staged = Path(work) / 'atlas-runtime'
        shutil.copy2(Path(work) / 'target' / 'debug' / 'atlas-runtime', staged)
        cache.mkdir(exist_ok=True)
        os.replace(staged, binary)
    return binary


class OutsideMergeTests(scenario.ParallelScenarioTests):
    # Only this file's tests.
    for _name in [n for n in dir(scenario.ParallelScenarioTests) if n.startswith('test_')]:
        locals()[_name] = None
    del _name

    launch_params = after.StartAfterTests.launch_params
    wait_for = after.StartAfterTests.wait_for
    waiting = after.StartAfterTests.waiting
    sessions = after.StartAfterTests.sessions

    def git(self, *args):
        return subprocess.run(['git', '-c', 'user.name=Person', '-c', 'user.email=person@example.invalid',
                               '-C', str(self.repo), *args],
                              capture_output=True, text=True, check=True).stdout.strip()

    def land(self, record):
        """The task's branch fast-forwarded into main in the project's own
        folder, by hand; main's new commit. After Noon's first look at the branch: a
        landing before it can't be told from what was there (on Linux a task starts,
        commits and lands within the scan's first second)."""
        seen = self.directory / 'branches-seen-v1.json'
        self.until(lambda: seen.exists() and self.project in json.loads(seen.read_text()), 'the first look', 30)
        self.git('merge', '--quiet', '--ff-only', record['branch'])
        return self.git('rev-parse', 'main')

    def rows(self, session):
        return [r for r in self.client.call('snapshot')['integrations'] if r['session_id'] == session]

    def landed(self, record, timeout=10):
        """The task's completed row once it appears, and how long that took."""
        start = time.monotonic()
        found = []
        self.until(lambda: found.extend(r for r in self.rows(record['id']) if r['state'] == 'completed') or found,
                   f"{record['id']}'s landing recorded", timeout)
        return found[0], time.monotonic() - start

    def branch_read(self, b):
        """Noon has read B's branch since the landing: until its next scan (a second),
        a branch that moved or was made just before holds the news back, so a call made
        at once is told nothing yet (a task that starts within 2 s of a landing)."""
        def read():
            with closing(sqlite3.connect(self.directory / 'atlas.sqlite3', timeout=10)) as db:
                row = db.execute('SELECT value FROM metadata WHERE key=?', (f"branch_read:{b['record']['id']}",)).fetchone()
            return row and row[0] == self.git('rev-parse', b['record']['branch'])
        self.until(read, "B's branch read", 10)

    def worked(self, record, name, label):
        fixture.write(record['workspace'], {name: f'{label}\n'})
        return self.commit(record, label)

    def test_a_terminal_merge_is_a_row_and_the_task_reads_merged(self):
        a = self.start_shell()
        tip = self.worked(a, 'notes/a.txt', 'A')
        before = self.git('rev-parse', 'main')
        merged = self.land(a)
        self.assertEqual(merged, tip)
        row, took = self.landed(a)
        self.assertEqual((row['request_id'], row['target_ref'], row['expected_source'], row['expected_target'],
                          row['result_commit'], row['skip_hooks']),
                         (f"outside:{a['id']}:{merged}", 'refs/heads/main', tip, before, merged, False), row)
        self.assertLess(took, 5)
        integrated = self.client.call('snapshot')['integrated']
        self.assertIn({'session_id': a['id'], 'target_ref': 'refs/heads/main'}, integrated)
        # Looked at again (a minute, or refs touched): no second row.
        self.git('update-ref', '-m', 'touch', 'refs/heads/main', merged)
        time.sleep(3)
        self.assertEqual(len(self.rows(a['id'])), 1)

    def test_twenty_landings_are_each_recorded_within_five_seconds(self):
        """One task landing twenty times (the project's worktree limit is 20):
        each new commit is a landing of its own."""
        task = self.start_shell()
        times = []
        for n in range(20):
            self.worked(task, f'notes/{n}.txt', f'step {n}')
            merged = self.land(task)
            start = time.monotonic()
            self.until(lambda: any(r['request_id'] == f"outside:{task['id']}:{merged}" for r in self.rows(task['id'])),
                       f'landing {n} recorded', 10)
            times.append(time.monotonic() - start)
        self.assertEqual(len(self.rows(task['id'])), 20)
        p95 = sorted(times)[int(len(times) * .95) - 1]
        print(f'landing recorded: median {statistics.median(times):.2f} s, p95 {p95:.2f} s, max {max(times):.2f} s')
        self.assertLess(p95, 5, times)

    def test_another_running_task_is_told_as_after_noons_merge(self):
        """PA1's test, with the landing made in a terminal."""
        b = self.stand_in_b('Sort the catalog')
        a = self.start_shell()
        self.start(b)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        fixture.write(b['workspace'], {'shop/catalog.py': fixture.CATALOG.replace(
            'return [label(i) for i in items]', 'return sorted(label(i) for i in items)')})
        self.until(lambda: self.listed(b, a), "A's change listed", 30)
        self.until(lambda: any(f[0] == 'shop/catalog.py' for f in self.files(b['record'])), "B's change listed", 30)
        self.prompt(b)
        self.commit(a, 'A')
        self.land(a)
        self.landed(a)
        # Stopped once landed, as PA1's test stops it once merged.
        self.finished(a)
        self.branch_read(b)
        prompt = self.prompt(b)
        self.assertRegex(prompt, r'^Noon: “.*” was merged into main\. It changed 1 file you changed '
                                 r'\(shop/catalog\.py\) and 1 file your changes import \(shop/text\.py\)\. '
                                 r'.*-- shop/catalog\.py shows the change')
        self.assertEqual(self.prompt(b), '', 'told once')
        note = self.read(b, 'shop/cart.py')
        self.assertRegex(note, r'^Noon: main changed this file after your copy was made \(“.*”, merged '
                               r'.*\); your copy has the old version\. git diff HEAD\.\.\.main -- shop/cart\.py')
        self.assertEqual(self.read(b, 'shop/cart.py'), '', 'noted once')

    def test_a_subagents_tool_calls_leave_the_news_for_the_main_agent(self):
        """MG1: hooks fire for an agent's subagents too, with their `agent_id`. The
        landing that a reviewer's reads came across first is still told to the task."""
        b = self.stand_in_b('Has a reviewer')
        a = self.start_shell()
        self.start(b)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        self.commit(a, 'A')
        self.land(a)
        self.landed(a)
        self.finished(a)
        self.branch_read(b)

        def reads(path, **payload):
            return self.moment(b, f'read {path}', {
                'hook_event_name': 'PostToolUse', 'tool_name': 'Read', 'tool_use_id': f'toolu_{uuid.uuid4().hex[:8]}',
                'tool_input': {'file_path': str(b['workspace'] / path)}, 'tool_response': {'type': 'text'}, **payload})
        changed = 'main changed this file after your copy was made'
        for path in ('README.md', 'shop/cart.py', 'shop/catalog.py'):
            heard = reads(path, agent_id='a4b15a19b3c2aed5d', agent_type='general-purpose')
            self.assertNotIn('was merged into main', heard)
            # Its own files' notes stay: a subagent works from an old copy too.
            self.assertEqual(changed in heard, path != 'README.md', heard)
        self.assertRegex(reads('README.md'), r'^Noon: “.*” was merged into main')
        self.assertNotIn('was merged into main', self.prompt(b), 'told once')

    def test_the_news_rides_a_call_that_names_no_file(self):
        """MG2: a build, a test run or a search carries a landing as a read does, for
        both agents' hooks; the next prompt doesn't repeat it."""
        b = self.stand_in_b('Runs the tests')
        a = self.start_shell()
        self.start(b)

        def ran(**payload):
            return self.moment(b, 'run', {
                'hook_event_name': 'PostToolUse', 'tool_name': 'Bash', 'tool_use_id': f'toolu_{uuid.uuid4().hex[:8]}',
                'tool_input': {'command': 'make "$TARGET"'}, 'tool_response': {'stdout': ''}, **payload})
        self.assertEqual(ran(), '')
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        self.commit(a, 'A')
        self.land(a)
        self.landed(a)
        self.finished(a)
        self.branch_read(b)
        self.assertEqual(ran(agent_id='a4b15a19b3c2aed5d'), '', "not a subagent's")
        # Codex's hook, for a task of its own (its `told.json` beside another socket).
        folder = self.root / 'x'  # a socket's path is short
        folder.mkdir()
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as listener:
            listener.bind(str(folder / 'events.sock'))

            def codex(event, **payload):
                env = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_')}
                env.update({k: b['env'][k] for k in ('ATLAS_DATA_DIR', 'ATLAS_PROJECT_ID', 'ATLAS_AGENT_NOTES')})
                out = subprocess.run([str(runtime.BINARY), 'codex-event', str(folder / 'events.sock'),
                                      b['record']['id'], str(b['workspace'])],
                                     input=json.dumps({'session_id': 'thread', 'turn_id': 'turn', 'hook_event_name': event,
                                                       'cwd': str(b['workspace']), 'tool_name': 'Bash',
                                                       'tool_use_id': 'call', 'tool_input': {'command': 'make "$TARGET"'},
                                                       **payload}), capture_output=True, text=True, timeout=10, env=env)
                self.assertEqual((out.returncode, out.stderr), (0, ''))
                return json.loads(out.stdout)['hookSpecificOutput'] if out.stdout.strip() else None
            self.assertIsNone(codex('PreToolUse'), 'before the call')
            self.assertIsNone(codex('PostToolUse', agent_id='sub'), "not a subagent's")
            said = codex('PostToolUse', tool_response='done')
            self.assertEqual(said['hookEventName'], 'PostToolUse')
            self.assertRegex(said['additionalContext'], r'^Noon: “.*” was merged into main')
            self.assertIsNone(codex('PostToolUse', tool_response='done'))
        # A failed command carries it too.
        self.assertRegex(ran(hook_event_name='PostToolUseFailure', error='exit 2'), r'^Noon: “.*” was merged into main')
        self.assertEqual(ran(), '')
        self.assertNotIn('was merged into main', self.prompt(b), 'told once')

    @git_activity.requires_pinned_git  # OG2 reads the task's own Git from Trace2
    def test_a_task_that_took_main_itself_isnt_told_again(self):
        """OG2: after A lands, B's agent runs `git merge main` in its workspace (with
        its terminal's environment, so Trace2 sees it): B isn't told of the merge it
        has; C, which didn't take it, is told once."""
        b = self.stand_in_b('Takes main')
        c = self.stand_in_b('Stays behind')
        a = self.start_shell()
        self.start(b)
        self.start(c)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        self.commit(a, 'A')
        self.land(a)
        self.landed(a)
        self.finished(a)
        subprocess.run(['git', '-C', str(b['workspace']), 'merge', '--quiet', '--no-edit', 'main'],
                       env=b['env'], check=True, capture_output=True)
        # MG2 review: the very call that merged main asks first, before the worker has
        # read the branch; nothing false is said then, nor while it is read.
        until = time.monotonic() + 2.5
        while time.monotonic() < until:
            self.assertEqual(self.moment(b, 'merged', {
                'hook_event_name': 'PostToolUse', 'tool_name': 'Bash', 'tool_use_id': f'toolu_{uuid.uuid4().hex[:8]}',
                'tool_input': {'command': 'git merge main && make "$TARGET"'}, 'tool_response': {'stdout': ''}}), '')
            self.assertEqual(self.read(b, 'shop/cart.py'), '')

        def took():
            events = self.client.call('activity.read', {'limit': 128})['events']
            return any(e.get('session_id') == b['record']['id'] and e['kind'] == 'git_operation'
                       and e['value'] == 'merge:finished' for e in events)
        self.until(took, "B's merge seen", 15)
        time.sleep(1.5)  # the worker's merge-base, after the event
        self.assertNotIn('was merged', self.prompt(b), 'B has the merge')
        self.assertEqual(self.read(b, 'shop/cart.py'), '', 'nor a note of it')
        self.assertRegex(self.prompt(c), r'^Noon: “.*” was merged into main')
        self.assertEqual(self.prompt(c), '', 'told once')

    @git_activity.requires_pinned_git
    def test_a_task_told_again_when_its_branch_loses_the_merge(self):
        """OG2 review: what counts is the task's own branch, both ways. B takes
        main and then undoes it (reset): it is told again. C only looks at main
        on a detached HEAD and goes back to its branch: it is told."""
        b = self.stand_in_b('Takes and undoes')
        c = self.stand_in_b('Looks at main')
        a = self.start_shell()
        self.start(b)
        self.start(c)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        self.commit(a, 'A')
        self.land(a)
        self.landed(a)
        self.finished(a)

        def git_in(task, *args):
            subprocess.run(['git', '-C', str(task['workspace']), *args], env=task['env'], check=True,
                           capture_output=True)

        def finished(task, value, count):
            events = self.client.call('activity.read', {'limit': 128})['events']
            return sum(1 for e in events if e.get('session_id') == task['record']['id']
                       and e['kind'] == 'git_operation' and e['value'] == value) >= count

        git_in(b, 'merge', '--quiet', 'main')
        self.until(lambda: finished(b, 'merge:finished', 1), "B's merge seen", 15)
        time.sleep(1.5)
        git_in(b, 'reset', '--quiet', '--hard', 'HEAD@{1}')
        self.until(lambda: finished(b, 'reset:finished', 1), "B's reset seen", 15)
        time.sleep(1.5)
        self.assertRegex(self.prompt(b), r'^Noon: “.*” was merged into main', 'told again once undone')
        git_in(c, 'checkout', '--quiet', '--detach', 'main')
        self.until(lambda: finished(c, 'checkout:finished', 1), "C's checkout seen", 15)
        git_in(c, 'checkout', '--quiet', c['record']['branch'])
        self.until(lambda: finished(c, 'checkout:finished', 2), "C's return seen", 15)
        time.sleep(1.5)
        self.assertRegex(self.prompt(c), r'^Noon: “.*” was merged into main', 'its branch lacks it')

    def test_what_an_untraced_task_took_is_read_from_its_branch(self):
        """MG4: B's agent unset its trace target (as this repository's suites need), so
        Trace2 never says that it merged main: its branch does. It isn't told of the
        landing it has; a reset brings the news back."""
        b = self.stand_in_b('Takes main unseen')
        a = self.start_shell()
        self.start(b)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        self.commit(a, 'A')
        self.land(a)
        self.landed(a)
        self.finished(a)
        quiet = {k: v for k, v in b['env'].items() if not k.startswith('GIT_TRACE2')}

        def git_in(*args):
            subprocess.run(['git', '-C', str(b['workspace']), *args], env=quiet, check=True, capture_output=True)
        git_in('merge', '--quiet', '--no-edit', 'main')
        time.sleep(2.5)  # a scan a second, then the worker's merge-base
        self.assertEqual(self.read(b, 'shop/cart.py'), '', 'nor a note of it')
        self.assertNotIn('was merged', self.prompt(b), 'B has the merge')
        git_in('reset', '--quiet', '--hard', 'HEAD@{1}')
        time.sleep(2.5)
        self.assertRegex(self.prompt(b), r'^Noon: “.*” was merged into main', 'told once undone')
        events = self.client.call('activity.read', {'limit': 128})['events']
        self.assertEqual([e['value'] for e in events if e.get('session_id') == b['record']['id']
                          and e['kind'] == 'git_operation' and e['value'].split(':')[0] in ('merge', 'reset')], [])

    def moves(self):
        with sqlite3.connect(self.directory / 'atlas.sqlite3', timeout=10) as db:
            return db.execute('SELECT commits, live_sessions FROM branch_moves ORDER BY rowid').fetchall()

    def test_main_moved_by_anyone_is_told_once(self):
        """MG7: the user's commit, a pull and another branch's fast-forward are each
        told once to a running task, as the branch's; a task's landing isn't told a
        second time as a move; a restart between the move and the news keeps it, and a
        task that took main isn't told."""
        b = self.stand_in_b('Works on')
        a = self.start_shell()
        self.start(b)
        fixture.write(b['workspace'], {'shop/catalog.py': fixture.CATALOG.replace(
            'return [label(i) for i in items]', 'return sorted(label(i) for i in items)')})
        self.until(lambda: any(f[0] == 'shop/catalog.py' for f in self.files(b['record'])), "B's change listed", 30)
        self.prompt(b)

        def mine(text, name='shop/catalog.py'):
            (self.repo / name).write_text(text)
            self.git('add', '-A')
            self.git('commit', '--quiet', '-m', text)

        def told(count):
            self.until(lambda: len(self.moves()) == count, f'move {count} recorded', 10)
            self.branch_read(b)
            # A hook past its half second (a busy machine) says nothing; the next one does.
            said = self.prompt(b) or self.prompt(b)
            self.assertNotIn('gained', self.prompt(b), f'told once, after {said!r}')
            return said
        mine('# one\n')
        self.assertRegex(told(1), r'^Noon: main gained 1 commit\. It changed 1 file you changed \(shop/catalog\.py\)\. '
                                  r'Your copy still has the old versions; git diff HEAD\.\.\.main -- shop/catalog\.py')
        # A pull, of two commits another clone pushed; the runtime restarts before B hears.
        origin, other = self.root / 'o.git', self.root / 'o'
        self.git('init', '--quiet', '--bare', '-b', 'main', str(origin))
        self.git('push', '--quiet', str(origin), 'main')
        self.git('clone', '--quiet', str(origin), str(other))
        for name in ('x.txt', 'y.txt'):
            (other / name).write_text(name)
            self.git('-C', str(other), 'add', '-A')
            self.git('-C', str(other), 'commit', '--quiet', '-m', name)
        self.git('-C', str(other), 'push', '--quiet', 'origin', 'main')
        self.git('pull', '--quiet', '--ff-only', str(origin), 'main')
        self.until(lambda: len(self.moves()) == 2, 'the pull recorded', 10)
        self.assertRegex(told(2), r'^Noon: main gained 2 commits; nothing you changed or import\.')
        # Another branch, fast-forwarded.
        self.git('switch', '--quiet', '-c', 'side')
        mine('side\n', 'side.txt')
        self.git('switch', '--quiet', 'main')
        self.git('merge', '--quiet', '--ff-only', 'side')
        self.assertRegex(told(3), r'^Noon: main gained 1 commit; ')
        # A's landing (on top of main) is A's news only.
        fixture.write(a['workspace'], {'notes/a.txt': 'A\n'})
        self.commit(a, 'A')
        subprocess.run(['git', '-C', a['workspace'], '-c', 'user.name=T', '-c', 'user.email=t@example.invalid',
                        'rebase', '--quiet', 'main'], check=True, capture_output=True)
        self.land(a)
        self.landed(a)
        self.branch_read(b)
        said = self.prompt(b)
        self.assertRegex(said, r'“.*” was merged into main')
        self.assertNotIn('gained', said)
        self.assertEqual(len(self.moves()), 3)
        # Taken before it is told: nothing.
        mine('z\n', 'z.txt')
        self.until(lambda: len(self.moves()) == 4, 'the last recorded', 10)
        for args in (['checkout', '--quiet', '.'], ['merge', '--quiet', '--no-edit', 'main']):
            subprocess.run(['git', '-C', str(b['workspace']), *args], env=b['env'], check=True, capture_output=True)
        time.sleep(2.5)
        self.assertNotIn('gained', self.prompt(b), 'B has it')

    def test_a_move_outlives_a_restart(self):
        """MG7: a move recorded before the runtime ended is kept, once, and still told
        (what was told is kept beside the task's socket, which ended with it)."""
        b = self.stand_in_b('Works on')
        self.start(b)
        time.sleep(2)
        (self.repo / 'mine.txt').write_text('mine\n')
        self.git('add', '-A')
        self.git('commit', '--quiet', '-m', 'mine')
        self.until(lambda: self.moves(), 'the move recorded', 10)
        self.client.close()
        self.client = runtime.Client(self.directory)
        time.sleep(3)
        self.assertEqual(len(self.moves()), 1, 'not recorded again')
        self.assertRegex(self.prompt(b), r'^Noon: main gained 1 commit; ')

    def test_a_waiting_task_starts_when_its_task_lands(self):
        a = self.start_shell()
        self.worked(a, 'notes/a.txt', 'A')
        waiting = self.wait_for(a, 'After A')
        self.assertIsNone(self.waiting()[waiting].get('reason'))
        merged = self.land(a)
        self.until(lambda: self.sessions().get(waiting, {}).get('state') == 'running', 'the waiting task started', 30)
        self.assertEqual(self.sessions()[waiting]['base_commit'], merged)

    def test_the_users_commit_noons_merge_and_a_reset_add_no_row(self):
        a = self.start_shell()
        self.worked(a, 'notes/a.txt', 'A')
        (self.repo / 'mine.txt').write_text('mine\n')
        self.git('add', 'mine.txt')
        self.git('commit', '--quiet', '-m', 'my own commit')
        # Noon's own merge: its row only.
        self.merge(a)
        time.sleep(3)
        self.assertEqual([r['request_id'].startswith('outside:') for r in self.rows(a['id'])], [False])
        self.git('reset', '--quiet', '--hard', 'HEAD~2')
        time.sleep(3)
        self.assertEqual(len(self.rows(a['id'])), 1)
        # After the reset, a landing of new work counts.
        b = self.start_shell()
        self.worked(b, 'notes/b.txt', 'B')
        self.land(b)
        self.landed(b)

    def test_a_landing_while_the_runtime_was_stopped_is_recorded_at_the_next_start(self):
        a = self.start_shell()
        self.worked(a, 'notes/a.txt', 'A')
        time.sleep(2)  # The branch as it was, seen.
        self.client.close()
        merged = self.land(a)
        self.client = runtime.Client(self.directory)
        row, _ = self.landed(a, 20)
        self.assertEqual(row['result_commit'], merged)

    def test_the_released_runtime_reads_the_rows(self):
        old = released_runtime()
        if old is None:
            self.skipTest('no 0.4.3 commit in this clone')
        a = self.start_shell()
        self.worked(a, 'notes/a.txt', 'A')
        merged = self.land(a)
        self.landed(a)
        # MG7: a table it doesn't know, with a row.
        c = self.start_shell()
        self.git('commit', '--quiet', '--allow-empty', '-m', 'nothing')
        (self.repo / 'mine.txt').write_text('mine\n')
        self.git('add', 'mine.txt')
        self.git('commit', '--quiet', '-m', 'mine')
        self.until(lambda: any(c['id'] in live for _, live in self.moves()), 'the move recorded', 10)
        self.client.close()
        # MG10: and another.
        with closing(sqlite3.connect(self.directory / 'atlas.sqlite3')) as conn, conn:
            conn.execute('INSERT INTO agent_messages(sender, recipient, at) VALUES(?, ?, 5)', (a['id'], c['id']))
        current, runtime.BINARY = runtime.BINARY, old
        try:
            client = runtime.Client(self.directory)
            try:
                snapshot = client.call('snapshot')
            finally:
                client.close()
        finally:
            runtime.BINARY = current
        rows = [r for r in snapshot['integrations'] if r['session_id'] == a['id']]
        self.assertEqual([(r['request_id'], r['state']) for r in rows], [(f"outside:{a['id']}:{merged}", 'completed')])
        self.assertIn({'session_id': a['id'], 'target_ref': 'refs/heads/main'}, snapshot['integrated'])
        self.client = runtime.Client(self.directory)
        self.assertEqual(len(self.moves()), 1)
        self.assertEqual(self.client.call('snapshot')['messages'],
                         [{'from': a['id'], 'to': c['id'], 'count': 1, 'at': 5}])


class NothingMovedTests(scenario.ParallelScenarioTests):
    """MG4: the tasks' branches are compared by their files each second; Git runs only
    when one moved."""
    for _name in [n for n in vars(scenario.ParallelScenarioTests) if n.startswith('test_')]:
        locals()[_name] = None
    git = OutsideMergeTests.git
    land = OutsideMergeTests.land
    rows = OutsideMergeTests.rows
    landed = OutsideMergeTests.landed

    def setUp(self):
        # Every Git the runtime starts, a line each (a debug build's own switch).
        self.logs = Path(tempfile.mkdtemp(prefix='atlas-counted-git-'))
        self.addCleanup(shutil.rmtree, self.logs, True)
        wrapper = self.logs / 'git'
        wrapper.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{self.logs}/log"\nexec /usr/bin/git "$@"\n')
        wrapper.chmod(0o755)
        os.environ['ATLAS_TEST_GIT'] = str(wrapper)
        self.addCleanup(os.environ.pop, 'ATLAS_TEST_GIT', None)
        super().setUp()

    def test_ten_idle_tasks_start_no_git(self):
        a = self.start_shell()
        tasks = [self.start_shell() for _ in range(10)]
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        self.commit(a, 'A')
        self.land(a)
        self.landed(a)

        def asked():
            """The tasks' branches read, one `rev-parse` a look (`merge_news::updated`)."""
            return [line.split()[-1].removesuffix('^{commit}')
                    for line in (self.logs / 'log').read_text().splitlines()
                    if 'rev-parse --verify refs/heads/atlas/' in line]
        time.sleep(4)
        settled = asked()
        self.assertEqual(sorted(settled), sorted(f"refs/heads/{t['branch']}" for t in tasks),
                         'each looked at once for the landing')
        time.sleep(6)
        self.assertEqual(asked(), settled, 'nothing moved, no Git')
        one = tasks[3]
        self.commit_untraced(one)
        self.until(lambda: len(asked()) > len(settled), "the moved branch's look", 10)
        time.sleep(3)
        self.assertEqual(asked()[len(settled):], [f"refs/heads/{one['branch']}"], 'its own only, once')

    def commit_untraced(self, record):
        env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        fixture.write(record['workspace'], {'notes/one.txt': 'one\n'})
        for args in (['add', '-A'], ['-c', 'user.name=T', '-c', 'user.email=t@example.invalid', 'commit', '-qm', 'one']):
            subprocess.run(['git', '-C', record['workspace'], *args], env=env, check=True, capture_output=True)


if __name__ == '__main__':
    unittest.main()
