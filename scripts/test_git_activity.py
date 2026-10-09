#!/usr/bin/env python3
"""Real Git/PTY fixtures for advisory workspace state and Trace2 metadata."""
import base64
import json
import os
import re
from pathlib import Path
import shlex
import socket
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime

# Trace2 projection is pinned to Git 2.54 (docs/PROTOCOL.md) and withholds what older Git
# cannot prove. Hosted runners can ship an older /usr/bin/git (Xcode 16.4: 2.39.5); those
# fixtures are skipped there with this reason rather than reported as product failures.
_GIT = subprocess.run(['/usr/bin/git', '--version'], capture_output=True, text=True).stdout.strip()
_VERSION = tuple(map(int, re.match(r'git version (\d+)\.(\d+)', _GIT).groups())) if _GIT.startswith('git version') else (0, 0)
requires_pinned_git = unittest.skipUnless(_VERSION >= (2, 54), f'Trace2 projection is pinned to Git 2.54; /usr/bin/git is {_GIT!r}')


class GitActivityTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def start_shell(self, command=None, wait_available=True):
        default_command = command is None
        command = command or "marker=retained; printf 'PID:%s:%s\\n' \"$$\" \"$marker\"; while IFS= read -r line; do eval \"$line\"; printf 'ACK:%s:%s\\n' \"$$\" \"$marker\"; done"
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project,
            title='Git observation demo fixture', provider='Shell', program='/bin/sh', args=['-c', command]))
        session = self.wait_state(session['id'], {'running'})
        if wait_available:
            self.wait_event(session, 'git_status', 'observer_state', 'available')
        if default_command:
            # Observer readiness is independent of terminal output delivery. Await
            # the actual shell marker before tests parse its PID or send input.
            deadline = time.monotonic()+5
            while b'PID:' not in self.output(session['id']) and time.monotonic()<deadline:
                time.sleep(.02)
            self.assertIn(b'PID:', self.output(session['id']))
        return session

    def events(self, session):
        records = []
        cursor = None
        while True:
            page = self.client.call('activity.read', {'cursor': cursor})
            records.extend(e for e in page['events'] if e['session_id'] == session['id'])
            if not page['has_more']:
                return records
            cursor = page['next_cursor']

    def wait_event(self, session, source, kind, value, file=None, after=0):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            records = self.events(session)
            found = [e for e in records if e['seq'] > after and (e['source'], e['kind'], e['value']) == (source, kind, value)
                     and (file is None or e.get('file_id') == base64.b64encode(os.fsencode(file)).decode())]
            if found:
                return found[-1]
            time.sleep(.04)
        self.fail(f'missing {source}/{kind}/{value}/{file}: {records}')

    def command(self, session, command):
        before = self.output(session['id']).count(b'ACK:')
        self.client.call('session.input', {'id': session['id'], 'data': base64.b64encode(command.encode() + b'\n').decode()})
        deadline = time.monotonic() + 5
        while self.output(session['id']).count(b'ACK:') <= before:
            if time.monotonic() > deadline:
                self.fail('terminal did not acknowledge fixture command')
            time.sleep(.02)

    def test_real_git_status_index_worktree_untracked_deleted_and_clean(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        (workspace/'README.md').write_text('unstaged\n')
        self.wait_event(session, 'git_status', 'file_state', '.M', 'README.md')
        self.command(session, '/usr/bin/git add README.md')
        self.wait_event(session, 'git_status', 'file_state', 'M.', 'README.md')
        (workspace/'README.md').write_text('staged and unstaged\n')
        self.wait_event(session, 'git_status', 'file_state', 'MM', 'README.md')
        (workspace/'README.md').unlink()
        self.wait_event(session, 'git_status', 'file_state', 'MD', 'README.md')
        self.command(session, '/usr/bin/git reset -q HEAD -- README.md; /usr/bin/git restore README.md')
        clean = self.wait_event(session, 'git_status', 'file_state', 'clean', 'README.md')
        raw = os.fsencode(workspace) + b'/new name\n\t.txt'
        with open(raw, 'wb') as f:
            f.write(b'fixture')
        self.wait_event(session, 'git_status', 'file_state', '??', b'new name\n\t.txt')
        os.unlink(raw)
        self.wait_event(session, 'git_status', 'file_state', 'clean', b'new name\n\t.txt')
        time.sleep(2.2)
        self.assertEqual(len([e for e in self.events(session) if e['value'] == 'clean' and e.get('file_id') == clean['file_id']]), 1)
        self.assertEqual(self.git('status', '--porcelain'), '')

    @requires_pinned_git
    def test_actual_trace_commands_failure_aliases_concurrency_and_private_metadata(self):
        session = self.start_shell()
        self.wait_event(session, 'git_trace2', 'observer_state', 'enabled')
        self.command(session, '/usr/bin/git status --porcelain; /usr/bin/git add nonexistent_SECRET_PATH; /usr/bin/git -c alias.inspect=status inspect --porcelain')
        self.wait_event(session, 'git_trace2', 'git_operation', 'status:started')
        self.wait_event(session, 'git_trace2', 'git_operation', 'status:finished')
        self.wait_event(session, 'git_trace2', 'git_operation', 'add:failed')
        self.command(session, '/usr/bin/git diff >/dev/null & /usr/bin/git log -1 --oneline >/dev/null & wait')
        self.wait_event(session, 'git_trace2', 'git_operation', 'diff:finished')
        self.wait_event(session, 'git_trace2', 'git_operation', 'log:finished')
        self.command(session, '/usr/bin/git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm SECRET_COMMIT_MESSAGE --allow-empty')
        self.wait_event(session, 'git_trace2', 'git_operation', 'commit:finished')
        serialized = json.dumps(self.events(session))
        for secret in ['SECRET_PATH', 'SECRET_COMMIT_MESSAGE', 'fixture@example.invalid', session['workspace']]:
            self.assertNotIn(secret, serialized)
        state = self.state(session['id'])
        self.assertEqual(state['base_commit'], session['base_commit'])
        self.assertFalse(state['attention'])
        self.assertIsNone(state['agent_state'])

    @requires_pinned_git
    def test_foreign_nested_repository_and_source_commands_do_not_bind(self):
        session = self.start_shell()
        nested = Path(session['workspace'])/'nested'
        self.command(session, f'/usr/bin/git init -q {shlex.quote(str(nested))}; /usr/bin/git -C {shlex.quote(str(nested))} status --porcelain; /usr/bin/git -C {shlex.quote(str(self.repo))} status --porcelain')
        time.sleep(.3)
        operations = [e for e in self.events(session) if e['kind'] == 'git_operation']
        self.assertEqual(operations, [])
        self.command(session, '/usr/bin/git status --porcelain')
        self.wait_event(session, 'git_trace2', 'git_operation', 'status:finished')

    def test_existing_trace_target_is_preserved_and_inspection_is_not_traced(self):
        self.client.close()
        target = self.root/'user-trace.jsonl'
        # Use a private wrapper to give only this test runtime an inherited target.
        wrapper = self.root/'runtime-with-tracing'
        wrapper.write_text('#!/bin/sh\nexport GIT_TRACE2_EVENT='+shlex.quote(str(target))+'\nexec '+shlex.quote(str(runtime.BINARY))+' "$@"\n')
        wrapper.chmod(0o700)
        original = runtime.BINARY
        try:
            runtime.BINARY = wrapper
            self.client = runtime.Client(self.directory)
        finally:
            runtime.BINARY = original
        session = self.start_shell()
        self.wait_event(session, 'git_trace2', 'observer_state', 'preserved_target')
        self.command(session, '/usr/bin/git status --porcelain')
        time.sleep(.2)
        self.assertIn('"name":"status"', target.read_text())
        before = target.read_bytes()
        self.client.call('session.changes', {'id':session['id']})
        time.sleep(2.2)
        self.assertEqual(target.read_bytes(), before)
        self.assertFalse(any(e['source'] == 'git_trace2' and e['kind'] == 'git_operation' for e in self.events(session)))

    def test_worktree_identity_loss_is_advisory_and_input_stop_stay_available(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        pointer = workspace/'.git'
        original = pointer.read_bytes()
        pointer.write_text('gitdir: /definitely/missing\n')
        unavailable = self.wait_event(session, 'git_status', 'observer_state', 'unavailable')
        self.command(session, "printf 'still-running:%s:%s\\n' \"$$\" \"$marker\"")
        self.assertIn(b'still-running:', self.output(session['id']))
        pointer.write_bytes(original)
        self.wait_event(session, 'git_status', 'observer_state', 'available', after=unavailable['seq'])
        start = time.monotonic()
        self.client.call('session.stop', {'id':session['id']})
        self.assertLess(time.monotonic() - start, .7)
        self.wait_state(session['id'], {'stopped'})
        self.assertEqual(self.state(session['id'])['base_commit'], session['base_commit'])

    def test_live_shell_unsent_input_and_identity_survive_git_graph_and_review(self):
        session = self.start_shell()
        first = self.output(session['id'])
        pid = first.split(b'PID:')[1].split(b':')[0]
        partial = b"printf 'UNSENT:%s:%s\\n' \"$$\" \"$marker\""
        self.client.call('session.input', {'id':session['id'], 'data':base64.b64encode(partial).decode()})
        (Path(session['workspace'])/'README.md').write_text('observe\n')
        self.wait_event(session, 'git_status', 'file_state', '.M', 'README.md')
        for _ in range(3):
            self.client.call('project.graph', {'id':self.project, 'schema_version':2})
            self.client.call('session.changes', {'id':session['id']})
        self.client.call('session.input', {'id':session['id'], 'data':base64.b64encode(b'\n').decode()})
        deadline = time.monotonic()+3
        while b'UNSENT:'+pid+b':retained' not in self.output(session['id']) and time.monotonic()<deadline:
            time.sleep(.02)
        self.assertIn(b'UNSENT:'+pid+b':retained', self.output(session['id']))
        state = self.state(session['id'])
        for field in ['id', 'project_id', 'workspace', 'branch', 'base_commit']:
            self.assertEqual(state[field], session[field])

    def test_tracking_overflow_withholds_partial_status_and_recovers(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        for n in range(1025):
            (workspace/f'file-{n}').touch()
        unavailable = self.wait_event(session, 'git_status', 'observer_state', 'unavailable')
        self.assertFalse(any(e['kind']=='file_state' for e in self.events(session)))
        for path in workspace.glob('file-*'):
            path.unlink()
        self.wait_event(session, 'git_status', 'observer_state', 'available', after=unavailable['seq'])
        self.command(session, "printf 'tracking-recovered\\n'")
        self.assertEqual(self.state(session['id'])['state'], 'running')

    @requires_pinned_git
    def test_conflicts_renames_and_creation_baseline_remain_distinct(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        self.command(session, '/usr/bin/git mv README.md renamed.md')
        self.wait_event(session, 'git_status', 'file_state', 'D.', 'README.md')
        self.wait_event(session, 'git_status', 'file_state', 'A.', 'renamed.md')
        self.command(session, '/usr/bin/git reset -q HEAD; /usr/bin/git restore README.md; rm renamed.md; /usr/bin/git branch fixture-other')
        (workspace/'README.md').write_text('ours\n')
        self.command(session, '/usr/bin/git add README.md; /usr/bin/git commit -qm ours')
        self.command(session, '/usr/bin/git checkout -q fixture-other')
        (workspace/'README.md').write_text('theirs\n')
        self.command(session, '/usr/bin/git add README.md; /usr/bin/git commit -qm theirs; /usr/bin/git checkout -q '+shlex.quote(session['branch'])+'; /usr/bin/git merge fixture-other')
        self.wait_event(session, 'git_status', 'file_state', 'UU', 'README.md')
        self.wait_event(session, 'git_trace2', 'git_operation', 'merge:failed')
        self.command(session, '/usr/bin/git merge --abort')
        self.wait_event(session, 'git_status', 'file_state', 'clean', 'README.md')
        review = self.client.call('session.changes', {'id':session['id']})
        self.assertEqual(review['base_commit'], session['base_commit'])
        self.assertEqual(review['files'][0]['path'], 'README.md')
        self.assertNotEqual(review['head_commit'], review['base_commit'])

    @requires_pinned_git
    def test_two_sessions_keep_exact_owners_and_private_trace_endpoints(self):
        first = self.start_shell()
        second = self.start_shell()
        self.command(first, '/usr/bin/git status --porcelain')
        self.command(second, '/usr/bin/git diff >/dev/null')
        self.wait_event(first, 'git_trace2', 'git_operation', 'status:finished')
        self.wait_event(second, 'git_trace2', 'git_operation', 'diff:finished')
        (Path(first['workspace'])/'README.md').write_text('first only\n')
        self.wait_event(first, 'git_status', 'file_state', '.M', 'README.md')
        time.sleep(2.2)
        self.assertFalse(any(e['kind']=='file_state' or e['value']=='status:finished' for e in self.events(second)))
        self.client.call('session.stop', {'id':first['id']})
        self.wait_state(first['id'], {'stopped'})
        self.command(second, "printf 'other-still-running\\n'")
        self.assertEqual(self.state(second['id'])['state'], 'running')

    def test_staged_deletion_and_untracked_replacement_both_remain_visible(self):
        session = self.start_shell()
        self.command(session,'/usr/bin/git rm -q README.md; printf replacement > README.md')
        self.wait_event(session,'git_status','file_state','D.+??','README.md')
        review = self.client.call('session.changes', {'id':session['id']})
        self.assertEqual({f['status'] for f in review['files']}, {'D','?'})
        self.command(session,'/usr/bin/git reset -q HEAD -- README.md; /usr/bin/git restore README.md')
        self.wait_event(session,'git_status','file_state','clean','README.md')

    def test_private_trace_pressure_malformed_packets_and_closed_endpoint_keep_pty_alive(self):
        session = self.start_shell()
        self.command(session, "printf 'TARGET:%s\\nPREFIX:%s\\n' \"$GIT_TRACE2_EVENT\" \"$GIT_TRACE2_PARENT_SID\"")
        output = self.output(session['id'])
        target = re.findall(rb'^TARGET:(af_unix:[^\r\n]+)', output, re.M)[-1].decode()
        prefix = re.findall(rb'^PREFIX:(atlas-[^\r\n]+)', output, re.M)[-1].decode()
        endpoint = target.removeprefix('af_unix:dgram:')
        peer = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        peer.settimeout(.1)
        peer.connect(endpoint)
        for n in range(320):
            packet = dict(event='version', sid=prefix+f'/packet-{n}', thread='main', evt='4')
            deadline = time.monotonic()+2
            while True:
                try:
                    peer.send(json.dumps(packet).encode())
                    break
                except (TimeoutError, OSError):
                    if time.monotonic()>deadline:
                        self.fail('fixture datagram could not be delivered')
                    time.sleep(.002)
        peer.send(b'not JSON')
        peer.close()
        self.wait_event(session, 'git_trace2', 'observer_gap', 'tracking_limit')
        # Removing the private receiving endpoint makes future Git tracing fail;
        # normal Git and terminal execution must continue without an Atlas error.
        Path(endpoint).unlink()
        self.command(session, '/usr/bin/git status --porcelain; printf TRACE_FALLBACK_OK')
        self.assertIn(b'TRACE_FALLBACK_OK', self.output(session['id']))
        start = time.monotonic()
        self.client.call('session.stop', {'id':session['id']})
        self.assertLess(time.monotonic()-start, .7)
        self.wait_state(session['id'], {'stopped'})

    def test_status_never_runs_configured_repository_helpers(self):
        marker = self.root/'repository-helper-executed'
        helper = 'touch '+shlex.quote(str(marker))+'; sleep 30'
        session = self.start_shell()
        self.git('config','core.fsmonitor',helper)
        self.git('config','filter.fixture.clean',helper)
        self.git('config','filter.fixture.required','true')
        workspace = Path(session['workspace'])
        (workspace/'.gitattributes').write_text('README.md filter=fixture\n')
        (workspace/'README.md').write_text('status fixture\n')
        self.wait_event(session,'git_status','observer_state','unavailable')
        self.assertFalse(marker.exists())
        self.command(session,"printf 'helpers-disabled-for-observation\\n'")
        (workspace/'.gitattributes').unlink()
        self.wait_event(session,'git_status','file_state','.M','README.md')
        self.assertFalse(marker.exists())

    def test_inherited_global_trace_configuration_and_explicit_disable_are_preserved(self):
        self.client.close()
        config = self.root/'private-global-config'
        target = self.root/'configured-trace.jsonl'
        config.write_text('[trace2]\n\teventTarget = '+str(target)+'\n')
        wrapper = self.root/'runtime-private-config'
        wrapper.write_text('#!/bin/sh\nexport GIT_CONFIG_GLOBAL='+shlex.quote(str(config))+'\nexec '+shlex.quote(str(runtime.BINARY))+' "$@"\n')
        wrapper.chmod(0o700)
        original = runtime.BINARY
        try:
            runtime.BINARY = wrapper
            self.client = runtime.Client(self.directory)
        finally:
            runtime.BINARY = original
        session = self.start_shell()
        self.wait_event(session,'git_trace2','observer_state','preserved_target')
        self.command(session,'/usr/bin/git status --porcelain')
        self.assertIn('"name":"status"',target.read_text())
        config.write_text('[trace2]\n\teventTarget = 0\n')
        second = self.start_shell()
        self.wait_event(second,'git_trace2','observer_state','preserved_target')
        before = target.read_bytes()
        self.command(second,'/usr/bin/git status --porcelain')
        self.assertEqual(target.read_bytes(),before)

    def test_slow_status_config_does_not_delay_terminal_input_or_stop(self):
        session = self.start_shell()
        fifo = self.root/'blocked-observer-config'
        os.mkfifo(fifo)
        config = self.repo/'.git/config'
        original = config.read_text()
        config.write_text(original+'\n[include]\n\tpath = '+str(fifo)+'\n')
        try:
            self.wait_event(session,'git_status','observer_state','unavailable')
            self.command(session,"printf 'slow-observer-input-ok\\n'")
            start = time.monotonic()
            self.client.call('session.stop',{'id':session['id']})
            self.assertLess(time.monotonic()-start,.7)
            self.wait_state(session['id'],{'stopped'})
        finally:
            config.write_text(original)

    def test_included_global_trace_target_is_preserved(self):
        self.client.close()
        config = self.root/'private-global-include'
        included = self.root/'trace-settings'
        target = self.root/'included-trace.jsonl'
        config.write_text('[include]\n\tpath = trace-settings\n')
        included.write_text('[trace2]\n\teventTarget = '+str(target)+'\n')
        wrapper = self.root/'runtime-included-config'
        wrapper.write_text('#!/bin/sh\nexport GIT_CONFIG_GLOBAL='+shlex.quote(str(config))+'\nexec '+shlex.quote(str(runtime.BINARY))+' "$@"\n')
        wrapper.chmod(0o700)
        original = runtime.BINARY
        try:
            runtime.BINARY = wrapper
            self.client = runtime.Client(self.directory)
        finally:
            runtime.BINARY = original
        session = self.start_shell()
        self.wait_event(session,'git_trace2','observer_state','preserved_target')
        before = target.read_bytes() if target.exists() else b''
        self.command(session,'/usr/bin/git status --porcelain')
        added = target.read_bytes()[len(before):]
        self.assertIn(b'"name":"status"', added)
        self.assertFalse(any(e['kind']=='git_operation' for e in self.events(session)))
        included.write_text('[trace2]\n\tenvVars = ATLAS_SESSION_ID\n')
        second = self.start_shell()
        self.wait_event(second,'git_trace2','observer_state','preserved_target')

    @requires_pinned_git
    def test_redirected_git_metadata_cannot_borrow_the_owned_worktree(self):
        session = self.start_shell()
        foreign = shlex.quote(str(self.repo/'.git'))
        workspace = shlex.quote(session['workspace'])
        self.command(session, f'/usr/bin/git --git-dir={foreign} --work-tree={workspace} status --porcelain')
        self.command(session, f'GIT_COMMON_DIR={foreign} /usr/bin/git status --porcelain')
        self.command(session, f'GIT_INDEX_FILE={foreign}/index /usr/bin/git status --porcelain')
        time.sleep(.2)
        self.assertFalse(any(e['kind']=='git_operation' for e in self.events(session)))
        self.command(session,'/usr/bin/git status --porcelain')
        self.wait_event(session,'git_trace2','git_operation','status:finished')

    def test_disabled_clean_filter_cannot_manufacture_dirty_state(self):
        # Make the existing indexed file non-racy before introducing attributes.
        # Ordinary add may trust this unchanged stat instead of applying a new
        # clean filter; the fixture must explicitly normalize its baseline.
        os.utime(self.repo/'README.md', (1, 1))
        self.git('update-index', '--refresh')
        self.git('config','filter.upper.clean','tr a-z A-Z')
        (self.repo/'.gitattributes').write_text('README.md filter=upper\n')
        self.git('add','.gitattributes')
        self.git('add','--renormalize','README.md')
        self.git('commit','-qm','filtered fixture')
        self.assertEqual(subprocess.check_output([
            '/usr/bin/git', '-C', str(self.repo), 'show', 'HEAD:README.md']), b'FIXTURE\n')
        self.assertEqual(subprocess.check_output([
            '/usr/bin/git', '-C', str(self.repo), 'show', ':README.md']), b'FIXTURE\n')
        session = self.start_shell(wait_available=False)
        (Path(session['workspace'])/'README.md').write_text('fixture\n')
        actual = subprocess.check_output(['/usr/bin/git','--no-optional-locks','-C',session['workspace'],'status','--porcelain'])
        self.assertEqual(actual,b'')
        self.wait_event(session,'git_status','observer_state','unavailable')
        self.assertFalse(any(e['kind']=='file_state' for e in self.events(session)))
        self.command(session,"printf 'filtered-status-input-ok\\n'")
        # Conversely, raw bytes can match the index while the real clean filter
        # would change them. This must not manufacture a clean transition either.
        self.git('config','filter.upper.clean',"sed 's/$/!/'")
        (Path(session['workspace'])/'README.md').write_text('FIXTURE\n')
        actual = subprocess.check_output(['/usr/bin/git','--no-optional-locks','-C',session['workspace'],'status','--porcelain'])
        self.assertIn(b'M README.md', actual)
        time.sleep(2.2)
        self.assertFalse(any(e['kind']=='file_state' for e in self.events(session)))
        unavailable = max(e['seq'] for e in self.events(session) if e['source']=='git_status' and e['value']=='unavailable')
        # A missing tracked attributes file falls back to its index copy.
        (Path(session['workspace'])/'.gitattributes').write_text('README.md -filter\n')
        self.wait_event(session,'git_status','observer_state','available',after=unavailable)

    def test_other_trace_targets_and_environment_selection_are_preserved(self):
        for variable, value in [('GIT_TRACE2', str(self.root/'normal-trace')), ('GIT_TRACE2_ENV_VARS', 'ATLAS_SESSION_ID')]:
            with self.subTest(variable=variable):
                self.client.close()
                wrapper = self.root/'runtime-other-tracing'
                wrapper.write_text('#!/bin/sh\nexport '+variable+'='+shlex.quote(value)+'\nexec '+shlex.quote(str(runtime.BINARY))+' "$@"\n')
                wrapper.chmod(0o700)
                original = runtime.BINARY
                try:
                    runtime.BINARY = wrapper
                    self.client = runtime.Client(self.directory)
                finally:
                    runtime.BINARY = original
                session = self.start_shell()
                self.wait_event(session,'git_trace2','observer_state','preserved_target')
                self.command(session,"/usr/bin/git status --porcelain; printf 'EVENT_TARGET:%s\\n' \"${GIT_TRACE2_EVENT-unset}\"")
                self.assertIn(b'EVENT_TARGET:unset', self.output(session['id']))
                self.assertFalse(any(e['kind']=='git_operation' for e in self.events(session)))

    @requires_pinned_git
    def test_modified_trace_environment_proof_withholds_commands(self):
        session = self.start_shell()
        self.command(session,'GIT_TRACE2_ENV_VARS=GIT_DIR /usr/bin/git status --porcelain')
        self.command(session,'GIT_TRACE2_ENV_VARS=GIT_TRACE2_ENV_VARS /usr/bin/git status --porcelain')
        time.sleep(.2)
        self.assertFalse(any(e['kind']=='git_operation' for e in self.events(session)))
        self.command(session,'/usr/bin/git status --porcelain')
        self.wait_event(session,'git_trace2','git_operation','status:finished')

    def test_inherited_filter_configuration_cannot_bypass_status_guard(self):
        self.git('config','filter.upper.clean','tr a-z A-Z')
        (self.repo/'.gitattributes').write_text('README.md filter=upper\n')
        self.git('add','.gitattributes','README.md')
        self.git('commit','-qm','inherited filter fixture')
        self.git('config','--unset','filter.upper.clean')
        config = self.root/'global-filter'
        config.write_text('[filter "upper"]\n\tclean = tr a-z A-Z\n')
        for exports in [
            'export GIT_CONFIG_GLOBAL='+shlex.quote(str(config)),
            'export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=filter.upper.clean GIT_CONFIG_VALUE_0='+shlex.quote('tr a-z A-Z'),
        ]:
            with self.subTest(exports=exports):
                self.client.close()
                wrapper = self.root/'runtime-filter-config'
                wrapper.write_text('#!/bin/sh\n'+exports+'\nexec '+shlex.quote(str(runtime.BINARY))+' "$@"\n')
                wrapper.chmod(0o700)
                original = runtime.BINARY
                try:
                    runtime.BINARY = wrapper
                    self.client = runtime.Client(self.directory)
                finally:
                    runtime.BINARY = original
                session = self.start_shell(wait_available=False)
                (Path(session['workspace'])/'README.md').write_text('fixture\n')
                self.wait_event(session,'git_status','observer_state','unavailable')
                time.sleep(2.2)
                self.assertFalse(any(e['kind']=='file_state' for e in self.events(session)))
                self.command(session,"printf 'config-preserved-input-ok\\n'")

    def test_old_runtime_sessions_journal_output_and_baseline_survive_restart(self):
        archive = os.environ.get('ATLAS_PREVIOUS_GIT_RUNTIME')
        if not archive:
            self.skipTest('Set ATLAS_PREVIOUS_GIT_RUNTIME to the actual reviewed pre-Git runtime')
        self.client.close()
        original = runtime.BINARY
        try:
            runtime.BINARY = Path(archive)
            runtime.as_archived_schema(self.directory)
            self.client = runtime.Client(self.directory)
            old = self.client.call('session.start', dict(id=str(uuid.uuid4()),project_id=self.project,title='Archived Git fixture',provider='Shell',program='/bin/sh',args=['-c','printf OLD_RUNTIME; exit 0']))
            old = self.wait_state(old['id'], {'exited'})
            old_events = self.events(old)
            self.client.close()
        finally:
            runtime.BINARY = original
        self.client = runtime.Client(self.directory)
        restored = self.state(old['id'])
        self.assertEqual(restored['base_commit'], old['base_commit'])
        self.assertIn(b'OLD_RUNTIME', self.output(old['id']))
        for record in old_events:
            self.assertIn(record, self.events(old))
        session = self.start_shell()
        self.command(session, '/usr/bin/git status --porcelain')
        observed = self.wait_event(session,'git_trace2','git_operation','status:finished')
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.assertIn(observed,self.events(session))
        self.assertEqual(self.state(session['id'])['base_commit'],session['base_commit'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
