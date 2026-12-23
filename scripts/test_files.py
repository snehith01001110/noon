#!/usr/bin/env python3
"""FV1: read-only file browsing (`files.list`, `files.read`, `files.bytes`) of a project checkout
and a task's workspace, against real Git repositories and ISO workspaces.
No installed agent runs; fixtures are disposable repositories under a private
temporary directory. Nothing here writes to a repository through the runtime.
"""
import base64
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

import test_runtime as runtime


def ident(path):
    return base64.b64encode(path.encode() if isinstance(path, str) else path).decode()


class FilesTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def project_root(self):
        return {'project': self.project}

    def listing(self, root, directory='', error=False, **options):
        params = dict(root=root, dir=ident(directory) if directory else '', **options)
        return self.client.call('files.list', params, error=error)

    def entries(self, root, directory='', **options):
        return [(e['name'], e['kind']) for e in self.listing(root, directory, **options)['entries']]

    def read(self, root, path, error=False, **options):
        return self.client.call('files.read', dict(root=root, id=ident(path), **options), error=error)

    def snapshot_repository(self):
        index = Path(self.git('rev-parse', '--git-path', 'index'))
        if not index.is_absolute():
            index = self.repo / index
        return self.git('status', '--porcelain=v1', '--ignored'), index.read_bytes()

    def test_hello_offers_files_v1(self):
        self.assertIn('files_v1', self.client.call('hello')['capabilities'])

    def test_project_listing_is_one_level_folders_first_with_ignored_on_request(self):
        (self.repo / '.gitignore').write_text('build/\n*.log\n')
        for path in ('src/a.py', 'src/deep/b.py', 'docs/guide.md', 'docs/gone.md'):
            (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / path).write_text(path + '\n')
        self.git('add', '.')
        self.git('commit', '-qm', 'tree')
        (self.repo / 'docs/gone.md').unlink()
        (self.repo / 'notes.txt').write_text('untracked\n')
        (self.repo / 'untracked-dir/inner').mkdir(parents=True)
        (self.repo / 'untracked-dir/inner/x.txt').write_text('x\n')
        (self.repo / 'build/sub').mkdir(parents=True)
        (self.repo / 'build/out.o').write_bytes(b'\0')
        (self.repo / 'build/sub/deep.o').write_bytes(b'\0')
        (self.repo / 'debug.log').write_text('log\n')
        before = self.snapshot_repository()
        root = self.project_root()
        reply = self.listing(root)
        self.assertEqual(reply['root_path'], str(self.repo))
        self.assertEqual(reply['dir'], '')
        self.assertFalse(reply['truncated'])
        self.assertIsInstance(reply['observed_at'], int)
        # Folders first, then names in byte order; ignored files hidden by default.
        self.assertEqual([(e['name'], e['kind']) for e in reply['entries']], [
            ('docs', 'dir'), ('src', 'dir'), ('untracked-dir', 'dir'),
            ('.gitignore', 'file'), ('README.md', 'file'), ('notes.txt', 'file')])
        by_name = {e['name']: e for e in reply['entries']}
        self.assertEqual((by_name['README.md']['tracked'], by_name['notes.txt']['tracked']), (True, False))
        self.assertEqual((by_name['src']['tracked'], by_name['untracked-dir']['tracked']), (True, False))
        self.assertEqual(by_name['README.md']['size'], len('fixture\n'))
        self.assertIsNone(by_name['src']['size'])
        self.assertEqual(by_name['src']['id'], ident('src'))
        self.assertEqual(by_name['src']['path'], 'src')
        self.assertTrue(all('status' not in e for e in reply['entries']), 'project roots carry no review status')
        self.assertTrue(all(not e['ignored'] for e in reply['entries']))
        # One level: a deeper path makes its first component a folder.
        self.assertEqual(self.entries(root, 'src'), [('deep', 'dir'), ('a.py', 'file')])
        self.assertEqual(self.listing(root, 'src')['entries'][1]['path'], 'src/a.py')
        self.assertEqual(self.entries(root, 'untracked-dir'), [('inner', 'dir')])
        # A tracked file deleted from the working tree is still listed.
        gone = {e['name']: e for e in self.listing(root, 'docs')['entries']}['gone.md']
        self.assertEqual((gone['kind'], gone['size'], gone['tracked']), ('file', None, True))
        # Ignored entries on request: an ignored folder is one entry.
        shown = {e['name']: e for e in self.listing(root, include_ignored=True)['entries']}
        self.assertEqual((shown['build']['kind'], shown['build']['ignored'], shown['build']['tracked']), ('dir', True, False))
        self.assertTrue(shown['debug.log']['ignored'])
        self.assertFalse(shown['notes.txt']['ignored'])
        self.assertFalse(shown['src']['ignored'])
        # Inside an ignored folder (and a folder inside that), everything is ignored.
        self.assertEqual(self.entries(root, 'build'), [])
        inside = self.listing(root, 'build', include_ignored=True)['entries']
        self.assertEqual([(e['name'], e['kind'], e['ignored']) for e in inside], [('sub', 'dir', True), ('out.o', 'file', True)])
        nested = self.listing(root, 'build/sub', include_ignored=True)['entries']
        self.assertEqual([(e['name'], e['ignored']) for e in nested], [('deep.o', True)])
        self.assertEqual(self.snapshot_repository(), before, 'listing never changes the repository')

    def test_listing_stops_at_its_limit(self):
        for name in 'abcde':
            (self.repo / f'{name}.txt').write_text(name)
        reply = self.listing(self.project_root(), limit=3)
        self.assertEqual([e['name'] for e in reply['entries']], ['README.md', 'a.txt', 'b.txt'])
        self.assertTrue(reply['truncated'])
        self.assertFalse(self.listing(self.project_root(), limit=6)['truncated'])
        # The default and largest limit is 2,000 entries.
        (self.repo / 'many').mkdir()
        for number in range(2001):
            (self.repo / 'many' / f'{number:04}.txt').write_text('')
        many = self.listing(self.project_root(), 'many')
        self.assertEqual((len(many['entries']), many['truncated']), (2000, True))
        self.assertEqual(many['entries'][-1]['name'], '1999.txt')
        self.assertIn('limit', self.listing(self.project_root(), limit=0, error=True))
        self.assertIn('limit', self.listing(self.project_root(), limit=2001, error=True))

    def test_task_workspace_listing_carries_review_status(self):
        session, _ = self.launch('sleep 120')
        running = self.wait_state(session['id'], {'running'})
        workspace = Path(running['workspace'])
        root = {'session': session['id']}
        (workspace / 'README.md').write_text('changed\n')
        (workspace / 'new.txt').write_text('new\n')
        (workspace / 'sub').mkdir()
        (workspace / 'sub/c.txt').write_text('c\n')
        (workspace / 'staged.txt').write_text('staged\n')
        runtime.subprocess.check_call(['/usr/bin/git', '-C', str(workspace), 'add', 'staged.txt'])
        reply = self.listing(root)
        self.assertEqual(Path(reply['root_path']), workspace.resolve())
        entries = {e['name']: e for e in reply['entries']}
        self.assertEqual(set(entries), {'sub', 'README.md', 'new.txt', 'staged.txt'})
        self.assertEqual(entries['README.md']['status'], ' M')
        self.assertEqual(entries['new.txt']['status'], '??')
        self.assertEqual(entries['staged.txt']['status'], 'A ')
        self.assertEqual(entries['sub']['status'], 'M', 'a folder holding a change is marked')
        self.assertEqual(self.listing(root, 'sub')['entries'][0]['status'], '??')
        self.assertEqual(self.read(root, 'README.md')['content'], 'changed\n')
        # The project checkout is a different root.
        self.assertEqual(self.read(self.project_root(), 'README.md')['content'], 'fixture\n')
        self.client.call('files.list', dict(root={'session': 'missing'}, dir=''), error=True)

    def test_listing_without_status_skips_the_review(self):
        session, _ = self.launch('sleep 120')
        running = self.wait_state(session['id'], {'running'})
        workspace = Path(running['workspace'])
        root = {'session': session['id']}
        (workspace / 'README.md').write_text('changed\n')
        (workspace / 'sub').mkdir()
        (workspace / 'sub/c.txt').write_text('c\n')
        # Untracked files elsewhere: the review reads them all, a listing of `sub` doesn't.
        bulk = workspace / 'bulk'
        bulk.mkdir()
        for index in range(3000):
            (bulk / f'{index}.txt').write_text(f'{index}\n')
        plain = self.listing(root, status=False)
        self.assertEqual({e['name'] for e in plain['entries']}, {'bulk', 'sub', 'README.md'})
        self.assertFalse([e for e in plain['entries'] if 'status' in e], 'status: false still carried statuses')
        self.assertFalse([e for e in self.listing(root, 'sub', status=False)['entries'] if 'status' in e])
        # The default (older apps) still carries them.
        self.assertEqual({e['name']: e.get('status') for e in self.listing(root)['entries']}['README.md'], ' M')

        def timed(**options):
            times = []
            for _ in range(3):
                start = time.monotonic()
                self.listing(root, 'sub', **options)
                times.append(time.monotonic() - start)
            return sorted(times)[1]
        without, with_status = timed(status=False), timed()
        self.assertLess(without, 2.0)
        self.assertLess(without, with_status, f'skipping the review was not faster ({without:.3f} s vs {with_status:.3f} s)')
        self.listing(root, status='no', error=True)

    def test_read_reports_text_binary_lossy_images_and_truncation(self):
        root = self.project_root()
        (self.repo / 'lines.txt').write_text('one\ntwo\nthree')
        text = self.read(root, 'lines.txt')
        self.assertEqual((text['kind'], text['content'], text['line_count'], text['truncated'], text['lossy']),
                         ('text', 'one\ntwo\nthree', 3, False, False))
        self.assertEqual((text['id'], text['path'], text['size']), (ident('lines.txt'), 'lines.txt', 13))
        (self.repo / 'blob.bin').write_bytes(b'abc\0def')
        binary = self.read(root, 'blob.bin')
        self.assertEqual(binary['kind'], 'binary')
        self.assertNotIn('content', binary)
        (self.repo / 'latin1.txt').write_bytes(b'caf\xe9\n')
        lossy = self.read(root, 'latin1.txt')
        self.assertEqual((lossy['kind'], lossy['lossy'], lossy['content']), ('text', True, 'caf�\n'))
        line = b'x' * 99 + b'\n'
        (self.repo / 'large.txt').write_bytes(line * 30000)  # about 2.9 MiB
        large = self.read(root, 'large.txt')
        self.assertEqual((large['kind'], large['truncated'], large['size']), ('text', True, 3000000))
        self.assertLessEqual(len(large['content'].encode()), 2 * 1024 * 1024)
        self.assertTrue(large['content'].endswith('\n'), 'cut at a line end')
        self.assertEqual(large['line_count'], len(large['content'].encode()) // 100)
        png = b'\x89PNG\r\n\x1a\n' + bytes(range(256))
        (self.repo / 'icon.png').write_bytes(png)
        image = self.read(root, 'icon.png')
        self.assertEqual(image['kind'], 'image')
        self.assertEqual(base64.b64decode(image['base64']), png)
        (self.repo / 'huge.jpg').write_bytes(b'\xff' * (4 * 1024 * 1024 + 1))
        huge = self.read(root, 'huge.jpg')
        self.assertEqual((huge['kind'], huge['size']), ('too_large', 4 * 1024 * 1024 + 1))
        self.assertNotIn('base64', huge)
        (self.repo / 'docs').mkdir()
        self.assertEqual(self.read(root, 'docs')['kind'], 'dir')

    def serialized(self, reply):
        return len(json.dumps(reply, ensure_ascii=False, separators=(',', ':')).encode())

    def test_replies_stay_under_the_apps_frame_limit(self):
        root = self.project_root()
        frame = 8 * 1024 * 1024
        # Control bytes escape to six bytes each, invalid UTF-8 to three.
        (self.repo / 'controls.txt').write_bytes(b'\x01' * (2 * 1024 * 1024 + 10))
        controls = self.read(root, 'controls.txt')
        self.assertEqual((controls['kind'], controls['truncated']), ('text', True))
        self.assertLess(self.serialized(controls), frame)
        self.assertLessEqual(len(json.dumps(controls['content'])), 6 * 1024 * 1024)
        (self.repo / 'latin1-large.txt').write_bytes(b'\xe9' * (2 * 1024 * 1024 + 10))
        latin = self.read(root, 'latin1-large.txt')
        self.assertEqual((latin['kind'], latin['truncated'], latin['lossy']), ('text', True, True))
        self.assertLess(self.serialized(latin), frame)
        (self.repo / 'late-nul.txt').write_bytes(b'a' * 9000 + b'\0' + b'b' * 10)
        self.assertEqual(self.read(root, 'late-nul.txt')['kind'], 'binary', 'a NUL after the first 8 KiB')
        # 2,000 entries whose long names and folders are control characters.
        folder = Path(*(['\x01' * 200] * 3))
        (self.repo / folder).mkdir(parents=True)
        for number in range(2000):
            (self.repo / folder / (f'{number:04}' + '\x02' * 196)).write_text('')
        listing = self.listing(root, str(folder))
        self.assertTrue(listing['truncated'])
        self.assertLess(len(listing['entries']), 2000)
        self.assertLess(self.serialized(listing), frame)

    # HL0: highlighting.

    CLASSES = ('keyword', 'string', 'comment', 'number', 'function', 'type', 'constant', 'property',
               'punctuation', 'operator', 'tag', 'attribute', 'variable', 'embedded')

    def spans(self, packed):
        """`highlights`: base64 of little-endian (u32 start, u32 end, u8 class) records."""
        raw = base64.b64decode(packed)
        self.assertEqual(len(raw) % 9, 0)
        return [(int.from_bytes(raw[i:i + 4], 'little'), int.from_bytes(raw[i + 4:i + 8], 'little'),
                 self.CLASSES[raw[i + 8]]) for i in range(0, len(raw), 9)]

    def spans_by_text(self, content, spans):
        data = content.encode()
        return {data[start:end].decode(): kind for start, end, kind in spans}

    def assert_sorted_disjoint(self, spans):
        for (a_start, a_end, _), (b_start, _, _) in zip(spans, spans[1:]):
            self.assertLess(a_start, a_end)
            self.assertLessEqual(a_end, b_start)

    def test_read_with_highlight_returns_language_and_spans(self):
        self.assertIn('files_highlight_v1', self.client.call('hello')['capabilities'])
        root = self.project_root()
        swift = 'func foo() -> Int { return 1 } // é🙂\n'
        (self.repo / 'a.swift').write_text(swift)
        read = self.read(root, 'a.swift', highlight=True)
        self.assertEqual((read['kind'], read['language'], read['highlights_truncated']), ('text', 'swift', False))
        spans = self.spans(read['highlights'])
        self.assert_sorted_disjoint(spans)
        found = self.spans_by_text(swift, spans)
        for text, kind in [('func', 'keyword'), ('foo', 'function'), ('Int', 'type'), ('return', 'keyword'),
                           ('1', 'number'), ('// é🙂', 'comment')]:
            self.assertEqual(found.get(text), kind, text)
        # Byte offsets: the comment ends at the file's last byte before the newline.
        self.assertEqual(spans[-1][1], len(swift.encode()) - 1)
        ts = 'interface P { name: string }\nconst p: P = { name: "n" };\n'
        (self.repo / 'b.ts').write_text(ts)
        read = self.read(root, 'b.ts', highlight=True)
        self.assertEqual(read['language'], 'typescript')
        found = self.spans_by_text(ts, self.spans(read['highlights']))
        for text, kind in [('interface', 'keyword'), ('const', 'keyword'), ('string', 'type'), ('"n"', 'string')]:
            self.assertEqual(found.get(text), kind, text)
        # ED6: what isn't code, by extension or by name.
        for name, language, text, piece, kind in [
                ('c.json', 'json', '{"key": 1}\n', '"key"', 'property'), ('d.md', 'markdown', '# T\n\nan **é** one\n', 'é', 'type'),
                ('e.yml', 'yaml', 'key: true\n', 'key', 'property'), ('.zshrc', 'shell', 'if true; then ls; fi\n', 'if', 'keyword')]:
            (self.repo / name).write_text(text)
            read = self.read(root, name, highlight=True)
            self.assertEqual((read['language'], read['highlights_truncated']), (language, False))
            self.assertEqual(self.spans_by_text(text, self.spans(read['highlights'])).get(piece), kind, name)
        # Not asked, or no known language: no highlighting fields.
        self.assertNotIn('language', self.read(root, 'a.swift'))
        (self.repo / 'notes.txt').write_text('func x\n')
        plain = self.read(root, 'notes.txt', highlight=True)
        self.assertEqual(plain['kind'], 'text')
        for key in ('language', 'highlights', 'highlights_truncated'):
            self.assertNotIn(key, plain)
        # Lossy text has a language and no spans.
        (self.repo / 'latin.py').write_bytes(b'x = "caf\xe9"\n')
        lossy = self.read(root, 'latin.py', highlight=True)
        self.assertEqual((lossy['lossy'], lossy['language'], lossy['highlights'], lossy['highlights_truncated']),
                         (True, 'python', '', True))

    def test_files_highlight_round_trip_equals_the_read(self):
        root = self.project_root()
        source = '\ufeffimport Foundation\n/// é\nstruct S { let a = "🙂\\(1)" }\n'
        (self.repo / 'c.swift').write_text(source)
        read = self.read(root, 'c.swift', highlight=True)
        self.assertEqual(read['content'], source)
        self.assertTrue(read['highlights'])
        self.assertEqual(self.spans(read['highlights'])[0][0], 3, 'offsets count the byte-order mark')
        again = self.client.call('files.highlight', dict(language='swift', content=read['content']))
        self.assertEqual((again['language'], again['highlights'], again['highlights_truncated']),
                         ('swift', read['highlights'], False))
        self.assertIn('Unknown highlight language',
                      self.client.call('files.highlight', dict(language='cobol', content='x'), error=True))
        self.client.call('files.highlight', dict(language='swift'), error=True)

    def test_text_over_512_kib_gets_no_spans(self):
        root = self.project_root()
        line = 'let x = 1 // ' + '.' * 50 + '\n'
        big = line * (512 * 1024 // len(line) + 1)
        (self.repo / 'big.swift').write_text(big)
        read = self.read(root, 'big.swift', highlight=True)
        self.assertEqual((read['kind'], read['truncated'], read['language'], read['highlights'], read['highlights_truncated']),
                         ('text', False, 'swift', '', True))
        reply = self.client.call('files.highlight', dict(language='swift', content=big))
        self.assertEqual((reply['highlights'], reply['highlights_truncated']), ('', True))
        fits = big[:512 * 1024 - (512 * 1024) % len(line)]
        reply = self.client.call('files.highlight', dict(language='swift', content=fits))
        self.assertFalse(reply['highlights_truncated'])
        self.assertTrue(reply['highlights'])
        self.assert_sorted_disjoint(self.spans(reply['highlights']))

    def workers(self):
        """The runtime's highlight workers: its children run as `atlas-runtime highlight`."""
        listed = subprocess.run(['ps', '-axo', 'pid=,ppid=,command='], capture_output=True, text=True, check=True).stdout
        rows = [line.split(None, 2) for line in listed.splitlines()]
        return [int(pid) for pid, parent, command in (r for r in rows if len(r) == 3)
                if int(parent) == self.client.process.pid and command.endswith(' highlight')]

    def test_hostile_text_costs_its_colours_and_nothing_else(self):
        # ED6's review: each of these ended the runtime, and with it every task, or held
        # an inspection slot for minutes. They are parsed in a process of their own.
        root = self.project_root()
        for name, text in (('indents.yaml', '- ' * 254 + 'a\n'), ('deep.js', '{a:' * 100_000), ('links.md', '[a](' * 60_000),
                           ('bold.md', '**a ' * 100_000), ('pipes.sh', 'a|' * 30_000), ('stars.md', '*a ' * 50_000)):
            (self.repo / name).write_text(text)
            started = time.monotonic()
            read = self.read(root, name, highlight=True)
            took = time.monotonic() - started
            self.assertEqual((read['kind'], read['content']), ('text', text), name)
            self.assertLess(took, 8, name)
            if name in ('indents.yaml', 'pipes.sh'):
                self.assertEqual((read['highlights'], read['highlights_truncated']), ('', True), name)
            self.assert_sorted_disjoint(self.spans(read['highlights']))
        self.assertIsNone(self.client.process.poll())
        # The next file has its colours, one level less deep too.
        (self.repo / 'fine.yaml').write_text('- ' * 200 + 'a\n')
        read = self.read(root, 'fine.yaml', highlight=True)
        self.assertFalse(read['highlights_truncated'])
        self.assertTrue(read['highlights'])

    def test_a_highlight_worker_is_reused_and_ends_with_the_runtime(self):
        root = self.project_root()
        (self.repo / 'a.json').write_text('{"a": 1}\n')
        self.assertTrue(self.read(root, 'a.json', highlight=True)['highlights'])
        first = self.workers()
        self.assertEqual(len(first), 1)
        self.assertTrue(self.read(root, 'a.json', highlight=True)['highlights'])
        self.assertEqual(self.workers(), first)
        # One that ended meanwhile is replaced unnoticed.
        os.kill(first[0], signal.SIGKILL)
        while subprocess.run(['ps', '-o', 'stat=', '-p', str(first[0])], capture_output=True, text=True).stdout.strip()[:1] not in ('Z', ''):
            time.sleep(0.02)
        self.assertTrue(self.client.call('files.highlight', dict(language='json', content='{"b": 2}'))['highlights'])
        second = self.workers()
        self.assertEqual(len(second), 1)
        self.assertNotEqual(second, first)
        # Killed, the runtime leaves none.
        self.client.process.kill()
        self.client.process.wait()
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                os.kill(second[0], 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        self.fail('the highlight worker outlived its runtime')

    def test_links_fifos_and_deleted_files_are_never_followed_or_opened(self):
        root = self.project_root()
        outside = Path(tempfile.mkdtemp(dir=self.root))
        (outside / 'secret.txt').write_text('secret outside the project\n')
        os.symlink('README.md', self.repo / 'inside-link')
        os.symlink(outside / 'secret.txt', self.repo / 'outside-link')
        os.symlink(outside, self.repo / 'linked-folder')
        for name, target in (('inside-link', 'README.md'), ('outside-link', str(outside / 'secret.txt'))):
            link = self.read(root, name)
            self.assertEqual((link['kind'], link['target']), ('symlink', target))
            self.assertNotIn('content', link)
            self.assertNotIn('base64', link)
        entries = {e['name']: e for e in self.listing(root)['entries']}
        self.assertEqual(entries['outside-link']['kind'], 'symlink')
        self.assertEqual(entries['linked-folder']['kind'], 'symlink', 'a linked folder is not a folder')
        # A path through a linked folder is refused, for reading and for listing.
        self.assertNotIn('secret', self.read(root, 'linked-folder/secret.txt', error=True))
        self.listing(root, 'linked-folder', error=True)
        os.mkfifo(self.repo / 'pipe')
        started = time.monotonic()
        fifo = self.read(root, 'pipe')
        self.assertEqual(fifo['kind'], 'other')
        self.assertNotIn('content', fifo)
        self.assertLess(time.monotonic() - started, 5, 'a FIFO is never opened for reading')
        (self.repo / 'soon-gone.txt').write_text('here\n')
        self.assertTrue(any(e['name'] == 'soon-gone.txt' for e in self.listing(root)['entries']))
        (self.repo / 'soon-gone.txt').unlink()
        self.assertEqual(self.read(root, 'soon-gone.txt', error=True), 'File not found; refresh the list')
        self.assertIn('Folder not found', self.listing(root, 'no-such-folder', error=True))
        self.assertIn('Not a folder', self.listing(root, 'README.md', error=True))

    def test_paths_outside_the_root_or_inside_git_are_refused(self):
        root = self.project_root()
        (self.repo / 'sub').mkdir()
        (self.repo / 'sub/file.txt').write_text('ok\n')
        self.assertEqual(self.read(root, 'sub/file.txt')['content'], 'ok\n')
        for path in ('../outside', '/etc/hosts', 'sub/../README.md', './README.md', 'sub//file.txt',
                     'sub/', '.git', '.git/config', '.GIT/HEAD', 'sub/.git/x', 'a\0b'):
            message = self.client.call('files.read', dict(root=root, id=ident(path)), error=True)
            self.assertNotIn('[core]', message, path)
            self.client.call('files.list', dict(root=root, dir=ident(path)), error=True)
        for bad in ('', 'not base64!'):
            self.client.call('files.read', dict(root=root, id=bad), error=True)
        self.client.call('files.list', dict(root=root, dir='not base64!'), error=True)
        # The root is exactly one of a session or a project; unknown fields are refused.
        self.client.call('files.list', dict(root={'session': 'x', 'project': self.project}, dir=''), error=True)
        self.client.call('files.list', dict(root={'folder': '/'}, dir=''), error=True)
        self.client.call('files.list', dict(root=root, dir='', surprise=True), error=True)
        self.client.call('files.read', dict(root=root, id=ident('README.md'), limit=1), error=True)
        self.client.call('files.list', dict(root={'project': 'missing'}, dir=''), error=True)
        # A removed project is no longer browsable.
        self.client.call('project.remove', {'id': self.project})
        self.listing(root, error=True)


    def find(self, root, query, error=False, **options):
        return self.client.call('files.find', dict(root=root, query=query, **options), error=error)

    def write_tree(self, base, paths):
        for path in paths:
            (base / path).parent.mkdir(parents=True, exist_ok=True)
            (base / path).write_text(path + '\n')

    def test_a_file_in_pieces(self):
        """PV2: `files.bytes`, also of the computer's own root."""
        self.assertIn('files_bytes_v1', self.client.call('hello')['capabilities'])
        whole = os.urandom(6 * 1024 * 1024 + 17)
        (self.repo / 'a.pdf').write_bytes(whole)
        largest = 4 * 1024 * 1024

        def piece(root, path, offset=0, limit=largest, error=False, **options):
            return self.client.call('files.bytes', dict(root=root, id=ident(path), offset=offset, limit=limit, **options), error=error)

        computer = str(self.repo.resolve() / 'a.pdf')[1:]
        for root, path in ((self.project_root(), 'a.pdf'), ('computer', computer)):
            first = piece(root, path)
            self.assertEqual((first['result'], first['size'], first['offset']), ('piece', len(whole), 0))
            self.assertEqual(first['stamp'], self.client.call('files.read', dict(root=root, id=ident(path)))['stamp'])
            rest = piece(root, path, largest, version=first['version'])
            self.assertEqual(base64.b64decode(first['base64']) + base64.b64decode(rest['base64']), whole)
        # Changed between two pieces: said so, with none of its bytes.
        (self.repo / 'a.pdf').write_bytes(whole[:-1] + b'x')
        changed = piece(root, path, largest, version=first['version'])
        self.assertEqual(changed['result'], 'changed')
        self.assertNotIn('base64', changed)
        # Over 64 MiB nothing is sent.
        with open(self.repo / 'big.pdf', 'wb') as big:
            big.truncate(64 * 1024 * 1024 + 1)
        large = piece(self.project_root(), 'big.pdf', limit=1)
        self.assertEqual((large['result'], large['size']), ('too_large', 64 * 1024 * 1024 + 1))
        self.assertNotIn('base64', large)
        # Refused as `files.read` refuses, a link and a pipe too: there is nothing to say of them.
        os.symlink('a.pdf', self.repo / 'link.pdf')
        os.mkfifo(self.repo / 'pipe')
        started = time.monotonic()
        for name in ('link.pdf', 'pipe', '../outside', '/etc/hosts', '.git/config', '.GIT/HEAD', 'gone.pdf'):
            self.assertNotIn('[core]', piece(self.project_root(), name, error=True), name)
        self.assertLess(time.monotonic() - started, 5)
        for options in (dict(offset=len(whole) + 1), dict(limit=0), dict(limit=largest + 1), dict(offset=-1), dict(surprise=1)):
            piece(self.project_root(), 'a.pdf', error=True, **options)
        self.assertEqual(self.client.call('files.bytes', dict(root='computer', id=ident(str(self.repo.resolve() / '.git/config')[1:]),
                                                             offset=0, limit=9), error=True).count('[core]'), 0)

    def test_find_ranks_subsequence_matches_and_skips_ignored_files(self):
        self.assertIn('files_find_v1', self.client.call('hello')['capabilities'])
        (self.repo / '.gitignore').write_text('build/\n')
        self.write_tree(self.repo, ['src/app.js', 'src/api/jobs/schema.ts', 'scripts/assets/js/setup.py',
                                    'docs/guide.md', 'build/sajs.js'])
        self.git('add', '.')
        self.git('commit', '-qm', 'tree')
        self.write_tree(self.repo, ['notes/saved/js/s.txt'])
        before = self.snapshot_repository()
        root = self.project_root()
        reply = self.find(root, 'sajs')
        self.assertEqual(reply['root_path'], str(self.repo))
        paths = [m['path'] for m in reply['matches']]
        self.assertEqual(paths[0], 'src/app.js', reply)
        # Ignored files are never candidates; untracked ones are.
        self.assertNotIn('build/sajs.js', paths)
        self.assertIn('notes/saved/js/s.txt', paths)
        self.assertNotIn('docs/guide.md', paths)
        self.assertEqual(reply['scanned'], 7)
        self.assertEqual(reply['matched'], len(paths))
        self.assertFalse(reply['truncated'])
        self.assertIsInstance(reply['observed_at'], int)
        scores = [m['score'] for m in reply['matches']]
        self.assertEqual(scores, sorted(scores, reverse=True))
        for m in reply['matches']:
            self.assertEqual(base64.b64decode(m['id']).decode(), m['path'])
            self.assertEqual(m['kind'], 'file')
        # Case and spaces in the query don't matter.
        self.assertEqual(self.find(root, 'S AJ s')['matches'], reply['matches'])
        # A match's id opens it.
        self.assertEqual(self.client.call('files.read', dict(root=root, id=reply['matches'][0]['id']))['content'], 'src/app.js\n')
        # Path-like queries are only text to match.
        dots = self.find(root, '../')
        self.assertTrue(all(m['path'].count('.') >= 2 for m in dots['matches']), dots)
        self.assertEqual(self.find(root, '/etc/passwd')['matches'], [])
        self.assertEqual(self.snapshot_repository(), before)

    def test_find_limits_and_truncation(self):
        self.write_tree(self.repo, [f'dir/file{i:02}.txt' for i in range(30)])
        self.git('add', '.')
        self.git('commit', '-qm', 'many')
        root = self.project_root()
        default = self.find(root, 'file')
        self.assertEqual((len(default['matches']), default['matched'], default['truncated']), (20, 30, False))
        self.assertEqual(len(self.find(root, 'file', limit=2)['matches']), 2)
        self.assertEqual(len(self.find(root, 'file', limit=50)['matches']), 30)
        for limit in (0, 51):
            self.assertIn('limit', self.find(root, 'file', error=True, limit=limit))
        self.find(root, 'file', error=True, surprise=True)
        for query in ('', ' ', 'x' * 257):
            self.assertIn('query', self.find(root, query, error=True))
        self.find(root, 'x' * 256)
        self.find({'project': 'missing'}, 'file', error=True)
        if runtime.BINARY.parts[-2] == 'debug':
            # A scan stops at its limit (250,000 paths; lowered here) and says so.
            self.client.close()
            self.client = runtime.Client(self.directory, env={**os.environ, 'ATLAS_FILES_FIND_SCAN_LIMIT': '5'})
            self.client.call('hello')
            cut = self.find(root, 'file')
            self.assertEqual((cut['scanned'], cut['truncated']), (5, True))
            self.assertLessEqual(len(cut['matches']), 5)

    def test_find_in_a_task_workspace(self):
        session, _ = self.launch('sleep 120')
        running = self.wait_state(session['id'], {'running'})
        workspace = Path(running['workspace'])
        self.write_tree(workspace, ['only/in/workspace.txt'])
        root = {'session': session['id']}
        reply = self.find(root, 'oiwork')
        self.assertEqual(Path(reply['root_path']), workspace.resolve())
        self.assertEqual([m['path'] for m in reply['matches']], ['only/in/workspace.txt'])
        self.assertEqual(self.find(self.project_root(), 'oiwork')['matches'], [])
        self.find({'session': 'missing'}, 'x', error=True)

if __name__ == '__main__':
    unittest.main(verbosity=2)
