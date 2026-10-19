#!/usr/bin/env python3
"""RG2: a task's instructions reach 32 KiB through a real isolated runtime and
PTY; no paid provider. The launch at the bound reaches the agent whole, through
the supervisor's specification; one byte more is refused before any effect; the
once-a-second snapshot carries at most 4 KiB of them and leaves out drafts a
task already started from."""
import json
from pathlib import Path
import shlex
import time
import unittest
import uuid

import test_runtime as runtime
import test_workspace_cleanup_commit as cleanup
import test_workspace_incomplete as incomplete

LIMIT = 32 * 1024
SNAPSHOT = 4096


def instructions(size):
    """`size` bytes: a first line, an 'é' straddling the snapshot's cut, and
    log-like lines with quotes, slashes and tabs."""
    head = 'Fix the flaky upload test\n' + 'a' * (SNAPSHOT - 27) + 'é'
    assert len(head.encode()) == SNAPSHOT + 1
    line = 'ERROR "upload" /var/tmp/x.log:\tretry\n'
    body = head
    while len(body.encode()) + len(line) <= size:
        body += line
    body += 'z' * (size - len(body.encode()))
    assert len(body.encode()) == size
    return body


class TaskInstructionsTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def scope(self):
        graph = self.client.call('project.graph', {'id': self.project, 'schema_version': 2})
        area = graph['areas'][0]
        return {'project_id': self.project, 'areas': [{'id': area['id'], 'name': area['name']}]}

    def fake_claude(self):
        received = self.root / 'received-prompt'
        fake = self.root / 'fake-claude'
        # Only the launch (`… -- <prompt>`) is recorded, not the runtime's
        # version probe; written aside, then renamed, so the test never reads
        # half a prompt.
        fake.write_text('#!/usr/bin/env python3\nimport os, sys\n'
                        'if "--" not in sys.argv:\n    print("2.1.0 (Claude Code)"); sys.exit(0)\n'
                        f'open({str(received) + ".part"!r}, "w", encoding="utf-8").write(sys.argv[-1])\n'
                        f'os.replace({str(received) + ".part"!r}, {str(received)!r})\n'
                        'print("READY", flush=True)\nfor line in sys.stdin: pass\n')
        fake.chmod(0o700)
        return fake, received

    def test_instructions_at_the_bound_reach_the_agent_whole(self):
        title = instructions(LIMIT)
        scope = self.scope()
        draft = dict(id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Claude Code',
                     requested_scope=scope)
        self.client.call('draft.save', draft)
        self.assertEqual(self.client.call('snapshot')['drafts'][0]['title'], title, 'a draft that can launch is sent whole')
        fake, received = self.fake_claude()
        record = self.client.call('session.start', dict(
            id=str(uuid.uuid4()), project_id=self.project, draft_id=draft['id'], title=title,
            provider='Claude Code', integration='claude_hooks', program=str(fake), args=[],
            requested_scope=scope))
        self.assertEqual(record['title'], title)
        prompt = record['effective_prompt']
        self.assertTrue(prompt.startswith(title + '\n\nAtlas requested areas'), prompt[-200:])
        # The specification repeats the instructions in the effective prompt:
        # more than the 64 KiB control frame.
        self.assertGreater(len(json.dumps(record).encode()), 64 * 1024)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and not received.exists():
            time.sleep(.05)
        self.wait_state(record['id'], {'running'})
        got = received.read_text(encoding='utf-8')
        self.assertEqual((len(got), got[:60], got[-60:]), (len(prompt), prompt[:60], prompt[-60:]))
        self.assertEqual(got, prompt)

        snapshot = self.client.call('snapshot')
        sent = next(s for s in snapshot['sessions'] if s['id'] == record['id'])
        cut = title.encode()[:SNAPSHOT].decode('utf-8', errors='ignore')
        self.assertEqual(len(cut.encode()), SNAPSHOT - 1, 'cut before the straddling character')
        self.assertEqual((sent['title'], sent.get('instructions_truncated')), (cut, True))
        self.assertNotIn('effective_prompt', sent)
        self.assertEqual(snapshot['drafts'], [], 'a launched draft is not sent')
        # The idempotent retry still compares the whole instructions.
        again = self.client.call('session.start', dict(
            id=record['id'], project_id=self.project, draft_id=draft['id'], title=title,
            provider='Claude Code', integration='claude_hooks', program=str(fake), args=[],
            requested_scope=scope))
        self.assertEqual(again['id'], record['id'])
        self.client.call('session.stop', {'id': record['id']})
        self.wait_state(record['id'], {'stopped', 'exited'})

    def test_one_byte_over_is_refused_before_any_effect(self):
        title = instructions(LIMIT + 1)
        message = 'task instructions must be nonempty and at most 32768 bytes'
        draft = dict(id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Shell')
        self.assertIn(message, self.client.call('draft.save', draft, error=True))
        start = dict(id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Shell',
                     program='/bin/sh', args=['-c', 'printf ready'])
        self.assertIn(message, self.client.call('session.start', start, error=True))
        snapshot = self.client.call('snapshot')
        self.assertEqual((snapshot['drafts'], snapshot['sessions']), ([], []))
        self.assertEqual(self.git('worktree', 'list', '--porcelain').count('worktree '), 1, 'no workspace was created')

    def test_short_instructions_stay_whole_in_the_snapshot(self):
        title = 'Line one\n' + 'b' * (SNAPSHOT - 9)
        self.assertEqual(len(title.encode()), SNAPSHOT)
        record = self.client.call('session.start', dict(
            id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Shell',
            program='/bin/sh', args=['-c', 'printf ready; sleep 30']))
        sent = self.wait_state(record['id'], {'running', 'exited'})
        self.assertEqual(sent['title'], title)
        self.assertNotIn('instructions_truncated', sent)
        self.client.call('session.stop', {'id': record['id']})
        self.wait_state(record['id'], {'stopped', 'exited'})



def escaped_instructions():
    """32 KiB whose JSON escaping nearly fills the 64 KiB launch request:
    stored, the record repeats them escaped in the effective prompt, and a
    cleanup journal escapes that record again."""
    text = 'Quote-heavy log\n' + '"' * (28 * 1024)
    return text + 'q' * (LIMIT - len(text.encode()))


class LongInstructionsWorkspaceTests(unittest.TestCase):
    """Workspace records that copy the session record still fit (review of
    RG2): cleanup journals and incomplete annotations."""
    setUp = cleanup.CleanupCommitTests.setUp
    tearDown = cleanup.CleanupCommitTests.tearDown
    git = cleanup.CleanupCommitTests.git
    state = cleanup.CleanupCommitTests.state
    wait_state = cleanup.CleanupCommitTests.wait_state
    call_commit = cleanup.CleanupCommitTests.call_commit
    scope = TaskInstructionsTests.scope
    fake_claude = TaskInstructionsTests.fake_claude
    git_fault = incomplete.WorkspaceIncompleteTests.git_fault
    sql = incomplete.WorkspaceIncompleteTests.sql
    iso = incomplete.WorkspaceIncompleteTests.iso
    metadata = incomplete.WorkspaceIncompleteTests.metadata

    def start(self):
        title = escaped_instructions()
        self.assertEqual(len(title.encode()), LIMIT)
        fake, _ = self.fake_claude()
        return self.client.call('session.start', dict(
            id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Claude Code',
            integration='claude_hooks', program=str(fake), args=[], requested_scope=self.scope()))

    def stored(self, key, table='metadata'):
        column, where = ('value', 'key') if table == 'metadata' else ('data', 'id')
        return self.sql(f'SELECT length(CAST({column} AS BLOB)) FROM {table} WHERE {where}=?', (key,))[0][0]

    def test_a_scoped_task_at_the_bound_is_cleaned_up_and_deleted(self):
        record = self.start()
        self.wait_state(record['id'], {'running'})
        self.client.call('session.stop', {'id': record['id']})
        session = self.wait_state(record['id'], {'stopped', 'exited'})
        self.assertGreater(self.stored(record['id'], 'sessions'), 64 * 1024, 'past the former journal bound')
        preview = self.client.call('session.workspace.cleanup.preview', {'id': record['id']})
        self.assertTrue(preview['eligible'], preview)
        answer = self.call_commit(dict(
            version=2, request_id=str(uuid.uuid4()), confirmed=True, session_id=session['id'],
            workspace=session['workspace'], branch=session['branch'], base_commit=session['base_commit'],
            expected_head=preview['workspace_head'], target_ref=preview['target_ref'],
            expected_target=preview['target_commit']))
        self.assertEqual((answer['kind'], answer['branch_deleted']), ('removed', True), answer)
        self.assertFalse(Path(session['workspace']).exists())
        self.assertGreater(self.stored('workspace_cleanup:' + record['id']), 128 * 1024, 'the journal copies the record')
        self.assertEqual(self.client.call('session.workspace.cleanup.status', {'id': record['id']})['kind'], 'removed')
        self.client.call('session.delete', {'id': record['id']})
        self.assertFalse(any(s['id'] == record['id'] for s in self.client.call('snapshot')['sessions']))

    def test_a_scoped_task_at_the_bound_is_recorded_incomplete(self):
        prefix = str(self.directory / 'workspaces')
        action = ('for arg in "$@"; do case "$arg" in ' + shlex.quote(prefix)
                  + '/*) mkdir -p "$arg"; printf partial-retained > "$arg/retain-me";; esac; done\nexit 57')
        with self.git_fault(action):
            record = self.start()
            session = self.wait_state(record['id'], {'failed'})
        self.assertEqual(self.client.call('session.workspace.inspect', {'id': session['id']})['kind'], 'incomplete')
        answer = self.client.call('session.workspace.record_incomplete', {'id': session['id']})
        self.assertTrue(answer['annotation_recorded'], answer)
        self.assertGreater(self.stored('workspace_incomplete:' + session['id']), 64 * 1024, 'the annotation copies the record')
        self.assertEqual((Path(session['workspace']) / 'retain-me').read_text(), 'partial-retained')


if __name__ == '__main__':
    unittest.main()
