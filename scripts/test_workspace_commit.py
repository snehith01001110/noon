#!/usr/bin/env python3
"""GP1: stage, unstage, discard and commit in a task's workspace, as the user's Git.
Disposable repositories and private runtime data only; no installed agent runs.
"""
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
import uuid

import test_codex_activity as codex
import test_runtime as runtime

# Test-only (debug builds): a commit's deadline, so `hook_timeout` is quick.
DEADLINE_MS = 4000


def ident(path, untracked=False):
    raw = base64.b64encode(os.fsencode(path)).decode()
    return 'untracked:' + raw if untracked else raw


class WorkspaceCommitTests(unittest.TestCase):
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    login_runtime = runtime.RuntimeTests.login_runtime
    FINDER_PATH = runtime.RuntimeTests.FINDER_PATH
    # The Codex stand-in reports provider states (working, review).
    fake_provider = codex.CodexActivityTests.fake_provider
    start_codex = codex.CodexActivityTests.start_codex
    wait_agent = codex.CodexActivityTests.wait_agent
    emit = codex.CodexActivityTests.emit

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-gp1-')
        self.root = Path(self.temp.name).resolve()
        self.repo = self.root / 'project with spaces'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 'atlas-tests@example.invalid')
        self.git('config', 'user.name', 'Atlas Tests')
        # The account's global settings must not sign or redirect hooks here.
        self.git('config', 'commit.gpgsign', 'false')
        self.hooks = self.root / 'hooks'
        self.hooks.mkdir()
        self.git('config', 'core.hooksPath', str(self.hooks))
        (self.repo / 'README.md').write_text('fixture\n')
        (self.repo / 'gone.txt').write_text('to be deleted\n')
        (self.repo / 'dir').mkdir()
        (self.repo / 'dir' / 'inner.txt').write_text('inner\n')
        (self.repo / '.gitignore').write_text('*.log\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.directory = self.root / 'state'
        env = dict(os.environ, ATLAS_TEST_COMMIT_DEADLINE_MS=str(DEADLINE_MS))
        self.client = runtime.Client(self.directory, env=env)
        self.client.call('hello')
        self.project = self.client.call('project.add', {'path': str(self.repo)})['id']

    # Helpers

    def task(self, command='true', client=None, project=None):
        client = client or self.client
        identity = str(uuid.uuid4())
        client.call('session.start', dict(id=identity, project_id=project or self.project, title='GP1 fixture',
                                          provider='Shell', program='/bin/sh', args=['-c', command]))
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            state = next(s for s in client.call('snapshot')['sessions'] if s['id'] == identity)
            if state['state'] in ('exited', 'running') and state.get('base_commit'):
                if command == 'true' and state['state'] != 'exited':
                    time.sleep(.04)
                    continue
                return state, Path(state['workspace'])
            time.sleep(.04)
        self.fail(f'task did not start: {state}')

    def wgit(self, workspace, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(workspace), *args],
                                       stderr=subprocess.STDOUT).decode()

    def short(self, workspace):
        return self.wgit(workspace, 'status', '--porcelain', '--untracked-files=all')

    def hook(self, name, body):
        path = self.hooks / name
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def stage(self, session, paths, unstage=False, client=None):
        return (client or self.client).call('session.git.stage', dict(id=session['id'], paths=paths, unstage=unstage))

    def commit(self, session, message, skip_hooks=False, client=None, timeout=20):
        return (client or self.client).call('session.git.commit', dict(id=session['id'], message=message,
                                                                        skip_hooks=skip_hooks), timeout=timeout)

    def index_path(self, workspace):
        return Path(self.wgit(workspace, 'rev-parse', '--path-format=absolute', '--git-path', 'index').strip())

    # Tests

    def test_capability_and_requests_checked_before_any_work(self):
        self.assertIn('workspace_commit_v1', self.client.call('hello')['capabilities'])
        session, workspace = self.task()
        (workspace / 'README.md').write_text('changed\n')
        before = self.short(workspace)
        for bad in ['../outside', '/etc/passwd', '.git/config', 'dir/.GIT/HEAD', 'a//b']:
            for method, extra in [('session.git.stage', {}), ('session.git.discard', {'confirmed': True})]:
                reply = self.client.call(method, dict(id=session['id'], paths=[ident('README.md'), ident(bad)], **extra))
                self.assertEqual((reply['result'], reply['reason']), ('refused', 'path_invalid'), bad)
        self.assertIn('Confirm', self.client.call('session.git.discard', dict(id=session['id'], paths=[ident('README.md')]), error=True))
        self.assertIn('empty', self.client.call('session.git.commit', dict(id=session['id'], message=' \n'), error=True))
        self.assertIn('2000', self.client.call('session.git.stage', dict(id=session['id'], paths=[ident(f'f{i}') for i in range(2001)]), error=True))
        self.client.call('session.git.stage', dict(id=str(uuid.uuid4()), paths=[ident('a')]), error=True)
        self.assertEqual(self.short(workspace), before, 'nothing changed')

    def test_stage_and_unstage_modified_deleted_untracked_and_folders(self):
        session, workspace = self.task()
        (workspace / 'README.md').write_text('changed\n')
        (workspace / 'gone.txt').unlink()
        (workspace / 'new file.txt').write_text('new\n')
        (workspace / 'dir' / 'inner.txt').write_text('inner changed\n')
        reply = self.stage(session, [ident('README.md'), ident('gone.txt'), ident('new file.txt', untracked=True),
                                     ident('never-existed.txt')])
        self.assertEqual(reply['result'], 'ok', reply)
        self.assertEqual(reply['changed'], 3, reply)
        self.assertEqual(reply['skipped'], [{'path': 'never-existed.txt', 'reason': 'missing'}])
        self.assertEqual(sorted(self.short(workspace).splitlines()),
                         sorted(['M  README.md', 'D  gone.txt', 'A  "new file.txt"', ' M dir/inner.txt']))
        # A folder id stages what changed under it.
        self.assertEqual(self.stage(session, [ident('dir')])['changed'], 1)
        self.assertIn('M  dir/inner.txt', self.short(workspace))
        reply = self.stage(session, [ident('README.md'), ident('gone.txt'), ident('new file.txt'), ident('dir')], unstage=True)
        self.assertEqual((reply['result'], reply['changed']), ('ok', 4), reply)
        self.assertEqual(sorted(self.short(workspace).splitlines()),
                         sorted([' M README.md', ' D gone.txt', '?? "new file.txt"', ' M dir/inner.txt']))
        self.assertEqual((workspace / 'README.md').read_text(), 'changed\n', 'unstaging keeps the file')
        # Repeating changes nothing.
        self.assertEqual(self.stage(session, [ident('README.md')], unstage=True)['changed'], 0)

    def test_discard_restores_tracked_and_removes_only_untracked_files_and_links(self):
        session, workspace = self.task()
        outside = self.root / 'outside-target.txt'
        outside.write_text('never touched\n')
        (workspace / 'README.md').write_text('staged\n')
        self.wgit(workspace, 'add', 'README.md')
        (workspace / 'README.md').write_text('staged then edited\n')
        (workspace / 'gone.txt').unlink()
        (workspace / 'new.txt').write_text('new\n')
        (workspace / 'added.txt').write_text('added\n')
        self.wgit(workspace, 'add', 'added.txt')
        os.symlink(outside, workspace / 'link')
        (workspace / 'newdir').mkdir()
        (workspace / 'newdir' / 'kept.txt').write_text('kept\n')
        (workspace / 'debug.log').write_text('ignored\n')
        reply = self.client.call('session.git.discard', dict(id=session['id'], confirmed=True, paths=[
            ident('README.md'), ident('gone.txt'), ident('new.txt', untracked=True), ident('added.txt'),
            ident('link', untracked=True), ident('newdir'), ident('dir'), ident('debug.log')]))
        self.assertEqual(reply['result'], 'ok', reply)
        self.assertEqual(sorted(reply['restored']), ['README.md', 'gone.txt'])
        self.assertEqual(sorted(reply['removed']), ['added.txt', 'link', 'new.txt'])
        self.assertEqual(sorted((k['path'], k['reason']) for k in reply['kept']),
                         [('debug.log', 'not_changed'), ('dir', 'folder'), ('newdir', 'folder')])
        self.assertEqual((workspace / 'README.md').read_text(), 'fixture\n')
        self.assertEqual((workspace / 'gone.txt').read_text(), 'to be deleted\n')
        self.assertFalse((workspace / 'new.txt').exists())
        self.assertFalse((workspace / 'added.txt').exists())
        self.assertFalse(os.path.lexists(workspace / 'link'), 'the link itself is removed')
        self.assertEqual(outside.read_text(), 'never touched\n', 'its target is untouched')
        self.assertEqual((workspace / 'newdir' / 'kept.txt').read_text(), 'kept\n', 'folders are never removed')
        self.assertTrue((workspace / 'debug.log').exists(), 'ignored files are never removed')
        self.assertEqual(sorted(self.short(workspace).splitlines()), ['?? newdir/kept.txt'])

    def test_discard_never_reaches_through_a_linked_folder(self):
        session, workspace = self.task()
        outside = self.root / 'outside-folder'
        outside.mkdir()
        (outside / 'victim.txt').write_text('keep\n')
        os.symlink(outside, workspace / 'linked')
        reply = self.client.call('session.git.discard', dict(id=session['id'], confirmed=True,
                                                             paths=[ident('linked/victim.txt')]))
        self.assertEqual(reply['kept'], [{'path': 'linked/victim.txt', 'reason': 'parent_link'}], reply)
        self.assertEqual((outside / 'victim.txt').read_text(), 'keep\n')
        # A folder where a tracked file was: restoring would delete its contents.
        (workspace / 'gone.txt').unlink()
        (workspace / 'gone.txt').mkdir()
        (workspace / 'gone.txt' / 'work.txt').write_text('work\n')
        reply = self.client.call('session.git.discard', dict(id=session['id'], confirmed=True, paths=[ident('gone.txt')]))
        self.assertEqual(reply['kept'], [{'path': 'gone.txt', 'reason': 'folder'}], reply)
        self.assertEqual((workspace / 'gone.txt' / 'work.txt').read_text(), 'work\n')

    def test_a_name_differing_only_in_case_is_never_overwritten_or_staged(self):
        """APFS finds `README.md` as `Readme.md`: a different file Git would
        overwrite, remove or stage under the asked name."""
        session, workspace = self.task()
        # (A) The agent renamed README.md to Readme.md and edited it.
        self.wgit(workspace, 'mv', 'README.md', 'Readme.md')
        (workspace / 'Readme.md').write_text('agent work, renamed and edited\n')
        reply = self.client.call('session.git.discard', dict(id=session['id'], confirmed=True, paths=[ident('README.md')]))
        self.assertEqual((reply['restored'], reply['kept']), ([], [{'path': 'README.md', 'reason': 'case_conflict'}]), reply)
        self.assertIn('Readme.md', os.listdir(workspace))
        self.assertEqual((workspace / 'Readme.md').read_text(), 'agent work, renamed and edited\n')
        reply = self.stage(session, [ident('README.md')])
        self.assertEqual(reply['skipped'], [{'path': 'README.md', 'reason': 'case_conflict'}], reply)
        # (B) gone.txt deleted (staged) and an untracked Gone.txt never in Git.
        self.wgit(workspace, 'rm', '-q', '--cached', 'gone.txt')
        os.rename(workspace / 'gone.txt', workspace / 'tmp')
        os.rename(workspace / 'tmp', workspace / 'Gone.txt')
        (workspace / 'Gone.txt').write_text('precious agent content\n')
        reply = self.client.call('session.git.discard', dict(id=session['id'], confirmed=True, paths=[ident('gone.txt')]))
        self.assertEqual(reply['kept'], [{'path': 'gone.txt', 'reason': 'case_conflict'}], reply)
        self.assertIn('Gone.txt', os.listdir(workspace))
        self.assertEqual((workspace / 'Gone.txt').read_text(), 'precious agent content\n')
        # The exact names still work.
        reply = self.client.call('session.git.discard', dict(id=session['id'], confirmed=True,
                                                             paths=[ident('Gone.txt', untracked=True)]))
        self.assertEqual(reply['removed'], ['Gone.txt'], reply)

    def test_stage_leaves_out_an_ignored_path_and_stages_the_rest(self):
        session, workspace = self.task()
        (workspace / 'README.md').write_text('changed\n')
        (workspace / 'debug.log').write_text('ignored\n')
        reply = self.stage(session, [ident('README.md'), ident('debug.log')])
        self.assertEqual((reply['result'], reply['changed'], reply['skipped']),
                         ('ok', 1, [{'path': 'debug.log', 'reason': 'ignored'}]), reply)
        self.assertIn('M  README.md', self.short(workspace))

    def test_commit_runs_hooks_skips_them_on_request_and_changes_show_it(self):
        session, workspace = self.task()
        markers = self.root / 'markers'
        self.hook('pre-commit', f'echo pre-commit ran; echo pre >> "{markers}"')
        self.hook('commit-msg', f'echo msg >> "{markers}"; grep -q "Add feature" "$1"')
        (workspace / 'feature.txt').write_text('feature\n')
        self.assertEqual(self.stage(session, [ident('feature.txt', untracked=True)])['changed'], 1)
        reply = self.commit(session, '  Add feature\n\nWith a body.\n')
        self.assertEqual(reply['result'], 'ok', reply)
        head = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        self.assertEqual(reply['commit'], head)
        self.assertEqual((reply['summary'], reply['files_changed']), ('Add feature', 1))
        self.assertIn('pre-commit ran', reply['output'])
        self.assertEqual(markers.read_text().split(), ['pre', 'msg'])
        self.assertEqual(self.wgit(workspace, 'log', '-1', '--format=%s%n%an').split('\n')[:2], ['Add feature', 'Atlas Tests'])
        self.assertEqual(self.wgit(workspace, 'rev-parse', 'HEAD^').strip(), session['base_commit'])
        changes = self.client.call('session.changes', {'id': session['id']})
        self.assertEqual((changes['head_commit'], changes['ahead']), (head, 1))
        feature = next(f for f in changes['files'] if f['path'] == 'feature.txt')
        self.assertEqual((feature['head_status'], feature.get('index_status'), feature.get('worktree_status')), ('A', None, None))
        # Skip hooks: neither runs.
        markers.unlink()
        (workspace / 'second.txt').write_text('second\n')
        self.stage(session, [ident('second.txt')])
        reply = self.commit(session, 'Second', skip_hooks=True)
        self.assertEqual(reply['result'], 'ok', reply)
        self.assertFalse(markers.exists(), 'hooks were skipped')
        self.assertEqual(self.wgit(workspace, 'rev-list', '--count', f'{session["base_commit"]}..HEAD').strip(), '2')

    def test_commit_refusals_and_failures_change_nothing(self):
        session, workspace = self.task()
        head = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        (workspace / 'README.md').write_text('changed\n')
        reply = self.commit(session, 'Nothing staged')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'nothing_staged'), reply)
        self.stage(session, [ident('README.md')])
        # A failing hook: its output comes back and nothing is committed.
        self.hook('pre-commit', 'echo "lint failed: README.md" >&2; exit 1')
        reply = self.commit(session, 'Refused by hook')
        self.assertEqual((reply['result'], reply['reason']), ('failed', 'hook_failed'), reply)
        self.assertIn('lint failed: README.md', reply['output'])
        self.assertEqual(self.wgit(workspace, 'rev-parse', 'HEAD').strip(), head)
        self.assertIn('M  README.md', self.short(workspace), 'still staged')
        # A hook that never ends: stopped at the deadline with its group, no lock left.
        self.hook('pre-commit', 'echo waiting; exec /bin/sleep 31.7')
        started = time.monotonic()
        reply = self.commit(session, 'Slow hook', timeout=DEADLINE_MS / 1000 + 10)
        self.assertEqual((reply['result'], reply['reason']), ('failed', 'hook_timeout'), reply)
        self.assertLess(time.monotonic() - started, DEADLINE_MS / 1000 + 4)
        self.assertIn('waiting', reply['output'])
        time.sleep(.2)
        self.assertEqual(subprocess.run(['/usr/bin/pgrep', '-f', 'sleep 31.7'], capture_output=True).stdout, b'',
                         'the hook was stopped')
        lock = Path(str(self.index_path(workspace)) + '.lock')
        self.assertFalse(lock.exists(), 'Git removed its index lock on SIGTERM')
        self.assertEqual(self.wgit(workspace, 'rev-parse', 'HEAD').strip(), head)
        # Another Git process's lock: refused, the lock left alone.
        (self.hooks / 'pre-commit').unlink()
        lock.write_text('')
        for reply in [self.commit(session, 'Locked'), self.stage(session, [ident('README.md')], unstage=True),
                      self.client.call('session.git.discard', dict(id=session['id'], confirmed=True, paths=[ident('README.md')]))]:
            self.assertEqual((reply['result'], reply['reason']), ('refused', 'index_locked'), reply)
            self.assertIn('index.lock', reply['detail'])
        self.assertTrue(lock.exists())
        lock.unlink()
        self.assertEqual(self.commit(session, 'Unlocked')['result'], 'ok')

    def test_failures_are_named_by_their_cause(self):
        session, workspace = self.task()
        (workspace / 'README.md').write_text('changed\n')
        self.stage(session, [ident('README.md')])
        # No hook installed: a signing failure is not blamed on a hook.
        self.git('config', 'commit.gpgsign', 'true')
        self.git('config', 'gpg.program', '/usr/bin/false')
        reply = self.commit(session, 'Signed')
        self.assertEqual((reply['result'], reply['reason']), ('failed', 'signing_failed'), reply)
        self.git('config', 'commit.gpgsign', 'false')
        # Unresolved conflicts left by an agent are refused before Git runs.
        blob = self.wgit(workspace, 'rev-parse', 'HEAD:README.md').strip()
        entries = ''.join(f'100644 {blob} {stage}\tconflicted.txt\n' for stage in (1, 2, 3))
        subprocess.run(['/usr/bin/git', '-C', str(workspace), 'update-index', '--index-info'],
                       input=entries.encode(), check=True)
        reply = self.commit(session, 'Conflicted')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'unmerged'), reply)

    def test_a_post_commit_hook_overrunning_still_reports_the_commit(self):
        session, workspace = self.task()
        head = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        self.hook('post-commit', 'echo after; exec /bin/sleep 32.3')
        (workspace / 'README.md').write_text('changed\n')
        self.stage(session, [ident('README.md')])
        reply = self.commit(session, 'Committed anyway', timeout=DEADLINE_MS / 1000 + 12)
        self.assertEqual((reply['result'], reply.get('warning')), ('ok', 'hook_timeout'), reply)
        new = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        self.assertEqual((reply['commit'], self.wgit(workspace, 'rev-parse', 'HEAD^').strip()), (new, head))
        self.assertIn('Committed', reply['detail'])
        self.assertEqual(self.commit(session, 'Again')['reason'], 'nothing_staged')

    def test_a_timed_out_hook_is_interrupted_first_so_it_can_put_changes_back(self):
        session, workspace = self.task()
        marker = self.root / 'set-aside'
        # Like pre-commit: sets unstaged changes aside, puts them back on Ctrl-C.
        self.hook('pre-commit', f'trap \'echo restored > "{marker}"; exit 130\' INT\n'
                                f'echo set-aside > "{marker}"\nwhile :; do sleep 0.05; done')
        (workspace / 'README.md').write_text('changed\n')
        self.stage(session, [ident('README.md')])
        started = time.monotonic()
        reply = self.commit(session, 'Interrupted', timeout=DEADLINE_MS / 1000 + 15)
        self.assertEqual((reply['result'], reply['reason']), ('failed', 'hook_timeout'), reply)
        self.assertLess(time.monotonic() - started, DEADLINE_MS / 1000 + 4, 'it ended on SIGINT')
        self.assertEqual(marker.read_text(), 'restored\n')
        self.assertIn('.cache/pre-commit', reply['detail'])
        # One that ignores SIGINT and SIGTERM is killed after both graces.
        self.hook('pre-commit', "trap '' INT TERM\nwhile :; do sleep 0.05; done # gp1-stubborn")
        started = time.monotonic()
        reply = self.commit(session, 'Stubborn', timeout=DEADLINE_MS / 1000 + 20)
        elapsed = time.monotonic() - started
        self.assertEqual((reply['result'], reply['reason']), ('failed', 'hook_timeout'), reply)
        self.assertGreater(elapsed, DEADLINE_MS / 1000 + 5 + 2 - .5, 'SIGINT, then SIGTERM, then SIGKILL')
        time.sleep(.2)
        self.assertEqual(subprocess.run(['/usr/bin/pgrep', '-f', 'gp1-stubborn'], capture_output=True).stdout, b'')
        self.assertFalse(Path(str(self.index_path(workspace)) + '.lock').exists())
        self.assertIn('M  README.md', self.short(workspace))

    def test_two_writes_at_once_one_is_busy(self):
        session, workspace = self.task()
        self.hook('pre-commit', 'sleep 1.5')
        (workspace / 'README.md').write_text('changed\n')
        self.stage(session, [ident('README.md')])
        client = self.client
        ids = []
        for message in ('First', 'Second'):
            client.counter += 1
            ids.append(str(client.counter))
            client.process.stdin.write(json.dumps(dict(version=1, id=ids[-1], method='session.git.commit',
                                                       params=dict(id=session['id'], message=message))).encode() + b'\n')
        client.process.stdin.flush()
        replies = {}
        for _ in ids:
            reply = client.messages.get(timeout=20)
            replies[reply['id']] = reply
        self.assertEqual(replies[ids[1]]['error']['code'], 'busy', replies)
        self.assertEqual(replies[ids[0]]['result']['result'], 'ok', replies)
        self.assertEqual(self.wgit(workspace, 'log', '-1', '--format=%s').strip(), 'First')

    def test_agent_working_refuses_and_a_finished_turn_allows(self):
        session, _ = self.start_codex()
        workspace = Path(session['workspace'])
        (workspace / 'README.md').write_text('changed\n')
        for reply in [self.stage(session, [ident('README.md')]), self.commit(session, 'While working'),
                      self.client.call('session.git.discard', dict(id=session['id'], confirmed=True, paths=[ident('README.md')]))]:
            self.assertEqual((reply['result'], reply['reason']), ('refused', 'agent_working'), reply)
        self.assertIn(' M README.md', self.short(workspace))
        self.emit(session, 'Stop')
        self.wait_agent(session, 'review')
        self.assertEqual(self.stage(session, [ident('README.md')])['changed'], 1)
        self.assertEqual(self.commit(session, 'After the turn')['result'], 'ok')
        # A running task without provider states (a terminal-only agent) is allowed.
        shell, shell_workspace = self.task('sleep 120')
        self.assertEqual(shell['state'], 'running')
        (shell_workspace / 'README.md').write_text('shell\n')
        self.assertEqual(self.stage(shell, [ident('README.md')])['changed'], 1)

    def test_refused_while_a_merge_runs(self):
        session, workspace = self.task()
        (workspace / 'feature.txt').write_text('feature\n')
        self.stage(session, [ident('feature.txt')])
        self.assertEqual(self.commit(session, 'Feature')['result'], 'ok')
        self.hook('pre-merge-commit', 'sleep 2')
        check = self.client.call('session.integration.preflight', {'id': session['id']})
        self.assertEqual(check['result'], 'clean', check)
        request = dict(id=session['id'], target_ref=check['target_ref'], expected_source=check['source_commit'],
                       expected_target=check['target_commit'], request_id=str(uuid.uuid4()))
        self.client.call('session.integration.merge', request)
        (workspace / 'more.txt').write_text('more\n')
        reply = self.stage(session, [ident('more.txt')])
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'merging'), reply)
        deadline = time.monotonic() + 30
        while self.client.call('session.integration.status', {'request_id': request['request_id']})['state'] in ('requested', 'merging'):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        self.assertEqual(self.stage(session, [ident('more.txt')])['changed'], 1)

    def test_identity_missing_and_the_login_environment(self):
        client, project, home = self.login_runtime('export PATH="$HOME/tools:$PATH"\n')
        repo = Path(next(p for p in client.call('snapshot')['projects'] if p['id'] == project)['path'])
        tools = home / 'tools'
        tools.mkdir()
        marker = self.root / 'tool-ran'
        (tools / 'gp1-hook-tool').write_text(f'#!/bin/sh\necho hook tool found\ntouch "{marker}"\n')
        (tools / 'gp1-hook-tool').chmod(0o755)
        hooks = home / 'hooks'
        hooks.mkdir()
        (hooks / 'pre-commit').write_text('#!/bin/sh\ngp1-hook-tool\n')
        (hooks / 'pre-commit').chmod(0o755)
        for key, value in [('core.hooksPath', str(hooks)), ('commit.gpgsign', 'false')]:
            subprocess.run(['/usr/bin/git', '-C', str(repo), 'config', key, value], check=True)
        session, workspace = self.task(client=client, project=project)
        (workspace / 'feature.txt').write_text('feature\n')
        self.assertEqual(self.stage(session, [ident('feature.txt')], client=client)['changed'], 1)
        # No name or email in the private home or the repository.
        reply = self.commit(session, 'Who am I', client=client)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'identity_missing'), reply)
        self.assertIn('git config --global user.name', reply['detail'])
        self.assertFalse(marker.exists())
        for key, value in [('user.name', 'Login Tests'), ('user.email', 'login@example.invalid')]:
            subprocess.run(['/usr/bin/git', '-C', str(repo), 'config', key, value], check=True)
        reply = self.commit(session, 'With identity', client=client)
        self.assertEqual(reply['result'], 'ok', reply)
        self.assertIn('hook tool found', reply['output'], 'found on the login profile\'s PATH only')
        self.assertTrue(marker.exists())


if __name__ == '__main__':
    unittest.main()
