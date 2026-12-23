#!/usr/bin/env python3
"""TL1: `files.locate` (which file a reference printed in a terminal names) and
`files.read` of the `computer` root, against a real runtime: a project's checkout, a
task's workspace, files outside both, a shell that changed folder, and that nothing
else accepts the `computer` root. The runtime's home is a private folder.
"""
import base64
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest

import test_runtime as runtime
from test_files import ident

READ_ONLY = 'Files outside your projects can only be read'


class LocateTests(unittest.TestCase):
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def setUp(self):
        self.outside_folder = tempfile.TemporaryDirectory(prefix='atlas-locate-')
        self.addCleanup(self.outside_folder.cleanup)
        self.home = Path(self.outside_folder.name).resolve()
        changed = {'HOME': str(self.home), 'ATLAS_TERMINAL_SHELL': '/bin/sh'}
        before = {name: os.environ.get(name) for name in changed}
        os.environ.update(changed)
        try:
            runtime.RuntimeTests.setUp(self)
        finally:
            for name, value in before.items():
                if value is None:
                    os.environ.pop(name, None)
                else:
                    os.environ[name] = value

    def tearDown(self):
        runtime.RuntimeTests.tearDown(self)

    def locate(self, base, *candidates, error=False):
        return self.client.call('files.locate', dict(base=base, candidates=[ident(c) for c in candidates]), error=error)

    def found(self, base, *candidates):
        return self.locate(base, *candidates)['found']

    def computer_id(self, path):
        return ident(str(path).lstrip('/'))

    def test_a_reference_in_a_project_and_outside_every_project(self):
        self.assertIn('files_locate_v1', self.client.call('hello')['capabilities'])
        project = {'project': self.project}
        (self.repo / '.gitignore').write_text('build/\n')
        draft = self.repo / 'build/Next Release/draft.md'
        draft.parent.mkdir(parents=True)
        draft.write_text('draft\n')
        # An ignored file by its absolute path, after guesses that don't exist.
        found = self.found(project, f'{draft} and more', str(draft))
        self.assertEqual((found['candidate'], found['root'], found['id'], found['kind'], found['path']),
                         (1, project, ident('build/Next Release/draft.md'), 'file', str(draft)))
        self.assertEqual(self.client.call('files.read', dict(root=found['root'], id=found['id']))['content'], 'draft\n')
        self.assertEqual(self.found(project, './README.md')['id'], ident('README.md'))
        self.assertEqual(self.found(project, 'build')['kind'], 'dir')
        self.assertEqual(self.found(project, 'build/')['id'], self.found(project, 'build')['id'])
        self.assertIsNone(self.found(project, 'no/such.rs', '/no/such.rs'))
        # Outside every project: the computer's own root, by `~` or absolute.
        plan = self.home / '.claude/plans/plan.md'
        plan.parent.mkdir(parents=True)
        plan.write_text('# Plan\n')
        for spelled in ('~/.claude/plans/plan.md', str(plan)):
            found = self.found(project, spelled)
            self.assertEqual((found['root'], found['id'], found['path']), ('computer', self.computer_id(plan), str(plan)))
        reply = self.client.call('files.read', dict(root='computer', id=found['id'], highlight=True))
        self.assertEqual((reply['kind'], reply['content'], reply['path']), ('text', '# Plan\n', str(plan)))
        self.assertIsInstance(reply['digest'], str)
        plan.unlink()
        self.assertEqual(self.client.call('files.read', dict(root='computer', id=found['id']), error=True),
                         'File not found; refresh the list')

    @unittest.skipUnless(sys.platform == 'darwin', 'a case-insensitive file system')
    def test_letter_case_is_the_file_systems(self):
        found = self.found({'project': self.project}, str(self.repo / 'readme.MD'))
        self.assertEqual((found['root'], found['id']), ({'project': self.project}, ident('README.md')))

    def test_a_tasks_workspace_comes_before_its_project(self):
        session, _ = self.launch('sleep 120')
        workspace = Path(self.wait_state(session['id'], {'running'})['workspace']).resolve()
        task = {'session': session['id']}
        found = self.found(task, 'README.md')
        self.assertEqual((found['root'], found['id']), (task, ident('README.md')))
        # Each by its own folder, wherever the reference was printed.
        self.assertEqual(self.found({'project': self.project}, str(workspace / 'README.md'))['root'], task)
        self.assertEqual(self.found(task, str(self.repo / 'README.md'))['root'], {'project': self.project})
        self.assertIn('.git', self.locate(task, '.git', error=True))

    def test_a_removed_projects_files_are_the_computers(self):
        readme = self.repo / 'README.md'
        self.client.call('project.remove', {'id': self.project})
        # Another project's folder is only a base here; the removed one names nothing.
        self.locate({'project': self.project}, str(readme), error=True)
        other = self.home / 'other'
        other.mkdir()
        runtime.subprocess.check_call(['/usr/bin/git', 'init', '-q', str(other)])
        runtime.subprocess.check_call(['/usr/bin/git', '-C', str(other), '-c', 'user.name=T', '-c', 'user.email=t@example.com',
                                       'commit', '-q', '--allow-empty', '-m', 'first'])
        added = self.client.call('project.add', {'path': str(other)})
        found = self.found({'project': added['id']}, str(readme))
        self.assertEqual((found['root'], found['id']), ('computer', self.computer_id(readme)))

    @unittest.skipUnless(runtime.BINARY.parts[-2] == 'debug', 'needs the debug runtime\'s ATLAS_TERMINAL_SHELL')
    def test_a_relative_reference_follows_the_shells_folder(self):
        (self.repo / 'docs').mkdir()
        (self.repo / 'docs/a.md').write_text('a\n')
        (self.home / 'elsewhere').mkdir()
        (self.home / 'elsewhere/b.md').write_text('b\n')
        self.client.call('terminal.open', dict(id='t-one', root={'project': self.project}))
        base = {'terminal': 't-one'}
        self.assertEqual(self.found(base, 'docs/a.md')['id'], ident('docs/a.md'))
        self.assertIsNone(self.found(base, './b.md'))
        # A program in front, in a folder of its own, then the shell's folder.
        command = f'cd docs && (cd {self.home}/elsewhere && exec sleep 60)\n'
        self.client.call('terminal.input', dict(id='t-one', data=base64.b64encode(command.encode()).decode()))
        deadline = time.monotonic() + 10
        while (found := self.found(base, './b.md')) is None and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual((found['root'], found['id']), ('computer', self.computer_id(self.home / 'elsewhere/b.md')))
        self.assertEqual(self.found(base, './a.md')['id'], ident('docs/a.md'))
        # Where it started is still tried.
        self.assertEqual(self.found(base, 'docs/a.md')['id'], ident('docs/a.md'))
        self.client.call('terminal.close', dict(id='t-one'))
        self.assertIn('closed', self.locate(base, 'docs/a.md', error=True))

    def test_only_a_read_takes_the_computer_root(self):
        note = self.home / 'note.md'
        note.write_text('note\n')
        digest = self.client.call('files.read', dict(root='computer', id=self.computer_id(note)))['digest']
        calls = {
            'files.list': dict(root='computer', dir=''),
            'files.find': dict(root='computer', query='note'),
            'files.search': dict(root='computer', query='note'),
            'files.write': dict(root='computer', id=self.computer_id(note), expected_digest=digest,
                                base64=base64.b64encode(b'changed\n').decode()),
            'terminal.open': dict(id='t-two', root='computer'),
        }
        for method, params in calls.items():
            with self.subTest(method):
                self.assertEqual(self.client.call(method, params, error=True), READ_ONLY)
        self.assertEqual(note.read_text(), 'note\n')
        # And a read keeps a project read's rules.
        (self.home / 'link.md').symlink_to(note)
        self.assertEqual(self.client.call('files.read', dict(root='computer', id=self.computer_id(self.home / 'link.md')))['kind'], 'symlink')
        (self.home / 'repo/.git').mkdir(parents=True)
        (self.home / 'repo/.git/config').write_text('secret\n')
        hidden = self.home / 'repo/.git/config'
        self.assertIn('.git', self.client.call('files.read', dict(root='computer', id=self.computer_id(hidden)), error=True))
        self.assertIn('.git', self.locate({'project': self.project}, str(hidden), error=True))

    def test_bad_requests_are_refused(self):
        project = {'project': self.project}
        for params in (
            dict(base=project, candidates=[]),
            dict(base=project, candidates=[ident('a')] * 17),
            dict(base=project, candidates=['not base64!']),
            dict(base=project, candidates=[ident('a\0b')]),
            dict(base={'project': 'unknown'}, candidates=[ident('a')]),
            dict(base={'session': 'unknown'}, candidates=[ident('a')]),
            dict(base='computer', candidates=[ident('a')]),
        ):
            with self.subTest(json.dumps(params)[:80]):
                self.client.call('files.locate', params, error=True)


if __name__ == '__main__':
    unittest.main()
