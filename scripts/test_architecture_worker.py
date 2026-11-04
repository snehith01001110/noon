#!/usr/bin/env python3
"""SM04: the runtime owns the one-shot architecture worker. Publications are
verified before they count. Failures, hangs and shutdown leave no publication
files and never disturb live sessions. Real Git fixtures with a private runtime."""
import base64
import hashlib
import json
import os
import signal
import stat
import struct
import subprocess
import time
import unittest
from pathlib import Path

import test_runtime as runtime

# Failure hooks exist only in debug runtimes.
DEBUG = '/release/' not in str(runtime.BINARY).lower()  # Cargo's target/release, or an app bundle's Build/Products/Release


def client_with(directory, env):
    saved = {key: os.environ.get(key) for key in env}
    os.environ.update(env)
    try:
        return runtime.Client(directory)
    finally:
        for key, value in saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


class ArchitectureWorkerTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def restart(self, env):
        self.client.close()
        self.client = client_with(self.directory, env)
        self.client.call('hello')

    def publications(self):
        directory = self.directory / 'architecture-v1' / self.project / 'publications'
        return sorted(p.name for p in directory.iterdir()) if directory.exists() else []

    def workers(self):
        rows = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,command='], text=True).splitlines()
        found = []
        for row in rows:
            parts = row.split(None, 2)
            if len(parts) == 3 and parts[1] == str(self.client.process.pid) and parts[2].endswith(' analyze'):
                found.append(int(parts[0]))
        return found

    def alive(self, pid):
        result = subprocess.run(['ps', '-p', str(pid), '-o', 'stat='], capture_output=True, text=True)
        return result.returncode == 0 and not result.stdout.strip().startswith('Z')

    def wait_for(self, predicate, timeout=15, message='condition'):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = predicate()
            if value:
                return value
            time.sleep(.03)
        self.fail(f'timed out waiting for {message}')

    def read_publication(self, name):
        data = (self.directory / 'architecture-v1' / self.project / 'publications' / name).read_bytes()
        header, body = data[:64], data[65:]
        self.assertEqual(data[64:65], b'\n')
        self.assertEqual(header.decode(), hashlib.sha256(body).hexdigest())
        return json.loads(body)

    def live_sessions(self):
        sessions = []
        for tag in ('FIRST', 'SECOND'):
            session, _ = self.launch(f'printf "{tag}_READY\\n"; while IFS= read -r line; do printf "{tag}_REPLY=%s\\n" "$line"; done')
            self.wait_state(session['id'], {'running'})
            self.wait_for(lambda: f'{tag}_READY'.encode() in self.output(session['id']), message=f'{tag} ready')
            sessions.append((tag, session['id']))
        return sessions

    def assert_sessions_live(self, sessions, marker):
        for tag, identity in sessions:
            self.client.call('session.input', {'id': identity, 'data': base64.b64encode(f'{marker}\n'.encode()).decode()})
            self.wait_for(lambda: f'{tag}_REPLY={marker}'.encode() in self.output(identity), message=f'{tag} reply')
            self.client.call('session.resize', {'id': identity, 'rows': 40, 'cols': 120})
            self.assertEqual(self.state(identity)['state'], 'running')

    def test_refresh_publishes_a_verified_structure_publication_and_prunes(self):
        reply = self.client.call('project.architecture.refresh', {'id': self.project})
        self.assertEqual(reply['generation'], 1)
        self.assertEqual(reply['job']['state'], 'running')
        self.wait_for(lambda: {'1.structure.json', '1.full.json'} <= set(self.publications()) and not self.workers(), message='publication 1')
        publication = self.read_publication('1.structure.json')
        # The full tier (SM10.1) holds every structure record, from the same capture.
        full = self.read_publication('1.full.json')
        self.assertEqual((full['tier'], full['generation'], full['input_fingerprint']), ('full', 1, publication['input_fingerprint']))
        self.assertEqual(sorted(e['id'] for e in full['entities']), sorted(e['id'] for e in publication['entities']))
        self.assertEqual((publication['schema'], publication['tier'], publication['generation']), ('atlas.architecture-publication', 'structure', 1))
        self.assertEqual(publication['project_id'], self.project)
        # The repository and its fallback source group (SM06.0) for the root README.
        self.assertEqual(sorted(e['kind'] for e in publication['entities']), ['repository', 'source_group'])
        self.assertEqual(publication['entities'][0]['name'], 'project with spaces')
        notes = [n['code'] for c in publication['coverage'] if c['adapter'] == 'structure' for n in c['notes']]
        self.assertIn('ignore_rule_repository_local', notes)
        for generation in (2, 3):
            # The previous run may still be verifying (job state is readable only
            # from SM05); a refresh then queues and the queued run takes the next
            # generation.
            reply = self.client.call('project.architecture.refresh', {'id': self.project})
            self.assertIn((reply['generation'], reply['job']['state']), {(generation, 'running'), (generation - 1, 'queued')})
            self.wait_for(lambda: f'{generation}.structure.json' in self.publications() and not self.workers(), message=f'publication {generation}')
        # Pruning follows the runtime's verification of generation 3.
        self.wait_for(lambda: self.publications() == ['2.full.json', '2.structure.json', '3.full.json', '3.structure.json'], message='pruned to two generations')
        # Unchanged repository bytes give the same identity.
        for tier in ('structure', 'full'):
            self.assertEqual(self.read_publication(f'2.{tier}.json')['publication_id'], self.read_publication(f'3.{tier}.json')['publication_id'])
        self.assertTrue(self.client.call('project.architecture.refresh', {'id': 'not-a-project'}, error=True))
        self.assertTrue(self.client.call('project.architecture.refresh', {'id': self.project, 'extra': 1}, error=True))

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_worker_failures_leave_no_files_and_live_sessions_continue(self):
        for hook in ('abort', 'allocate', 'malformed', 'partial', 'hang'):
            with self.subTest(hook=hook):
                self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': hook, 'ATLAS_ARCHITECTURE_DEADLINE_MS': '1500'})
                sessions = self.live_sessions()
                before = self.publications()
                self.client.call('project.architecture.refresh', {'id': self.project})
                if hook == 'hang':
                    self.wait_for(self.workers, timeout=5, message='worker start')
                self.assert_sessions_live(sessions, f'during-{hook}')
                self.wait_for(lambda: not self.workers(), timeout=10, message='worker gone')
                time.sleep(.2)
                self.assertEqual(self.publications(), before, hook)
                start = time.monotonic()
                self.assertEqual(self.client.call('hello')['protocol_version'], 1)
                self.assertLess(time.monotonic() - start, 2)
                self.assert_sessions_live(sessions, f'after-{hook}')
                self.client.call('session.stop', {'id': sessions[0][1]})
                self.wait_state(sessions[0][1], {'stopped'})
                self.assert_sessions_live(sessions[1:], f'after-stop-{hook}')
                self.client.call('session.stop', {'id': sessions[1][1]})
                self.wait_state(sessions[1][1], {'stopped'})

    @unittest.skipUnless(DEBUG, 'the capture pause exists only in debug runtimes')
    def test_an_edit_during_capture_is_retried_under_a_new_generation(self):
        self.restart({'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '1500'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(self.workers, timeout=5, message='worker start')
        time.sleep(.7)
        (self.repo / 'README.md').write_text('edited during capture\n')
        # The first attempt reports the edit; its retry runs as generation 2.
        self.wait_for(lambda: self.publications() == ['2.full.json', '2.structure.json'], timeout=20, message='retried publication')
        self.assertEqual(self.read_publication('2.structure.json')['generation'], 2)

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_shutdown_kills_a_running_worker_and_refresh_queues_behind_it(self):
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'hang'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        [worker] = self.wait_for(self.workers, timeout=5, message='worker start')
        queued = self.client.call('project.architecture.refresh', {'id': self.project})
        self.assertEqual((queued['generation'], queued['job']['state']), (1, 'queued'))
        self.client.close()
        self.wait_for(lambda: not self.alive(worker), timeout=5, message='worker killed')
        self.assertEqual(self.publications(), [])
        self.client = runtime.Client(self.directory)

    def test_a_repository_over_the_file_limit_maps_the_files_that_rank_first(self):
        """SM17: realistic path lengths fit the listing up to the automatic 250,000-file
        limit. P0.12: past it the map holds 250,000 files (build files and source code
        first) and its coverage says how many it left off."""
        crowd = self.repo / 'services/payments/src/main/java/com/example/payments/generated'

        def add(folders):
            for folder in folders:
                (crowd / f'folder-{folder:03}').mkdir(parents=True)
                for index in range(1000):
                    (crowd / f'folder-{folder:03}' / f'ExampleGeneratedSourceFileNumber-{index:05}.txt').touch()

        def run():
            target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
            return self.wait_for(lambda: (j := self.client.call('project.architecture.read', {'id': self.project})['job'])['state'] in ('idle', 'failed')
                                 and j['generation'] >= target and j, timeout=120, message='the run to end')

        add(range(40))  # 40,000 paths of about 130 bytes: past the old 4 MiB listing cap
        self.assertEqual(run()['state'], 'idle', 'untracked: a large repository under the file limit is mapped')
        # Tracked, they are also listed again by the runtime's check after the run.
        self.git('add', '-A')
        self.assertEqual(run()['state'], 'idle', 'tracked: a large repository under the file limit is mapped')
        limits = self.client.call('project.architecture.settings', {'id': self.project})['limits']['everything']
        limit = limits['max_files']
        self.assertEqual(limits['max_listed'], 4 * limit)
        add(range(40, limit // 1000 + 1))
        job = run()
        self.assertEqual((job['state'], job.get('reason')), ('idle', None), job)
        # The map shown (a later automatic run the watcher starts may end unchanged, P0.13).
        shown = self.client.call('project.architecture.read', {'id': self.project})['full']['generation']
        full = self.read_publication(f'{shown}.full.json')
        notes = [n['message'] for c in full['coverage'] for n in c['notes'] if n['code'] == 'analysis_budget' and c['adapter'] == 'structure']
        self.assertTrue(any(n.endswith(f"files aren't on the map: it holds {limit:,} files, build files and source code first.") for n in notes), notes)

    def test_a_crafted_index_naming_paths_outside_the_root_is_refused(self):
        outside = self.root / 'outside-secret.txt'
        outside.write_text('secret\n')
        blob = self.git('hash-object', '-w', str(outside))
        readme = self.git('rev-parse', 'HEAD:README.md')

        def entry(path, sha):
            name = path.encode()
            fixed = struct.pack('>10I', 0, 0, 0, 0, 0, 0, 0o100644, 0, 0, 0) + bytes.fromhex(sha) + struct.pack('>H', len(name))
            raw = fixed + name
            return raw + b'\0' * (8 - len(raw) % 8)
        entries = sorted([('../outside-secret.txt', blob), ('README.md', readme)], key=lambda e: e[0].encode())
        body = b'DIRC' + struct.pack('>II', 2, len(entries)) + b''.join(entry(p, s) for p, s in entries)
        (self.repo / '.git' / 'index').write_bytes(body + hashlib.sha1(body).digest())
        self.assertIn('../outside-secret.txt', self.git('ls-files'))
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: not self.workers(), message='worker exit')
        time.sleep(.5)
        self.assertEqual([n for n in self.publications() if not n.startswith('.')], [])

    @unittest.skipUnless(DEBUG, 'the capture pause exists only in debug runtimes')
    def test_a_dead_runtime_ends_its_worker_and_nothing_is_published(self):
        self.restart({'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '2500'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        [worker] = self.wait_for(self.workers, timeout=5, message='worker start')
        os.kill(self.client.process.pid, signal.SIGKILL)
        self.client.process.wait()
        self.wait_for(lambda: not self.alive(worker), timeout=3, message='worker exit after runtime death')
        time.sleep(3)
        self.assertFalse(any(name.endswith('.json') for name in self.publications()))
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        self.assertEqual(self.client.call('project.architecture.refresh', {'id': self.project})['generation'], 1)
        self.wait_for(lambda: self.publications() == ['1.full.json', '1.structure.json'], message='clean publication after restart')

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_a_worker_dying_after_the_structure_tier_publishes_that_tier_only(self):
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: self.publications() == ['1.full.json', '1.structure.json'] and not self.workers(), message='both tiers')
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'structure-only'})
        sessions = self.live_sessions()
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: '2.structure.json' in self.publications() and not self.workers(), message='structure tier 2')
        self.assert_sessions_live(sessions, 'after-structure-only')
        time.sleep(.2)
        # The complete structure tier counts; no full tier, and no staging file, remains.
        self.assertEqual(self.publications(), ['1.full.json', '1.structure.json', '2.structure.json'])
        # SF1: a worker that succeeds always prints the full line, so stopping after
        # the structure tier fails the run (the map says the update didn't finish,
        # with Retry) while keeping that tier; the previous full map stays shown.
        state = self.client.call('project.architecture.read', {'id': self.project})
        self.assertEqual((state['structure']['generation'], state['full']['generation'], state['job']['state'], state['job']['reason']),
                         (2, 1, 'failed', 'worker_failed'))
        self.assertEqual(self.default_publication(), state['full']['publication_id'])
        for _, identity in sessions:
            self.client.call('session.stop', {'id': identity})
            self.wait_state(identity, {'stopped'})

    def status(self):
        return self.client.call('activity.read', {'limit': 1})['architecture'].get(self.project)

    def default_publication(self):
        # The default tier answers a files request without a publication.
        reply = self.client.call('project.architecture.files', {'id': self.project, 'entity_id': 'structure:cmVwb3NpdG9yeQ'})
        return reply['publication_id']

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_the_structure_tier_is_published_before_the_full_tier(self):
        # SF1: the first map's folders and packages appear while connections are mapped.
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'slow-full', 'ATLAS_ARCHITECTURE_FULL_DELAY_MS': '4000'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: '1.structure.json' in self.publications(), message='structure tier 1')
        self.assertTrue(self.workers(), 'the run goes on to the full tier')
        self.assertNotIn('1.full.json', self.publications())
        state = self.client.call('project.architecture.read', {'id': self.project})
        self.assertEqual((state['structure']['generation'], state.get('full'), state['job']['state'], state['job']['tier_running']),
                         (1, None, 'running', 'full'))
        # The job's fields (P0.8 adds a run's elapsed time and progress beside them).
        status = self.status()
        self.assertEqual({k: status.get(k) for k in ('generation', 'state', 'tier_running')},
                         {'generation': 1, 'state': 'running', 'tier_running': 'full'})
        self.assertIn('elapsed_ms', status)
        self.assertEqual(self.default_publication(), state['structure']['publication_id'], 'with no full map, the structure tier is shown')
        self.wait_for(lambda: '1.full.json' in self.publications() and not self.workers(), message='full tier 1')
        state = self.wait_for(lambda: (s := self.client.call('project.architecture.read', {'id': self.project}))['job']['state'] == 'idle' and s)
        self.assertEqual((state['structure']['generation'], state['full']['generation']), (1, 1))
        self.assertNotIn('tier_running', state['job'])
        self.assertEqual(self.status(), {'generation': 1, 'state': 'idle'})
        self.assertEqual(self.publications(), ['1.full.json', '1.structure.json'], 'no staging file remains')

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_a_timeout_keeps_the_structure_tier_it_published(self):
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'slow-full', 'ATLAS_ARCHITECTURE_FULL_DELAY_MS': '30000',
                      'ATLAS_ARCHITECTURE_DEADLINE_MS': '2500'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        state = self.wait_for(lambda: (s := self.client.call('project.architecture.read', {'id': self.project}))['job']['state'] == 'failed' and s,
                              timeout=20, message='the run times out')
        self.assertEqual(state['job']['reason'], 'timeout')
        self.assertEqual((state['structure']['generation'], state.get('full')), (1, None))
        self.wait_for(lambda: not self.workers(), message='the worker is gone')
        time.sleep(.3)
        # The published structure tier stays; the staged full tier is gone.
        self.assertEqual(self.publications(), ['1.structure.json'])
        self.assertEqual(self.default_publication(), state['structure']['publication_id'])
        # It is restored after a restart like any publication.
        self.restart({})
        restored = self.wait_for(lambda: (s := self.client.call('project.architecture.read', {'id': self.project})).get('structure') and s,
                                 message='restored structure tier')
        self.assertEqual(restored['structure']['publication_id'], state['structure']['publication_id'])

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_a_refresh_shows_the_previous_full_map_until_the_new_one(self):
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: self.publications() == ['1.full.json', '1.structure.json'] and not self.workers(), message='both tiers')
        first = self.client.call('project.architecture.read', {'id': self.project})['full']['publication_id']
        (self.repo / 'added.py').write_text('value = 1\n')
        self.git('add', 'added.py')
        self.git('commit', '-qm', 'added')
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'slow-full', 'ATLAS_ARCHITECTURE_FULL_DELAY_MS': '4000'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: '2.structure.json' in self.publications(), message='structure tier 2')
        state = self.client.call('project.architecture.read', {'id': self.project})
        self.assertEqual((state['structure']['generation'], state['full']['generation'], state['job']['tier_running']), (2, 1, 'full'))
        # A map with connections isn't traded for one without while they're mapped.
        self.assertEqual(self.default_publication(), first)
        self.wait_for(lambda: '2.full.json' in self.publications() and not self.workers(), message='full tier 2')
        self.wait_for(lambda: self.default_publication() != first, message='the new full map')
        state = self.client.call('project.architecture.read', {'id': self.project})
        self.assertEqual(self.default_publication(), state['full']['publication_id'])
        self.assertEqual(state['full']['generation'], 2)

    @unittest.skipUnless(DEBUG, 'failure hooks exist only in debug runtimes')
    def test_a_panicking_adapter_costs_only_its_part_of_the_map(self):
        # P0.5: a full-tier adapter (web imports), the structure tier's package
        # declarations and each of the structure adapter's own steps panic on
        # purpose; each run still publishes both tiers, with the coverage of
        # what stopped saying so, and only that part left out.
        (self.repo / 'package.json').write_text('{"name": "web", "private": true}\n')
        (self.repo / 'src').mkdir()
        (self.repo / 'src' / 'app.js').write_text('import "./util.js";\n')
        (self.repo / 'src' / 'util.js').write_text('export const util = 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'web')
        kinds = lambda p: {e['kind'] for e in p['entities']}
        cases = (
            ('panic:web_imports', 'web_imports', lambda p: 'source_group' in kinds(p) and 'library' in kinds(p)),
            ('panic:npm', 'npm', lambda p: 'source_group' in kinds(p) and 'library' not in kinds(p)),
            ('panic:structure:groups', 'structure', lambda p: 'source_group' not in kinds(p) and 'library' in kinds(p)),
            ('panic:structure:languages', 'structure', lambda p: 'source_group' in kinds(p) and 'library' in kinds(p)),
            ('panic:structure:packages', 'structure', lambda p: 'source_group' in kinds(p) and 'library' not in kinds(p)),
            ('panic:structure:counts', 'structure', lambda p: 'source_group' in kinds(p) and not any('file_count' in e for e in p['entities'])),
        )
        for generation, (hook, adapter, kept) in enumerate(cases, start=1):
            with self.subTest(hook=hook):
                self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': hook})
                self.client.call('project.architecture.refresh', {'id': self.project})
                state = self.wait_for(lambda: (s := self.client.call('project.architecture.read', {'id': self.project}))['job']['state'] in ('idle', 'failed') and s.get('full', {}).get('generation') == generation and s,
                                      timeout=30, message=f'generation {generation}')
                self.assertEqual(state['job']['state'], 'idle', state['job'])
                full = self.read_publication(f'{generation}.full.json')
                notes = [n for c in full['coverage'] if c['adapter'] == adapter for n in c['notes'] if n['code'] == 'adapter_failed']
                self.assertEqual(len(notes), 1, full['coverage'])
                self.assertIn('stopped unexpectedly', notes[0]['message'])
                self.assertTrue(kept(full), sorted(kinds(full)))
                # The runtime's log says where, never the panic's message (it can
                # quote the repository's text).
                logged = self.wait_for(lambda: [l for l in self.client.diagnostics if b'analysis panicked at ' in l],
                                       timeout=5, message='the panic logged')
                self.assertIn(b'worker.rs:', logged[0])
                self.assertFalse(any(b'a test panic' in l for l in self.client.diagnostics), self.client.diagnostics)

    def test_repository_hooks_and_scripts_never_execute(self):
        markers = [self.root / name for name in ('hook-ran', 'postinstall-ran', 'build-rs-ran')]
        (self.repo / 'package.json').write_text(json.dumps({'name': 'sentinel', 'scripts': {'postinstall': f'touch "{markers[1]}"'}}))
        (self.repo / 'Cargo.toml').write_text('[package]\nname = "sentinel"\nversion = "0.1.0"\nedition = "2021"\nbuild = "build.rs"\n')
        (self.repo / 'build.rs').write_text(f'fn main() {{ std::fs::write("{markers[2]}", "").unwrap(); }}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'sentinels')
        hook = self.repo / '.git' / 'hooks' / 'pre-commit'
        hook.write_text(f'#!/bin/sh\ntouch "{markers[0]}"\n')
        hook.chmod(hook.stat().st_mode | stat.S_IXUSR)
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: '1.structure.json' in self.publications() and not self.workers(), message='publication')
        for marker in markers:
            self.assertFalse(marker.exists(), marker.name)

    def test_a_deep_repository_maps_with_a_finder_apps_descriptor_limit(self):
        # MD1: an app opened from the Finder has a soft limit of 256 open files,
        # which the runtime and its worker inherit. The worker keeps folders open
        # between paths and reads on several threads; however deep the
        # repository, it must stay within that and publish.
        import resource
        import uuid
        repo = self.root / 'deep'
        chain = repo.joinpath(*[f'level{i:02d}' for i in range(70)])
        chain.mkdir(parents=True)
        for i in range(300):
            (chain / f'm{i:03d}.py').write_text(f'value = {i}\n')
        for depth in (10, 30, 50):
            middle = repo.joinpath(*[f'level{i:02d}' for i in range(depth)])
            (middle / 'here.txt').write_text(f'{depth}\n')
        git = lambda *args: subprocess.check_output(['/usr/bin/git', '-C', str(repo), *args], stderr=subprocess.STDOUT)
        git('init', '-q', '-b', 'main')
        git('add', '-A')
        git('-c', 'user.email=t@example.invalid', '-c', 'user.name=T', 'commit', '-qm', 'deep')
        identity = lambda path: {'path': str(path), 'device': path.stat().st_dev, 'inode': path.stat().st_ino}
        output, cache = self.root / 'deep-output', self.root / 'deep-cache'
        request = {
            'project_id': str(uuid.uuid4()), 'generation': 1, 'run_id': str(uuid.uuid4()), 'name': 'deep',
            'repository_identity': {'version': 1, 'root': identity(repo.resolve()), 'common': identity((repo / '.git').resolve())},
            'profile': {'id': 'everything', 'version': 1}, 'output_dir': str(output), 'cache_dir': str(cache),
            'deadline_ms': 60_000,
        }
        hard = resource.getrlimit(resource.RLIMIT_NOFILE)[1]
        limit = lambda: resource.setrlimit(resource.RLIMIT_NOFILE, (256, hard))
        environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        # Stdin stays open while it runs: its end is the worker's lifeline.
        with subprocess.Popen([str(runtime.BINARY), 'analyze'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, env=environment, preexec_fn=limit) as process:
            process.stdin.write((json.dumps(request) + '\n').encode())
            process.stdin.flush()
            # P0.8: progress lines go out beside the two status lines.
            lines = [line for line in map(json.loads, process.stdout) if 'progress' not in line]
            process.stdin.close()
            diagnostic = process.stderr.read().decode(errors='replace')[-500:]
            self.assertEqual(process.wait(timeout=60), 0, diagnostic)
        self.assertEqual([(line['tier'], line['status']) for line in lines], [('structure', 'ok'), ('full', 'ok')], diagnostic)
        self.assertEqual(lines[0]['stats']['files'], 303)


if __name__ == '__main__':
    unittest.main()
