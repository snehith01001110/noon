#!/usr/bin/env python3
"""AT1: the files a user attaches to a new task. Sent in pieces before the task exists
(`attachment.put`), they are in its own folder when it starts, byte for byte and listed on
its record, or it doesn't start; the repository never has them; nothing is left by a task
that is removed, cancelled or never started. Stand-in agents, disposable repositories,
private app data."""
import base64
import hashlib
import json
import os
import signal
import tempfile
import time
import unittest
import uuid
from unittest import mock

import leftover_audit
import test_agent_options as options
import test_codex_activity as codex
import test_runtime as runtime

PNG = b'\x89PNG\r\n\x1a\n' + bytes(range(256)) * 40
PIECE = 256 * 1024


class AttachmentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Removing a task looks through the agents' histories: never the user's own here.
        home = cls.enterClassContext(tempfile.TemporaryDirectory(prefix='atlas-agents-'))
        cls.enterClassContext(mock.patch.dict(os.environ, CLAUDE_CONFIG_DIR=f'{home}/claude', CODEX_HOME=f'{home}/codex'))

    for name in ('setUp', 'tearDown', 'git', 'state', 'wait_state', 'output', 'launch'):
        locals()[name] = vars(runtime.RuntimeTests)[name]
    del name

    def restart(self, **more):
        self.client.close()
        self.client = runtime.Client(self.directory, env=os.environ | more)
        self.client.call('hello')  # its start is over: what the last one left is swept

    def attachment(self, number, name, content, kind='file'):
        stored = f'{number}-' + ''.join(c if c.isascii() and (c.isalnum() or c in '.-_') else '-' for c in name)
        return dict(file=stored, name=name, kind=kind, size=len(content), sha256=hashlib.sha256(content).hexdigest())

    def put(self, task, attachment, content, offset, end=None, started=None, **call):
        data = base64.b64encode(content[offset:end]).decode()
        more = {} if started is None else dict(started=started)
        return self.client.call('attachment.put', dict(attachment, task=task, offset=offset, data=data, **more), **call)

    def send(self, task, attachment, content):
        received, done = 0, False
        while not done:
            reply = self.put(task, attachment, content, received, received + PIECE)
            received, done = reply['received'], reply['done']
        self.assertEqual(received, len(content))

    def params(self, attachments, title='look at these', **more):
        fake = self.root / 'claude'
        if not fake.exists():
            fake.write_text(options.FAKE_CLAUDE)
            fake.chmod(0o700)
        return dict(id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Claude Code', program=str(fake),
                    args=[], integration='claude_hooks', attachments=attachments, **more)

    def two(self):
        """An image and a file of several pieces, whose name is nothing a path may hold."""
        log = os.urandom(3 * PIECE + 17)
        return [(self.attachment(1, 'Screenshot 2026-12-25, 10.14.png', PNG, 'image'), PNG),
                (self.attachment(2, 'sérver log.txt', log), log)]

    def uploads(self, task):
        return self.directory / 'attachment-uploads' / task

    def folder(self, task):
        return self.directory / 'task-temp' / task / 'attachments'

    def assert_delivered(self, task, files):
        self.assertEqual({p.name: p.read_bytes() for p in self.folder(task).iterdir()},
                         {a['file']: content for a, content in files})
        self.assertFalse(self.uploads(task).exists())
        self.assertEqual(self.folder(task).stat().st_mode & 0o777, 0o700)

    def sessions(self):
        return {s['id']: s for s in self.client.call('snapshot')['sessions']}

    def finish(self, task):
        self.client.call('session.stop', {'id': task})
        self.wait_state(task, {'stopped', 'exited'})

    def remove(self, task):
        preview = self.client.call('session.discard.preview', {'id': task})
        states = {w['session_id']: w['state'] for w in preview['workspaces']}
        self.client.call('session.discard', {'id': task, 'confirmed': True, 'states': states}, timeout=40)

    def until(self, condition, what, seconds=20):
        deadline = time.monotonic() + seconds
        while not condition():
            self.assertLess(time.monotonic(), deadline, what)
            time.sleep(.05)

    def nothing_left(self):
        self.until(lambda: leftover_audit.leftovers(self.directory, [self.repo]) == [], 'nothing is left')

    def test_a_task_starts_with_its_files_and_removing_it_leaves_nothing(self):
        self.assertIn('task_attachments_v1', self.client.call('hello')['capabilities'])
        files = self.two()
        start = self.params([a for a, _ in files])
        for attachment, content in files:
            self.send(start['id'], attachment, content)
        session = self.client.call('session.start', start)
        self.assertEqual(session['attachments'], start['attachments'])
        self.wait_state(session['id'], {'running'})
        self.assert_delivered(session['id'], files)
        self.assertEqual(self.sessions()[session['id']]['attachments'], start['attachments'])
        status = runtime.subprocess.run(['git', '-C', session['workspace'], 'status', '--porcelain', '--ignored'],
                                        capture_output=True, check=True).stdout
        self.assertEqual(status, b'')
        # The same launch again is the same task; other files are another launch.
        self.assertEqual(self.client.call('session.start', start)['id'], session['id'])
        fewer = dict(start, attachments=start['attachments'][:1])
        self.assertIn('different launch', self.client.call('session.start', fewer, error=True))
        self.assertEqual(len(self.sessions()), 1)
        # A client whose reply was lost sends them again: they are there. Others are refused.
        self.assertEqual(self.put(session['id'], files[0][0], PNG, 0), dict(received=len(PNG), done=True))
        late = self.attachment(3, 'late.txt', b'late')
        self.assertIn('already started', self.put(session['id'], late, b'late', 0, error=True))
        # Stop and Resume keep them.
        self.finish(session['id'])
        self.assertEqual(self.client.call('session.resume', {'id': session['id']})['state'], 'running')
        self.assert_delivered(session['id'], files)
        self.finish(session['id'])
        self.remove(session['id'])
        self.assertFalse(self.folder(session['id']).parent.exists())
        self.nothing_left()

    def test_a_start_whose_files_are_not_all_there_saves_nothing(self):
        files = self.two()
        start = self.params([a for a, _ in files])
        def refused(start):
            return self.client.call('session.start', start, error=True)
        self.assertIn("didn't finish uploading", refused(start))
        self.send(start['id'], *files[0])
        self.assertIn("didn't finish uploading", refused(start))
        self.put(start['id'], *files[1], 0, PIECE)
        self.assertIn("didn't finish uploading", refused(start))
        self.send(start['id'], *files[1])
        changed = [dict(files[0][0], sha256='0' * 64), files[1][0]]
        self.assertIn("didn't finish uploading", refused(dict(start, attachments=changed)))
        self.assertIn('at most 10', refused(dict(start, attachments=[files[0][0]] * 11)))
        self.assertIn('invalid attachment file name', refused(dict(start, attachments=[dict(files[0][0], file='1-../../x')])))
        plain = dict(start, provider='Shell', program='/bin/sh', integration=None)
        self.assertIn('Attachments are for Claude Code and Codex', refused(plain))
        self.assertEqual(self.sessions(), {})
        self.assertFalse((self.directory / 'task-temp' / start['id']).exists())
        # What had arrived was kept meanwhile: the start goes on from there.
        session = self.client.call('session.start', start)
        self.wait_state(session['id'], {'running'})
        self.assert_delivered(session['id'], files)
        self.finish(session['id'])

    def test_a_task_without_attachments_is_as_before(self):
        start = self.params([])
        del start['attachments']
        session = self.client.call('session.start', start)
        self.wait_state(session['id'], {'running'})
        self.assertNotIn('attachments', self.sessions()[session['id']])
        self.assertEqual(list(self.folder(session['id']).iterdir()), [])  # for what it gets later (AT4)
        self.finish(session['id'])

    def later(self, task, name, content, kind='file', **call):
        """Sends one file to a task that has started; the last reply."""
        attachment, reply = self.attachment(1, name, content, kind), dict(received=0, done=False)
        while not reply['done']:
            at = reply['received']
            reply = self.put(task, attachment, content, at, at + PIECE, started=True, **call)
            if call.get('error'):
                return reply
        return reply

    def test_a_started_task_takes_more_files(self):
        # AT4: each goes under the next number, and the reply says where the agent finds it.
        self.assertIn('later_attachments_v1', self.client.call('hello')['capabilities'])
        files = self.two()
        start = self.params([a for a, _ in files])
        for attachment, content in files:
            self.send(start['id'], attachment, content)
        task = self.client.call('session.start', start)['id']
        self.wait_state(task, {'running'})
        log = os.urandom(2 * PIECE + 5)
        reply = self.later(task, 'later.log', log)
        self.assertEqual(os.path.basename(reply['path']), '3-later.log')
        self.assertEqual(os.path.realpath(reply['path']), str((self.folder(task) / '3-later.log').resolve()))
        self.assertNotIn(' ', reply['path'])
        picture = self.later(task, 'Pasted image.png', PNG + b'other', 'image')
        self.assertEqual(os.path.basename(picture['path']), '4-Pasted-image.png')
        expected = {a['file']: c for a, c in files} | {'3-later.log': log, '4-Pasted-image.png': PNG + b'other'}
        has = lambda: {p.name: p.read_bytes() for p in self.folder(task).iterdir()}
        self.assertEqual(has(), expected)
        self.assertEqual((self.folder(task) / '3-later.log').stat().st_mode & 0o777, 0o600)
        self.assertFalse(self.uploads(task).exists())
        # The reply was lost and the last piece comes again: the same file.
        again = self.put(task, self.attachment(1, 'later.log', log), log, 2 * PIECE, started=True)
        self.assertEqual(again, reply)
        # An upload left unfinished gives way to another one.
        self.assertFalse(self.put(task, self.attachment(1, 'half.bin', log), log, 0, PIECE, started=True)['done'])
        self.assertTrue(self.later(task, 'whole.txt', b'whole')['path'].endswith('/5-whole.txt'))
        expected['5-whole.txt'] = b'whole'
        self.assertEqual(has(), expected)
        # The record lists what came with the instructions; an ended task takes files too,
        # and Resume and a restart keep them.
        self.assertEqual(self.sessions()[task]['attachments'], start['attachments'])
        self.finish(task)
        self.assertTrue(self.later(task, 'ended.txt', b'ended')['path'].endswith('/6-ended.txt'))
        expected['6-ended.txt'] = b'ended'
        self.assertFalse(self.put(task, self.attachment(1, 'half.bin', log), log, 0, PIECE, started=True)['done'])
        self.restart()
        self.assertEqual(has(), expected)
        self.assertFalse(self.uploads(task).exists())
        self.assertEqual(self.client.call('session.resume', {'id': task})['state'], 'running')
        self.assertEqual(has(), expected)
        self.finish(task)
        self.remove(task)
        self.nothing_left()
        self.assertIn('was removed', self.later(task, 'gone.txt', b'gone', error=True))
        self.nothing_left()

    def test_a_started_task_keeps_the_limits_and_its_own_folder(self):
        start = self.params([])
        task = self.client.call('session.start', start)['id']
        self.wait_state(task, {'running'})
        self.assertIn("isn't a PNG", self.later(task, 'not.png', b'text', 'image', error=True))
        for n in range(10):
            self.later(task, f'{n}.txt', b'%d' % n)
        self.assertIn('up to 10', self.later(task, 'more.txt', b'more', error=True))
        self.assertEqual(len(list(self.folder(task).iterdir())), 10)
        # Counted over the folder, whoever wrote there.
        for path in self.folder(task).iterdir():
            path.unlink()
        with (self.folder(task) / 'large').open('wb') as large:
            large.truncate(50 * 1024 * 1024 - 3)
        self.assertIn('50 MB', self.later(task, 'more.txt', b'more', error=True))
        # The agent put a link in the folder's place: nothing is written where it leads.
        self.folder(task).rename(self.folder(task).with_name('moved'))
        elsewhere = self.root / 'elsewhere'
        elsewhere.mkdir(mode=0o700)
        self.folder(task).symlink_to(elsewhere)
        self.assertTrue(self.later(task, 'more.txt', b'more', error=True))
        self.assertEqual(list(elsewhere.iterdir()), [])
        self.finish(task)

    def test_an_upload_is_checked(self):
        task = str(uuid.uuid4())
        text = self.attachment(1, 'a.png', b'not a picture', 'image')
        self.assertIn("isn't a PNG", self.put(task, text, b'not a picture', 0, error=True))
        wrong = self.attachment(2, 'b.txt', b'right')
        self.assertIn("didn't arrive as it was sent", self.put(task, wrong, b'wrong', 0, error=True))
        large = dict(wrong, size=20 * 1024 * 1024 + 1)
        self.assertIn('larger than 20 MB', self.put(task, large, b'x', 0, error=True))
        for bad in (dict(task='../x'), dict(file='2-a/b'), dict(kind='folder'), dict(data='***'), dict(surprise=1), dict(offset=-1)):
            params = dict(wrong, task=task, offset=0, data=base64.b64encode(b'right').decode()) | bad
            self.client.call('attachment.put', params, error=True)
        self.assertTrue(self.put(task, wrong, b'right', 0)['done'])

    def test_a_waiting_task_keeps_its_files_until_it_starts(self):
        awaited, _ = self.launch('sleep 600')
        self.wait_state(awaited['id'], {'running'})
        files = self.two()
        start = self.params([a for a, _ in files])
        wait = dict(start=start, after=awaited['id'])
        self.assertIn("didn't finish uploading", self.client.call('session.after.create', wait, error=True))
        for attachment, content in files:
            self.send(start['id'], attachment, content)
        waiting = self.client.call('session.after.create', wait)
        self.assertEqual(self.client.call('session.after.create', wait), waiting)
        self.restart()
        self.assertTrue(self.uploads(start['id']).exists())
        self.client.call('session.after.start', {'id': start['id']})
        self.wait_state(start['id'], {'running'})
        self.assert_delivered(start['id'], files)
        # A cancelled one's go.
        other = dict(self.params([files[0][0]]))
        self.send(other['id'], *files[0])
        self.client.call('session.after.create', dict(start=other, after=start['id']))
        self.client.call('session.after.cancel', {'id': other['id']})
        self.assertFalse(self.uploads(other['id']).exists())
        self.until(lambda: not (self.directory / 'removing').exists(), 'the cancelled files are deleted')
        self.finish(start['id'])

    def die(self):
        self.client.process.send_signal(signal.SIGKILL)
        self.client.process.wait(timeout=10)

    def test_a_runtime_killed_between_pieces_goes_on(self):
        files = self.two()
        start = self.params([a for a, _ in files])
        self.send(start['id'], *files[0])
        self.put(start['id'], *files[1], 0, PIECE)
        self.die()
        self.restart()
        self.assertIn("didn't finish uploading", self.client.call('session.start', start, error=True))
        self.assertEqual(self.put(start['id'], *files[1], 0, 0), dict(received=PIECE, done=False))
        self.send(start['id'], *files[1])
        session = self.client.call('session.start', start)
        self.wait_state(session['id'], {'running'})
        self.assert_delivered(session['id'], files)
        self.finish(session['id'])

    def test_a_runtime_killed_before_the_files_are_moved_moves_them_at_its_next_start(self):
        self.restart(ATLAS_TEST_DISCARD_DIE='attachments_adopt')
        files = self.two()
        start = self.params([a for a, _ in files])
        for attachment, content in files:
            self.send(start['id'], attachment, content)
        with self.assertRaises(AssertionError):
            self.client.call('session.start', start)
        self.assertEqual(self.client.process.wait(timeout=10), -signal.SIGABRT)
        self.assertTrue(self.uploads(start['id']).exists())
        self.assertIn('unmoved attachments', str(leftover_audit.leftovers(self.directory, [self.repo])))
        self.restart()
        self.assert_delivered(start['id'], files)
        self.assertIn(self.sessions()[start['id']]['state'], ('interrupted', 'failed'))
        self.remove(start['id'])
        self.nothing_left()

    def test_an_upload_no_task_used_goes_after_a_day(self):
        a = self.attachment(1, 'a.txt', b'text')
        old, new = str(uuid.uuid4()), str(uuid.uuid4())
        for task in (old, new):
            self.send(task, a, b'text')
        self.assertEqual(leftover_audit.leftovers(self.directory, [self.repo]), [])
        before = time.time() - 25 * 60 * 60
        for path in [*self.uploads(old).iterdir(), self.uploads(old)]:
            os.utime(path, (before, before))
        self.assertIn('unused attachments', str(leftover_audit.leftovers(self.directory, [self.repo])))
        self.restart()
        self.assertFalse(self.uploads(old).exists())
        self.assertTrue(self.uploads(new).exists())
        self.nothing_left()

    # AT2: what each agent is given.
    argv = options.AgentOptionsTests.argv
    fake_provider = codex.CodexActivityTests.fake_provider

    def told(self, task, files):
        """The block after the instructions; its paths are the agent's own TMPDIR's."""
        folder = f'/tmp/noon-tmp-{os.geteuid()}/{task}/attachments'
        self.assertEqual(os.path.realpath(folder), os.path.realpath(self.folder(task)))
        (image, _), (log, _) = files
        return folder, ('\n\nAttached files (Noon saved these copies for this task, outside the repository; '
                        'read each one before you start):\n'
                        f'1. {folder}/{image["file"]} (image; was "{image["name"]}")\n'
                        f'2. {folder}/{log["file"]} (file, 787 KB; was "{log["name"]}")')

    def sent(self, **more):
        files = self.two()
        start = self.params([a for a, _ in files], **more)
        for attachment, content in files:
            self.send(start['id'], attachment, content)
        return start, files

    def test_claude_code_is_told_and_may_read_them(self):
        for tools in (True, False):
            with self.subTest(tools=tools):
                start, files = self.sent(agent_options=['--model', 'opus', '--effort', 'high'], agent_tools=tools)
                task = self.client.call('session.start', start)['id']
                self.wait_state(task, {'running'})
                folder, block = self.told(task, files)
                argv = self.argv(task)
                self.assertEqual(argv[:4], start['agent_options'])
                self.assertEqual(argv[-2:], ['--', start['title'] + block])
                rules = (['mcp__noon__*'] if tools else []) + [f'Read(/{folder}/**)', f'Read(/{os.path.realpath(folder)}/**)']
                at = argv.index('--allowedTools') + 1
                self.assertEqual(argv[at:-2], rules)
                self.assertNotIn('--add-dir', argv)
                # The record keeps the instructions as the user wrote them.
                self.assertEqual(self.sessions()[task]['title'], start['title'])
                self.assertNotIn('effective_prompt', self.sessions()[task])
                self.finish(task)
                self.client.call('session.resume', {'id': task})
                resumed = self.argv(task, 2)
                at = resumed.index('--allowedTools') + 1
                self.assertEqual(resumed[at:-2], rules)
                self.assertEqual(resumed[-2], '--resume')
                self.finish(task)
                # The agent put a link in the folder's place: no rule for where it leads.
                self.folder(task).rename(self.folder(task).with_name('moved'))
                self.folder(task).symlink_to(self.root)
                self.client.call('session.resume', {'id': task})
                swapped = self.argv(task, 3)
                self.assertFalse([a for a in swapped if a.startswith('Read(')], swapped)
                self.finish(task)

    def test_codex_gets_images_as_images_and_every_path(self):
        fake = self.fake_provider()
        kept = fake.with_suffix('.argv')
        for integration, hooks in (('codex_hooks', True), ('codex_terminal', False)):
            with self.subTest(integration=integration):
                kept.unlink(missing_ok=True)
                start, files = self.sent(agent_options=['--model', 'gpt-5.5'])
                start.update(provider='Codex', program=str(fake), integration=integration)
                task = self.client.call('session.start', start)['id']
                self.wait_state(task, {'running'})
                self.until(lambda: kept.exists() and kept.read_text(), 'the agent started')
                folder, block = self.told(task, files)
                argv = json.loads(kept.read_text())
                self.assertEqual(argv[:4], ['--model', 'gpt-5.5', f'--image={folder}/{files[0][0]["file"]}', '--no-daemon'])
                self.assertEqual(argv[-2:], ['--', start['title'] + block])
                self.assertEqual([a for a in argv if a.startswith(('--image', '-i'))], argv[2:3])
                self.assertEqual(any(a.startswith('hooks.') for a in argv), hooks)
                self.finish(task)
                kept.unlink()
                self.client.call('session.resume', {'id': task})
                self.until(lambda: kept.exists() and kept.read_text(), 'the agent resumed')
                resumed = json.loads(kept.read_text())
                self.assertEqual(resumed[:4], ['resume', '--last', '--model', 'gpt-5.5'])
                self.assertFalse([a for a in resumed if a.startswith('--image') or 'Attached files' in a])
                self.finish(task)

    def test_typing_stays_responsive_during_an_upload(self):
        echo, _ = self.launch('stty -echo; cat')
        self.wait_state(echo['id'], {'running'})
        content = os.urandom(20 * 1024 * 1024)
        attachment = self.attachment(1, 'large.bin', content)
        task, replies, latencies = str(uuid.uuid4()), {}, []

        def request(identity, method, params):
            self.client.process.stdin.write(json.dumps(dict(version=1, id=identity, method=method, params=params)).encode() + b'\n')
            self.client.process.stdin.flush()

        def reply(identity):
            while identity not in replies:
                message = self.client.messages.get(timeout=12)
                replies[message['id']] = message
            self.assertNotIn('error', replies[identity])
            return replies[identity]['result']

        received = 0
        while received < len(content):
            piece = base64.b64encode(content[received:received + PIECE]).decode()
            request(f'put-{received}', 'attachment.put', dict(attachment, task=task, offset=received, data=piece))
            began = time.monotonic()
            request(f'typed-{received}', 'session.input', {'id': echo['id'], 'data': base64.b64encode(b'typed\n').decode()})
            reply(f'typed-{received}')
            latencies.append(time.monotonic() - began)
            received = reply(f'put-{received}')['received']
        latencies.sort()
        p95 = latencies[int(len(latencies) * .95)]
        print(f'typing during an upload: p95 {p95 * 1000:.1f} ms, max {latencies[-1] * 1000:.1f} ms over {len(latencies)}')
        self.assertLess(p95, .15)
        self.assertLess(latencies[-1], 1)
        self.finish(echo['id'])


if __name__ == '__main__':
    unittest.main()
