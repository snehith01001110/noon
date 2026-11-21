#!/usr/bin/env python3
"""FF1: Find in Files (`files.search`) in a project's checkout and a task's
workspace, against real Git repositories and ISO workspaces: what is searched
(tracked and untracked files, never ignored ones, binaries or links), the
options, the bounds, and its lane (a newer search stops an older one; a
search never holds the shared inspection slots or shutdown). No agent runs;
fixtures are disposable repositories under a private temporary directory.
"""
import base64
import json
import os
from pathlib import Path
import time
import unittest

import test_runtime as runtime


def ident(path):
    return base64.b64encode(path.encode()).decode()


class FilesSearchTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def search(self, query, root=None, error=False, **options):
        params = dict(root=root or {'project': self.project}, query=query, **options)
        return self.client.call('files.search', params, error=error, timeout=30)

    def write(self, base, files):
        for path, content in files.items():
            (base / path).parent.mkdir(parents=True, exist_ok=True)
            (base / path).write_bytes(content.encode() if isinstance(content, str) else content)

    def lines(self, reply):
        return [(f['path'], line['line']) for f in reply['files'] for line in f['lines']]

    def snapshot(self):
        return self.git('status', '--porcelain=v1', '--ignored'), self.git('rev-parse', 'HEAD')

    def test_hello_offers_files_search_v1(self):
        self.assertIn('files_search_v1', self.client.call('hello')['capabilities'])

    def test_finds_lines_in_tracked_and_untracked_files_but_never_ignored_ones(self):
        (self.repo / '.gitignore').write_text('build/\n*.log\n')
        self.write(self.repo, {
            'src/app.ts': 'const Needle = 1;\n  // needle in a comment\nnothing here\n',
            'src/lib/util.ts': 'export function needle() {}\r\n',
            'build/out.js': 'needle\n',
            'debug.log': 'needle\n',
            'assets/logo.png': b'\x89PNG\0needle\n',
        })
        self.git('add', '.')
        self.git('commit', '-qm', 'tree')
        self.write(self.repo, {'notes/todo.md': 'find the needle\n'})
        (self.repo / 'linked.ts').symlink_to(self.repo / 'src' / 'app.ts')
        before = self.snapshot()
        reply = self.search('needle')
        self.assertEqual(reply['root_path'], str(self.repo))
        # Path order, then line order; ignored files, binaries and links never appear.
        self.assertEqual(self.lines(reply), [('notes/todo.md', 1), ('src/app.ts', 1), ('src/app.ts', 2), ('src/lib/util.ts', 1)])
        self.assertEqual((reply['file_count'], reply['line_count']), (3, 4))
        self.assertEqual(reply['skipped'], {'binary': 1, 'too_large': 0, 'unreadable': 0})
        self.assertEqual((reply['truncated'], reply['stopped']), (False, None))
        self.assertIsInstance(reply['observed_at'], int)
        app = next(f for f in reply['files'] if f['path'] == 'src/app.ts')
        self.assertEqual(base64.b64decode(app['id']).decode(), 'src/app.ts')
        self.assertEqual(app['line_count'], 2)
        # A preview leaves out the indentation; ranges are bytes of the whole line.
        first, second = app['lines']
        self.assertEqual((first['preview'], first['preview_start'], first['ranges']), ('const Needle = 1;', 0, [[6, 12]]))
        self.assertEqual((second['preview'], second['preview_start'], second['ranges']), ('// needle in a comment', 2, [[5, 11]]))
        # No carriage return in a CRLF line's preview.
        util = next(f for f in reply['files'] if f['path'] == 'src/lib/util.ts')
        self.assertEqual(util['lines'][0]['preview'], 'export function needle() {}')
        # A result's id opens its file.
        read = self.client.call('files.read', dict(root={'project': self.project}, id=app['id']))
        self.assertTrue(read['content'].startswith('const Needle'))
        self.assertEqual(self.snapshot(), before)

    def test_case_words_patterns_and_file_filters(self):
        self.write(self.repo, {
            'a.py': 'Foo foo food\nfoo_bar = foo2\n',
            'pkg/b.py': 'foo\n',
            'pkg/b.test.py': 'foo\n',
            'docs/c.md': 'foo\n',
        })
        self.git('add', '.')
        self.git('commit', '-qm', 'tree')
        self.assertEqual(self.search('foo')['line_count'], 5)
        exact = self.search('Foo', case_sensitive=True)
        self.assertEqual(self.lines(exact), [('a.py', 1)])
        self.assertEqual(exact['files'][0]['lines'][0]['ranges'], [[0, 3]])
        words = self.search('foo', whole_word=True)
        self.assertEqual(words['files'][0]['lines'][0]['ranges'], [[0, 3], [4, 7]])
        self.assertEqual([len(f['lines']) for f in words['files']], [1, 1, 1, 1])
        pattern = self.search(r'foo\d|food', regex=True)
        self.assertEqual(self.lines(pattern), [('a.py', 1), ('a.py', 2)])
        self.assertEqual(pattern['files'][0]['lines'][1]['ranges'], [[10, 14]])
        # Text is never a pattern unless asked.
        self.assertEqual(self.search(r'foo\d')['line_count'], 0)
        self.assertEqual([f['path'] for f in self.search('foo', include='*.py')['files']], ['a.py', 'pkg/b.py', 'pkg/b.test.py'])
        self.assertEqual([f['path'] for f in self.search('foo', include='pkg', exclude='*.test.py')['files']], ['pkg/b.py'])
        self.assertEqual([f['path'] for f in self.search('foo', include='./docs, ./a.py')['files']], ['a.py', 'docs/c.md'])
        self.assertEqual(self.search('foo', include='nowhere')['files'], [])
        self.assertEqual(self.search('(open', regex=True, error=True), 'Invalid regular expression: unclosed group')

    def test_requests_are_checked_and_bounded(self):
        for query in ('', 'x' * 1025, 'a\0b'):
            self.assertIn('query', self.search(query, error=True))
        self.search('x' * 1024)
        for limit in (0, 10_001):
            self.assertIn('limit', self.search('x', limit=limit, error=True))
        self.search('x', error=True, surprise=True)
        self.search('x', root={'project': 'missing'}, error=True)
        self.search('x', root={'session': 'missing'}, error=True)
        self.write(self.repo, {f'many/{i:03}.txt': 'hit\nhit\n' for i in range(40)})
        self.git('add', '.')
        self.git('commit', '-qm', 'many')
        cut = self.search('hit', limit=11)
        self.assertEqual((cut['truncated'], cut['stopped']), (True, 'limit'))
        self.assertEqual(len(self.lines(cut)), 11)
        self.assertEqual(self.lines(cut)[-1], ('many/005.txt', 1))
        self.assertEqual(self.search('hit', limit=80)['stopped'], None)
        # Larger files aren't read, and say so.
        (self.repo / 'big.txt').write_bytes(b'hit\n' + b'x' * (8 * 1024 * 1024))
        self.assertEqual(self.search('hit', include='big.txt')['skipped']['too_large'], 1)
        if runtime.BINARY.parts[-2] == 'debug':
            # A listing stops at its limit (250,000 paths; lowered here) and says so.
            self.client.close()
            self.client = runtime.Client(self.directory, env={**os.environ, 'ATLAS_FILES_SEARCH_SCAN_LIMIT': '5'})
            self.client.call('hello')
            files = self.search('hit')
            self.assertEqual((files['searched'], files['stopped']), (5, 'files'))

    def test_a_task_workspace_is_its_own_root(self):
        session, _ = self.launch('sleep 120')
        running = self.wait_state(session['id'], {'running'})
        workspace = Path(running['workspace'])
        self.write(workspace, {'only/here.txt': 'workspace needle\n'})
        reply = self.search('needle', root={'session': session['id']})
        self.assertEqual(Path(reply['root_path']), workspace.resolve())
        self.assertEqual(self.lines(reply), [('only/here.txt', 1)])
        self.assertEqual(self.search('needle')['files'], [])

    def send(self, identity, method, params):
        frame = dict(version=1, id=identity, method=method, params=params)
        self.client.process.stdin.write(json.dumps(frame).encode() + b'\n')
        self.client.process.stdin.flush()

    def replies(self, identities, seconds=20):
        found = {}
        deadline = time.monotonic() + seconds
        while set(identities) - set(found):
            message = self.client.messages.get(timeout=max(0.1, deadline - time.monotonic()))
            self.assertIsNotNone(message, self.client.diagnostic_text())
            found[message['id']] = message
        return found

    @unittest.skipUnless(runtime.BINARY.parts[-2] == 'debug', 'needs the debug runtime\'s file delay')
    def test_a_newer_search_stops_an_older_one_and_neither_takes_the_shared_slots(self):
        self.write(self.repo, {f'slow/{i:03}.txt': 'hit\n' for i in range(200)})
        self.git('add', '.')
        self.git('commit', '-qm', 'slow')
        self.client.close()
        self.client = runtime.Client(self.directory, env={**os.environ, 'ATLAS_FILES_SEARCH_FILE_DELAY_MS': '40'})
        self.client.call('hello')
        root = {'project': self.project}
        self.send('old', 'files.search', dict(root=root, query='hit'))
        time.sleep(0.3)
        # Two listings (the shared slots' limit) answer while the search runs.
        self.send('list-1', 'files.list', dict(root=root, dir=''))
        self.send('list-2', 'files.list', dict(root=root, dir=''))
        listed = self.replies(['list-1', 'list-2'], seconds=5)
        self.assertTrue(all('result' in r for r in listed.values()), listed)
        started = time.monotonic()
        self.send('new', 'files.search', dict(root=root, query='hit', include='slow/00*'))
        got = self.replies(['old', 'new'])
        self.assertIn('Search stopped', got['old']['error']['message'])
        self.assertEqual(len(self.lines(got['new']['result'])), 10)
        self.assertLess(time.monotonic() - started, 5)
        # Cancel stops what runs (a cleared query), and only that.
        self.send('again', 'files.search', dict(root=root, query='hit'))
        time.sleep(0.3)
        self.send('cancel', 'files.search.cancel', {})
        got = self.replies(['again', 'cancel'])
        self.assertEqual(got['cancel']['result'], {'stopped': 1})
        self.assertIn('Search stopped', got['again']['error']['message'])
        self.assertEqual(self.client.call('files.search.cancel'), {'stopped': 0})
        self.client.call('files.search.cancel', {'surprise': 1}, error=True)
        # Shutdown doesn't wait for a running search.
        self.send('slow', 'files.search', dict(root=root, query='hit'))
        time.sleep(0.3)
        started = time.monotonic()
        self.send('stop', 'shutdown', {})
        self.assertEqual(self.replies(['stop'], seconds=5)['stop']['result'], {'stopped': True})
        self.client.process.stdin.close()
        self.client.process.wait(timeout=5)
        self.assertLess(time.monotonic() - started, 3)


if __name__ == '__main__':
    unittest.main(verbosity=2)
