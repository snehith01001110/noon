#!/usr/bin/env python3
"""RG2: a task's instructions reach 32 KiB through a real isolated runtime and
PTY; no paid provider. The launch at the bound reaches the agent whole, through
the supervisor's specification; one byte more is refused before any effect; the
once-a-second snapshot carries at most 4 KiB of them and leaves out drafts a
task already started from."""
import json
from pathlib import Path
import time
import unittest
import uuid

import test_runtime as runtime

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
        # Written aside, then renamed, so the test never reads half a prompt.
        fake.write_text('#!/usr/bin/env python3\nimport os, sys\n'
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
        self.assertEqual(received.read_text(encoding='utf-8'), prompt)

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


if __name__ == '__main__':
    unittest.main()
