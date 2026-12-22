#!/usr/bin/env python3
"""LM6: the whole map's requests (`project.map.files`, `project.map.edges`,
capability `whole_map_v1`) over the protocol, on a private runtime. A small
fixture checks the order, columns and edges; a synthetic repository of
100,000 files (`architecture_scale_fixture.py`) checks the pages stay under
6 MiB and records their bytes (WHOLE_MAP_SCALE=250000 for another size)."""
import json
import os
import subprocess
import sys
import time
import unittest
from pathlib import Path

import test_runtime as runtime

SCRIPTS = Path(__file__).resolve().parent


class WholeMapProtocolTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git

    def wait_for(self, predicate, timeout=120, message='condition'):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = predicate()
            if value:
                return value
            time.sleep(.1)
        # Slow and failed look alike from here, so the message says where Noon was.
        try:
            job = self.client.call('project.architecture.read', {'id': self.project})['job']
            base = self.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(self.project)
            state = f'; the map: {json.dumps(job)}; the base: {json.dumps(base)}'
        except Exception as problem:
            state = f'; its state can\'t be read: {problem}'
        self.fail(f'timed out waiting for {message}{state[:2000]}')

    def mapped(self):
        """A map, then its code graph base."""
        target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
        self.wait_for(lambda: (j := self.client.call('project.architecture.read', {'id': self.project})['job'])['state'] == 'idle'
                      and j['generation'] >= target, message='the map')
        full = self.client.call('project.architecture.read', {'id': self.project})['full']
        self.wait_for(lambda: (s := self.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(self.project))
                      and s['state'] == 'complete' and s['generation'] == full['generation'], timeout=300, message='the base')
        return full

    def pages(self):
        pages, cursor = [], None
        while True:
            params = {'id': self.project}
            if cursor:
                params['cursor'] = cursor
            page = self.client.call('project.map.files', params)
            pages.append(page)
            cursor = page.get('next_cursor')
            if not cursor:
                return pages

    def test_capability_and_a_project_without_a_code_graph(self):
        self.assertIn('whole_map_v1', self.client.call('hello')['capabilities'])
        self.assertEqual(self.client.call('project.map.files', {'id': self.project})['status'], 'none')

    def test_files_and_edges_of_a_small_repository(self):
        web = self.repo / 'web' / 'src'
        web.mkdir(parents=True)
        (self.repo / 'web' / 'package.json').write_text(json.dumps({'name': 'web'}) + '\n')
        (self.repo / 'web' / 'tsconfig.json').write_text(json.dumps({'compilerOptions': {'moduleResolution': 'bundler'}}) + '\n')
        (web / 'a.ts').write_text("import { b } from './b';\nimport { c } from '../../api/c';\n")
        (web / 'b.ts').write_text('export const b = 1;\n')
        api = self.repo / 'api'
        api.mkdir()
        (api / 'package.json').write_text(json.dumps({'name': 'api'}) + '\n')
        (api / 'c.ts').write_text('export const c = 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.mapped()
        [page] = self.pages()
        self.assertEqual(page['status'], 'complete')
        files = page['files']
        paths = [(page['folders'][f[0]] + '/' if page['folders'][f[0]] else '') + f[1] for f in files]
        self.assertEqual(len(paths), page['files_total'])
        # Owner, folder, name order: each owner's files together.
        owner_of = {}
        for owner, first, count in page['runs']:
            for i in range(first, first + count):
                owner_of[paths[i]] = page['owners'][owner] if owner >= 0 else None
        self.assertEqual(sum(c for _, _, c in page['runs']), len(paths))
        web_owner, api_owner = owner_of['web/src/a.ts'], owner_of['api/c.ts']
        self.assertNotEqual(web_owner, api_owner)
        index = {p: i for i, p in enumerate(paths)}
        within = self.client.call('project.map.edges', {'id': self.project, 'revision': page['revision'], 'from': web_owner, 'to': web_owner})
        self.assertIn([index['web/src/a.ts'], index['web/src/b.ts'], 1, 'exact'], within['edges'])
        between = self.client.call('project.map.edges', {'id': self.project, 'revision': page['revision'], 'from': web_owner, 'to': api_owner})
        self.assertEqual(between['edges'], [[index['web/src/a.ts'], index['api/c.ts'], 1, 'exact']])
        # LM8d: lists of owners on each side give every edge among them.
        among = self.client.call('project.map.edges', {'id': self.project, 'revision': page['revision'],
                                                       'from': [web_owner, api_owner], 'to': [api_owner, web_owner]})
        self.assertEqual(sorted(map(tuple, among['edges'])), sorted(map(tuple, within['edges'] + between['edges'])))
        refused = self.client.call('project.map.edges', {'id': self.project, 'revision': page['revision'], 'from': [],
                                                         'to': [web_owner]}, error='full')
        self.assertEqual(refused['code'], 'invalid_value', refused)
        # A map with nothing changed keeps the revision, so the indexes stay good.
        revision = page['revision']
        self.mapped()
        self.assertEqual(self.pages()[0]['revision'], revision)
        # A stale revision or cursor is refused with `invalid_cursor` (LM8a review), as is a malformed one.
        refused = self.client.call('project.map.edges', {'id': self.project, 'revision': page['revision'] - 1,
                                                         'from': web_owner, 'to': api_owner}, error='full')
        self.assertEqual(refused['code'], 'invalid_cursor', refused)
        for cursor in (f"{page['revision'] - 1}:0", 'nonsense', f"{page['revision']}:x"):
            refused = self.client.call('project.map.files', {'id': self.project, 'cursor': cursor}, error='full')
            self.assertEqual(refused['code'], 'invalid_cursor', (cursor, refused))

    def test_edge_summary_counts_owner_pairs_by_confidence(self):
        # MS6: the whole map's bundles. Two systems joined by two file edges
        # (one exact, one likely: a Python script importing its neighbour) and
        # one within a system, which a pair never counts.
        self.assertIn('whole_map_edge_summary_v1', self.client.call('hello')['capabilities'])
        web = self.repo / 'web' / 'src'
        web.mkdir(parents=True)
        (self.repo / 'web' / 'package.json').write_text(json.dumps({'name': 'web'}) + '\n')
        (self.repo / 'web' / 'tsconfig.json').write_text(json.dumps({'compilerOptions': {'moduleResolution': 'bundler'}}) + '\n')
        (web / 'a.ts').write_text("import { b } from './b';\nimport { c } from '../../api/c';\nimport x from 'missing-package';\n")
        (web / 'b.ts').write_text("import { c } from '../../api/c';\nexport const b = 1;\n")
        api = self.repo / 'api'
        api.mkdir()
        (api / 'package.json').write_text(json.dumps({'name': 'api'}) + '\n')
        (api / 'c.ts').write_text('export const c = 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.mapped()
        [page] = self.pages()
        summary = self.client.call('project.map.edge_summary', {'id': self.project, 'revision': page['revision']})
        self.assertEqual(summary['revision'], page['revision'])
        self.assertFalse(summary['truncated'])
        pairs = {(summary['owners'][a], summary['owners'][b]): (exact, likely) for a, b, exact, likely in summary['pairs']}
        self.assertEqual(len(pairs), 1, summary)
        (source, target), counts = next(iter(pairs.items()))
        self.assertEqual(counts, (2, 0), 'two file edges from web to api, both exact')
        self.assertEqual(summary['totals'], {'exact': 3, 'likely': 0}, 'within web counts in the totals only')
        self.assertGreaterEqual(summary['unresolved'].get('TypeScript', 0), 1, summary)
        refused = self.client.call('project.map.edge_summary', {'id': self.project, 'revision': page['revision'] - 1}, error='full')
        self.assertEqual(refused['code'], 'invalid_cursor', refused)

    def test_communities_group_systems_that_import_each_other(self):
        # MS10: two pairs of packages that import each other heavily, joined
        # by one import, are two communities; each lists its most imported file.
        self.assertIn('map_communities_v1', self.client.call('hello')['capabilities'])
        names = ['a', 'b', 'c', 'd']
        for name in names:
            folder = self.repo / name
            folder.mkdir()
            (folder / 'package.json').write_text(json.dumps({'name': name}) + '\n')
            (folder / 'tsconfig.json').write_text(json.dumps({'compilerOptions': {'moduleResolution': 'bundler'}}) + '\n')
            (folder / 'core.ts').write_text('export const x = 1;\n')
        def imports(source, target, count):
            for k in range(count):
                (self.repo / source / f'use{k}.ts').write_text(f"import {{ x }} from '../{target}/core';\n")
        imports('a', 'b', 4)
        imports('b', 'a', 4)
        imports('c', 'd', 4)
        imports('d', 'c', 4)
        (self.repo / 'b' / 'bridge.ts').write_text("import { x } from '../c/core';\n")
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.mapped()
        [page] = self.pages()
        result = self.client.call('project.map.communities', {'id': self.project, 'revision': page['revision']})
        self.assertEqual(result['status'], 'complete', result)
        groups = [sorted(c['owners']) for c in result['communities']]
        self.assertEqual(len(groups), 2, result)
        owner_of = {}
        for owner, first, count in page['runs']:
            for i in range(first, first + count):
                f = page['files'][i]
                path = (page['folders'][f[0]] + '/' if page['folders'][f[0]] else '') + f[1]
                owner_of[path.split('/')[0]] = page['owners'][owner] if owner >= 0 else None
        expected = sorted([sorted([owner_of['a'], owner_of['b']]), sorted([owner_of['c'], owner_of['d']])])
        self.assertEqual(sorted(groups), expected)
        for community in result['communities']:
            self.assertTrue(community['hubs'] and community['hubs'][0][0].endswith('core.ts'), community)
        refused = self.client.call('project.map.communities', {'id': self.project, 'revision': page['revision'] - 1}, error='full')
        self.assertEqual(refused['code'], 'invalid_cursor', refused)

    def test_a_files_edges_and_the_projects_hubs(self):
        # MS9: a file's imports and importers, with owners and confidence; the
        # summary's hubs are the most imported files.
        self.assertIn('map_file_edges_v1', self.client.call('hello')['capabilities'])
        for name in ['a', 'b']:
            folder = self.repo / name
            folder.mkdir()
            (folder / 'package.json').write_text(json.dumps({'name': name}) + '\n')
            (folder / 'tsconfig.json').write_text(json.dumps({'compilerOptions': {'moduleResolution': 'bundler'}}) + '\n')
        (self.repo / 'b' / 'core.ts').write_text('export const x = 1;\n')
        (self.repo / 'b' / 'util.ts').write_text("import { x } from './core';\nexport const y = x;\n")
        for k in range(3):
            (self.repo / 'a' / f'use{k}.ts').write_text("import { x } from '../b/core';\nimport { y } from '../b/util';\n")
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.mapped()
        [page] = self.pages()
        revision = page['revision']
        core = self.client.call('project.map.file_edges', {'id': self.project, 'revision': revision, 'path': 'b/core.ts'})
        self.assertEqual(core['imports'], [], core)
        self.assertEqual([e[0] for e in core['imported_by']], ['a/use0.ts', 'a/use1.ts', 'a/use2.ts', 'b/util.ts'], core)
        self.assertEqual(core['imported_by_count'], 4)
        self.assertFalse(core['truncated'])
        self.assertTrue(all(e[2] == 'exact' and e[1] for e in core['imported_by']), core)
        owners = {e[0].split('/')[0]: e[1] for e in core['imported_by']}
        self.assertNotEqual(owners['a'], owners['b'], core)
        use = self.client.call('project.map.file_edges', {'id': self.project, 'revision': revision, 'path': 'a/use0.ts'})
        self.assertEqual([e[0] for e in use['imports']], ['b/core.ts', 'b/util.ts'], use)
        self.assertEqual(use['imported_by'], [])
        summary = self.client.call('project.map.edge_summary', {'id': self.project, 'revision': revision})
        self.assertEqual(summary['hubs'][0], ['b/core.ts', 4], summary['hubs'])
        self.assertEqual(summary['hubs'][1], ['b/util.ts', 3], summary['hubs'])
        refused = self.client.call('project.map.file_edges', {'id': self.project, 'revision': revision - 1, 'path': 'b/core.ts'}, error='full')
        self.assertEqual(refused['code'], 'invalid_cursor', refused)

    def test_edges_of_a_large_dense_owner_come_quickly(self):
        """LM6 re-review: one owner of thousands of files, each importing three."""
        web = self.repo / 'web' / 'src'
        web.mkdir(parents=True)
        (self.repo / 'web' / 'package.json').write_text(json.dumps({'name': 'web'}) + '\n')
        (self.repo / 'web' / 'tsconfig.json').write_text(json.dumps({'compilerOptions': {'moduleResolution': 'bundler'}}) + '\n')
        count = 6000
        for n in range(count):
            imports = ''.join(f"import {{ v{k} }} from './f{(n + k) % count:05}';\n" for k in (1, 2, 3))
            (web / f'f{n:05}.ts').write_text(imports + f'export const v0 = {n};\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'dense')
        self.mapped()
        pages = self.pages()
        files = [f for p in pages for f in p['files']]
        runs = [(p['owners'][o], first, c) for p in pages for o, first, c in p['runs'] if o >= 0]
        owner = max(runs, key=lambda r: r[2])[0]
        started = time.monotonic()
        reply = self.client.call('project.map.edges', {'id': self.project, 'revision': pages[0]['revision'], 'from': owner, 'to': owner})
        took = time.monotonic() - started
        self.assertEqual(len(reply['edges']), 2000)
        self.assertTrue(reply['truncated'])
        self.assertLess(took, 10, f'{took:.1f}s')
        self.assertTrue(all(0 <= s < len(files) and 0 <= t < len(files) for s, t, _, _ in reply['edges']))
        print(f'\nedges of one owner of {count} files ({3 * count} imports): {took:.2f}s', file=sys.stderr)

    @runtime.left_to_the_mac("mapping 100,000 files has a 120 s limit of Noon's own")
    def test_a_large_repository_pages_under_six_mib(self):
        count = int(os.environ.get('WHOLE_MAP_SCALE', '100000'))
        self.client.call('project.remove', {'id': self.project})
        repo = self.root / f'scale-{count}'
        subprocess.run([sys.executable, str(SCRIPTS / 'architecture_scale_fixture.py'), str(count), str(repo)], check=True,
                       stdout=subprocess.DEVNULL)
        self.project = self.client.call('project.add', {'path': str(repo)})['id']
        started = time.monotonic()
        self.mapped()
        built = time.monotonic() - started
        started = time.monotonic()
        pages = self.pages()
        read = time.monotonic() - started
        sizes = [len(json.dumps(p).encode()) for p in pages]
        total = sum(len(p['files']) for p in pages)
        self.assertEqual(total, pages[0]['files_total'])
        self.assertTrue(all(size < 6 * 1024 * 1024 for size in sizes), sizes)
        self.assertEqual(len({p['revision'] for p in pages}), 1)
        print(f'\n{count} files: map and base {built:.1f}s; {len(pages)} pages of {sizes} bytes '
              f'({sum(sizes) / total:.1f} B a file) read in {read:.2f}s', file=sys.stderr)


if __name__ == '__main__':
    unittest.main()
