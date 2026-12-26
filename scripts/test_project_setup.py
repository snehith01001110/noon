#!/usr/bin/env python3
"""FD1–FD2: `project.inspect` says what a folder is and what setting up
version control in it would do; `project.setup` does it as a cancellable,
journaled job and registers the project. Disposable folders and private
runtime data only; the runtime's HOME is a disposable folder, so the user's
global Git configuration is neither read nor written.

`ATLAS_SETUP_LARGE=1` adds the 300,000-small-files inspection (under 10 s).
"""
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

import test_runtime as runtime

IDENTITY = {'name': 'Setup Tests', 'email': 'setup-tests@example.invalid'}


def tree(root):
    """Every path under root but `.git` and `.gitignore`: its kind, content
    hash, mode and modification time (links by their target, never followed)."""
    found = {}
    for folder, dirs, files in os.walk(root):
        rel_folder = os.path.relpath(folder, root)
        if rel_folder == '.git' or rel_folder.startswith('.git' + os.sep):
            continue
        dirs[:] = [d for d in dirs if not (rel_folder == '.' and d == '.git')]
        for name in dirs + files:
            path = os.path.join(folder, name)
            rel = os.path.normpath(os.path.join(rel_folder, name))
            if rel in ('.git', '.gitignore'):
                continue
            stat = os.lstat(path)
            if os.path.islink(path):
                found[rel] = ('link', os.readlink(path))
            elif os.path.isdir(path):
                found[rel] = ('dir', stat.st_mode, stat.st_mtime_ns)
            else:
                found[rel] = ('file', hashlib.sha256(Path(path).read_bytes()).hexdigest(),
                              stat.st_mode, stat.st_mtime_ns)
    return found


class ProjectSetupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-fd-')
        self.root = Path(self.temp.name).resolve()
        self.home = self.root / 'home'
        self.home.mkdir()
        self.directory = self.root / 'state'
        self.clients = []
        self.client = self.start()

    def tearDown(self):
        for client in self.clients:
            try:
                client.close()
            except Exception:
                if client.process.poll() is None:
                    client.process.kill()
        self.temp.cleanup()

    # Helpers

    def env(self, **extra):
        env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_') and not k.startswith('ATLAS_')}
        env.update(HOME=str(self.home), GIT_CEILING_DIRECTORIES=str(self.root), **extra)
        return env

    def start(self, **extra):
        client = runtime.Client(self.directory, env=self.env(**extra))
        client.call('hello')
        self.clients.append(client)
        return client

    def restart(self, **extra):
        self.client.close()
        self.client = self.start(**extra)

    def git(self, folder, *args, check=True):
        env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        env.update(HOME=str(self.home), GIT_CEILING_DIRECTORIES=str(self.root))
        result = subprocess.run(['/usr/bin/git', '-C', str(folder), *args], env=env,
                                capture_output=True, text=True)
        if check:
            self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def folder(self, name, files):
        folder = self.root / name
        for rel, content in files.items():
            path = folder / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content if isinstance(content, bytes) else content.encode())
        folder.mkdir(exist_ok=True)
        return folder

    def inspect(self, path, client=None):
        return (client or self.client).call('project.inspect', {'path': str(path)}, timeout=30)

    def setup(self, path, client=None, **params):
        params.setdefault('identity', IDENTITY)
        if params['identity'] is None:
            del params['identity']
        return (client or self.client).call('project.setup', dict(path=str(path), **params))

    def wait(self, operation_id, states=('done', 'failed', 'cancelled', 'refused'), client=None, seconds=60):
        client = client or self.client
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            record = client.call('project.setup.operation', {'operation_id': operation_id})
            if record is not None and record['state'] in states:
                return record
            time.sleep(.05)
        self.fail(f'setup still running: {record}')

    def run_setup(self, path, **params):
        reply = self.setup(path, **params)
        self.assertEqual(reply['result'], 'started', reply)
        return self.wait(reply['operation_id'])

    def projects(self, client=None):
        return (client or self.client).call('snapshot')['projects']

    def assert_global_untouched(self):
        self.assertFalse((self.home / '.gitconfig').exists())
        self.assertFalse((self.home / '.config' / 'git').exists())

    # FD1: inspect

    def test_each_kind(self):
        plain = self.folder('plain', {'src/main.py': 'print(1)\n'})
        reply = self.inspect(plain)
        self.assertEqual(reply['kind'], 'folder', reply)
        self.assertEqual(reply['root'], str(plain))
        plan = reply['plan']
        self.assertEqual((plan['entries'], plan['bytes'], plan['truncated']), (2, 9, False))
        self.assertEqual(plan['branch'], 'main')
        self.assertEqual(plan['identity'], {'name': None, 'email': None})
        self.assertEqual((plan['has_gitignore'], plan['can_exclude'], plan['warnings']), (False, True, []))
        self.assertIsNone(plan['synced_location'])

        unborn = self.folder('unborn', {'a.txt': 'a\n'})
        self.git(unborn, 'init', '-q', '-b', 'trunk')
        reply = self.inspect(unborn)
        self.assertEqual((reply['kind'], reply['plan']['branch'], reply['plan']['can_exclude']),
                         ('unborn', 'trunk', False), reply)

        repo = self.folder('repo', {'sub/b.txt': 'b\n'})
        self.git(repo, 'init', '-q', '-b', 'main')
        self.git(repo, 'add', '-A')
        self.git(repo, '-c', 'user.name=T', '-c', 'user.email=t@e.invalid', 'commit', '-qm', 'c')
        reply = self.inspect(repo / 'sub')
        self.assertEqual((reply['kind'], reply['root']), ('repository', str(repo)), reply)
        self.assertNotIn('plan', reply)

        for path, reason in [(self.root / 'missing', 'not_a_folder'), (plain / 'src/main.py', 'not_a_folder'),
                             ('relative/path', 'not_a_folder'), (self.home, 'home')]:
            reply = self.inspect(path)
            self.assertEqual((reply['kind'], reply['reason']), ('refused', reason), (path, reply))
        (self.home / 'Desktop').mkdir()
        self.assertEqual(self.inspect(self.home / 'Desktop')['reason'], 'system_folder')
        # By resolved path: a link to the Desktop is the Desktop.
        os.symlink(self.home / 'Desktop', self.root / 'desk')
        self.assertEqual(self.inspect(self.root / 'desk')['reason'], 'system_folder')
        locked = self.folder('locked', {'a': 'a'})
        locked.chmod(0o500)
        try:
            self.assertEqual(self.inspect(locked)['reason'], 'unwritable')
        finally:
            locked.chmod(0o700)
        synced = self.folder('home/Library/Mobile Documents/com~apple~CloudDocs/code', {'a': 'a'})
        plan = self.inspect(synced)['plan']
        self.assertEqual((plan['synced_location'], plan['warnings']), ('icloud', ['synced']))
        (self.home / '.gitconfig').write_text('[user]\n\tname = Global Name\n\temail = g@example.invalid\n')
        plan = self.inspect(plain)['plan']
        self.assertEqual(plan['identity'], {'name': 'Global Name', 'email': 'g@example.invalid'})

    def test_heavy_folders(self):
        folder = self.folder('app', {
            'package.json': '{}',
            'node_modules/left/index.js': 'x',
            'packages/web/node_modules/nested/index.js': 'xy',
            'ignored/node_modules/a.js': 'a',
            'target/debug/out': 'no Cargo.toml beside it',
            'rust/Cargo.toml': '[package]',
            'rust/target/debug/out': 'o',
            'dist/app.js': 'built',
            'src/.DS_Store': 'ds',
        })
        reply = self.inspect(folder)
        heavy = {h['path']: (h['entries'], h['bytes'], h['pattern']) for h in reply['plan']['heavy_folders']}
        self.assertEqual(heavy, {
            '.DS_Store': (1, 2, True), 'dist': (1, 5, False), 'ignored/node_modules': (1, 1, False),
            'node_modules': (2, 1, False), 'packages/web/node_modules': (2, 2, False),
            'rust/target': (2, 1, False)})
        # A plain folder's .gitignore: a line naming the folder skips it.
        (folder / '.gitignore').write_text('ignored/node_modules/\n')
        reply = self.inspect(folder)
        self.assertNotIn('ignored/node_modules', [h['path'] for h in reply['plan']['heavy_folders']])
        self.assertEqual((reply['plan']['has_gitignore'], reply['plan']['can_exclude']), (True, False))
        # A repository with no commits: Git says what it ignores (a pattern too).
        (folder / '.gitignore').write_text('**/web/node_modules\n')
        self.git(folder, 'init', '-q')
        paths = [h['path'] for h in self.inspect(folder)['plan']['heavy_folders']]
        self.assertNotIn('packages/web/node_modules', paths)
        self.assertIn('ignored/node_modules', paths)

    def test_repositories_inside_are_named_and_left_out(self):
        folder = self.folder('many', {'package.json': '{}', 'src/a.js': 'a\n', 'libs/one/one.js': 'one\n',
                                      'libs/one/deep/two.js': 'two\n', 'node_modules/dep/dep.js': 'dep\n',
                                      'notes/.git/readme': 'no repository'})
        for name in ('libs/one/deep', 'libs/one', 'node_modules/dep'):
            self.git(folder / name, 'init', '-q')
            self.git(folder / name, 'add', '-A')
            self.git(folder / name, '-c', 'user.name=T', '-c', 'user.email=t@example.invalid', 'commit', '-qm', 'one')
        # The one inside another isn't named apart; one in a heavy folder says which.
        self.assertEqual(self.inspect(folder)['plan']['nested_repositories'],
                         [{'path': 'libs/one', 'inside': None, 'commits': True},
                          {'path': 'node_modules/dep', 'inside': 'node_modules', 'commits': True}])
        record = self.run_setup(folder, exclude=['node_modules'])
        self.assertEqual(record['state'], 'done', record)
        # What the sheet says: a link to its commit, no files.
        listed = self.git(folder, 'ls-files', '-s')
        self.assertRegex(listed, r'(?m)^160000 [0-9a-f]+ 0\tlibs/one$')
        self.assertNotIn('one.js', listed)
        # A submodule's folder once the project lost its `.git`: ordinary files to Git, the
        # repository inside it isn't. A worktree is one; its branch may be packed.
        lost = self.folder('lost', {'sub/f': 'f\n', 'sub/.git': 'gitdir: ../.git/modules/sub\n', 'sub/in/g': 'g\n'})
        self.git(folder / 'libs/one', 'worktree', 'add', '-q', str(lost / 'tree'))
        self.git(folder / 'libs/one', 'pack-refs', '--all')
        self.git(lost / 'sub/in', 'init', '-q'); self.git(lost / 'sub/in', 'add', '-A')
        self.assertEqual(self.inspect(lost)['plan']['nested_repositories'],
                         [{'path': 'sub/in', 'inside': None, 'commits': False}, {'path': 'tree', 'inside': None, 'commits': True}])
        # Without a commit Git can't add it, which the sheet says beforehand.
        record = self.run_setup(lost)
        self.assertEqual((record['state'], record['reason']), ('failed', 'git_failed'), record)
        self.git(lost / 'sub/in', '-c', 'user.name=T', '-c', 'user.email=t@example.invalid', 'commit', '-qm', 'one')
        record = self.run_setup(lost)
        self.assertEqual(record['state'], 'done', record)
        listed = self.git(lost, 'ls-files', '-s')
        self.assertRegex(listed, r'(?m)^160000 [0-9a-f]+ 0\tsub/in$')
        self.assertRegex(listed, r'(?m)^160000 [0-9a-f]+ 0\ttree$')
        self.assertRegex(listed, r'(?m)^100644 [0-9a-f]+ 0\tsub/f$')
        # Already ignored: not named.
        ignored = self.folder('ignored', {'.gitignore': 'node_modules/\n', 'node_modules/dep/dep.js': 'dep\n'})
        self.git(ignored / 'node_modules/dep', 'init', '-q')
        self.assertEqual(self.inspect(ignored)['plan']['nested_repositories'], [])
        # The same for any ignored folder, told by a plain folder's own lines or by Git.
        for unborn in (False, True):
            ignored = self.folder(f'ignored-{unborn}', {'.gitignore': '/own/\n', 'a.txt': 'a\n', 'own/sub/f': 'f\n'})
            self.git(ignored / 'own/sub', 'init', '-q')
            if unborn:
                self.git(ignored, 'init', '-q')
            self.assertEqual(self.inspect(ignored)['plan']['nested_repositories'], [], unborn)
            record = self.run_setup(ignored)
            self.assertEqual(record['state'], 'done', record)
        # Commits, but none checked out: Git can't add it either.
        orphan = self.folder('orphan', {'sub/f': 'f\n'})
        self.git(orphan / 'sub', 'init', '-q'); self.git(orphan / 'sub', 'add', '-A')
        self.git(orphan / 'sub', '-c', 'user.name=T', '-c', 'user.email=t@example.invalid', 'commit', '-qm', 'one')
        self.git(orphan / 'sub', 'checkout', '-q', '--orphan', 'new')
        self.assertEqual(self.inspect(orphan)['plan']['nested_repositories'], [{'path': 'sub', 'inside': None, 'commits': False}])

    def test_the_walk_stops_at_the_ceiling_and_never_follows_links(self):
        folder = self.folder('links', {'a/b.txt': 'b'})
        os.symlink(folder, folder / 'a' / 'loop')
        os.symlink('/', folder / 'to-root')
        started = time.monotonic()
        plan = self.inspect(folder)['plan']
        self.assertLess(time.monotonic() - started, 10)
        self.assertEqual((plan['entries'], plan['truncated']), (4, False))
        self.restart(ATLAS_TEST_SETUP_CEILING='3')
        reply = self.inspect(folder)
        self.assertEqual((reply['kind'], reply['reason']), ('refused', 'too_many_entries'))
        record = self.run_setup(folder)
        self.assertEqual((record['state'], record['reason']), ('failed', 'too_large'))
        self.assertFalse((folder / '.git').exists())

    @unittest.skipUnless(os.environ.get('ATLAS_SETUP_LARGE'), 'ATLAS_SETUP_LARGE=1 runs the 300,000-file case')
    def test_three_hundred_thousand_small_files_inspect_in_under_ten_seconds(self):
        folder = self.root / 'large'
        for i in range(300):
            sub = folder / f'd{i:03}'
            sub.mkdir(parents=True)
            for j in range(1000):
                (sub / f'f{j:04}.txt').write_bytes(b'x')
        started = time.monotonic()
        reply = self.inspect(folder)
        elapsed = time.monotonic() - started
        print(f'\n300,000 files inspected in {elapsed:.2f} s', flush=True)
        self.assertEqual(reply['plan']['entries'], 300_300)
        self.assertFalse(reply['plan']['truncated'])
        self.assertEqual(reply['plan']['warnings'], ['large', 'very_large'])
        self.assertLess(elapsed, 10)

    # FD2: setup

    def test_a_folder_becomes_a_project_without_its_heavy_folders(self):
        folder = self.folder('app', {'package.json': '{}', 'src/index.js': 'x\n',
                                     'node_modules/dep/index.js': 'dep\n'})
        os.symlink('src/index.js', folder / 'link.js')
        before = tree(folder)
        record = self.run_setup(folder, exclude=['node_modules'])
        self.assertEqual(record['state'], 'done', record)
        self.assertEqual((record['kind'], record['root'], record['entries']), ('folder', str(folder), 7))
        project = record['project']['id']
        self.assertIn(project, [p['id'] for p in self.projects()])
        self.assertEqual(tree(folder), before, 'the folder\'s files changed')
        text = (folder / '.gitignore').read_text()
        self.assertRegex(text, r'^# Left out of version control by Noon on \d{4}-\d\d-\d\d; edit freely\.\n/node_modules/\n$')
        files = self.git(folder, 'ls-tree', '-r', '--name-only', 'HEAD').split('\n')
        self.assertEqual(sorted(files), ['.gitignore', 'link.js', 'package.json', 'src/index.js'])
        self.assertEqual(self.git(folder, 'log', '--format=%s|%an|%ae'), 'Initial commit|Setup Tests|setup-tests@example.invalid')
        self.assertEqual(self.git(folder, 'symbolic-ref', '--short', 'HEAD'), 'main')
        # The identity is the repository's own; the global configuration untouched.
        self.assertEqual(self.git(folder, 'config', '--local', 'user.email'), 'setup-tests@example.invalid')
        self.assert_global_untouched()
        self.assertEqual(self.git(folder, 'remote'), '')
        # The project enters as project.add makes it: adding it again finds it.
        self.assertEqual(self.client.call('project.add', {'path': str(folder)})['id'], project)
        # A second setup is refused: it is a repository now.
        record = self.run_setup(folder)
        self.assertEqual((record['state'], record['reason']), ('refused', 'repository'))

    def test_an_existing_gitignore_is_untouched(self):
        content = b'# mine\nnode_modules\r\nbuild/  \n'
        folder = self.folder('kept', {'.gitignore': content, 'a.txt': 'a', 'node_modules/x.js': 'x'})
        reply = self.inspect(folder)
        self.assertEqual(reply['plan']['heavy_folders'], [])
        record = self.run_setup(folder, exclude=['node_modules'])
        self.assertEqual((record['state'], record['reason']), ('refused', 'exclude_not_allowed'))
        self.assertFalse((folder / '.git').exists())
        record = self.run_setup(folder)
        self.assertEqual(record['state'], 'done', record)
        self.assertEqual((folder / '.gitignore').read_bytes(), content)
        self.assertNotIn('node_modules/x.js', self.git(folder, 'ls-files'))

    def test_requests_are_checked(self):
        folder = self.folder('checked', {'a.txt': 'a', 'node_modules/x': 'x', 'notheavy/x': 'x'})
        record = self.run_setup(folder, identity=None)
        self.assertEqual((record['state'], record['reason']), ('refused', 'identity_missing'))
        for exclude in (['notheavy'], ['missing/node_modules']):
            record = self.run_setup(folder, exclude=exclude)
            self.assertEqual((record['state'], record['reason']), ('refused', 'invalid_exclude'), exclude)
        for bad in (['../x'], ['/abs'], ['a\nb']):
            self.assertIn('exclude paths', self.client.call('project.setup', {'path': str(folder), 'exclude': bad},
                                                            error=True))
        self.assertFalse((folder / '.git').exists())
        self.assertFalse((folder / '.gitignore').exists())
        self.assertEqual(self.client.call('project.setup.operation', {'operation_id': 'unknown'}), None)
        self.assertEqual(self.client.call('project.setup.cancel', {'operation_id': 'unknown'}), {'cancelled': False})

    def test_an_unborn_repository_with_a_failing_hook(self):
        folder = self.folder('unborn', {'staged.txt': 's\n', 'other.txt': 'o\n'})
        self.git(folder, 'init', '-q', '-b', 'trunk')
        self.git(folder, 'add', 'staged.txt')
        hook = folder / '.git' / 'hooks' / 'pre-commit'
        hook.write_text('#!/bin/sh\necho "lint says no" >&2\nexit 1\n')
        hook.chmod(0o755)
        index = (folder / '.git' / 'index').read_bytes()
        record = self.run_setup(folder)
        self.assertEqual((record['state'], record['reason'], record['kind']), ('failed', 'hook_failed', 'unborn'), record)
        self.assertIn('lint says no', record['detail'])
        self.assertEqual((folder / '.git' / 'index').read_bytes(), index)
        self.assertEqual(self.git(folder, 'rev-parse', '--verify', '-q', 'HEAD', check=False), '')
        self.assertEqual(self.git(folder, 'diff', '--cached', '--name-only'), 'staged.txt')
        self.assertEqual(self.projects(), [])
        # Without the hook it commits on the branch HEAD names.
        hook.unlink()
        record = self.run_setup(folder)
        self.assertEqual(record['state'], 'done', record)
        self.assertEqual(self.git(folder, 'symbolic-ref', '--short', 'HEAD'), 'trunk')
        self.assertEqual(sorted(self.git(folder, 'ls-files').split('\n')), ['other.txt', 'staged.txt'])

    def test_cancel_while_adding_leaves_no_git(self):
        self.restart(ATLAS_TEST_SETUP_PAUSE='adding:30')
        folder = self.folder('cancelled', {'a.txt': 'a', 'node_modules/x': 'x'})
        before = tree(folder)
        reply = self.setup(folder, exclude=['node_modules'])
        self.wait(reply['operation_id'], states=('adding',))
        self.assertTrue((folder / '.git').is_dir())
        self.assertEqual(self.client.call('project.setup.cancel', {'operation_id': reply['operation_id']}),
                         {'cancelled': True})
        record = self.wait(reply['operation_id'])
        self.assertEqual(record['state'], 'cancelled', record)
        self.assertEqual(sorted(record['removed']), ['.git', '.gitignore'])
        self.assertFalse((folder / '.git').exists())
        self.assertFalse((folder / '.gitignore').exists())
        self.assertEqual(tree(folder), before)
        self.assertEqual(self.projects(), [])

    def kill(self):
        self.client.process.send_signal(signal.SIGKILL)
        self.client.process.wait(timeout=10)
        self.clients.remove(self.client)
        for stream in (self.client.process.stdin, self.client.process.stdout, self.client.process.stderr):
            stream.close()

    def test_inspect_answers_while_both_shared_inspection_slots_are_held(self):
        """FD3 review: `project.inspect` has its own lane. Two repository reads
        blocked on a FIFO hold the two shared slots (a third is refused busy);
        a folder is still inspected at once."""
        held = []
        for name in ('held-a', 'held-b'):
            repo = self.folder(name, {'README': name})
            self.git(repo, 'init', '-q', '-b', 'main')
            self.git(repo, 'add', '-A')
            self.git(repo, '-c', 'user.name=T', '-c', 'user.email=t@example.invalid', 'commit', '-q', '-m', 'one')
            project = self.client.call('project.add', {'path': str(repo)})['id']
            config = repo / '.git' / 'config'
            held.append((project, config, config.read_bytes()))
        plain = self.folder('plain-beside', {'a.txt': 'a'})
        process = self.client.process
        try:
            for project, config, _ in held:
                config.unlink()
                os.mkfifo(config)
            for number, (project, _, _) in enumerate(held):
                process.stdin.write(json.dumps(dict(version=1, id=f'held-{number}', method='project.repository.status',
                                                    params={'id': project})).encode() + b'\n')
            process.stdin.flush()
            time.sleep(.5)
            refused = self.client.call('project.repository.status', {'id': held[0][0]}, error='full')
            self.assertEqual(refused['code'], 'busy', refused)
            started = time.monotonic()
            found = self.inspect(plain)
            self.assertEqual(found['kind'], 'folder', found)
            self.assertLess(time.monotonic() - started, 5)
        finally:
            for _, config, saved in held:
                fd = os.open(config, os.O_RDWR | os.O_NONBLOCK)
                config.unlink()
                config.write_bytes(saved)
                os.close(fd)
        answered = set()
        deadline = time.monotonic() + 30
        while answered != {'held-0', 'held-1'} and time.monotonic() < deadline:
            message = self.client.messages.get(timeout=30)
            if message and message.get('id', '').startswith('held-'):
                answered.add(message['id'])
        self.assertEqual(answered, {'held-0', 'held-1'})

    def test_a_runtime_killed_while_adding_leaves_no_git_and_no_project(self):
        self.restart(ATLAS_TEST_SETUP_PAUSE='adding:60')
        folder = self.folder('killed', {'a.txt': 'a', 'node_modules/x': 'x'})
        before = tree(folder)
        reply = self.setup(folder, exclude=['node_modules'])
        self.wait(reply['operation_id'], states=('adding',))
        self.kill()
        self.assertTrue((folder / '.git').is_dir())
        self.client = self.start()
        self.assertFalse((folder / '.git').exists())
        self.assertFalse((folder / '.gitignore').exists())
        self.assertEqual(tree(folder), before)
        self.assertEqual(self.projects(), [])
        record = self.client.call('project.setup.operation', {'operation_id': reply['operation_id']})
        self.assertEqual((record['state'], record['reason']), ('failed', 'interrupted'), record)
        self.assertEqual(sorted(record['removed']), ['.git', '.gitignore'])
        # The folder can be set up again.
        self.assertEqual(self.run_setup(folder, exclude=['node_modules'])['state'], 'done')

    def test_a_runtime_killed_after_the_commit_restarts_into_a_project(self):
        self.restart(ATLAS_TEST_SETUP_PAUSE='registering:60')
        folder = self.folder('committed', {'a.txt': 'a'})
        reply = self.setup(folder)
        deadline = time.monotonic() + 30
        while self.git(folder, 'rev-parse', '--verify', '-q', 'HEAD', check=False) == '':
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        self.assertEqual(self.client.call('project.setup.cancel', {'operation_id': reply['operation_id']}),
                         {'cancelled': False})
        self.kill()
        self.client = self.start()
        record = self.client.call('project.setup.operation', {'operation_id': reply['operation_id']})
        self.assertEqual(record['state'], 'done', record)
        self.assertEqual([p['id'] for p in self.projects()], [record['project']['id']])
        self.assertEqual(self.git(folder, 'log', '--format=%s'), 'Initial commit')
        self.assertEqual(self.git(folder, 'config', '--local', 'user.name'), 'Setup Tests')
        self.assert_global_untouched()
        with runtime.closing(runtime.sqlite3.connect(self.directory / 'atlas.sqlite3')) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM metadata WHERE key LIKE 'project_setup:%'").fetchone(), (0,))

    def test_the_sweep_never_removes_a_git_noon_did_not_make(self):
        self.restart(ATLAS_TEST_SETUP_PAUSE='adding:60')
        folder = self.folder('replaced', {'a.txt': 'a'})
        reply = self.setup(folder)
        self.wait(reply['operation_id'], states=('adding',))
        self.kill()
        # Meanwhile the user replaced the .git with their own repository.
        subprocess.run(['rm', '-rf', str(folder / '.git')], check=True)
        self.git(folder, 'init', '-q')
        self.client = self.start()
        self.assertTrue((folder / '.git').is_dir())
        record = self.client.call('project.setup.operation', {'operation_id': reply['operation_id']})
        self.assertEqual((record['state'], record['reason'], record['left']), ('failed', 'interrupted', ['.git']))


if __name__ == '__main__':
    unittest.main()
