#!/usr/bin/env python3
"""G13-A: read-only integration preflight against real Git repositories and ISO workspaces.
No installed agent runs; fixtures are disposable repositories under a private temporary directory.
"""
import base64
import errno
import hashlib
import json
import sqlite3
import os
from pathlib import Path
import shlex
import subprocess
import sys
import threading
import time
import unittest
import uuid

import test_runtime as runtime

QUIET = dict(os.environ, GIT_OPTIONAL_LOCKS='0')


class IntegrationPreflightTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def start(self, command='sleep 120'):
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project,
            title='Integration preflight demo fixture', provider='Shell', program='/bin/sh', args=['-c', command]))
        return self.wait_state(session['id'], {'running'})

    def run_git(self, path, *args, env=None):
        return subprocess.check_output(['/usr/bin/git', '-C', str(path), *args], stderr=subprocess.STDOUT, env=env)

    def commit(self, path, files, message='fixture change', remove=()):
        for name, content in files.items():
            target = Path(os.fsdecode(os.path.join(os.fsencode(str(path)), name if isinstance(name, bytes) else os.fsencode(name))))
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content if isinstance(content, bytes) else content.encode())
        for name in remove:
            self.run_git(path, 'rm', '-q', name)
        self.run_git(path, 'add', '-A')
        self.run_git(path, 'commit', '-qm', message)

    def preflight(self, session, **params):
        return self.client.call('session.integration.preflight', dict(id=session['id'], **params))

    def observed_state(self, *paths):
        """Refs, index bytes and porcelain status; index hashes are read before status runs."""
        record = [self.run_git(self.repo, 'for-each-ref', '--format=%(refname) %(objectname)')]
        for path in paths:
            index = Path(self.run_git(path, 'rev-parse', '--path-format=absolute', '--git-path', 'index').decode().strip())
            record.append(hashlib.sha256(index.read_bytes()).hexdigest())
            record.append(self.run_git(path, 'rev-parse', 'HEAD'))
        for path in paths:
            record.append(self.run_git(path, 'status', '--porcelain=v2', '-z', '--untracked-files=all', env=QUIET))
        return record

    def test_clean_merge_changes_no_ref_index_or_worktree(self):
        self.assertIn('integration_preflight_v1', self.client.call('hello')['capabilities'])
        session = self.start()
        workspace = Path(session['workspace'])
        self.commit(workspace, {'feature.txt': 'agent work\n'})
        self.commit(self.repo, {'other.txt': 'main work\n'})
        before = self.observed_state(self.repo, workspace)
        result = self.preflight(session)
        self.assertEqual(self.observed_state(self.repo, workspace), before)
        self.assertEqual(result['result'], 'clean', result)
        self.assertEqual(result['target_ref'], 'refs/heads/main')
        self.assertEqual(result['target_commit'], self.git('rev-parse', 'main'))
        self.assertEqual(result['source_ref'], 'refs/heads/' + session['branch'])
        self.assertEqual(result['source_commit'], self.run_git(workspace, 'rev-parse', 'HEAD').decode().strip())
        self.assertEqual(result['base_commit'], session['base_commit'])
        self.assertEqual(result['merge_base'], session['base_commit'])
        self.assertEqual(result['target_checkout'], 'project_root')
        self.assertEqual(result['excluded_uncommitted'], 0)
        self.assertTrue(result['workspace_on_session_branch'])
        self.assertEqual(result['conflicts'], [])
        # The session and its creation baseline are untouched.
        state = self.state(session['id'])
        self.assertEqual((state['state'], state['base_commit']), ('running', session['base_commit']))
        # A later review exposes the moved session branch that the app labels against this result.
        self.commit(workspace, {'later.txt': 'agent\n'})
        changes = self.client.call('session.changes', {'id': session['id']})
        self.assertNotEqual(changes['head_commit'], result['source_commit'])
        self.assertGreater(changes['observed_at'], result['observed_at'])

    def test_content_modify_delete_and_binary_conflicts_report_types(self):
        (self.repo/'delete-me.txt').write_text('base\n')
        (self.repo/'image.bin').write_bytes(b'\0base\0')
        self.run_git(self.repo, 'add', '-A'); self.run_git(self.repo, 'commit', '-qm', 'more fixture files')
        session = self.start()
        workspace = Path(session['workspace'])
        self.commit(workspace, {'README.md': 'agent\n', 'delete-me.txt': 'agent edit\n', 'image.bin': b'\0agent\0'})
        self.commit(self.repo, {'README.md': 'main\n', 'image.bin': b'\0main\0'}, remove=['delete-me.txt'])
        before = self.observed_state(self.repo, workspace)
        result = self.preflight(session)
        self.assertEqual(self.observed_state(self.repo, workspace), before)
        self.assertEqual(result['result'], 'conflicts', result)
        kinds = {c['path']: c['kinds'] for c in result['conflicts']}
        self.assertEqual(set(kinds), {'README.md', 'delete-me.txt', 'image.bin'})
        self.assertIn('contents', kinds['README.md'])
        self.assertIn('modify/delete', kinds['delete-me.txt'])
        self.assertTrue(kinds['image.bin'], kinds)
        for conflict in result['conflicts']:
            self.assertEqual(base64.b64decode(conflict['id']), conflict['path'].encode())
        self.assertFalse(result['conflicts_truncated'])

    def plumbing_commit(self, parent, raw_name, content):
        """APFS rejects non-UTF-8 names on disk; Git trees do not. Build the commit without a checkout."""
        blob = subprocess.run(['/usr/bin/git', '-C', str(self.repo), 'hash-object', '-w', '--stdin'],
                              input=content, capture_output=True, check=True).stdout.strip()
        entries = self.run_git(self.repo, 'ls-tree', '-z', parent) + b'100644 blob ' + blob + b'\t' + raw_name + b'\0'
        tree = subprocess.run(['/usr/bin/git', '-C', str(self.repo), 'mktree', '-z'],
                              input=entries, capture_output=True, check=True).stdout.strip().decode()
        return self.run_git(self.repo, 'commit-tree', tree, '-p', parent, '-m', 'plumbing fixture').decode().strip()

    def test_non_utf8_conflict_path_keeps_raw_identity(self):
        raw = b'caf\xe9.txt'
        session = self.start()
        source = self.plumbing_commit(session['base_commit'], raw, b'agent\n')
        self.git('update-ref', 'refs/heads/' + session['branch'], source)
        self.git('update-ref', 'refs/heads/plumbing-target', self.plumbing_commit(session['base_commit'], raw, b'main\n'))
        result = self.preflight(session, target_ref='plumbing-target')
        self.assertEqual(result['result'], 'conflicts', result)
        self.assertEqual([base64.b64decode(c['id']) for c in result['conflicts']], [raw])

    def test_no_commits_up_to_date_and_uncommitted_work_is_excluded(self):
        session = self.start()
        workspace = Path(session['workspace'])
        (workspace/'README.md').write_text('uncommitted edit\n')
        (workspace/'scratch.txt').write_text('untracked\n')
        result = self.preflight(session)
        self.assertEqual(result['result'], 'no_commits', result)
        self.assertEqual(result['excluded_uncommitted'], 2)
        self.run_git(workspace, 'add', 'README.md'); self.run_git(workspace, 'commit', '-qm', 'agent commit')
        self.git('merge', '-q', '--ff-only', session['branch'])
        result = self.preflight(session)
        self.assertEqual(result['result'], 'up_to_date', result)
        self.assertEqual(result['excluded_uncommitted'], 1)

    def test_target_validation_and_unavailable_reasons(self):
        session = self.start()
        self.commit(Path(session['workspace']), {'feature.txt': 'agent\n'})
        self.assertEqual(self.preflight(session, target_ref='missing-branch')['reason'], 'target_missing')
        self.assertEqual(self.preflight(session, target_ref=session['branch'])['reason'], 'target_is_session_branch')
        for invalid in ['refs/remotes/origin/main', 'refs/tags/v1', 'a..b', '-x', 'bad\nname']:
            self.assertIn('target', self.client.call('session.integration.preflight',
                dict(id=session['id'], target_ref=invalid), error=True).lower())
        self.assertIn('unknown field', self.client.call('session.integration.preflight',
            dict(id=session['id'], force=True), error=True))
        self.git('branch', 'release')
        explicit = self.preflight(session, target_ref='refs/heads/release')
        self.assertEqual((explicit['result'], explicit['target_ref'], explicit['target_checkout']), ('clean', 'refs/heads/release', 'none'))
        self.git('checkout', '-q', '--detach')
        detached = self.preflight(session)
        self.assertEqual((detached['result'], detached['reason'], detached['target_ref']), ('unavailable', 'target_detached', None))

    def test_target_checkout_locations_include_linked_and_agent_worktrees(self):
        first = self.start()
        second = self.start()
        self.commit(Path(first['workspace']), {'first.txt': 'agent\n'})
        linked = self.root/'linked worktree'
        self.git('worktree', 'add', '-q', '-b', 'linked-target', str(linked))
        self.assertEqual(self.preflight(first, target_ref='linked-target')['target_checkout'], 'linked_worktree')
        agent = self.preflight(first, target_ref=second['branch'])
        self.assertEqual((agent['result'], agent['target_checkout']), ('clean', 'atlas_workspace'))

    def test_off_branch_workspace_is_reported(self):
        session = self.start()
        workspace = Path(session['workspace'])
        self.commit(workspace, {'feature.txt': 'agent\n'})
        self.run_git(workspace, 'checkout', '-q', '-b', 'agent-side-branch')
        result = self.preflight(session)
        self.assertFalse(result['workspace_on_session_branch'])
        self.assertEqual(result['result'], 'clean')

    def test_filtered_content_and_custom_merge_drivers_are_unavailable_and_never_run(self):
        marker = self.root/'driver-ran'
        self.git('config', 'filter.fixture.clean', f'touch {marker}; cat')
        self.git('config', 'filter.fixture.smudge', 'cat')
        self.commit(self.repo, {'.gitattributes': '*.dat filter=fixture\n', 'value.dat': 'base\n'}, 'filter fixture')
        session = self.start()
        if marker.exists():
            marker.unlink()  # Workspace checkout may legitimately run the user's own filter.
        self.commit(Path(session['workspace']), {'value.dat': 'agent\n'})
        self.commit(self.repo, {'other.txt': 'main\n'})
        marker.unlink(missing_ok=True)
        result = self.preflight(session)
        self.assertEqual((result['result'], result['reason']), ('unavailable', 'filtered_content'), result)
        self.assertFalse(marker.exists(), 'preflight ran a configured clean filter')
        self.git('config', '--unset', 'filter.fixture.clean')
        self.git('config', 'merge.fixture.driver', f'touch {marker}; false')
        self.commit(self.repo, {'.gitattributes': '*.txt merge=fixture\n'}, 'driver fixture')
        result = self.preflight(session)
        self.assertEqual((result['result'], result['reason']), ('unavailable', 'merge_driver_configured'), result)
        self.assertFalse(marker.exists(), 'preflight ran a configured merge driver')

    def test_live_shell_identity_unsent_input_and_baseline_survive_preflight(self):
        command = "marker=retained; printf 'PID:%s:%s\\n' \"$$\" \"$marker\"; while IFS= read -r line; do eval \"$line\"; done"
        shell = self.start(command)
        agent = self.start()
        self.commit(Path(agent['workspace']), {'README.md': 'agent\n'})
        self.commit(self.repo, {'README.md': 'main\n'})
        deadline = time.monotonic() + 5
        while b'PID:' not in self.output(shell['id']) and time.monotonic() < deadline:
            time.sleep(.02)
        pid = self.output(shell['id']).split(b'PID:')[1].split(b':')[0]
        partial = b"printf 'UNSENT:%s:%s\\n' \"$$\" \"$marker\""
        self.client.call('session.input', {'id': shell['id'], 'data': base64.b64encode(partial).decode()})
        for _ in range(3):
            self.assertEqual(self.preflight(agent)['result'], 'conflicts')
            self.preflight(shell)
        self.client.call('session.input', {'id': shell['id'], 'data': base64.b64encode(b'\n').decode()})
        deadline = time.monotonic() + 3
        while b'UNSENT:' + pid + b':retained' not in self.output(shell['id']) and time.monotonic() < deadline:
            time.sleep(.02)
        self.assertIn(b'UNSENT:' + pid + b':retained', self.output(shell['id']))
        for session in (shell, agent):
            state = self.state(session['id'])
            for field in ['id', 'workspace', 'branch', 'base_commit']:
                self.assertEqual(state[field], session[field])
            self.assertEqual(state['state'], 'running')

    def test_refs_resolve_exactly_without_dwim(self):
        """`rev-parse refs/heads/x` falls back to refs/remotes/refs/heads/x and similar; preflight must not."""
        session = self.start()
        workspace = Path(session['workspace'])
        self.commit(workspace, {'feature.txt': 'agent\n'})
        main = self.git('rev-parse', 'main')
        self.git('update-ref', 'refs/remotes/refs/heads/remote-only', main)
        self.git('update-ref', 'refs/tags/refs/heads/tag-only', main)
        self.git('update-ref', 'refs/heads/prefix/child', main)
        for name in ['remote-only', 'tag-only', 'prefix']:
            result = self.preflight(session, target_ref=name)
            self.assertEqual((result['result'], result['reason'], result['target_commit']),
                             ('unavailable', 'target_missing', None), result)
        source = self.run_git(workspace, 'rev-parse', 'HEAD').decode().strip()
        self.run_git(workspace, 'checkout', '-q', '-b', 'agent-side-branch')
        self.git('update-ref', 'refs/tags/refs/heads/' + session['branch'], source)
        self.git('update-ref', '-d', 'refs/heads/' + session['branch'])
        result = self.preflight(session)
        self.assertEqual((result['result'], result['reason'], result['source_commit']),
                         ('unavailable', 'source_missing', None), result)

    def test_deleted_checked_out_session_branch_is_source_missing(self):
        """G13A-R4: the workspace HEAD no longer resolves; report the missing source, not a Git error."""
        session = self.start()
        workspace = Path(session['workspace'])
        self.commit(workspace, {'feature.txt': 'agent\n'})
        (workspace/'scratch.txt').write_text('untracked\n')
        self.git('update-ref', '-d', 'refs/heads/' + session['branch'])
        before = self.observed_state(self.repo)
        result = self.preflight(session)
        self.assertEqual(self.observed_state(self.repo), before)
        self.assertEqual((result['result'], result['reason'], result['source_commit'], result['excluded_uncommitted'],
                          result['workspace_on_session_branch']), ('unavailable', 'source_missing', None, None, True), result)
        self.assertEqual(self.state(session['id'])['base_commit'], session['base_commit'])

    def test_default_target_must_be_a_local_branch(self):
        session = self.start()
        self.commit(Path(session['workspace']), {'feature.txt': 'agent\n'})
        main = self.git('rev-parse', 'main')
        for ref in ['refs/remotes/origin/main', 'refs/tags/v1']:
            self.git('update-ref', ref, main)
            self.git('symbolic-ref', 'HEAD', ref)
            result = self.preflight(session)
            self.assertEqual((result['result'], result['reason'], result['target_ref'], result['target_commit']),
                             ('unavailable', 'target_not_local_branch', ref, None), result)
        self.git('symbolic-ref', 'HEAD', 'refs/heads/main')
        self.assertEqual(self.preflight(session)['result'], 'clean')

    def test_conflict_listing_is_bounded_in_bytes(self):
        """Control characters expand sixfold in JSON; 500 long names must not exceed the app's review budget."""
        session = self.start()
        base = session['base_commit']
        names = [b'\x01' * 2000 + b'%03d' % n for n in range(450)]
        def side(content):
            entries = self.run_git(self.repo, 'ls-tree', '-z', base)
            blob = subprocess.run(['/usr/bin/git', '-C', str(self.repo), 'hash-object', '-w', '--stdin'],
                                  input=content, capture_output=True, check=True).stdout.strip()
            for name in names:
                entries += b'100644 blob ' + blob + b'\t' + name + b'\0'
            tree = subprocess.run(['/usr/bin/git', '-C', str(self.repo), 'mktree', '-z'],
                                  input=entries, capture_output=True, check=True).stdout.strip().decode()
            return self.run_git(self.repo, 'commit-tree', tree, '-p', base, '-m', 'plumbing fixture').decode().strip()
        self.git('update-ref', 'refs/heads/' + session['branch'], side(b'agent\n'))
        self.git('update-ref', 'refs/heads/bytes-target', side(b'main\n'))
        result = self.preflight(session, target_ref='bytes-target')
        self.assertEqual(result['result'], 'conflicts')
        encoded = len(json.dumps(result, ensure_ascii=False, separators=(',', ':')).encode())
        self.assertLessEqual(encoded, 2 * 1024 * 1024, f'{len(result["conflicts"])} entries, {encoded} bytes')
        self.assertTrue(result['conflicts_truncated'])
        self.assertTrue(0 < len(result['conflicts']) < len(names))
        for conflict in result['conflicts']:
            self.assertIn(base64.b64decode(conflict['id']), names)

    def preflight_while_merge_tree_waits(self, session, move):
        """Deterministic `stale` race without production hooks: the shared info/attributes file is a
        FIFO, so each Git reader blocks until this writer opens it. Other readers get EOF at once;
        while merge-tree waits, `move` changes a ref, then merge-tree continues."""
        fifo = Path(self.run_git(self.repo, 'rev-parse', '--path-format=absolute', '--git-common-dir').decode().strip())/'info'/'attributes'
        self.assertFalse(fifo.exists())
        fifo.parent.mkdir(exist_ok=True)
        os.mkfifo(fifo)
        outcome, moved = {}, []
        def call():
            try:
                outcome['result'] = self.preflight(session)
            except BaseException as error:  # Reported by the main thread.
                outcome['error'] = error
        thread = threading.Thread(target=call)
        thread.start()
        try:
            deadline = time.monotonic() + 20
            while thread.is_alive() and time.monotonic() < deadline:
                try:
                    fd = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
                except OSError as error:
                    if error.errno != errno.ENXIO:
                        raise
                    time.sleep(.005)
                    continue
                try:
                    # A reader blocked in open() has no descriptor for lsof to report. Any merge-tree
                    # for this project runs after the initial ref reads and before the final ones.
                    if not moved:
                        commands = subprocess.run(['/bin/ps', '-axo', 'command='], capture_output=True, check=True).stdout.splitlines()
                        if any(b' merge-tree ' in command and os.fsencode(str(self.repo)) in command for command in commands):
                            move()
                            moved.append(True)
                finally:
                    os.close(fd)
            thread.join(timeout=5)
        finally:
            fifo.unlink()
        self.assertTrue(moved, 'merge-tree never read the attributes FIFO')
        if 'error' in outcome:
            raise outcome['error']
        return outcome['result']

    def test_branch_moving_during_merge_tree_reports_stale(self):
        session = self.start()
        workspace = Path(session['workspace'])
        self.commit(workspace, {'README.md': 'agent\n'})
        self.commit(self.repo, {'README.md': 'main\n'})
        source = self.run_git(workspace, 'rev-parse', 'HEAD').decode().strip()
        target = self.git('rev-parse', 'main')
        moved_target = self.git('commit-tree', 'main^{tree}', '-p', 'main', '-m', 'target moved')
        result = self.preflight_while_merge_tree_waits(session, lambda: self.git('update-ref', 'refs/heads/main', moved_target, target))
        self.assertEqual((result['result'], result['source_commit'], result['target_commit'], result['conflicts'], result['conflicts_truncated']),
                         ('stale', source, target, [], False), result)
        moved_source = self.git('commit-tree', source + '^{tree}', '-p', source, '-m', 'source moved')
        branch = 'refs/heads/' + session['branch']
        result = self.preflight_while_merge_tree_waits(session, lambda: self.git('update-ref', branch, moved_source, source))
        self.assertEqual((result['result'], result['source_commit'], result['target_commit']), ('stale', source, moved_target), result)
        settled = self.preflight(session)
        self.assertEqual((settled['result'], settled['source_commit'], settled['target_commit']), ('conflicts', moved_source, moved_target))

    def test_ended_session_and_preparing_rules(self):
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project,
            title='Integration preflight demo fixture', provider='Shell', program='/bin/sh',
            args=['-c', '/usr/bin/git -c user.name=F -c user.email=f@example.invalid commit -q --allow-empty -m done']))
        ended = self.wait_state(session['id'], {'exited'})
        result = self.preflight(ended)
        self.assertEqual(result['result'], 'clean', result)
        self.assertIn('not found', self.client.call('session.integration.preflight',
            dict(id=str(uuid.uuid4())), error=True).lower().replace('no rows', 'not found'))



class IntegrationMergeTests(unittest.TestCase):
    """G13-B: explicit merge with the repository's hooks, journaled for crash recovery."""
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    start = IntegrationPreflightTests.start
    run_git = IntegrationPreflightTests.run_git
    commit = IntegrationPreflightTests.commit
    preflight = IntegrationPreflightTests.preflight
    observed_state = IntegrationPreflightTests.observed_state
    HOOKS = ['pre-merge-commit', 'prepare-commit-msg', 'commit-msg', 'post-merge']

    def hook(self, name, body=''):
        path = self.repo/'.git'/'hooks'/name
        path.write_text(f'#!/bin/sh\necho {name} >> "{self.root}/hooks.log"\n{body}\n')
        path.chmod(0o755)

    def hook_log(self):
        log = self.root/'hooks.log'
        return log.read_text().split() if log.exists() else []

    def agent_with_work(self):
        session = self.start()
        workspace = Path(session['workspace'])
        self.commit(workspace, {'feature.txt': 'agent\n'})
        self.commit(self.repo, {'other.txt': 'main\n'})
        return session, workspace

    def request(self, session, check=None, **overrides):
        check = check or self.preflight(session)
        params = dict(id=session['id'], target_ref=check['target_ref'], expected_source=check['source_commit'],
                      expected_target=check['target_commit'], request_id=str(uuid.uuid4()))
        params.update(overrides)
        return params

    def wait_merge(self, request_id, timeout=60):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            row = self.client.call('session.integration.status', {'request_id': request_id})
            if row['state'] not in ('requested', 'merging'):
                return row
            time.sleep(.05)
        self.fail(f'merge did not settle: {row}')

    def merge(self, params):
        started = self.client.call('session.integration.merge', params)
        self.assertEqual(started['request_id'], params['request_id'])
        return self.wait_merge(params['request_id'])

    def locked_worktrees(self):
        listing = self.git('worktree', 'list', '--porcelain').split('\n\n')
        return sorted(block.splitlines()[0] for block in listing if '\nlocked' in block)

    def test_merge_runs_hooks_in_order_and_is_idempotent(self):
        self.assertIn('integration_merge_v1', self.client.call('hello')['capabilities'])
        session, workspace = self.agent_with_work()
        locked = self.locked_worktrees()
        self.assertIn('worktree ' + str(workspace), locked)
        for name in self.HOOKS:
            self.hook(name)
        # PL24: the merge commit names the task as the user named it.
        self.client.call('session.rename', {'id': session['id'], 'title': 'Fix the login bug'})
        check = self.preflight(session)
        self.assertEqual((check['result'], check['target_worktree']), ('clean', str(self.repo)))
        params = self.request(session, check)
        row = self.merge(params)
        self.assertEqual((row['state'], row['reason'], row['skip_hooks']), ('completed', None, False), row)
        self.assertEqual(self.hook_log(), self.HOOKS)
        tip = self.git('rev-parse', 'main')
        self.assertEqual(row['result_commit'], tip)
        self.assertEqual(self.git('rev-list', '--parents', '-n', '1', tip).split()[1:],
                         [check['target_commit'], check['source_commit']])
        self.assertTrue(row['tree_matches_preflight'], row)
        self.assertEqual(row['worktree'], str(self.repo))
        self.assertEqual(self.git('status', '--porcelain'), '')
        message = self.git('log', '-1', '--format=%B')
        self.assertTrue(message.startswith('Merge Noon task "Fix the login bug" into main\n'), message)
        self.assertIn(f'Noon-Task: {session["id"]}', message)
        self.assertIn(f'Noon-Source: {check["source_commit"]}', message)
        self.assertNotIn('Atlas', message)
        # The integrated session keeps its workspace, branch, ISO lock, record and baseline.
        self.assertTrue((workspace/'feature.txt').exists())
        self.assertEqual(self.git('rev-parse', 'refs/heads/' + session['branch']), check['source_commit'])
        self.assertEqual(self.locked_worktrees(), locked)
        state = self.state(session['id'])
        for field in ['id', 'workspace', 'branch', 'base_commit', 'state']:
            self.assertEqual(state[field], session[field])
        # Snapshot exposes the attempt without its output; a repeated request returns it.
        listed = [r for r in self.client.call('snapshot')['integrations'] if r['request_id'] == params['request_id']]
        self.assertEqual((len(listed), listed[0]['state'], 'output' in listed[0]), (1, 'completed', False))
        self.assertEqual(self.client.call('snapshot')['integrated'],
                         [{'session_id': session['id'], 'target_ref': 'refs/heads/main'}])
        again = self.client.call('session.integration.merge', params)
        self.assertEqual((again['state'], again['result_commit']), ('completed', tip))
        self.assertEqual(self.hook_log(), self.HOOKS, 'a repeated request ran the merge again')
        self.assertEqual(self.git('rev-parse', 'main'), tip)
        self.assertIn('different merge', self.client.call('session.integration.merge',
            dict(params, skip_hooks=True), error=True))

    def test_skip_hooks_skips_only_verification_hooks(self):
        session, _ = self.agent_with_work()
        for name in self.HOOKS:
            self.hook(name, 'exit 1' if name in ('pre-merge-commit', 'commit-msg') else '')
        row = self.merge(self.request(session, skip_hooks=True))
        self.assertEqual((row['state'], row['skip_hooks']), ('completed', True), row)
        self.assertEqual(self.hook_log(), ['prepare-commit-msg', 'post-merge'])

    def test_failing_hooks_restore_the_target_and_show_output(self):
        session, _ = self.agent_with_work()
        for name in ['pre-merge-commit', 'commit-msg']:
            for other in self.HOOKS:
                (self.repo/'.git'/'hooks'/other).unlink(missing_ok=True)
            self.hook(name, f'echo "{name} fixture refused" >&2; exit 1')
            before = self.observed_state(self.repo)
            row = self.merge(self.request(session))
            self.assertEqual((row['state'], row['reason']), ('failed', 'merge_failed'), row)
            self.assertIn(f'{name} fixture refused', row['output'])
            self.assertEqual(len(row['output_sha256']), 64)
            self.assertEqual(self.observed_state(self.repo), before)
            self.assertFalse((self.repo/'.git'/'MERGE_HEAD').exists())
            self.assertIsNone(row['result_commit'])

    def test_refusals_change_nothing(self):
        session, workspace = self.agent_with_work()
        other = self.start()
        self.hook('pre-merge-commit')
        def refused(params, reason):
            before = self.observed_state(self.repo)
            files = {p: p.read_bytes() for p in self.repo.iterdir() if p.is_file()}
            row = self.merge(params)
            self.assertEqual((row['state'], row['reason']), ('rejected', reason), row)
            self.assertEqual(self.observed_state(self.repo), before)
            self.assertEqual({p: p.read_bytes() for p in self.repo.iterdir() if p.is_file()}, files)
            return row
        # Not checked out anywhere.
        self.git('branch', 'release', 'main')
        row = refused(self.request(session, self.preflight(session, target_ref='release')), 'target_not_checked_out')
        self.assertIn('Check out release', row['detail'])
        # Checked out in another agent's workspace.
        refused(self.request(session, self.preflight(session, target_ref=other['branch'])), 'target_in_agent_workspace')
        # The target moved after confirmation.
        stale = self.request(session)
        self.commit(self.repo, {'later.txt': 'main later\n'})
        refused(stale, 'target_moved')
        # The session branch moved after confirmation.
        stale = self.request(session)
        self.commit(workspace, {'feature.txt': 'agent later\n'})
        refused(stale, 'source_moved')
        # A dirty target worktree.
        (self.repo/'README.md').write_text('uncommitted user edit\n')
        row = refused(self.request(session), 'worktree_dirty')
        self.assertEqual((self.repo/'README.md').read_text(), 'uncommitted user edit\n')
        self.run_git(self.repo, 'checkout', '--', 'README.md')
        # A conflicting check blocks merging.
        self.commit(workspace, {'README.md': 'agent\n'})
        self.commit(self.repo, {'README.md': 'main\n'})
        check = self.preflight(session)
        self.assertEqual(check['result'], 'conflicts')
        row = refused(self.request(session, check), 'not_clean')
        self.assertIn('conflicts', row['detail'])
        self.assertEqual(self.hook_log(), [], 'a refused merge ran a hook')
        # Malformed requests are rejected before journaling.
        for bad in [dict(request_id='not-a-uuid'), dict(expected_source='abc'), dict(target_ref='refs/tags/v1')]:
            self.client.call('session.integration.merge', dict(self.request(session, check), **bad), error=True)

    def test_merge_never_replaces_an_untracked_or_ignored_file(self):
        """An agent's commit of a path the user keeps ignored (`.env`) would make Git's
        merge replace the user's file silently; the check names it and the merge refuses."""
        self.commit(self.repo, {'.gitignore': '.env\nsecrets/\n'}, 'ignore fixture')
        session = self.start()
        workspace = Path(session['workspace'])
        self.run_git(workspace, 'config', 'core.ignorecase', 'true')
        (workspace/'.env').write_text('SECRET=placeholder\n')
        (workspace/'secrets').write_text('agent file where the user has a folder\n')
        self.run_git(workspace, 'add', '-f', '.env', 'secrets')
        self.run_git(workspace, 'commit', '-qm', 'agent adds ignored paths')
        self.commit(self.repo, {'other.txt': 'main\n'})
        (self.repo/'.env').write_text('SECRET=user-real-key\n')
        (self.repo/'secrets').mkdir()
        (self.repo/'secrets'/'key').write_text('user key\n')
        check = self.preflight(session)
        self.assertEqual((check['result'], check['reason']), ('unavailable', 'untracked_in_target'), check)
        self.assertEqual(sorted(check['target_untracked']), ['.env', 'secrets'])
        before = self.observed_state(self.repo)
        row = self.merge(self.request(session, dict(check, result='clean')))
        self.assertEqual((row['state'], row['reason']), ('rejected', 'untracked_in_target'), row)
        self.assertIn('Move it aside', row['detail'])
        self.assertEqual(self.observed_state(self.repo), before)
        self.assertEqual((self.repo/'.env').read_text(), 'SECRET=user-real-key\n')
        self.assertEqual((self.repo/'secrets'/'key').read_text(), 'user key\n')
        # A parent the agent adds a file under, where the user keeps an ignored file.
        (self.repo/'secrets'/'key').unlink()
        (self.repo/'secrets').rmdir()
        self.run_git(workspace, 'rm', '-q', 'secrets')
        (workspace/'secrets').mkdir()
        (workspace/'secrets'/'key').write_text('agent\n')
        self.run_git(workspace, 'add', '-f', 'secrets/key')
        self.run_git(workspace, 'commit', '-qm', 'agent turns secrets into a folder')
        (self.repo/'.env').unlink()
        (self.repo/'secrets').write_text('user file\n')
        check = self.preflight(session)
        self.assertEqual((check['reason'], check['target_untracked']), ('untracked_in_target', ['secrets']), check)
        # Moved aside: the merge goes ahead and writes the agent's files.
        (self.repo/'secrets').unlink()
        check = self.preflight(session)
        self.assertEqual(check['result'], 'clean', check)
        row = self.merge(self.request(session, check))
        self.assertEqual(row['state'], 'completed', row)
        self.assertEqual((self.repo/'.env').read_text(), 'SECRET=placeholder\n')
        # A path the target tracks under another case is Git's to handle, not untracked.
        session = self.start()
        workspace = Path(session['workspace'])
        self.run_git(workspace, 'mv', 'README.md', 'tmp.md')
        self.run_git(workspace, 'mv', 'tmp.md', 'Readme.md')
        self.run_git(workspace, 'commit', '-qm', 'agent renames by case')
        self.commit(self.repo, {'other.txt': 'main again\n'})
        check = self.preflight(session)
        self.assertNotEqual(check['reason'], 'untracked_in_target', check)

    def test_merge_never_replaces_a_tracked_folder_holding_untracked_files(self):
        """A folder the target tracks, replaced by a file in the agent's commits: Git
        deletes the user's ignored files inside it silently."""
        self.commit(self.repo, {'.gitignore': '.env\n', 'foo/a.txt': 'tracked\n', 'Src/a.c': 'int a;\n'}, 'folders')
        session = self.start()
        workspace = Path(session['workspace'])
        self.run_git(workspace, 'rm', '-rq', 'foo')
        (workspace/'foo').write_text('agent file\n')
        self.run_git(workspace, 'add', 'foo')
        self.run_git(workspace, 'commit', '-qm', 'agent replaces a folder with a file')
        self.commit(self.repo, {'other.txt': 'main\n'})
        (self.repo/'foo'/'.env').write_text('SECRET=user-real-key\n')
        check = self.preflight(session)
        self.assertEqual((check['reason'], check['target_untracked']), ('untracked_in_target', ['foo/.env']), check)
        row = self.merge(self.request(session, dict(check, result='clean')))
        self.assertEqual((row['state'], row['reason']), ('rejected', 'untracked_in_target'), row)
        self.assertEqual((self.repo/'foo'/'.env').read_text(), 'SECRET=user-real-key\n')
        (self.repo/'foo'/'.env').unlink()
        self.assertEqual(self.preflight(session)['result'], 'clean')
        # A folder renamed only by case is tracked, not untracked.
        session = self.start()
        workspace = Path(session['workspace'])
        self.run_git(workspace, 'mv', 'Src', 'tmp')
        self.run_git(workspace, 'mv', 'tmp', 'src')
        self.run_git(workspace, 'commit', '-qm', 'agent renames a folder by case')
        check = self.preflight(session)
        self.assertEqual(check['result'], 'clean', check)

    def test_second_agent_keeps_process_input_and_baseline(self):
        command = "marker=retained; printf 'PID:%s:%s\\n' \"$$\" \"$marker\"; while IFS= read -r line; do eval \"$line\"; done"
        shell = self.start(command)
        shell_workspace = Path(shell['workspace'])
        (shell_workspace/'notes.txt').write_text('second agent work in progress\n')
        session, _ = self.agent_with_work()
        deadline = time.monotonic() + 5
        while b'PID:' not in self.output(shell['id']) and time.monotonic() < deadline:
            time.sleep(.02)
        pid = self.output(shell['id']).split(b'PID:')[1].split(b':')[0]
        partial = b"printf 'UNSENT:%s:%s\\n' \"$$\" \"$marker\""
        self.client.call('session.input', {'id': shell['id'], 'data': base64.b64encode(partial).decode()})
        before = (self.client.call('session.changes', {'id': shell['id']})['files'],
                  self.git('rev-parse', 'refs/heads/' + shell['branch']), (shell_workspace/'notes.txt').read_text())
        self.assertEqual(self.merge(self.request(session))['state'], 'completed')
        after = (self.client.call('session.changes', {'id': shell['id']})['files'],
                 self.git('rev-parse', 'refs/heads/' + shell['branch']), (shell_workspace/'notes.txt').read_text())
        self.assertEqual(after, before)
        self.client.call('session.input', {'id': shell['id'], 'data': base64.b64encode(b'\n').decode()})
        deadline = time.monotonic() + 3
        while b'UNSENT:' + pid + b':retained' not in self.output(shell['id']) and time.monotonic() < deadline:
            time.sleep(.02)
        self.assertIn(b'UNSENT:' + pid + b':retained', self.output(shell['id']))
        state = self.state(shell['id'])
        self.assertEqual((state['state'], state['base_commit'], state['branch']), ('running', shell['base_commit'], shell['branch']))

    def crash_and_recover(self):
        """SIGKILL the runtime mid-attempt, as a crash would, then relaunch on the same data."""
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        for stream in (self.client.process.stdin, self.client.process.stdout, self.client.process.stderr):
            stream.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')

    def blocking_hook(self, name):
        """The hook records its process group, then waits; the test kills that group."""
        self.hook(name, f'ps -o pgid= -p $$ > "{self.root}/{name}.pgid"; sleep 60')
        return self.root/f'{name}.pgid'

    def wait_for(self, path, timeout=20):
        deadline = time.monotonic() + timeout
        while not (path.exists() and path.read_text().strip()) and time.monotonic() < deadline:
            time.sleep(.02)
        self.assertTrue(path.exists(), f'{path.name} never appeared')
        return int(path.read_text().strip())

    def test_crash_before_merge_recovers_as_abandoned(self):
        session, _ = self.agent_with_work()
        self.hook('pre-merge-commit')
        import fcntl
        with open(self.repo/'.git'/'atlas-operation.lock', 'a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            params = self.request(session)
            before = self.observed_state(self.repo)
            self.assertEqual(self.client.call('session.integration.merge', params)['state'], 'requested')
            time.sleep(.3)
            self.assertEqual(self.client.call('session.integration.status', {'request_id': params['request_id']})['state'], 'requested')
            self.crash_and_recover()
        row = self.wait_merge(params['request_id'])
        self.assertEqual((row['state'], row['reason']), ('abandoned', 'interrupted_before_merge'), row)
        self.assertEqual(self.observed_state(self.repo), before)
        self.assertEqual(self.hook_log(), [])

    def test_crash_during_hook_with_merge_state_needs_attention(self):
        session, _ = self.agent_with_work()
        pgid_file = self.blocking_hook('commit-msg')
        params = self.request(session)
        tip = self.git('rev-parse', 'main')
        self.client.call('session.integration.merge', params)
        pgid = self.wait_for(pgid_file)
        self.assertTrue((self.repo/'.git'/'MERGE_HEAD').exists())
        self.assertEqual(self.client.call('session.integration.status', {'request_id': params['request_id']})['state'], 'merging')
        self.crash_and_recover_killing(pgid)
        row = self.wait_merge(params['request_id'])
        self.assertEqual((row['state'], row['reason']), ('needs_attention', 'interrupted'), row)
        self.assertIn('git merge --abort', row['detail'])
        self.assertEqual(self.git('rev-parse', 'main'), tip)
        self.assertTrue((self.repo/'.git'/'MERGE_HEAD').exists(), 'recovery aborted the merge')
        self.assertEqual(self.hook_log(), ['commit-msg'], 'recovery re-ran the merge')

    def crash_and_recover_killing(self, pgid):
        # A machine crash also ends the merge; kill its process group with the runtime.
        os.killpg(pgid, 9)
        self.crash_and_recover()

    def test_crash_after_merge_commit_recovers_as_completed(self):
        session, _ = self.agent_with_work()
        pgid_file = self.blocking_hook('post-merge')
        check = self.preflight(session)
        params = self.request(session, check)
        self.client.call('session.integration.merge', params)
        pgid = self.wait_for(pgid_file)
        merged = self.git('rev-parse', 'main')
        self.assertNotEqual(merged, check['target_commit'])
        self.crash_and_recover_killing(pgid)
        row = self.wait_merge(params['request_id'])
        self.assertEqual((row['state'], row['reason'], row['result_commit']), ('completed', 'recovered', merged), row)
        self.assertEqual(self.git('rev-parse', 'main'), merged)
        self.assertEqual(self.hook_log(), ['post-merge'], 'recovery re-ran the merge')

    def test_runtime_only_crash_waits_for_the_running_merge(self):
        """G13B-R1: a crash or quit kills the runtime, not Git. Recovery waits for the
        journaled Git process instead of classifying a merge that is still running."""
        session, _ = self.agent_with_work()
        self.hook('pre-merge-commit', f'touch "{self.root}/hook.started"; sleep 3; echo slow hook finished >&2')
        self.hook('post-merge')
        check = self.preflight(session)
        params = self.request(session, check)
        self.client.call('session.integration.merge', params)
        started = self.root/'hook.started'
        deadline = time.monotonic() + 20
        while not started.exists() and time.monotonic() < deadline:
            time.sleep(.02)
        self.assertTrue(started.exists())
        self.crash_and_recover()  # Git and the hook keep running
        self.assertEqual(self.client.call('session.integration.status', {'request_id': params['request_id']})['state'],
                         'merging', 'recovery classified a merge that was still running')
        row = self.wait_merge(params['request_id'])
        tip = self.git('rev-parse', 'main')
        self.assertEqual((row['state'], row['reason'], row['result_commit']), ('completed', 'recovered', tip), row)
        self.assertEqual(self.git('rev-list', '--parents', '-n', '1', tip).split()[1:],
                         [check['target_commit'], check['source_commit']])
        # Output was spooled, not piped: no SIGPIPE, post-merge ran, output survives.
        self.assertEqual(self.hook_log(), ['pre-merge-commit', 'post-merge'])
        self.assertIn('slow hook finished', row['output'])
        self.assertEqual(self.git('status', '--porcelain'), '')
        self.assertEqual(list((self.directory/'merges').iterdir()), [])

    def test_quit_during_merge_leaves_it_running_for_recovery(self):
        """Quitting Atlas sends a graceful shutdown. The merge keeps running, and the next
        runtime waits for it rather than classifying it mid-flight."""
        session, _ = self.agent_with_work()
        self.hook('pre-merge-commit', f'touch "{self.root}/hook.started"; sleep 3')
        self.hook('post-merge')
        check = self.preflight(session)
        params = self.request(session, check)
        self.client.call('session.integration.merge', params)
        started = self.root/'hook.started'
        deadline = time.monotonic() + 20
        while not started.exists() and time.monotonic() < deadline:
            time.sleep(.02)
        self.assertTrue(started.exists())
        self.client.close()  # the app's quit path: `shutdown`, then the runtime exits
        self.assertEqual(self.git('rev-parse', 'main'), check['target_commit'], 'the merge finished before the quit')
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        row = self.wait_merge(params['request_id'])
        tip = self.git('rev-parse', 'main')
        self.assertEqual((row['state'], row['reason'], row['result_commit']), ('completed', 'recovered', tip), row)
        self.assertEqual(self.git('rev-list', '--parents', '-n', '1', tip).split()[1:],
                         [check['target_commit'], check['source_commit']])
        self.assertEqual(self.hook_log(), ['pre-merge-commit', 'post-merge'])

    def background_output_hook(self):
        """Git exits after 56 MiB; its background hook then attempts another 24 MiB, so only
        8 MiB must arrive in the 2 s grace to reach the 64 MiB limit on a slow machine."""
        ready = self.root/'output.ready'
        producer = self.root/'output.py'
        producer.write_text('''import os, signal, sys, time
from pathlib import Path
signal.signal(signal.SIGPIPE, signal.SIG_DFL)
chunk = b'x' * (1024 * 1024)
for _ in range(56):
    os.write(1, chunk)
Path(sys.argv[1]).write_text(str(os.getpid()))
time.sleep(.5)
for _ in range(24):
    os.write(1, chunk)
    time.sleep(.01)
''')
        self.hook('post-merge', f'{shlex.quote(sys.executable)} {shlex.quote(str(producer))} {shlex.quote(str(ready))} &\n'
                  f'while [ ! -f {shlex.quote(str(ready))} ]; do sleep .01; done')
        return ready

    def assert_capped_background_output(self, request_id):
        log = self.directory/'merges'/f'{request_id}.log'
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            if log.exists():
                self.assertLessEqual(log.stat().st_size, 64 * 1024 * 1024)
            row = self.client.call('session.integration.status', {'request_id': request_id})
            if row['state'] not in ('requested', 'merging'):
                self.assertEqual(row['state'], 'completed', row)
                self.assertIn('output limit', row['detail'].lower(), row)
                self.assertTrue(row['output_truncated'])
                self.assertEqual(len(row['output_sha256']), 64)
                self.assertFalse(log.exists())
                return
            time.sleep(.02)
        self.fail('background hook output kept the merge worker occupied')

    def test_background_hook_output_is_capped_after_git_exits(self):
        session, _ = self.agent_with_work()
        self.background_output_hook()
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        self.assert_capped_background_output(params['request_id'])

    def test_background_output_collector_survives_runtime_crash(self):
        session, _ = self.agent_with_work()
        ready = self.background_output_hook()
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        self.wait_for(ready)
        self.crash_and_recover()
        self.assert_capped_background_output(params['request_id'])

    def test_recovery_reports_unwritable_operation_lock_and_releases_merge_worker(self):
        session, _ = self.agent_with_work()
        pgid_file = self.blocking_hook('post-merge')
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        pgid = self.wait_for(pgid_file)
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        os.killpg(pgid, 9)
        self.client.close()
        lock = self.repo/'.git'/'atlas-operation.lock'
        lock.chmod(0o400)
        try:
            self.client = runtime.Client(self.directory)
            self.client.call('hello')
            row = self.wait_merge(params['request_id'], timeout=12)
            self.assertEqual((row['state'], row['reason']), ('needs_attention', 'recovery_lock_unavailable'), row)
            self.assertIn(str(lock), row['detail'])
            self.assertNotEqual(self.git('rev-parse', 'main'), params['expected_target'])
        finally:
            lock.chmod(0o600)
        # Recovery ends without guessing at Git state, and permits a fresh explicit attempt.
        self.git('merge', '--quit')
        second = self.start()
        self.commit(Path(second['workspace']), {'next.txt': 'next merge\n'})
        (self.repo/'.git/hooks/post-merge').unlink()
        self.assertEqual(self.merge(self.request(second))['state'], 'completed')

    def test_completed_recovery_reports_leftover_target_ref_lock(self):
        session, _ = self.agent_with_work()
        started = self.root/'post.started'
        held = self.root/'held.pgid'
        self.hook('reference-transaction', f'if [ "$1" = prepared ] && [ -f "{started}" ] && grep -q refs/heads/main; '
                  f'then ps -o pgid= -p $$ > "{held}"; sleep 60; fi\nexit 0')
        self.hook('post-merge', f'touch "{started}"\n/usr/bin/git update-ref refs/heads/main HEAD')
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        pgid = self.wait_for(held)
        self.crash_and_recover_killing(pgid)
        row = self.wait_merge(params['request_id'])
        lock = self.repo/'.git/refs/heads/main.lock'
        self.assertEqual(row['state'], 'completed', row)
        self.assertTrue(lock.exists())
        self.assertIn(str(lock), row['detail'])
        self.assertIn('only if no Git command is running', row['detail'])

    def test_failing_hook_diagnostic_survives_background_output_holder(self):
        """G13B-R8: closing capture after the grace keeps output the collector already read."""
        session, _ = self.agent_with_work()
        marker = self.root/'background.pid'
        diagnostic = 'HOOK REFUSED: required validation failed'
        self.hook('pre-merge-commit', f'echo "{diagnostic}" >&2; sleep 30 & echo $! > "{marker}"; exit 1')
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        background = self.wait_for(marker)
        try:
            row = self.wait_merge(params['request_id'])
        finally:
            os.kill(background, 9)
        self.assertEqual((row['state'], row['reason']), ('failed', 'output_background_timeout'), row)
        self.assertIn(diagnostic, row['output'])
        self.assertTrue(row['output_truncated'])
        self.assertEqual(self.git('rev-parse', 'main'), params['expected_target'])

    def test_capture_cutoff_survives_a_crash_before_finalizing(self):
        """G13B-R9: the cutoff is journaled before capture closes, so recovery reports it
        even when the collector is gone and the spool is under the cap."""
        session, _ = self.agent_with_work()
        background = self.root/'background.pid'
        blocked = self.root/'fsmonitor.pgid'
        armed = self.root/'post-merge.done'
        # After the merge, the result check runs the user's `git status`, which runs this
        # fsmonitor; it holds the attempt there, after capture closed and before finalizing.
        script = self.root/'fsmonitor.sh'
        script.write_text(f'#!/bin/sh\nif [ -f "{armed}" ]; then ps -o pgid= -p $$ > "{blocked}"; sleep 60; fi\nexit 1\n')
        script.chmod(0o755)
        self.git('config', 'core.fsmonitor', str(script))
        self.hook('post-merge', f'echo CAPTURE_BEFORE_CUTOFF; sleep 30 & echo $! > "{background}"; touch "{armed}"')
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        holder = self.wait_for(background)
        try:
            pgid = self.wait_for(blocked)
            with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
                state, output_pid = db.execute('SELECT state,output_pid FROM integrations WHERE request_id=?',
                                               (params['request_id'],)).fetchone()
            self.assertEqual(state, 'merging')
            self.assertNotEqual(subprocess.run(['/bin/ps', '-p', str(output_pid)], capture_output=True).returncode, 0,
                                'collector still running')
            self.crash_and_recover_killing(pgid)
            row = self.wait_merge(params['request_id'])
        finally:
            try:
                os.kill(holder, 9)
            except ProcessLookupError:
                pass
            self.git('config', '--unset', 'core.fsmonitor')
        self.assertEqual((row['state'], row['reason']), ('completed', 'recovered'), row)
        self.assertTrue(row['output_truncated'], row)
        self.assertIn('background hook', row['detail'])
        self.assertIn('CAPTURE_BEFORE_CUTOFF', row['output'])

    def test_recovery_never_recreates_a_moved_repository(self):
        """G13B-R10: after a crash, the user moved the repository. Recovery reports it and
        writes nothing at the old location."""
        session, _ = self.agent_with_work()
        pgid_file = self.blocking_hook('post-merge')
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        pgid = self.wait_for(pgid_file)
        os.killpg(pgid, 9)
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        self.client.close()
        moved = self.root/'moved-repo'
        self.repo.rename(moved)
        try:
            self.client = runtime.Client(self.directory)
            self.client.call('hello')
            row = self.wait_merge(params['request_id'])
            self.assertFalse(self.repo.exists(), 'recovery recreated the moved repository')
        finally:
            if not self.repo.exists():
                moved.rename(self.repo)
        self.assertEqual((row['state'], row['reason']), ('unknown', 'repository_missing'), row)
        self.assertIn('moved or deleted', row['detail'])
        self.assertEqual(list((self.directory/'merges').iterdir()), [])

    def test_merge_never_recreates_a_moved_repository(self):
        """G13B-R10: the repository moved between the check and the confirmed merge."""
        session, _ = self.agent_with_work()
        params = self.request(session)
        moved = self.root/'moved-repo'
        self.repo.rename(moved)
        try:
            self.assertIn('unavailable', self.client.call('session.integration.merge', params, error=True))
            self.assertEqual(self.client.call('snapshot')['integrations'], [])
            self.assertFalse(self.repo.exists(), 'the merge recreated the moved repository')
        finally:
            if not self.repo.exists():
                moved.rename(self.repo)
        self.assertEqual(self.git('rev-parse', 'main'), params['expected_target'])

    def test_unwritable_operation_lock_is_not_reported_as_busy(self):
        """G13B-R11: a permanent lock error names its cause instead of asking to retry."""
        session, _ = self.agent_with_work()
        lock = self.repo/'.git'/'atlas-operation.lock'
        lock.touch()
        lock.chmod(0o400)
        try:
            row = self.merge(self.request(session))
        finally:
            lock.chmod(0o600)
        self.assertEqual((row['state'], row['reason']), ('rejected', 'lock_unavailable'), row)
        self.assertIn(str(lock), row['detail'])
        self.assertEqual(self.hook_log(), [])

    def crash_while_requested(self, session):
        """Another holder keeps the operation lock, so the attempt stays `requested` (no Git
        runs); then the runtime crashes. Returns the attempt's parameters."""
        import fcntl
        self.hook('pre-merge-commit')
        params = self.request(session)
        with open(self.repo/'.git'/'atlas-operation.lock', 'a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertEqual(self.client.call('session.integration.merge', params)['state'], 'requested')
            time.sleep(.3)
            self.client.process.kill()
            self.client.process.wait(timeout=5)
            self.client.close()
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            self.assertEqual(db.execute('SELECT state,git_pid FROM integrations WHERE request_id=?',
                                        (params['request_id'],)).fetchone(), ('requested', None))
        return params

    def test_requested_attempt_in_a_moved_repository_recovers_as_abandoned(self):
        """G13B-R13: an attempt that never started Git is abandoned even when the repository
        has since moved, and recovery still writes nothing at the old location."""
        session, _ = self.agent_with_work()
        params = self.crash_while_requested(session)
        moved = self.root/'moved-repo'
        self.repo.rename(moved)
        try:
            self.client = runtime.Client(self.directory)
            self.client.call('hello')
            row = self.wait_merge(params['request_id'])
            self.assertFalse(self.repo.exists(), 'recovery recreated the moved repository')
        finally:
            if not self.repo.exists():
                moved.rename(self.repo)
        self.assertEqual((row['state'], row['reason']), ('abandoned', 'interrupted_before_merge'), row)
        self.assertEqual(self.hook_log(), [])
        self.assertEqual(self.git('rev-parse', 'main'), params['expected_target'])

    def test_requested_attempt_with_an_unwritable_lock_recovers_as_abandoned(self):
        """G13B-R13: a permanent lock error does not turn an attempt that never started Git
        into `needs_attention`."""
        session, _ = self.agent_with_work()
        params = self.crash_while_requested(session)
        lock = self.repo/'.git'/'atlas-operation.lock'
        lock.chmod(0o400)
        try:
            self.client = runtime.Client(self.directory)
            self.client.call('hello')
            row = self.wait_merge(params['request_id'])
        finally:
            lock.chmod(0o600)
        self.assertEqual((row['state'], row['reason']), ('abandoned', 'interrupted_before_merge'), row)
        self.assertEqual(self.hook_log(), [])

    def test_recovery_in_a_moved_repository_supervises_the_running_merge(self):
        """G13B-R10/R13 review: only the runtime crashed and the repository then moved. Recovery
        waits for the exact journaled Git, drains its collector and writes nothing at the old
        location."""
        session, _ = self.agent_with_work()
        release, started = self.root/'release', self.root/'hook-started'
        self.hook('post-merge', f'echo HOOK_BEFORE_RELEASE; : > "{started}"; '
                                f'while [ ! -e "{release}" ]; do sleep 0.05; done; echo HOOK_AFTER_RELEASE')
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        deadline = time.monotonic() + 20
        while not started.exists() and time.monotonic() < deadline:
            time.sleep(.02)
        self.assertTrue(started.exists(), 'post-merge never started')
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            git_pid, output_pid = db.execute('SELECT git_pid,output_pid FROM integrations WHERE request_id=?',
                                             (params['request_id'],)).fetchone()
        alive = lambda pid: subprocess.run(['/bin/ps', '-p', str(pid)], capture_output=True).returncode == 0
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        self.client.close()
        self.assertTrue(alive(git_pid) and alive(output_pid))
        moved = self.root/'moved-repo'
        self.repo.rename(moved)
        try:
            self.client = runtime.Client(self.directory)
            self.client.call('hello')
            time.sleep(1)
            waiting = self.client.call('session.integration.status', {'request_id': params['request_id']})
            self.assertEqual(waiting['state'], 'merging', 'recovery finalized while the journaled Git ran')
            self.assertTrue(alive(git_pid), 'recovery stopped Git before its deadline')
            release.touch()
            row = self.wait_merge(params['request_id'])
            self.assertFalse(self.repo.exists(), 'recovery recreated the moved repository')
        finally:
            if not self.repo.exists():
                moved.rename(self.repo)
        self.assertEqual((row['state'], row['reason']), ('unknown', 'repository_missing'), row)
        self.assertIn('HOOK_AFTER_RELEASE', row['output'])
        self.assertFalse(alive(git_pid) or alive(output_pid))
        self.assertEqual(list((self.directory/'merges').iterdir()), [])

    def test_clean_check_reports_a_dirty_target_worktree_read_only(self):
        """The Changes tab hides Merge… before confirmation when the target worktree has
        tracked changes; the check itself changes nothing and runs no fsmonitor."""
        session, _ = self.agent_with_work()
        self.assertIs(self.preflight(session)['target_worktree_dirty'], False)
        log = self.root/'fsmonitor.log'
        script = self.root/'fsmonitor.sh'
        script.write_text(f'#!/bin/sh\necho ran >> "{log}"\nexit 1\n')
        script.chmod(0o755)
        (self.repo/'README.md').write_text('uncommitted user edit\n')
        before = self.observed_state(self.repo)
        # The fixture's own `git status` would run fsmonitor; enable it only for the check.
        self.git('config', 'core.fsmonitor', str(script))
        check = self.preflight(session)
        self.assertFalse(log.exists(), 'the read-only check ran the repository fsmonitor program')
        self.git('config', '--unset', 'core.fsmonitor')
        self.assertEqual((check['result'], check['target_worktree_dirty']), ('clean', True))
        self.assertEqual(self.observed_state(self.repo), before)
        # Only untracked files: Git refuses to overwrite them itself, so they do not block.
        self.run_git(self.repo, 'checkout', '--', 'README.md')
        (self.repo/'scratch.txt').write_text('untracked\n')
        self.assertIs(self.preflight(session)['target_worktree_dirty'], False)
        # Not reported for results that cannot merge anyway.
        self.assertIsNone(self.preflight(session, target_ref=session['branch'])['target_worktree_dirty'])

    def test_recovery_runs_no_repository_program(self):
        """G13B-R2: startup recovery reads state with fsmonitor and filters disabled."""
        session, _ = self.agent_with_work()
        pgid_file = self.blocking_hook('commit-msg')
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        pgid = self.wait_for(pgid_file)
        log = self.root/'fsmonitor.log'
        script = self.root/'fsmonitor.sh'
        script.write_text(f'#!/bin/sh\necho ran >> "{log}"\nexit 1\n')
        script.chmod(0o755)
        self.git('config', 'core.fsmonitor', str(script))
        self.crash_and_recover_killing(pgid)
        row = self.wait_merge(params['request_id'])
        self.assertEqual((row['state'], row['reason']), ('needs_attention', 'interrupted'), row)
        self.assertFalse(log.exists(), 'startup recovery ran the repository fsmonitor program')
        self.assertTrue((self.repo/'.git'/'MERGE_HEAD').exists(), 'recovery aborted the merge')

    def test_schema_4_archive_upgrades_and_merges(self):
        archive = os.environ.get('ATLAS_PREVIOUS_INTEGRATION_RUNTIME')
        if not archive:
            self.skipTest('Set ATLAS_PREVIOUS_INTEGRATION_RUNTIME to the actual pre-G13-B runtime')
        # setUp's data is already schema 5; the archived runtime must refuse it, so start fresh.
        self.client.close()
        self.directory = self.root/'archived-state'
        original = runtime.BINARY
        try:
            runtime.BINARY = Path(archive)
            self.client = runtime.Client(self.directory)
            self.assertNotIn('integration_merge_v1', self.client.call('hello')['capabilities'])
            self.project = self.client.call('project.add', {'path': str(self.repo)})['id']
            old = self.start()
            self.commit(Path(old['workspace']), {'feature.txt': 'agent\n'})
            old_check = self.preflight(old)
            self.client.close()
        finally:
            runtime.BINARY = original
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 4)
        self.client = runtime.Client(self.directory)
        self.assertIn('integration_merge_v1', self.client.call('hello')['capabilities'])
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 5)
        restored = self.state(old['id'])
        self.assertEqual((restored['base_commit'], restored['branch']), (old['base_commit'], old['branch']))
        self.assertEqual(self.client.call('snapshot')['integrations'], [])
        self.assertIn('Add Project', self.client.call('session.integration.preflight', {'id':restored['id']}, error=True))
        self.assertEqual(self.client.call('project.add', {'path':str(self.repo)})['id'], self.project)
        self.assertEqual(self.preflight(restored)['source_commit'], old_check['source_commit'])
        self.assertEqual(self.merge(self.request(restored))['state'], 'completed')

    def test_previous_schema_5_journal_preserves_attempts_and_adds_output_identity(self):
        archive = os.environ.get('ATLAS_PREVIOUS_MERGE_FIX_RUNTIME')
        if not archive:
            self.skipTest('Set ATLAS_PREVIOUS_MERGE_FIX_RUNTIME to the actual pre-R5 runtime')
        self.client.close()
        self.directory = self.root/'previous-schema-five'
        original = runtime.BINARY
        try:
            runtime.BINARY = Path(archive)
            self.client = runtime.Client(self.directory)
            self.client.call('hello')
            self.project = self.client.call('project.add', {'path': str(self.repo)})['id']
            session, workspace = self.agent_with_work()
            old = self.merge(self.request(session))
            self.assertEqual(old['state'], 'completed')
            self.client.close()
        finally:
            runtime.BINARY = original
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            names = {r[1] for r in db.execute('PRAGMA table_info(integrations)')}
            self.assertIn('git_pid', names)
            self.assertNotIn('output_pid', names)
            self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 5)
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        preserved = self.client.call('session.integration.status', {'request_id': old['request_id']})
        self.assertEqual(preserved, old)
        self.assertEqual(self.client.call('project.add', {'path':str(self.repo)})['id'], self.project)
        self.commit(workspace, {'next.txt': 'commit after journal upgrade\n'})
        new = self.merge(self.request(self.state(session['id'])))
        self.assertEqual(new['state'], 'completed', new)
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 5)
            self.assertTrue(all(db.execute('SELECT output_pid,output_started FROM integrations WHERE request_id=?',
                                          (new['request_id'],)).fetchone()))

if __name__ == '__main__':
    unittest.main()
