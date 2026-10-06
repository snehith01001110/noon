#!/usr/bin/env python3
"""Retained index acceptance: disposable repositories and private runtime data only."""
import base64
import json
import os
from pathlib import Path
import stat
import time
import unittest
import test_runtime


class GraphIndexTests(unittest.TestCase):
    setUp = test_runtime.RuntimeTests.setUp
    tearDown = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git

    def graph(self, **extra):
        return self.client.call('project.graph', dict(id=self.project, schema_version=2, **extra))

    def ready(self, previous=None):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            graph = self.graph()
            if graph['index_state']['state'] == 'ready' and (previous is None or graph['revision'] != previous):
                return graph
            time.sleep(.06)
        self.fail(f'index did not publish: {graph}')

    def page(self, graph, area=None, **extra):
        return self.client.call('project.graph.files', dict(id=self.project, schema_version=2, revision=graph['revision'], area_id=area or graph['areas'][0]['id'], **extra))

    def evidence(self, graph, **extra):
        return self.client.call('project.graph.evidence', dict(id=self.project, schema_version=2, revision=graph['revision'], edge_id=graph['edges'][0]['id'], **extra))

    def restart(self):
        self.client.close()
        self.client = test_runtime.Client(self.directory)
        self.client.call('hello')

    def fixture(self):
        (self.repo/'app').mkdir(); (self.repo/'lib').mkdir()
        (self.repo/'app/main.js').write_text("import '../lib/target.js';\n")
        (self.repo/'lib/target.js').write_text('export default 1;\n')
        self.git('add', '.'); self.git('commit', '-qm', 'source fixture')
        return self.ready()

    def test_generation_pages_survive_edits_failures_and_restart(self):
        first = self.fixture()
        area = next(a['id'] for a in first['areas'] if a['name'] == 'app')
        old_files = self.page(first, area); old_evidence = self.evidence(first)
        (self.repo/'app/main.js').unlink()
        # Cached details work even when live source has been replaced by an unsupported FIFO.
        os.mkfifo(self.repo/'app/main.js')
        self.assertEqual(old_files, self.page(first, area))
        self.assertEqual(old_evidence, self.evidence(first))
        stale = self.graph(refresh=True)
        self.assertEqual(stale['revision'], first['revision'])
        self.assertEqual(stale['index_state']['state'], 'stale')
        self.assertIn('supports regular files', stale['index_state']['error'])
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)
        (self.repo/'app/main.js').unlink()
        second = self.ready(first['revision'])
        self.assertEqual(second['edges'], [])
        self.assertEqual(old_evidence, self.evidence(first))
        self.restart()
        # A saved generation can be addressed before asking for another overview.
        self.assertEqual(old_files, self.page(first, area))
        restored = self.ready()
        self.assertTrue(restored['index_state']['recovered_from_disk'])
        self.assertEqual(second['revision'], restored['revision'])

    def test_incremental_reuses_extraction_and_invalidates_restored_mtime(self):
        directory = self.repo/'lib'; directory.mkdir()
        for n in range(40): (directory/f'{n:03}.js').write_text('export default 1;\n')
        main = self.repo/'main.js'; main.write_text("import './lib/000.js';\n")
        first = self.ready(); saved = main.stat()
        main.write_text("import './lib/001.js';\n")
        os.utime(main, ns=(saved.st_atime_ns, saved.st_mtime_ns))
        changed = self.ready(first['revision'])
        scan = changed['index_state']['last_scan']
        self.assertGreaterEqual(scan['reused_files'], 40)
        self.assertLessEqual(scan['read_files'], 2)
        self.assertTrue(self.evidence(changed)['evidence'][0]['target_file_id'].endswith(base64.urlsafe_b64encode(b'lib/001.js').decode().rstrip('=')))
        self.restart()
        main.write_text("import './lib/002.js';\n")
        restarted = self.ready(changed['revision'])
        self.assertTrue(restarted['index_state']['recovered_from_disk'])
        self.assertGreaterEqual(restarted['index_state']['last_scan']['reused_files'], 40)
        self.assertLessEqual(restarted['index_state']['last_scan']['read_files'], 2)
        explicit = self.graph(refresh=True)
        self.assertEqual(explicit['revision'], restarted['revision'])
        self.assertEqual(explicit['index_state']['last_scan']['reused_files'], 0)
        self.assertEqual(explicit['index_state']['last_scan']['read_files'], explicit['file_count'])

    def test_new_target_re_resolves_unchanged_import_and_inventory_git_invalidation(self):
        (self.repo/'main.js').write_text("import './target.js';\n")
        first = self.ready(); self.assertEqual(first['edges'], [])
        (self.repo/'target.js').write_text('export default 1;\n')
        second = self.ready(first['revision']); self.assertEqual(len(second['edges']), 1)
        (self.repo/'.gitignore').write_text('target.js\n')
        ignored = self.ready(second['revision']); self.assertEqual(ignored['edges'], [])
        (self.repo/'.gitignore').unlink()
        unignored = self.ready(ignored['revision']); self.assertEqual(len(unignored['edges']), 1)
        self.git('add', '.'); staged = self.ready(unignored['revision'])
        self.assertNotEqual(staged['revision'], unignored['revision'])
        self.git('commit', '-qm', 'changed head'); committed = self.ready(staged['revision'])
        self.assertNotEqual(committed['head_commit'], staged['head_commit'])
        self.git('mv', 'target.js', 'renamed.js'); renamed = self.ready(committed['revision'])
        self.assertEqual(renamed['edges'], [])
        self.git('checkout', '-q', '-b', 'other', 'HEAD~1')
        branch = self.ready(renamed['revision'])
        self.assertNotEqual(branch['head_commit'], committed['head_commit'])

    def test_corrupt_cache_rebuilds_and_preserves_authoritative_drafts(self):
        first = self.fixture()
        import uuid
        draft = str(uuid.uuid4())
        self.client.call('draft.save', dict(id=draft, project_id=self.project, title='Retain me', provider='Shell'))
        self.client.close()
        cache = next((self.directory/'graph-cache-v1').glob('*.json'))
        original = cache.read_bytes()
        self.assertEqual(stat.S_IMODE(cache.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(cache.parent.stat().st_mode), 0o700)
        cache.write_bytes(original[:100] + b'corruption' + original[110:])
        self.client = test_runtime.Client(self.directory)
        rebuilt = self.ready()
        self.assertEqual(rebuilt['revision'], first['revision'])
        self.assertFalse(rebuilt['index_state']['recovered_from_disk'])
        self.assertIn('checksum', rebuilt['index_state']['cache_error'])
        self.assertTrue(any(d['id'] == draft for d in self.client.call('snapshot')['drafts']))
        self.restart()
        self.assertTrue(self.ready()['index_state']['recovered_from_disk'])

    def test_retention_eviction_cursor_binding_and_version_negotiation(self):
        (self.repo/'a.js').write_text('1')
        first = self.ready(); initial = self.page(first, limit=1)
        (self.repo/'b.js').write_text('2'); second = self.ready(first['revision'])
        self.assertEqual(initial, self.page(first, limit=1))
        self.assertIn('cursor belongs', self.client.call('project.graph.files', dict(id=self.project, schema_version=2, revision=second['revision'], area_id=second['areas'][0]['id'], cursor=initial['next_cursor']), error=True))
        (self.repo/'c.js').write_text('3'); third = self.ready(second['revision'])
        self.assertEqual(third['index_state']['retained_generations'], 2)
        self.assertIn('generation expired', self.client.call('project.graph.files', dict(id=self.project, schema_version=2, revision=first['revision'], area_id=first['areas'][0]['id']), error=True))
        self.assertIn('Unsupported graph schema', self.client.call('project.graph', dict(id=self.project, schema_version=3), error=True))
        hello = self.client.call('hello'); self.assertIn('project_graph_generations', hello['capabilities'])
        # Existing clients still get v1 and reject current-source invalidation before paging.
        legacy = self.client.call('project.graph', dict(id=self.project))
        self.assertEqual(legacy['schema_version'], 1)
        (self.repo/'a.js').write_text('4')
        self.assertIn('Stale graph revision', self.client.call('project.graph.files', dict(id=self.project, revision=legacy['revision'], area_id=legacy['areas'][0]['id']), error=True))

    def test_cached_pages_refuse_replaced_repository_identity(self):
        graph = self.ready()
        original = self.repo/'.git'; original.rename(self.repo/'retained-metadata')
        self.git('init', '-q', '-b', 'replacement')
        for _ in range(3):
            self.assertIn('identity changed', self.client.call('project.graph.files', dict(id=self.project, schema_version=2, revision=graph['revision'], area_id=graph['areas'][0]['id']), error=True))
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)

    def test_cache_directory_symlink_is_refused_and_failed_saves_retry(self):
        outside = self.root/'outside-cache'; outside.mkdir(mode=0o755)
        sentinel = outside/'keep.json'; sentinel.write_text('retain')
        self.directory.joinpath('graph-cache-v1').symlink_to(outside)
        mode = stat.S_IMODE(outside.stat().st_mode)
        graph = self.ready()
        self.assertIsNotNone(graph['index_state']['cache_error'])
        self.assertEqual(sentinel.read_text(), 'retain')
        self.assertEqual(stat.S_IMODE(outside.stat().st_mode), mode)
        self.assertEqual([p.name for p in outside.iterdir()], ['keep.json'])
        # Fix only the fixture's cache destination; unchanged source must be retried.
        self.directory.joinpath('graph-cache-v1').unlink()
        self.ready()
        self.assertEqual(len(list(self.directory.joinpath('graph-cache-v1').glob('*.json'))), 1)
        self.restart()
        self.assertTrue(self.ready()['index_state']['recovered_from_disk'])

    def test_cache_payload_is_bound_to_registered_project_identity(self):
        import hashlib
        graph = self.ready()
        old_id = self.project
        cached = self.directory/'graph-cache-v1'/f'{hashlib.sha256(old_id.encode()).hexdigest()}.json'
        payload = cached.read_bytes()
        self.client.call('project.remove', {'id': old_id})
        self.project = self.client.call('project.add', {'path': str(self.repo)})['id']
        self.assertNotEqual(old_id, self.project)
        replacement = self.directory/'graph-cache-v1'/f'{hashlib.sha256(self.project.encode()).hexdigest()}.json'
        replacement.write_bytes(payload)
        rebuilt = self.ready()
        self.assertEqual(rebuilt['project_id'], self.project)
        self.assertFalse(rebuilt['index_state']['recovered_from_disk'])
        self.assertIn('identity', rebuilt['index_state']['cache_error'])
        self.assertNotEqual(graph['areas'][0]['id'], rebuilt['areas'][0]['id'])

    def test_cached_detail_latency_and_source_content_independence(self):
        first = self.fixture()
        area = next(a['id'] for a in first['areas'] if a['name'] == 'app')
        expected = self.page(first, area)
        # Current source cannot be fingerprinted, but immutable pages need no source reads.
        (self.repo/'too-big.bin').write_bytes(b'')
        with (self.repo/'too-big.bin').open('wb') as f: f.truncate(17 * 1024 * 1024)
        samples = []
        for _ in range(8):
            start = time.monotonic(); self.assertEqual(expected, self.page(first, area)); samples.append(time.monotonic()-start)
        self.assertLess(max(samples), .2, samples)
        print('  cached detail milliseconds:', [round(s*1000,1) for s in samples])
        self.assertEqual(first['revision'], self.graph(refresh=True)['revision'])


if __name__ == '__main__': unittest.main(verbosity=2)
