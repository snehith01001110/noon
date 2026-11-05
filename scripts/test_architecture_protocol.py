#!/usr/bin/env python3
"""SM05: architecture publications through the protocol. Covers refresh and read,
paged records, children and evidence, restore on restart, coalescing, one worker at
a time, and keeping the previous publication when a run fails. Real Git fixtures
with a private runtime; publications for the record methods come from the SM03
Python reference."""
import base64
import copy
import hashlib
import json
import os
import shutil
import subprocess
import time
import unittest

import architecture_vectors as reference
import test_runtime as runtime
from test_architecture_worker import DEBUG, client_with


class ArchitectureProtocolTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git

    def restart(self, env=None):
        self.client.close()
        self.client = client_with(self.directory, env or {})
        self.client.call('hello')

    def call_error(self, method, params):
        self.client.counter += 1
        identity = str(self.client.counter)
        self.client.process.stdin.write(json.dumps(dict(version=1, id=identity, method=method, params=params)).encode() + b'\n')
        self.client.process.stdin.flush()
        response = self.client.messages.get(timeout=12)
        self.assertEqual(response['id'], identity)
        self.assertIn('error', response, response)
        return response['error']['code']

    def read(self, project=None):
        return self.client.call('project.architecture.read', {'id': project or self.project})

    def wait_read(self, predicate, project=None, timeout=20, message='read state'):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            state = self.read(project)
            if predicate(state):
                return state
            time.sleep(.05)
        self.fail(f'timed out waiting for {message}: {state}')

    def workers(self):
        rows = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,command='], text=True).splitlines()
        return [r for r in rows if len(r.split(None, 2)) == 3 and r.split(None, 2)[1] == str(self.client.process.pid) and r.endswith(' analyze')]

    def collection(self, publication_id, name, project=None):
        out, cursor, pages = [], None, 0
        while True:
            params = {'id': project or self.project, 'publication_id': publication_id, 'collection': name}
            if cursor:
                params['cursor'] = cursor
            page = self.client.call('project.architecture.records', params)
            self.assertTrue(page['records'] or not out, 'pages are never empty')
            out += page['records']
            pages += 1
            cursor = page.get('next_cursor')
            if not cursor:
                return out

    def assemble(self, header, project=None):
        publication = dict(header)
        for name in ('entities', 'relations', 'evidence', 'contexts', 'coverage', 'occurrences'):
            publication[name] = self.collection(header['publication_id'], name, project)
        # The reassembled publication hashes to its header.
        reference.rehash(publication)
        self.assertEqual(publication['publication_id'], header['publication_id'])
        self.assertEqual(publication['semantic_revision'], header['semantic_revision'])
        return publication

    def test_capability_refresh_read_records_and_restart(self):
        self.assertIn('architecture_map_v1', self.client.call('hello')['capabilities'])
        empty = self.read()
        self.assertNotIn('structure', empty)
        self.assertEqual(empty['job']['state'], 'idle')
        self.assertEqual(self.call_error('project.architecture.records', {'id': self.project, 'publication_id': 'sha256:' + '0' * 64, 'collection': 'entities'}), 'no_publication')
        self.client.call('project.architecture.refresh', {'id': self.project})
        state = self.wait_read(lambda s: 'structure' in s and s['job']['state'] == 'idle', message='structure publication')
        header = state['structure']
        self.assertEqual((header['tier'], header['generation'], header['project_id']), ('structure', 1, self.project))
        publication = self.assemble(header)
        self.assertEqual(sorted(e['kind'] for e in publication['entities']), ['repository', 'source_group'])
        # The full tier of the same run reassembles and re-hashes under the reference.
        full = self.wait_read(lambda s: 'full' in s, message='full publication')['full']
        self.assertEqual((full['tier'], full['generation']), ('full', 1))
        self.assertEqual(sorted(e['id'] for e in self.assemble(full)['entities']), sorted(e['id'] for e in publication['entities']))
        self.assertEqual(self.call_error('project.architecture.records', {'id': self.project, 'publication_id': 'sha256:' + '0' * 64, 'collection': 'entities'}), 'stale_publication')
        self.assertEqual(self.call_error('project.architecture.records', {'id': self.project, 'publication_id': header['publication_id'], 'collection': 'entities', 'cursor': 'bogus'}), 'invalid_cursor')
        self.assertEqual(self.call_error('project.architecture.records', {'id': self.project, 'publication_id': header['publication_id'], 'collection': 'nope'}), 'invalid_value')
        self.assertEqual(self.call_error('project.architecture.read', {'id': self.project, 'extra': True}), 'operation_failed')
        self.restart()
        restored = self.wait_read(lambda s: 'structure' in s, message='restored publication')
        self.assertEqual(restored['structure']['publication_id'], header['publication_id'])
        # A new run after restart continues the generation sequence.
        self.assertEqual(self.client.call('project.architecture.refresh', {'id': self.project})['generation'], 2)

    def test_repository_reading_is_automatic_despite_legacy_opt_out(self):
        """The larger profile is automatic, including old saved false values,
        restarts and re-adds. Legacy setters cannot silently reduce coverage."""
        self.assertIn('architecture_settings_v1', self.client.call('hello')['capabilities'])
        saved = self.directory / 'architecture-v1' / self.project / 'settings.json'
        saved.parent.mkdir(parents=True, exist_ok=True)
        saved.write_text('{"read_everything":false}')
        reply = self.client.call('project.architecture.settings', {'id': self.project})
        self.assertTrue(reply['read_everything'])
        self.assertEqual(reply['limits']['default'], reply['limits']['everything'])
        self.assertEqual(reply['limits']['default'], dict(max_files=250_000, max_listed=1_000_000, max_kept_file_bytes=8*1024*1024, max_kept_bytes=512*1024*1024))
        self.assertEqual(self.read()['settings'], reply)
        self.assertNotIn('last_run', self.read())
        self.client.call('project.architecture.refresh', {'id': self.project})
        state = self.wait_read(lambda s: 'full' in s and s['job']['state'] == 'idle', message='full publication')
        self.assertEqual(state['full']['profile']['id'], 'everything')
        last = state['last_run']
        self.assertEqual((last['profile'], last['generation']), ('everything', state['full']['generation']))
        self.assertGreater(last['milliseconds'], 0)
        self.assertGreater(last['peak_memory_bytes'], 1024 * 1024)
        generation = state['job']['generation']
        for enabled in (False, True):
            self.assertTrue(self.client.call('project.architecture.settings', {'id': self.project, 'read_everything': enabled})['read_everything'])
            self.assertEqual(self.read()['job']['generation'], generation)
        self.restart()
        self.assertTrue(self.read()['settings']['read_everything'])
        self.client.call('project.architecture.refresh', {'id': self.project})
        state = self.wait_read(lambda s: s.get('full', {}).get('generation', 0) > generation and s['job']['state'] == 'idle')
        self.assertEqual(state['full']['profile']['id'], 'everything')
        # CL4: no version reads the old per-project setting; a start deletes it.
        self.assertFalse(saved.exists(), 'unread legacy setting removed at startup')
        self.client.call('project.remove', {'id': self.project})
        self.project = self.client.call('project.add', {'path': str(self.repo)})['id']
        self.assertTrue(self.read()['settings']['read_everything'])
        other = self.root / 'other'
        other.mkdir()
        subprocess.run(['/usr/bin/git', 'init', '-q', '-b', 'main', str(other)], check=True)
        (other / 'a.txt').write_text('a\n')
        subprocess.run(['/usr/bin/git', '-C', str(other), 'add', '-A'], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(other), '-c', 'user.email=t@atlas.invalid', '-c', 'user.name=T', 'commit', '-qm', 'a'], check=True)
        second = self.client.call('project.add', {'path': str(other)})['id']
        self.assertTrue(self.client.call('project.architecture.settings', {'id': second})['read_everything'])
        self.assertEqual(self.call_error('project.architecture.settings', {'id': self.project, 'read_everything': 'yes'}), 'operation_failed')
        self.assertEqual(self.call_error('project.architecture.settings', {'id': self.project, 'other': 1}), 'operation_failed')

    def test_cold_warm_and_wiped_cache_runs_publish_the_same_identity(self):
        identities = []
        for wipe in (False, False, True):
            if wipe:
                shutil.rmtree(self.directory / 'architecture-v1' / self.project / 'cache', ignore_errors=True)
            before = self.read().get('structure', {}).get('generation', 0)
            self.client.call('project.architecture.refresh', {'id': self.project})
            state = self.wait_read(lambda s: s.get('structure', {}).get('generation', 0) > before and s['job']['state'] == 'idle', message='publication')
            identities.append(state['structure']['publication_id'])
        self.assertEqual(len(set(identities)), 1, identities)

    def test_refresh_storms_coalesce(self):
        replies = [self.client.call('project.architecture.refresh', {'id': self.project}) for _ in range(20)]
        self.assertEqual(replies[0]['job']['state'], 'running')
        self.assertTrue(all(r['job']['state'] == 'queued' for r in replies[1:]), replies[1:3])
        state = self.wait_read(lambda s: 'structure' in s and s['job']['state'] == 'idle', message='coalesced runs')
        # One running and one queued run, never twenty.
        self.assertLessEqual(state['structure']['generation'], 2)
        self.assertLessEqual(state['job']['generation'], 2)

    def test_one_worker_at_a_time_across_projects(self):
        other = self.root / 'second project'
        other.mkdir()
        subprocess.check_call(['/usr/bin/git', '-C', str(other), 'init', '-q', '-b', 'main'])
        (other / 'README.md').write_text('second\n')
        subprocess.check_call(['/usr/bin/git', '-C', str(other), 'add', '-A'])
        subprocess.check_call(['/usr/bin/git', '-C', str(other), '-c', 'user.email=a@example.invalid', '-c', 'user.name=A', 'commit', '-qm', 'x'])
        second = self.client.call('project.add', {'path': str(other)})['id']
        if DEBUG:
            self.restart({'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '600'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        waiting = self.client.call('project.architecture.refresh', {'id': second})
        self.assertEqual(waiting['job']['state'], 'queued')
        peak = 0
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            peak = max(peak, len(self.workers()))
            if 'structure' in self.read() and 'structure' in self.read(second):
                break
            time.sleep(.02)
        self.assertEqual(peak, 1)
        self.assertIn('structure', self.read(second))

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_a_failed_run_keeps_the_previous_publication(self):
        self.client.call('project.architecture.refresh', {'id': self.project})
        good = self.wait_read(lambda s: 'structure' in s and s['job']['state'] == 'idle', message='first publication')['structure']
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'malformed'})
        self.wait_read(lambda s: 'structure' in s, message='restore')
        self.client.call('project.architecture.refresh', {'id': self.project})
        failed = self.wait_read(lambda s: s['job']['state'] == 'failed', message='failed run')
        self.assertEqual(failed['job']['reason'], 'invalid_output')
        self.assertEqual(failed['structure']['publication_id'], good['publication_id'])

    def install_full_publication(self):
        """A valid full-tier publication for this project with real and stale evidence."""
        compose = ('services:\n' + '#' * 1170 + '\n' + 'x' * 600 + '\n').encode()
        compose = compose[:1700] + b'      DATABASE_URL: postgresql://postgres:hunter2@db:5432/app\n'
        compose += b'#' * (2000 - len(compose)) + b'\n'
        (self.repo / 'compose.yml').write_bytes(compose)
        self.git('add', 'compose.yml')
        self.git('commit', '-qm', 'compose')
        publication = reference.base_publication()
        publication['project_id'] = self.project
        publication['generation'] = 50
        digest = 'sha256:' + hashlib.sha256(compose).hexdigest()
        for evidence in publication['evidence']:
            if evidence['path'] == reference.path(b'compose.yml'):
                evidence['digest'] = digest
        reference.canonicalize(publication)
        body = reference.canon(publication)
        directory = self.directory / 'architecture-v1' / self.project / 'publications'
        directory.mkdir(parents=True, exist_ok=True)
        (directory / '50.full.json').write_bytes(hashlib.sha256(body).hexdigest().encode() + b'\n' + body)
        return publication

    def test_a_version_2_publication_is_restored_and_served_whole(self):
        """EN2 review: a stored version 2 publication (a newer runtime's) is
        restored and served as its tree: its header and record pages hold
        every field and value this version doesn't know."""
        planted = json.loads((reference.OUT / 'valid-v2-extended.json').read_bytes())
        planted['project_id'] = self.project
        planted['generation'] = 51
        body = reference.canon(planted)
        directory = self.directory / 'architecture-v1' / self.project / 'publications'
        directory.mkdir(parents=True, exist_ok=True)
        (directory / '51.full.json').write_bytes(hashlib.sha256(body).hexdigest().encode() + b'\n' + body)
        self.restart()
        state = self.wait_read(lambda s: 'full' in s, message='restored version 2 publication')
        header = state['full']
        self.assertEqual((header['publication_id'], header['schema_version']), (planted['publication_id'], 2))
        self.assertEqual(header['future_collection'], planted['future_collection'])
        # Reassembled from its pages, it hashes to its header and is the document.
        self.assertEqual(reference.canon(self.assemble(header)), body)
        # EN2's second review: a newer one whose header is over 256 KiB is
        # refused, and the last good one stays.
        big = dict(planted, generation=52, future_text='x' * (300 * 1024))
        reference.rehash(big)
        big_body = reference.canon(big)
        (directory / '52.full.json').write_bytes(hashlib.sha256(big_body).hexdigest().encode() + b'\n' + big_body)
        self.restart()
        state = self.wait_read(lambda s: 'full' in s, message='the last good version 2 publication')
        self.assertEqual(state['full']['publication_id'], planted['publication_id'])

    def test_children_and_evidence_on_a_full_publication(self):
        installed = self.install_full_publication()
        self.restart()
        state = self.wait_read(lambda s: 'full' in s, message='restored full publication')
        header = state['full']
        self.assertEqual(header['publication_id'], installed['publication_id'])
        self.assertEqual(self.assemble(header)['entities'], installed['entities'])
        backend = 'compose:c2VydmljZTpiYWNrZW5k'
        children = self.client.call('project.architecture.children', {'id': self.project, 'publication_id': header['publication_id'], 'entity_id': backend, 'limit': 50})
        self.assertEqual([e['id'] for e in children['entities']], ['compose:aW5ncmVzczpiYWNrZW5kOjgwMDA', 'fastapi:YXBwLm1haW4uYXBw'])
        self.assertIn(backend, [e['id'] for e in children['boundary']])
        self.assertEqual(self.call_error('project.architecture.children', {'id': self.project, 'publication_id': header['publication_id'], 'entity_id': 'compose:bm9uZQ', 'limit': 5}), 'unknown_entity')
        endpoint = next(r for r in installed['relations'] if r['family'] == 'configured_endpoint')
        items = self.client.call('project.architecture.evidence', {'id': self.project, 'publication_id': header['publication_id'], 'relation_id': endpoint['id'], 'limit': 10})['items']
        self.assertEqual(len(items), 1)
        self.assertFalse(items[0]['stale'])
        self.assertIn('db:5432/app', items[0]['excerpt'])
        self.assertNotIn('hunter2', items[0]['excerpt'])
        self.assertEqual(items[0]['claim'], 'DATABASE_URL names service db')
        # The override file was never committed: its evidence is stale.
        ingress = next(r for r in installed['relations'] if r['family'] == 'contains' and r['target'] == 'compose:aW5ncmVzczpiYWNrZW5kOjgwMDA')
        stale = self.client.call('project.architecture.evidence', {'id': self.project, 'publication_id': header['publication_id'], 'relation_id': ingress['id'], 'limit': 10})['items']
        self.assertTrue(stale[0]['stale'])
        self.assertNotIn('excerpt', stale[0])
        # Editing the file makes fresh evidence stale.
        (self.repo / 'compose.yml').write_text('services: {}\n')
        again = self.client.call('project.architecture.evidence', {'id': self.project, 'publication_id': header['publication_id'], 'relation_id': endpoint['id'], 'limit': 10})['items']
        self.assertTrue(again[0]['stale'])
        self.assertEqual(self.call_error('project.architecture.evidence', {'id': self.project, 'publication_id': header['publication_id'], 'relation_id': 'relation:nope', 'limit': 5}), 'unknown_relation')


    def entity_files(self, entity_id, publication_id=None, limit=2):
        """Every page of an entity's files (WB0), checking each page."""
        out, cursor, pages = [], None, 0
        while True:
            params = {'id': self.project, 'entity_id': entity_id, 'limit': limit}
            if publication_id:
                params['publication_id'] = publication_id
            if cursor:
                params['cursor'] = cursor
            page = self.client.call('project.architecture.files', params)
            self.assertEqual(page['entity_id'], entity_id)
            if publication_id:
                self.assertEqual(page['publication_id'], publication_id)
            self.assertLessEqual(len(page['files']), limit)
            self.assertFalse(page['truncated'])
            self.assertIsInstance(page['observed_at'], int)
            out += page['files']
            pages += 1
            cursor = page.get('next_cursor')
            if not cursor:
                return out

    def test_entity_files_list_what_the_map_counts(self):
        self.assertIn('architecture_files_v1', self.client.call('hello')['capabilities'])
        self.assertEqual(self.call_error('project.architecture.files', {'id': self.project, 'entity_id': 'structure:cmVwb3NpdG9yeQ'}), 'no_publication')
        layout = {
            'package.json': '{"name":"root","version":"1.0.0"}\n',
            'backend/app/main.py': 'x = 1\n', 'backend/app/models_user.py': '', 'backend/app/models_item.py': '',
            'backend/app/routes_api.py': '', 'backend/app/routes_web.py': '', 'backend/tests/test_main.py': '',
            'backend/tests/test_api.py': '', 'backend/setup.cfg': '[x]\n', 'database/models.py': '', 'database/db.go': '',
            'frontend/src/App.tsx': '', 'frontend/src/components/Button.tsx': '', 'frontend/src/components/Card.tsx': '',
            'src/lib/util.rs': '', 'tools/web/package.json': '{"name":"web","version":"1.0.0"}\n', 'tools/web/index.js': '',
            'tools/run.sh': '', 'tools/lib/a.py': '',
        }
        for path, body in layout.items():
            (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / path).write_text(body)
        self.git('add', '-A')
        self.git('commit', '-qm', 'layout')
        self.client.call('project.architecture.refresh', {'id': self.project})
        state = self.wait_read(lambda s: 'full' in s and s['job']['state'] == 'idle', message='full publication')
        tiers = {tier: self.assemble(state[tier]) for tier in ('structure', 'full')}
        by_name = {e['name']: e for e in tiers['full']['entities']}
        for tier, publication in tiers.items():
            groups = [e for e in publication['entities'] if e['kind'] == 'source_group']
            self.assertGreaterEqual(len(groups), 6, tier)
            for group in groups:
                files = self.entity_files(group['id'], publication['publication_id'])
                paths = [base64.b64decode(f['id']) for f in files]
                # Exactly what the published counts count, in byte order, once each.
                self.assertEqual(len(files), group['file_count'], (tier, group['name'], paths))
                self.assertEqual(sum(f['source'] for f in files), group['source_file_count'], (tier, group['name']))
                self.assertEqual(paths, sorted(set(paths)))
                for f, raw in zip(files, paths):
                    self.assertEqual((f['path'], f['kind']), (raw.decode(), 'file'))
                    self.assertEqual(f['size'], (self.repo / f['path']).stat().st_size)
        names = lambda entity: [f['path'] for f in self.entity_files(by_name[entity]['id'])]
        # A folder lists its nested group's files.
        self.assertEqual(names('frontend'), ['frontend/src/App.tsx', 'frontend/src/components/Button.tsx', 'frontend/src/components/Card.tsx'])
        self.assertEqual(names('components'), ['frontend/src/components/Button.tsx', 'frontend/src/components/Card.tsx'])
        # The root group owns files one by one; the root package takes package.json.
        self.assertEqual([base64.urlsafe_b64decode(p + '=' * (-len(p) % 4)) for p in by_name['Project files']['owned_paths']], [b'README.md', b'package.json'])
        self.assertEqual(names('Project files'), ['README.md'])
        self.assertEqual(names('root'), ['package.json'])
        # A package claiming a folder inside a group takes the folder's files.
        self.assertEqual(names('tools'), ['tools/lib/a.py', 'tools/run.sh'])
        self.assertEqual(names('web'), ['tools/web/index.js', 'tools/web/package.json'])
        # The default publication is the full tier's; paging with a cursor.
        backend = by_name['backend']['id']
        first = self.client.call('project.architecture.files', {'id': self.project, 'entity_id': backend, 'limit': 2})
        self.assertEqual(first['publication_id'], state['full']['publication_id'])
        self.assertEqual([f['path'] for f in first['files']], ['backend/app/main.py', 'backend/app/models_item.py'])
        second = self.client.call('project.architecture.files', {'id': self.project, 'entity_id': backend, 'limit': 2, 'cursor': first['next_cursor']})
        self.assertEqual([f['path'] for f in second['files']], ['backend/app/models_user.py', 'backend/app/routes_api.py'])
        self.assertEqual(len(self.client.call('project.architecture.files', {'id': self.project, 'entity_id': backend})['files']), 8)
        # A cursor from another entity or publication, or a made-up one, is refused.
        error = lambda **extra: self.call_error('project.architecture.files', {'id': self.project, 'entity_id': backend, **extra})
        self.assertEqual(error(cursor=self.client.call('project.architecture.files', {'id': self.project, 'entity_id': by_name['frontend']['id'], 'limit': 1})['next_cursor']), 'invalid_cursor')
        self.assertEqual(error(cursor=first['next_cursor'], publication_id=state['structure']['publication_id']), 'invalid_cursor')
        self.assertEqual(error(cursor='bogus'), 'invalid_cursor')
        self.assertEqual(error(entity_id='structure:bm9uZQ'), 'unknown_entity')
        self.assertEqual(error(publication_id='sha256:' + '0' * 64), 'stale_publication')
        self.assertEqual(error(limit=0), 'invalid_value')
        self.assertEqual(error(limit=201), 'invalid_value')
        self.assertEqual(error(other=1), 'operation_failed')
        # The listing is live, under the inventory's rules: an untracked file
        # counts, an ignored file, a link and a submodule-like nested repository don't.
        (self.repo / '.gitignore').write_text('*.log\n')
        (self.repo / 'backend/new.py').write_text('')
        (self.repo / 'backend/debug.log').write_text('')
        os.symlink('app/main.py', self.repo / 'backend/link.py')
        subprocess.check_call(['/usr/bin/git', 'init', '-q', str(self.repo / 'backend/nested')])
        (self.repo / 'backend/nested/inner.py').write_text('')
        live = [f['path'] for f in self.entity_files(backend, limit=200)]
        self.assertIn('backend/new.py', live)
        self.assertEqual(len(live), 9)

if __name__ == '__main__':
    unittest.main()
