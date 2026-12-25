#!/usr/bin/env python3
"""ED0: `files.write`, the user's own save of a text file in a task's workspace
or a project's checkout, against real Git repositories and ISO workspaces.
Every refusal must leave every byte and every stamp as it was. Disposable
repositories, a local bare "origin" and private runtime data only; no installed
agent runs (a Codex stand-in reports provider states).
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import shlex
import stat
import subprocess
import time
import unittest
import uuid

import test_codex_activity as codex
import test_repository as repository
import test_runtime as runtime


def ident(path):
    return base64.b64encode(os.fsencode(path)).decode()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def snapshot(folder):
    """Every entry under `folder` (links never followed, a `.git` folder
    skipped): its kind, bytes or link target, and its full stamp."""
    seen = {}
    for directory, folders, files in os.walk(folder, followlinks=False):
        folders[:] = [f for f in folders if f != '.git']
        for name in folders + files:
            path = Path(directory) / name
            info = path.lstat()
            if stat.S_ISREG(info.st_mode):
                content = path.read_bytes()
            elif stat.S_ISLNK(info.st_mode):
                content = os.readlink(path)
            else:
                content = None
            seen[str(path.relative_to(folder))] = (
                stat.S_IFMT(info.st_mode), content, info.st_ino, info.st_dev, info.st_size,
                info.st_mtime_ns, info.st_ctime_ns, info.st_mode, info.st_nlink)
    return seen


class FilesWriteTests(unittest.TestCase):
    setUp = repository.RepositoryTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    configure = staticmethod(repository.RepositoryTests.configure)
    ogit = repository.RepositoryTests.ogit
    hook = repository.RepositoryTests.hook
    operate = repository.RepositoryTests.operate
    wait = repository.RepositoryTests.wait
    slow_filter = staticmethod(repository.RepositoryTests.slow_filter)
    slow_files = staticmethod(repository.RepositoryTests.slow_files)
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    fake_provider = codex.CodexActivityTests.fake_provider
    start_codex = codex.CodexActivityTests.start_codex
    wait_agent = codex.CodexActivityTests.wait_agent
    emit = codex.CodexActivityTests.emit

    # Helpers

    def task(self, command='sleep 120'):
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='ED0 fixture',
                                               provider='Shell', program='/bin/sh', args=['-c', command]))
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            state = self.state(identity)
            if state['state'] in ('running', 'exited') and state.get('base_commit'):
                if command == 'true' and state['state'] != 'exited':
                    time.sleep(.04)
                    continue
                return {'session': identity}, Path(state['workspace']), state
            time.sleep(.04)
        self.fail(f'task did not start: {state}')

    def project_root(self):
        return {'project': self.project}

    def write(self, root, path, data, expected, mode=None, error=False):
        params = dict(root=root, id=ident(path), base64=base64.b64encode(data).decode(), expected_digest=expected)
        if mode is not None:
            params['mode'] = mode
        return self.client.call('files.write', params, error=error, timeout=30)

    def read(self, root, path):
        return self.client.call('files.read', dict(root=root, id=ident(path)))

    def temporaries(self, folder):
        return [str(p) for p in Path(folder).rglob('.noon-write-*') if '.git' not in p.parts]

    def assertRefused(self, reply, reason):
        self.assertEqual((reply.get('result'), reply.get('reason')), ('refused', reason), reply)
        self.assertTrue(reply.get('detail'), reply)

    def wgit(self, workspace, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(workspace), *args], stderr=subprocess.STDOUT).decode()

    # Tests

    def test_capabilities_and_read_digests(self):
        capabilities = self.client.call('hello')['capabilities']
        self.assertIn('frames_v2', capabilities)
        self.assertIn('files_write_v1', capabilities)
        root, workspace, _ = self.task()
        (workspace / 'bin.dat').write_bytes(b'a\0b')
        (workspace / 'bad.txt').write_bytes(b'ok \xff\n')
        (workspace / 'big.txt').write_bytes(b'x\n' * (1024 * 1024 + 1))
        text = self.read(root, 'README.md')
        self.assertEqual(text['digest'], sha(b'fixture\n'))
        info = (workspace / 'README.md').lstat()
        self.assertEqual(text['stamp'], dict(dev=info.st_dev, ino=info.st_ino, size=info.st_size,
                                             mtime=[int(info.st_mtime), info.st_mtime_ns % 10**9],
                                             ctime=[int(info.st_ctime), info.st_ctime_ns % 10**9], mode=info.st_mode))
        # Only an exact reply has a digest.
        for path in ('bin.dat', 'bad.txt', 'big.txt'):
            reply = self.read(root, path)
            self.assertIsNone(reply['digest'], path)
            self.assertIn('ino', reply['stamp'])

    def test_replace_create_and_read_back(self):
        root, workspace, _ = self.task()
        before = self.read(root, 'README.md')
        reply = self.write(root, 'README.md', b'saved by the user\n', before['digest'])
        self.assertEqual(reply['result'], 'written', reply)
        self.assertEqual(reply['digest'], sha(b'saved by the user\n'))
        self.assertEqual(reply['size'], len(b'saved by the user\n'))
        self.assertEqual((workspace / 'README.md').read_bytes(), b'saved by the user\n')
        after = self.read(root, 'README.md')
        self.assertEqual(after['digest'], reply['digest'])
        self.assertEqual(after['stamp'], reply['stamp'])
        self.assertIsInstance(reply['observed_at'], int)
        # Create a file that must not exist, executable on request.
        self.assertRefused(self.write(root, 'dir new/run.sh', b'#!/bin/sh\n', '', mode=0o755), 'in_the_way')
        self.assertFalse((workspace / 'dir new').exists(), 'folders are never created')
        (workspace / 'tools').mkdir()
        reply = self.write(root, 'tools/run.sh', b'#!/bin/sh\necho hi\n', '', mode=0o755)
        self.assertEqual(reply['result'], 'written', reply)
        self.assertEqual((workspace / 'tools/run.sh').stat().st_mode & 0o777, 0o755)
        reply = self.write(root, 'tools/plain.txt', b'plain\n', '')
        self.assertEqual((workspace / 'tools/plain.txt').stat().st_mode & 0o777, 0o644)
        # An existing file's mode is kept.
        (workspace / 'tools/run.sh').chmod(0o755)
        reply = self.write(root, 'tools/run.sh', b'#!/bin/sh\necho bye\n', sha(b'#!/bin/sh\necho hi\n'))
        self.assertEqual(reply['result'], 'written', reply)
        self.assertEqual((workspace / 'tools/run.sh').stat().st_mode & 0o777, 0o755)
        # The project's checkout is a root too.
        reply = self.write(self.project_root(), 'README.md', b'project\n', sha(b'fixture\n'))
        self.assertEqual(reply['result'], 'written', reply)
        self.assertEqual((self.repo / 'README.md').read_bytes(), b'project\n')
        self.assertEqual(self.temporaries(workspace) + self.temporaries(self.repo), [])

    def test_requests_are_checked_before_any_work(self):
        root, workspace, _ = self.task()
        before = snapshot(workspace)
        digest = sha(b'fixture\n')
        for bad in ['../outside', '/etc/passwd', '.git/config', 'dir/.GIT/HEAD', 'a//b', '.git']:
            self.assertRefused(self.write(root, bad, b'x', digest), 'path_invalid')
        # Malformed requests are errors.
        self.assertIn('expected_digest', self.write(root, 'README.md', b'x', 'ABC', error=True))
        self.assertIn('expected_digest', self.write(root, 'README.md', b'x', digest.upper(), error=True))
        self.assertIn('mode', self.write(root, 'README.md', b'x', digest, mode=0o755, error=True))
        self.assertIn('mode', self.write(root, 'x.txt', b'x', '', mode=0o777, error=True))
        self.client.call('files.write', dict(root=root, id=ident('README.md'), base64='not base64!',
                                             expected_digest=digest), error=True)
        self.client.call('files.write', dict(root=root, id=ident('README.md'), base64='', expected_digest=digest,
                                             extra=True), error=True)
        self.client.call('files.write', dict(root={'session': str(uuid.uuid4())}, id=ident('README.md'),
                                             base64='', expected_digest=digest), error=True)
        self.assertEqual(snapshot(workspace), before)

    def test_changed_on_disk_returns_what_is_there(self):
        root, workspace, _ = self.task()
        opened = self.read(root, 'README.md')
        (workspace / 'README.md').write_text('edited in another editor\n')
        before = snapshot(workspace)
        reply = self.write(root, 'README.md', b'mine\n', opened['digest'])
        self.assertRefused(reply, 'changed_on_disk')
        self.assertEqual(reply['digest'], sha(b'edited in another editor\n'))
        self.assertEqual(reply['stamp']['ino'], (workspace / 'README.md').lstat().st_ino)
        # Create over an existing file.
        reply = self.write(root, 'README.md', b'mine\n', '')
        self.assertRefused(reply, 'changed_on_disk')
        self.assertEqual(reply['digest'], sha(b'edited in another editor\n'))
        # Save a file that was deleted meanwhile.
        reply = self.write(root, 'deleted.txt', b'mine\n', sha(b'old\n'))
        self.assertRefused(reply, 'changed_on_disk')
        self.assertNotIn('digest', reply)
        self.assertEqual(snapshot(workspace), before)
        # Overwrite with the digest just returned.
        current = self.write(root, 'README.md', b'mine\n', '')['digest']
        self.assertEqual(self.write(root, 'README.md', b'mine\n', current)['result'], 'written')

    def test_refusals_leave_every_byte_and_stamp(self):
        root, workspace, _ = self.task()
        outside = self.root / 'outside'
        outside.mkdir()
        (outside / 'secret.txt').write_text('secret\n')
        (workspace / 'leaf.txt').symlink_to(outside / 'secret.txt')
        (workspace / 'linked').symlink_to(outside)
        (workspace / 'folder').mkdir()
        os.mkfifo(workspace / 'pipe')
        (workspace / 'plain').write_text('plain\n')
        (workspace / 'hard.txt').write_text('hard\n')
        os.link(workspace / 'hard.txt', self.root / 'hard-link-elsewhere.txt')
        (workspace / 'locked.txt').write_text('locked\n')
        (workspace / 'locked.txt').chmod(0o444)
        cases = [
            ('leaf.txt', sha(b'secret\n'), b'x', 'read_only'),
            ('linked/secret.txt', sha(b'secret\n'), b'x', 'in_the_way'),
            ('linked/new.txt', '', b'x', 'in_the_way'),
            ('folder', sha(b''), b'x', 'read_only'),
            ('pipe', sha(b''), b'x', 'read_only'),
            ('plain/inside.txt', '', b'x', 'in_the_way'),
            ('missing/new.txt', '', b'x', 'in_the_way'),
            ('readme.md', sha(b'fixture\n'), b'x', 'case_conflict'),
            ('readme.md', '', b'x', 'case_conflict'),
            ('FOLDER/new.txt', '', b'x', 'case_conflict'),
            ('README.md', sha(b'fixture\n'), b'text\0with a NUL', 'read_only'),
            ('README.md', sha(b'fixture\n'), b'x' * (2 * 1024 * 1024 + 1), 'read_only'),
            ('hard.txt', sha(b'hard\n'), b'x', 'read_only'),
            ('locked.txt', sha(b'locked\n'), b'x', 'read_only'),
            ('.noon-write-0123', '', b'x', 'path_invalid'),
        ]
        before = (snapshot(workspace), snapshot(outside), (self.root / 'hard-link-elsewhere.txt').read_bytes())
        for path, expected, data, reason in cases:
            self.assertRefused(self.write(root, path, data, expected), reason)
            self.assertEqual((snapshot(workspace), snapshot(outside),
                              (self.root / 'hard-link-elsewhere.txt').read_bytes()), before, path)
        self.assertFalse((workspace / 'missing').exists())
        self.assertNotIn('readme.md', os.listdir(workspace))
        # Exactly 2 MiB is accepted.
        reply = self.write(root, 'README.md', b'x' * (2 * 1024 * 1024), sha(b'fixture\n'))
        self.assertEqual(reply['result'], 'written', reply)
        self.assertEqual(self.temporaries(workspace), [])

    def test_a_leftover_temporary_file_is_neither_followed_nor_in_the_way(self):
        root, workspace, _ = self.task()
        victim = self.root / 'victim.txt'
        victim.write_text('victim\n')
        (workspace / '.noon-write-0123456789abcdef').write_text('a crashed attempt\n')
        (workspace / '.noon-write-link').symlink_to(victim)
        reply = self.write(root, 'README.md', b'after a crash\n', sha(b'fixture\n'))
        self.assertEqual(reply['result'], 'written', reply)
        self.assertEqual(victim.read_text(), 'victim\n')
        self.assertEqual((workspace / '.noon-write-0123456789abcdef').read_text(), 'a crashed attempt\n')
        self.assertTrue((workspace / '.noon-write-link').is_symlink())
        self.assertEqual(sorted(Path(p).name for p in self.temporaries(workspace)),
                         ['.noon-write-0123456789abcdef', '.noon-write-link'])

    def test_agent_working_refuses_and_a_finished_turn_allows(self):
        session, _ = self.start_codex()
        root = {'session': session['id']}
        workspace = Path(session['workspace'])
        before = snapshot(workspace)
        self.assertRefused(self.write(root, 'README.md', b'mine\n', sha(b'fixture\n')), 'agent_working')
        self.assertEqual(snapshot(workspace), before)
        self.emit(session, 'Stop')
        self.wait_agent(session, 'review')
        self.assertEqual(self.write(root, 'README.md', b'mine\n', sha(b'fixture\n'))['result'], 'written')
        # A running task without provider states (a terminal-only agent) is allowed.
        shell, shell_workspace, state = self.task('sleep 120')
        self.assertEqual(state['state'], 'running')
        self.assertEqual(self.write(shell, 'README.md', b'shell\n', sha(b'fixture\n'))['result'], 'written')
        self.assertEqual((shell_workspace / 'README.md').read_text(), 'shell\n')

    def test_refused_while_a_merge_runs(self):
        root, workspace, _ = self.task('true')
        (workspace / 'feature.txt').write_text('feature\n')
        self.wgit(workspace, 'add', 'feature.txt')
        self.wgit(workspace, 'commit', '-qm', 'Feature')
        waiting = self.root / 'merge-hook-waiting'
        release = self.root / 'merge-hook-release'
        fixture = shlex.quote(str(self.root))
        self.hook('pre-merge-commit', f'touch {shlex.quote(str(waiting))} || exit 1; '
                  f'while [ -d {fixture} ] && [ ! -f {shlex.quote(str(release))} ]; do sleep .02; done')
        session = root['session']
        check = self.client.call('session.integration.preflight', {'id': session})
        self.assertEqual(check['result'], 'clean', check)
        request = dict(id=session, target_ref=check['target_ref'], expected_source=check['source_commit'],
                       expected_target=check['target_commit'], request_id=str(uuid.uuid4()))
        try:
            self.client.call('session.integration.merge', request)
            deadline = time.monotonic() + 30
            while not waiting.exists():
                self.assertLess(time.monotonic(), deadline, 'the merge hook did not start')
                time.sleep(.02)
            before = snapshot(workspace)
            self.assertRefused(self.write(root, 'README.md', b'mine\n', sha(b'fixture\n')), 'merging')
            self.assertRefused(self.write(self.project_root(), 'README.md', b'mine\n', sha(b'fixture\n')), 'merging')
            self.assertEqual(snapshot(workspace), before)
        finally:
            release.touch()
        deadline = time.monotonic() + 30
        while self.client.call('session.integration.status', {'request_id': request['request_id']})['state'] in ('requested', 'merging'):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        self.assertEqual(self.write(root, 'README.md', b'mine\n', sha(b'fixture\n'))['result'], 'written')

    def test_a_project_root_is_refused_while_a_pull_updates_it(self):
        self.slow_filter(self.repo)
        self.ogit('pull', '-q', '--ff-only')
        self.slow_files(self.other, self.ogit, count=4)
        self.ogit('push', '-q', 'origin', 'HEAD:main')
        reply = self.operate('pull')
        self.assertEqual(reply['result'], 'started', reply)
        deadline = time.monotonic() + 15
        while '$ git merge' not in self.client.call('project.repository.operation', {'id': self.project})['output']:
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.02)
        reply = self.write(self.project_root(), 'README.md', b'mine\n', sha(b'fixture\n'))
        self.assertRefused(reply, 'repository_operating')
        record = self.wait()
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertEqual((self.repo / 'README.md').read_text(), 'fixture\n')
        self.assertEqual(self.write(self.project_root(), 'README.md', b'mine\n', sha(b'fixture\n'))['result'], 'written')

    def test_one_save_per_file_at_a_time(self):
        root, workspace, _ = self.task()
        client = self.client
        digest = sha(b'fixture\n')
        ids = [str(uuid.uuid4()) for _ in range(3)]
        lines = b''
        for index, (request_id, path) in enumerate(zip(ids, ['README.md', 'README.md', 'readme.MD'])):
            params = dict(root=root, id=ident(path), base64=base64.b64encode(b'save %d\n' % index).decode(),
                          expected_digest=digest)
            lines += json.dumps(dict(version=1, id=request_id, method='files.write', params=params)).encode() + b'\n'
        client.process.stdin.write(lines)
        client.process.stdin.flush()
        replies = {}
        for _ in ids:
            reply = client.messages.get(timeout=30)
            replies[reply['id']] = reply
        self.assertEqual(replies[ids[0]]['result']['result'], 'written', replies)
        for request_id in ids[1:]:
            self.assertEqual(replies[request_id]['error']['code'], 'busy', replies)
        self.assertEqual((workspace / 'README.md').read_text(), 'save 0\n')
        self.assertEqual(self.temporaries(workspace), [])

    def test_a_cleaned_up_or_unknown_workspace_is_unavailable(self):
        root, workspace, _ = self.task('true')
        # A workspace whose folder is gone: nothing is created.
        os.rename(workspace, self.root / 'moved-away')
        reply = self.client.call('files.write', dict(root=root, id=ident('README.md'),
                                                     base64=base64.b64encode(b'x').decode(),
                                                     expected_digest=sha(b'fixture\n')), error=True)
        self.assertIn('no longer exists', reply)
        self.assertFalse(workspace.exists())


if __name__ == '__main__':
    unittest.main()
