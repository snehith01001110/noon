#!/usr/bin/env python3
"""A12: historical identity, refusal before side effects, and journal compatibility.
Only disposable repositories/private runtimes; fake providers record every invocation.
"""
import ctypes
import fcntl
import json
import os
import re
from pathlib import Path
import shutil
import sqlite3
import subprocess
import threading
import time
import unittest
import uuid
from contextlib import closing, contextmanager
import shlex
import sys
import signal

import test_runtime as runtime
import test_integration as integration


class RepositoryIdentityTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    start = integration.IntegrationPreflightTests.start
    run_git = integration.IntegrationPreflightTests.run_git
    commit = integration.IntegrationPreflightTests.commit
    preflight = integration.IntegrationPreflightTests.preflight
    agent_with_work = integration.IntegrationMergeTests.agent_with_work
    request = integration.IntegrationMergeTests.request
    wait_merge = integration.IntegrationMergeTests.wait_merge
    merge = integration.IntegrationMergeTests.merge

    @property
    def binding_key(self):
        return 'repository_identity:' + self.project

    @contextmanager
    def database(self):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            with db:
                yield db

    def binding(self):
        with self.database() as db:
            row = db.execute('SELECT value FROM metadata WHERE key=?', (self.binding_key,)).fetchone()
            return row[0] if row else None

    def set_binding(self, text):
        with self.database() as db:
            if text is None:
                db.execute('DELETE FROM metadata WHERE key=?', (self.binding_key,))
            else:
                db.execute('UPDATE metadata SET value=? WHERE key=?', (text, self.binding_key))

    def fake_provider(self):
        marker = self.root/'provider-invocations'
        program = self.root/'codex-fixture'
        program.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{marker}"\nexit 0\n')
        program.chmod(0o755)
        params = dict(id=str(uuid.uuid4()), project_id=self.project, title='identity probe',
                      provider='Codex', program=str(program), integration='codex_hooks')
        return marker, program, params

    def replace(self):
        retained = self.root/'retained-original'
        self.repo.rename(retained)
        shutil.copytree(retained, self.repo, symlinks=True)
        return retained

    def replace_at_once(self):
        """`replace` for a process that is looking: the folder is never missing."""
        retained = self.root/'retained-original'
        shutil.copytree(self.repo, retained, symlinks=True)
        libc, here, there = ctypes.CDLL(None, use_errno=True), os.fsencode(self.repo), os.fsencode(retained)
        if sys.platform == 'darwin':
            failed = libc.renamex_np(here, there, 2)  # RENAME_SWAP
        else:
            failed = libc.renameat2(-100, here, -100, there, 2)  # AT_FDCWD, RENAME_EXCHANGE
        if failed: raise OSError(ctypes.get_errno(), 'swapping the folders')
        return retained

    def fingerprint(self, root=None):
        root = root or self.repo
        return (self.run_git(root, 'show-ref'), self.run_git(root, 'status', '--porcelain'),
                (root/'.git'/'atlas-operation.lock').read_bytes() if (root/'.git'/'atlas-operation.lock').exists() else None)

    def renumber(self, delta=2):
        """What macOS did to every project after a restart (RID1): each recorded
        device number moved, the inodes stayed. The runtime is stopped."""
        pattern = re.compile(rb'"device":\s*(\d+)')
        changed = 0

        def bump(match):
            nonlocal changed
            changed += 1
            return b'"device":' + str(int(match.group(1)) + delta).encode()

        with self.database() as db:
            tables = [r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")]
            for table in tables:
                columns = [r[1] for r in db.execute(f'PRAGMA table_info("{table}")')]
                try:
                    rows = db.execute(f'SELECT rowid, * FROM "{table}"').fetchall()
                except sqlite3.OperationalError:
                    continue  # WITHOUT ROWID: no identities there
                for row in rows:
                    for column, value in zip(columns, row[1:]):
                        if isinstance(value, str) and '"device"' in value:
                            db.execute(f'UPDATE "{table}" SET "{column}"=? WHERE rowid=?',
                                       (pattern.sub(bump, value.encode()).decode(), row[0]))
        # ISO's state in the repository's common Git directory.
        for path in sorted((self.repo/'.git'/'atlas-iso').rglob('*')):
            if path.is_file() and b'"device"' in path.read_bytes():
                path.write_bytes(pattern.sub(bump, path.read_bytes()))
        return changed

    def test_a_volume_renumbered_after_a_restart_keeps_every_identity(self):
        """RID1: macOS numbers a volume when it mounts it, so after a restart the
        same folders can have another device number. The project, its map, an
        existing task's merge and a new task go on; a real replacement (another
        inode) is still refused."""
        session, _ = self.agent_with_work()
        self.client.close()
        self.assertGreater(self.renumber(), 2, 'the project, the task and ISO recorded device numbers')
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            read = self.client.call('project.architecture.read', {'id': self.project})
            if read['job']['state'] == 'idle' and read['job']['generation'] >= target:
                break
            time.sleep(.1)
        self.assertGreaterEqual((read.get('full') or {}).get('generation', 0), target, read['job'])
        # The existing task: Atlas's binding and ISO's owner records.
        row = self.merge(self.request(session))
        self.assertEqual(row['state'], 'completed', row)
        fresh, _ = self.launch('printf after-renumbering')
        self.wait_state(fresh['id'], {'exited'})
        self.assertIn(b'after-renumbering', self.output(fresh['id']))
        # A replacement at the path still has another inode.
        self.replace()
        marker, _, params = self.fake_provider()
        self.assertIn('identity', self.client.call('session.start', params, error=True).lower())
        self.assertFalse(marker.exists())

    def test_same_path_copy_refuses_launch_registration_and_provider_probes(self):
        before = self.binding()
        retained = self.replace()
        fingerprints = [self.fingerprint(p) for p in (self.repo, retained)]
        marker, _, params = self.fake_provider()
        self.assertIn('identity', self.client.call('session.start', params, error=True).lower())
        self.assertIn('identity', self.client.call('project.add', {'path':str(self.repo)}, error=True).lower())
        self.assertFalse(marker.exists())
        self.assertEqual(self.binding(), before)
        self.assertEqual(self.client.call('snapshot')['sessions'], [])
        self.assertEqual([self.fingerprint(p) for p in (self.repo, retained)], fingerprints)

    def test_missing_root_refuses_before_any_capability_probe(self):
        self.repo.rename(self.root/'retained-original')
        marker, _, params = self.fake_provider()
        self.client.call('session.start', params, error=True)
        self.assertFalse(marker.exists())
        self.assertFalse(self.repo.exists())
        self.assertEqual(self.client.call('snapshot')['sessions'], [])

    def test_stored_linked_root_replacement_is_refused_with_same_common_inode(self):
        linked = self.root/'registered-linked'
        self.git('worktree', 'add', '-qb', 'registered', str(linked))
        self.client.close()
        self.directory = self.root/'linked-state'
        self.client = runtime.Client(self.directory)
        self.project = self.client.call('project.add', {'path':str(linked)})['id']
        before = json.loads(self.binding())
        moved = self.root/'retained-linked'
        self.git('worktree', 'move', str(linked), str(moved))
        self.git('worktree', 'add', '-qb', 'replacement', str(linked))
        self.assertEqual(before['common']['inode'], (self.repo/'.git').stat().st_ino)
        marker, _, params = self.fake_provider()
        self.client.call('session.start', params, error=True)
        self.client.call('project.add', {'path':str(self.repo)}, error=True)
        self.assertFalse(marker.exists())
        self.assertEqual(self.run_git(moved, 'status', '--porcelain'), b'')
        self.assertEqual(self.run_git(linked, 'status', '--porcelain'), b'')

    def test_aliases_preserve_registered_tuple_and_restart(self):
        before = self.binding()
        alias = self.root/'alias'; alias.symlink_to(self.repo)
        (self.repo/'nested').mkdir()
        linked = self.root/'linked'; self.git('worktree','add','-qb','linked',str(linked))
        for path in (alias, self.repo/'nested', linked):
            self.assertEqual(self.client.call('project.add', {'path':str(path)})['id'], self.project)
            self.assertEqual(self.binding(), before)
        self.client.close(); self.client = runtime.Client(self.directory)
        session, _ = self.launch('printf same-identity')
        self.wait_state(session['id'], {'exited'})
        self.assertIn(b'same-identity', self.output(session['id']))
        self.assertEqual(self.binding(), before)

    def test_unbound_legacy_requires_explicit_registration_and_preserves_history(self):
        session, _ = self.launch('printf retained-history')
        ended = self.wait_state(session['id'], {'exited'})
        self.set_binding(None)
        marker, _, params = self.fake_provider()
        self.assertTrue(self.client.call('snapshot')['projects'][0]['requires_folder_confirmation'])
        self.assertIn('Confirm this project', self.client.call('session.start', params, error=True))
        self.assertFalse(marker.exists())
        self.assertEqual(self.state(session['id']), ended)
        self.assertIn(b'retained-history', self.output(session['id']))
        self.assertEqual(self.client.call('project.add', {'path':str(self.repo)})['id'], self.project)
        self.assertFalse(self.client.call('snapshot')['projects'][0]['requires_folder_confirmation'])
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.assertFalse(self.client.call('snapshot')['projects'][0]['requires_folder_confirmation'])
        next_session, _ = self.launch('printf rebound-original')
        self.wait_state(next_session['id'], {'exited'})
        self.assertEqual(self.state(session['id'])['base_commit'], ended['base_commit'])

    def test_corrupt_future_oversized_bindings_are_preserved_and_fail_closed(self):
        original = json.loads(self.binding())
        candidates = ['{broken', json.dumps(dict(original, version=99)), 'x'*16385,
                      json.dumps(dict(original, unknown=True)), json.dumps(dict(original, root=None))]
        marker, _, params = self.fake_provider()
        for text in candidates:
            with self.subTest(text=text[:80]):
                self.set_binding(text)
                self.client.call('session.start', params, error=True)
                self.client.call('project.add', {'path':str(self.repo)}, error=True)
                self.assertEqual(self.binding(), text)
                self.assertFalse(marker.exists())

    def test_existing_session_control_survives_repository_unavailability(self):
        session, _ = self.launch('printf live; exec sleep 90')
        running = self.wait_state(session['id'], {'running'})
        self.repo.rename(self.root/'retained-original')
        self.client.call('session.input', {'id':session['id'], 'data':'cHJpbnRmIGNvbnRyb2wK'})
        self.client.call('session.stop', {'id':session['id']})
        ended = self.wait_state(session['id'], {'exited','interrupted','stopped'})
        self.assertEqual(ended['base_commit'], running['base_commit'])
        self.client.call('session.archive', {'id':session['id'], 'archived':True})
        self.assertTrue(self.state(session['id'])['archived'])

    def test_merge_and_preflight_refuse_copy_before_lock_refs_or_journal_changes(self):
        session, _ = self.agent_with_work()
        params = self.request(session)
        retained = self.replace()
        fingerprints = [self.fingerprint(p) for p in (self.repo, retained)]
        self.client.call('session.integration.preflight', {'id':session['id']}, error=True)
        self.client.call('session.integration.merge', params, error=True)
        self.assertEqual(self.client.call('snapshot')['integrations'], [])
        self.assertEqual([self.fingerprint(p) for p in (self.repo, retained)], fingerprints)
        self.assertEqual(self.state(session['id'])['base_commit'], session['base_commit'])

    def synthetic_merging(self, row):
        self.client.close()
        with self.database() as db:
            db.execute("UPDATE integrations SET state='merging' WHERE request_id=?", (row['request_id'],))

    def test_recovery_copy_refuses_before_operation_lock_or_refs_change(self):
        session, _ = self.agent_with_work()
        params = self.request(session)
        row = self.merge(params)
        self.assertEqual(row['state'], 'completed')
        self.synthetic_merging(row)  # classification fixture, not an actual crash claim
        retained = self.replace()
        fingerprints = [self.fingerprint(p) for p in (self.repo, retained)]
        self.client = runtime.Client(self.directory)
        recovered = self.wait_merge(row['request_id'])
        self.assertEqual((recovered['state'], recovered['reason']), ('needs_attention','repository_identity_unavailable'))
        self.assertEqual([self.fingerprint(p) for p in (self.repo, retained)], fingerprints)
        self.assertEqual(self.client.call('session.integration.merge', params)['request_id'], row['request_id'])

    def test_legacy_corrupt_future_merge_identity_is_never_backfilled(self):
        session, _ = self.agent_with_work()
        params = self.request(session)
        row = self.merge(params)
        self.client.close()
        with self.database() as db:
            original = db.execute('SELECT repository_identity FROM integrations WHERE request_id=?', (row['request_id'],)).fetchone()[0]
        candidates = [None, '{broken', json.dumps(dict(json.loads(original), version=99)), 'x'*16385]
        for text in candidates:
            with self.subTest(identity=text):
                with self.database() as db:
                    db.execute("UPDATE integrations SET state='merging',repository_identity=? WHERE request_id=?", (text,row['request_id']))
                fingerprint = self.fingerprint()
                self.client = runtime.Client(self.directory)
                result = self.wait_merge(row['request_id'])
                self.assertEqual(result['reason'], 'repository_identity_unavailable')
                self.assertEqual(self.fingerprint(), fingerprint)
                self.assertEqual(self.client.call('project.add', {'path':str(self.repo)})['id'], self.project)
                self.client.close()
                with self.database() as db:
                    self.assertEqual(db.execute('SELECT repository_identity FROM integrations WHERE request_id=?', (row['request_id'],)).fetchone()[0], text)

    def test_replacement_recovery_still_waits_for_exact_orphans_and_retains_output(self):
        session, _ = self.agent_with_work()
        release, started = self.root/'release', self.root/'hook-started'
        hook = self.repo/'.git/hooks/post-merge'
        hook.write_text(f'#!/bin/sh\necho BEFORE_RELEASE\n: > "{started}"\nwhile [ ! -e "{release}" ]; do sleep .05; done\necho AFTER_RELEASE\n')
        hook.chmod(0o755)
        params = self.request(session)
        self.client.call('session.integration.merge', params)
        deadline = time.monotonic()+20
        while not started.exists() and time.monotonic()<deadline: time.sleep(.02)
        self.assertTrue(started.exists())
        with self.database() as db:
            git_pid, output_pid = db.execute('SELECT git_pid,output_pid FROM integrations WHERE request_id=?',(params['request_id'],)).fetchone()
        alive = lambda pid: subprocess.run(['/bin/ps','-p',str(pid)],capture_output=True).returncode == 0
        try:
            self.client.process.kill(); self.client.process.wait(timeout=5); self.client.close()
            retained = self.replace()
            fingerprints = [self.fingerprint(p) for p in (self.repo, retained)]
            self.client = runtime.Client(self.directory)
            self.client.call('hello'); time.sleep(.4)
            self.assertEqual(self.client.call('session.integration.status',{'request_id':params['request_id']})['state'],'merging')
            self.assertTrue(alive(git_pid), 'identity refusal stopped the exact Git process before its deadline')
            release.touch()
            row = self.wait_merge(params['request_id'])
            self.assertEqual(row['reason'],'repository_identity_unavailable')
            self.assertIn('AFTER_RELEASE',row['output'])
            self.assertEqual(self.fingerprint(),fingerprints[0])
            # The surviving Git may clear its own MERGE_HEAD in the retained original;
            # Atlas performs no classification or repair in either replacement path.
            self.assertEqual(self.run_git(retained,'show-ref'),fingerprints[1][0])
        finally:
            release.touch()
            deadline=time.monotonic()+8
            while (alive(git_pid) or alive(output_pid)) and time.monotonic()<deadline: time.sleep(.05)
            if alive(git_pid): os.killpg(git_pid, signal.SIGKILL)
            if alive(output_pid): os.killpg(output_pid, signal.SIGKILL)
        self.assertFalse(alive(git_pid) or alive(output_pid))

    def worktree_binding(self, session):
        def directory(path):
            path = Path(path).resolve(); meta = path.stat()
            return dict(path=str(path), device=meta.st_dev, inode=meta.st_ino)
        return dict(version=1, root=directory(session['workspace']),
                    git_dir=directory(self.run_git(Path(session['workspace']), 'rev-parse','--absolute-git-dir').decode().strip()),
                    branch='refs/heads/' + session['branch'])

    def test_supervisor_rechecks_frozen_identity_before_observers_or_provider(self):
        session, _ = self.launch('true'); ended = self.wait_state(session['id'], {'exited'})
        repository = json.loads(self.binding()); worktree = self.worktree_binding(ended)
        marker, program, _ = self.fake_provider()
        owner = json.loads((self.repo/'.git/atlas-iso/state.json').read_text())['active_worktrees'][ended['branch']].get('atlas_owner')
        self.replace()
        spec = dict(ended, program=str(program), args=[], provider='Claude Code', integration='claude_hooks',
                    repository_identity=repository, worktree_identity=worktree,
                    git_common_dir=repository['common']['path'], atlas_owner_record=owner)
        result = subprocess.run([str(runtime.BINARY), 'supervise'], input=json.dumps(spec).encode()+b'\n', capture_output=True, timeout=15)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(marker.exists())
        self.assertEqual(self.state(session['id'])['base_commit'], ended['base_commit'])

    def test_supervisor_refuses_replaced_session_worktree_with_unchanged_project(self):
        session, _ = self.launch('true'); ended = self.wait_state(session['id'], {'exited'})
        before = self.binding(); repository = json.loads(before); worktree = self.worktree_binding(ended)
        marker, program, _ = self.fake_provider()
        owner = json.loads((self.repo/'.git/atlas-iso/state.json').read_text())['active_worktrees'][ended['branch']].get('atlas_owner')
        path = Path(ended['workspace']); retained = self.root/'retained-worktree'
        self.git('worktree','unlock',str(path))
        self.git('worktree','move',str(path),str(retained))
        self.git('worktree','add','-qb','replacement-worktree',str(path))
        spec = dict(ended, program=str(program), args=[], provider='Claude Code', integration='claude_hooks',
                    repository_identity=repository, worktree_identity=worktree,
                    git_common_dir=repository['common']['path'], atlas_owner_record=owner)
        # The control pipe stays open, as the runtime keeps it: a closed pipe is a
        # Stop, which ends a supervisor before it launches (PL2: the workspace is
        # checked under the launch lock, not before it).
        process = subprocess.Popen([str(runtime.BINARY), 'supervise'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        process.stdin.write(json.dumps(spec).encode()+b'\n'); process.stdin.flush()
        try:
            process.wait(timeout=15)
        finally:
            if process.poll() is None:
                process.kill()
            process.stdin.close()
        output = process.stdout.read(); process.stdout.close(); process.stderr.close()
        self.assertNotEqual(process.returncode, 0)
        self.assertIn(b'"kind":"error"', output)
        self.assertFalse(marker.exists())
        self.assertEqual(self.binding(), before)

    def test_replacement_during_first_provider_probe_prevents_remaining_invocations(self):
        marker, program, params = self.fake_provider()
        retained = self.root/'retained-by-probe'
        program.write_text('#!/bin/sh\n' +
            f'printf "%s\\n" "$*" >> {shlex.quote(str(marker))}\n' +
            f'/bin/mv {shlex.quote(str(self.repo))} {shlex.quote(str(retained))}\n' +
            f'/bin/cp -R {shlex.quote(str(retained))} {shlex.quote(str(self.repo))}\n' +
            'printf "codex-cli 0.160.0\\n"\n')
        self.client.call('session.start', params, error=True)
        self.assertEqual(marker.read_text().splitlines(), ['--version'])
        self.assertEqual(self.client.call('snapshot')['sessions'], [])

    def test_post_hook_replacement_is_not_observed_refreshed_aborted_or_reset(self):
        session, _ = self.agent_with_work()
        params = self.request(session)
        retained = self.root/'retained-by-hook'
        probe = self.root/'replace-hook.py'
        probe.write_text('import pathlib, shutil, hashlib\n' +
            f'root=pathlib.Path({str(self.repo)!r}); retained=pathlib.Path({str(retained)!r})\n' +
            'root.rename(retained); shutil.copytree(retained,root,symlinks=True)\n' +
            '(root/"README.md").write_text("replacement-only-edit\\n")\n' +
            f'pathlib.Path({str(self.root/"replacement-index-sha")!r}).write_text(hashlib.sha256((root/".git/index").read_bytes()).hexdigest())\n')
        hook = self.repo/'.git/hooks/pre-merge-commit'
        hook.write_text(f'#!/bin/sh\n{shlex.quote(sys.executable)} {shlex.quote(str(probe))}\nexit 1\n'); hook.chmod(0o755)
        row = self.merge(params)
        self.assertEqual((row['state'],row['reason']), ('needs_attention','repository_identity_unavailable'), row)
        import hashlib
        self.assertEqual(hashlib.sha256((self.repo/'.git/index').read_bytes()).hexdigest(), (self.root/'replacement-index-sha').read_text())
        self.assertEqual((self.repo/'README.md').read_text(), 'replacement-only-edit\n')
        self.assertEqual(self.run_git(retained,'rev-parse','main').decode().strip(), params['expected_target'])

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_REPOSITORY_RUNTIME'), 'actual pre-A12 archive required')
    def test_actual_archive_upgrade_explicit_binding_and_downgrade_retention(self):
        self.client.close(); self.directory = self.root/'actual-archive-state'
        current = runtime.BINARY; old_binary = Path(os.environ['ATLAS_PREVIOUS_REPOSITORY_RUNTIME'])
        try:
            runtime.BINARY = old_binary; self.client = runtime.Client(self.directory)
            self.project = self.client.call('project.add', {'path':str(self.repo)})['id']
            session, _ = self.launch('printf archived-output')
            ended = self.wait_state(session['id'], {'exited'})
            self.client.close()
        finally:
            runtime.BINARY = current
        self.client = runtime.Client(self.directory)
        self.assertIsNone(self.binding())
        marker, _, params = self.fake_provider()
        self.assertTrue(self.client.call('snapshot')['projects'][0]['requires_folder_confirmation'])
        self.assertIn('Confirm this project', self.client.call('session.start', params, error=True))
        self.assertFalse(marker.exists())
        self.assertEqual(self.state(session['id']), ended)
        self.assertIn(b'archived-output',self.output(session['id']))
        self.assertEqual(self.client.call('project.add', {'path':str(self.repo)})['id'],self.project)
        workspace=Path(ended['workspace']); self.commit(workspace, {'feature.txt':'upgrade\n'}); self.commit(self.repo, {'other.txt':'main\n'})
        row=self.merge(self.request(ended)); self.assertEqual(row['state'],'completed')
        binding=self.binding()
        with self.database() as db:
            journal=db.execute('SELECT repository_identity,worktree_identity FROM integrations WHERE request_id=?',(row['request_id'],)).fetchone()
        self.client.close()
        try:
            runtime.BINARY=old_binary; self.client=runtime.Client(self.directory)
            self.assertEqual(self.state(session['id'])['base_commit'],ended['base_commit'])
            self.assertEqual(self.client.call('session.integration.status',{'request_id':row['request_id']}),row)
            self.assertEqual(self.binding(),binding)
            with self.database() as db:
                self.assertEqual(db.execute('SELECT repository_identity,worktree_identity FROM integrations WHERE request_id=?',(row['request_id'],)).fetchone(),journal)
            self.client.close()
        finally:
            runtime.BINARY=current
        self.client=runtime.Client(self.directory)
        self.assertEqual(self.binding(),binding)
        self.assertIn(b'archived-output',self.output(session['id']))

    def test_worker_rechecks_under_lock_after_registered_root_moves(self):
        repository = json.loads(self.binding())
        session = str(uuid.uuid4())
        data = self.directory.resolve()
        target, about = data/'workspaces'/session, data.stat()
        # The request the runtime sends (`prepare` in server/start.rs), its record included:
        # the worker checks that before it waits.
        owner = dict(version=1, session_id=session, project_id=self.project, root=repository['root'],
                     common=repository['common'], path=str(target), branch=f'atlas/{session}',
                     data=dict(path=str(data), device=about.st_dev, inode=about.st_ino))
        request = dict(repo=repository['root']['path'], workspace=str(target), branch=owner['branch'],
                       repository_identity=repository, atlas_owner_intent=owner)
        with (self.repo/'.git'/'atlas-operation.lock').open('a+b') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            worker = subprocess.Popen([str(runtime.BINARY),'workspace-create'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            overdue = threading.Timer(30, worker.kill)
            overdue.start()
            try:
                worker.stdin.write(json.dumps(request).encode()+b'\n'); worker.stdin.close(); worker.stdin=None
                said = worker.stdout.readline()
                self.assertEqual(said, b'{"waiting":true}\n', said or worker.stderr.read())
                # It looks at the folder once more, then tries the lock again and again, saying
                # nothing: a second puts the swap among those tries (on a slow computer it can
                # meet that first look, which refuses too).
                time.sleep(1)
                retained = self.replace_at_once()
                replacement_before = self.fingerprint()
                fcntl.flock(lock, fcntl.LOCK_UN)
                out, err = worker.communicate()
                self.assertEqual((worker.returncode, out), (1, b''), err)
                self.assertIn(b'identity changed', err)  # worded by whichever check saw it
                self.assertFalse(target.exists())
                self.assertEqual(self.fingerprint(), replacement_before)
                self.assertEqual(self.run_git(retained,'status','--porcelain'), b'')
            finally:
                overdue.cancel()
                if worker.poll() is None: worker.kill()
                worker.communicate()


if __name__ == '__main__':
    unittest.main()
