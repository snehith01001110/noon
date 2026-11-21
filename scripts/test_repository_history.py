#!/usr/bin/env python3
"""GH1: the Repository panel's history: `project.repository.log` (pages from a
fixed starting commit), `project.repository.commit` (a commit's message, author,
parents and changed files with counts) and `project.repository.commit_diff`
(one file's patch, a rename with its old path). Disposable repositories and
private runtime data only; reads change nothing.
"""
import base64
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

import test_runtime as runtime

IDENTITY = ['-c', 'user.email=atlas-tests@example.invalid', '-c', 'user.name=Atlas Tests',
            '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null']


def file_id(path):
    return base64.b64encode(path.encode() if isinstance(path, str) else path).decode()


class RepositoryHistoryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-gh1-')
        self.root = Path(self.temp.name).resolve()
        self.repo = self.root / 'project with spaces'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'main')
        # A project needs a first commit.
        (self.repo / 'start.txt').write_text('start\n')
        self.start = self.commit('start')
        self.client = runtime.Client(self.root / 'state')
        self.client.call('hello')
        self.project = self.client.call('project.add', {'path': str(self.repo)})['id']

    def tearDown(self):
        self.client.close()
        self.temp.cleanup()

    def git(self, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(self.repo), *IDENTITY, *args],
                                       stderr=subprocess.STDOUT).decode().strip()

    def commit(self, message, *more):
        self.git('add', '-A')
        self.git('commit', '-q', '--allow-empty', '-m', message, *more)
        return self.git('rev-parse', 'HEAD')

    def log(self, **params):
        return self.client.call('project.repository.log', {'id': self.project, **params})

    def test_capability_and_a_one_commit_repository(self):
        self.assertIn('repository_history_v1', self.client.call('hello')['capabilities'])
        page = self.log(count=True)
        self.assertEqual((page['from'], [c['sha'] for c in page['commits']], page['more'], page['total']),
                         (self.start, [self.start], False, 1))

    def test_pages_line_up_from_their_start_while_head_moves(self):
        made = [self.start] + [self.commit(f'commit {n}') for n in range(25)]
        first = self.log(limit=10, count=True)
        self.assertEqual(first['from'], made[-1])
        self.assertEqual(first['total'], 26)
        self.assertTrue(first['more'])
        self.assertEqual([c['sha'] for c in first['commits']], made[::-1][:10])
        # A new commit doesn't shift the pages anchored at the first one's start.
        self.commit('later')
        second = self.log(**{'from': first['from'], 'skip': 10, 'limit': 10})
        third = self.log(**{'from': first['from'], 'skip': 20, 'limit': 10})
        self.assertEqual([c['sha'] for c in second['commits']], made[::-1][10:20])
        self.assertEqual([c['sha'] for c in third['commits']], made[::-1][20:])
        self.assertFalse(third['more'])
        self.assertIsNone(third['total'])
        self.assertEqual(third['commits'][-1]['parents'], [])
        # The status's first page is the same list.
        status = self.client.call('project.repository.status', {'id': self.project})
        self.assertEqual(status['commits'][0]['subject'], 'later')
        self.assertEqual(len(status['commits']), 27)

    def test_refused_requests(self):
        self.commit('one')
        for bad in ['HEAD', 'abc1234', '-n', 'A' * 40, '0' * 39]:
            self.assertIn('Not a commit ID', self.client.call('project.repository.commit', {'id': self.project, 'sha': bad}, error=True))
        self.assertIn('no longer in this repository',
                      self.client.call('project.repository.commit', {'id': self.project, 'sha': 'f' * 40}, error=True))
        self.assertIn('at most 200', self.client.call('project.repository.log', {'id': self.project, 'limit': 201}, error=True))
        self.client.call('project.repository.log', {'id': self.project, 'surprise': 1}, error=True)

    def test_a_commit_its_files_and_their_patches(self):
        (self.repo / 'x.txt').write_text(''.join(f'{c}\n' for c in 'abcdefg'))
        (self.repo / 'bin.dat').write_bytes(b'\0\1\2')
        (self.repo / 'gone.txt').write_text('bye\n')
        root = self.commit('root files', '-m', 'A body\n\nwith two paragraphs.')
        self.git('mv', 'x.txt', 'y.txt')
        (self.repo / 'y.txt').write_text(''.join(f'{c}\n' for c in 'abcdefG'))
        (self.repo / 'gone.txt').unlink()
        (self.repo / 'bin.dat').write_bytes(b'\0\1\3')
        (self.repo / 'new file.md').write_text('# hello\n')
        second = self.commit('rename and more')
        detail = self.client.call('project.repository.commit', {'id': self.project, 'sha': second})
        self.assertEqual((detail['sha'], detail['subject'], detail['body'], detail['parents'], detail['compared_to']),
                         (second, 'rename and more', '', [root], root))
        self.assertEqual(detail['author'], 'Atlas Tests')
        files = {f['path']: f for f in detail['files']}
        self.assertEqual(set(files), {'bin.dat', 'gone.txt', 'new file.md', 'y.txt'})
        self.assertEqual((files['y.txt']['status'], files['y.txt']['old_path'], files['y.txt']['additions'],
                          files['y.txt']['deletions']), ('R', 'x.txt', 1, 1))
        self.assertEqual((files['gone.txt']['status'], files['gone.txt']['deletions']), ('D', 1))
        self.assertEqual((files['new file.md']['status'], files['new file.md']['additions']), ('A', 1))
        self.assertEqual((files['bin.dat']['binary'], files['bin.dat']['additions']), (True, None))
        self.assertEqual((detail['changed'], detail['additions'], detail['deletions'], detail['files_truncated']), (4, 2, 2, False))

        patch = self.client.call('project.repository.commit_diff',
                                 {'id': self.project, 'sha': second, 'file_id': files['y.txt']['id'], 'highlight': True})
        self.assertEqual(patch['path'], 'y.txt')
        self.assertIn('rename from x.txt', patch['patch'])
        self.assertIn('-g\n+G', patch['patch'])
        self.assertFalse(patch['binary'] or patch['truncated'])
        binary = self.client.call('project.repository.commit_diff', {'id': self.project, 'sha': second, 'file_id': file_id('bin.dat')})
        self.assertEqual((binary['binary'], binary['patch']), (True, ''))
        self.assertIn("isn't changed in this commit",
                      self.client.call('project.repository.commit_diff', {'id': self.project, 'sha': second, 'file_id': file_id('README')}, error=True))

        first = self.client.call('project.repository.commit', {'id': self.project, 'sha': root})
        self.assertEqual((first['compared_to'], first['body']), (self.start, 'A body\n\nwith two paragraphs.'))
        self.assertEqual(sorted(f['status'] for f in first['files']), ['A', 'A', 'A'])
        added = self.client.call('project.repository.commit_diff', {'id': self.project, 'sha': root, 'file_id': file_id('x.txt')})
        self.assertIn('new file mode', added['patch'])
        # A root commit is shown against the empty tree.
        start = self.client.call('project.repository.commit', {'id': self.project, 'sha': self.start})
        self.assertEqual((start['compared_to'], [f['path'] for f in start['files']]), (None, ['start.txt']))
        self.assertIn('+start', self.client.call('project.repository.commit_diff',
                                                 {'id': self.project, 'sha': self.start, 'file_id': file_id('start.txt')})['patch'])

    def test_a_merge_is_shown_against_its_first_parent(self):
        (self.repo / 'a.txt').write_text('a\n')
        base = self.commit('base')
        self.git('switch', '-q', '-c', 'topic')
        (self.repo / 'b.txt').write_text('b\n')
        topic = self.commit('topic')
        self.git('switch', '-q', 'main')
        (self.repo / 'c.txt').write_text('c\n')
        main = self.commit('main side')
        self.git('merge', '-q', '--no-ff', '--no-edit', 'topic')
        merge = self.git('rev-parse', 'HEAD')
        detail = self.client.call('project.repository.commit', {'id': self.project, 'sha': merge})
        self.assertEqual(detail['parents'], [main, topic])
        self.assertEqual([f['path'] for f in detail['files']], ['b.txt'])
        self.assertEqual(self.log(count=True)['total'], 5)
        self.assertNotEqual(base, merge)

    def test_a_commit_with_long_paths_stays_under_the_line(self):
        # Review: 3,200 files with paths of about 1.4 KB made a 10 MB reply, past the
        # app's 8 MiB line (which ends the connection). Built in the index alone.
        blob = subprocess.run(['/usr/bin/git', '-C', str(self.repo), 'hash-object', '-w', '--stdin'], input=b'x\n',
                              capture_output=True, check=True).stdout.decode().strip()
        deep = '/'.join(['d' * 200] * 7)
        lines = ''.join(f'100644 {blob}\t{deep}/{n:05}.txt\n' for n in range(3200))
        subprocess.run(['/usr/bin/git', '-C', str(self.repo), 'update-index', '--index-info'], input=lines.encode(), check=True)
        self.git('commit', '-q', '-m', 'many long paths')
        sha = self.git('rev-parse', 'HEAD')
        detail = self.client.call('project.repository.commit', {'id': self.project, 'sha': sha}, timeout=30)
        size = len(json.dumps(detail))
        self.assertLess(size, 3 * 1024 * 1024)
        self.assertTrue(detail['files_truncated'])
        self.assertLess(len(detail['files']), 3200)
        self.assertEqual((detail['changed'], detail['additions'], detail['deletions']), (3200, 3200, 0))

    def test_odd_paths_round_trip_by_id(self):
        name = 'dir/tab\there é.txt'
        (self.repo / 'dir').mkdir()
        (self.repo / name).write_text('one\n')
        sha = self.commit('odd')
        detail = self.client.call('project.repository.commit', {'id': self.project, 'sha': sha})
        [entry] = detail['files']
        self.assertEqual((entry['path'], entry['id']), (name, file_id(name)))
        patch = self.client.call('project.repository.commit_diff', {'id': self.project, 'sha': sha, 'file_id': entry['id']})
        self.assertIn('+one', patch['patch'])


if __name__ == '__main__':
    unittest.main()
