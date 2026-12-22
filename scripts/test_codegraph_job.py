#!/usr/bin/env python3
"""LM2: the code graph's indexer child. A private runtime with a real Git
fixture: the base follows the newest map, a killed or recycled child resumes to
the same dump, a map run pauses base work, a removed project's code graph goes,
the child ends with its runtime, and a child that keeps crashing is left
stopped. Debug knobs slow batches down."""
import base64
from contextlib import closing
import hashlib
import json
import os
import signal
import sqlite3
import subprocess
import time
import unittest

import test_runtime as runtime
from test_architecture_worker import DEBUG, client_with


class CodegraphJobTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git

    def restart(self, env):
        self.client.close()
        self.client = client_with(self.directory, env)
        self.client.call('hello')

    def status(self):
        return self.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(self.project)

    def wait_for(self, predicate, timeout=60, message='condition'):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = predicate()
            if value:
                return value
            time.sleep(.05)
        self.fail(f'timed out waiting for {message}: {self.status()}')

    def folder(self):
        return self.directory / 'architecture-v1' / self.project

    def database(self):
        return self.folder() / 'codegraph.sqlite3'

    def dump(self):
        return subprocess.check_output([str(runtime.BINARY), 'codegraph', 'export', '--canonical', str(self.database())]).decode()

    def indexers(self):
        rows = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,command='], text=True).splitlines()
        found = []
        for row in rows:
            parts = row.split(None, 2)
            if len(parts) == 3 and parts[1] == str(self.client.process.pid) and ' index --data-dir ' in parts[2]:
                found.append(int(parts[0]))
        return found

    def alive(self, pid):
        result = subprocess.run(['ps', '-p', str(pid), '-o', 'stat='], capture_output=True, text=True)
        return result.returncode == 0 and not result.stdout.strip().startswith('Z')

    def fixture(self, count):
        for n in range(count):
            folder = self.repo / 'src' / f'pkg{n // 100:03}'
            folder.mkdir(parents=True, exist_ok=True)
            (folder / f'mod{n:05}.py').write_text(f'value = {n}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')

    def map(self, automatic=False):
        """A map run; the full generation shown once it ends."""
        params = {'id': self.project}
        if automatic:
            params['automatic'] = True
        target = self.client.call('project.architecture.refresh', params)['generation']
        self.wait_for(lambda: (j := self.client.call('project.architecture.read', {'id': self.project})['job'])['state'] == 'idle'
                      and j['generation'] >= target, message='the map run')
        return self.client.call('project.architecture.read', {'id': self.project})['full']

    def complete(self, generation):
        return self.wait_for(lambda: (s := self.status()) and s['state'] == 'complete' and s['generation'] == generation and s,
                             message=f'the base of generation {generation}')

    def forget_database(self):
        """Stops the runtime and deletes the code graph (the map stays)."""
        self.client.close()
        for suffix in ('', '-wal', '-shm'):
            path = self.folder() / f'codegraph.sqlite3{suffix}'
            if path.exists():
                path.unlink()

    def test_the_base_follows_the_newest_map(self):
        self.fixture(30)
        full = self.map()
        status = self.complete(full['generation'])
        dump = self.dump()
        files = {line.split()[1] for line in dump.splitlines() if line.startswith('file ')}
        tracked = {'/' + p for p in self.git('ls-files').splitlines()}
        self.assertEqual(files, tracked)
        self.assertEqual(status['files_total'], len(tracked))
        self.assertIn(f"publication={full['publication_id']}", dump)
        digest = 'sha256:' + hashlib.sha256((self.repo / 'README.md').read_bytes()).hexdigest()
        self.assertIn(f'file /README.md id=', dump)
        self.assertIn(f'digest={digest}', next(l for l in dump.splitlines() if l.startswith('file /README.md ')))
        # A new map: the base follows, a removed file goes and a new one comes.
        (self.repo / 'src' / 'pkg000' / 'mod00000.py').unlink()
        (self.repo / 'src' / 'new.py').write_text('fresh = True\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'change')
        full = self.map()
        self.complete(full['generation'])
        dump = self.dump()
        self.assertNotIn('file /src/pkg000/mod00000.py ', dump)
        self.assertIn('file /src/new.py ', dump)
        self.assertIn(f"publication={full['publication_id']}", dump)

    def published(self, generation):
        data = (self.folder() / 'publications' / f'{generation}.full.json').read_bytes()
        return json.loads(data[65:])

    @staticmethod
    def expected_owner(publication, path):
        """The publication's ownership rule, independently: per claimed path the
        declared kinds over source groups over the repository, then the smallest
        id; a file goes to its longest claimed path."""
        rank = lambda kind: {'repository': 0, 'source_group': 1}.get(kind, 2)
        claims = {}
        for entity in publication['entities']:
            for owned in entity['owned_paths']:
                raw = base64.urlsafe_b64decode(owned + '=' * (-len(owned) % 4)).decode()
                current = claims.get(raw)
                if current is None or (rank(entity['kind']), [-b for b in entity['id'].encode()]) > \
                        (rank(current['kind']), [-b for b in current['id'].encode()]):
                    claims[raw] = entity
        cut = path
        while True:
            if cut in claims:
                return claims[cut]['id']
            if '/' not in cut:
                return claims[''] ['id'] if '' in claims else None
            cut = cut.rsplit('/', 1)[0]

    def test_files_carry_the_map_s_owner_language_and_lines(self):
        # Only this test's maps build bases: the change watcher's own runs
        # (SM13.1) would come at times it doesn't control, one of them reading
        # the new package.json before the map that counts it (debug knob).
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        for name in ('web', 'api'):
            folder = self.repo / 'apps' / name / 'src'
            folder.mkdir(parents=True)
            (self.repo / 'apps' / name / 'package.json').write_text(json.dumps({'name': name}) + '\n')
            (folder / 'index.ts').write_text('export const a = 1;\nexport const b = 2;\n')
        (self.repo / 'tools.py').write_text('print(1)')
        self.git('add', '-A')
        self.git('commit', '-qm', 'packages')
        full = self.map()
        self.complete(full['generation'])
        publication = self.published(full['generation'])
        rows = {line.split()[1][1:]: dict(f.split('=', 1) for f in line.split()[2:] if '=' in f)
                for line in self.dump().splitlines() if line.startswith('file ')}
        for path, row in rows.items():
            self.assertEqual(row.get('owner'), self.expected_owner(publication, path), path)
        web = rows['apps/web/src/index.ts']
        self.assertEqual((web['language'], web['lines'], web['status']), ('TypeScript', '2', 'extracted'))
        self.assertEqual((rows['tools.py']['language'], rows['tools.py']['lines']), ('Python', '1'))
        self.assertNotIn('language', rows['README.md'])
        # The two packages own their files, not the repository.
        self.assertNotEqual(web['owner'], rows['README.md']['owner'])
        self.assertNotEqual(web['owner'], rows['apps/api/src/index.ts']['owner'])
        # A new map moves unchanged files to a new owner without reading them.
        lib = self.repo / 'lib'
        lib.mkdir()
        for n in range(3):
            (lib / f'm{n}.ts').write_text(f'export const m{n} = {n};\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'lib')
        # Stamps compare whole seconds, so a file is trusted only once a build
        # starts 3 s after its write (RACY is 2 s): these must be stamped.
        time.sleep(3.1)
        full = self.map()
        self.complete(full['generation'])
        before = {l.split()[1]: l for l in self.dump().splitlines() if l.startswith('file /lib/')}
        time.sleep(2.5)
        (lib / 'package.json').write_text(json.dumps({'name': 'lib'}) + '\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'lib package')
        time.sleep(2.5)
        full = self.map()
        status = self.complete(full['generation'])
        if DEBUG:  # a release runtime has no knob to hold the watcher off
            self.assertEqual(status['files_read'], 1, 'only the new package.json')
        publication = self.published(full['generation'])
        after = {l.split()[1]: l for l in self.dump().splitlines() if l.startswith('file /lib/')}
        for n in range(3):
            path = f'lib/m{n}.ts'
            owner = self.expected_owner(publication, path)
            self.assertIn(f'owner={owner} ', after['/' + path])
            self.assertNotEqual(before['/' + path], after['/' + path], 'the owner moved')

    def edges(self):
        return sorted(line for line in self.dump().splitlines() if line.startswith('edge '))

    def test_imports_become_file_edges_and_follow_their_targets(self):
        # Only this test's maps build bases (the change watcher's own runs would
        # come at times it doesn't control; debug knob), as in the owner test.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        web = self.repo / 'web' / 'src'
        web.mkdir(parents=True)
        (self.repo / 'web' / 'package.json').write_text(json.dumps({'name': 'web'}) + '\n')
        # Extensionless imports resolve as the project's configuration says.
        (self.repo / 'web' / 'tsconfig.json').write_text(json.dumps({'compilerOptions': {'moduleResolution': 'bundler'}}) + '\n')
        (web / 'a.ts').write_text("import { b } from './b';\nimport React from 'react';\n")
        (web / 'b.ts').write_text('export const b = 1;\n')
        (web / 'style.css').write_text('a { color: red; }\n')
        pkg = self.repo / 'pkg'
        pkg.mkdir(parents=True)
        (pkg / '__init__.py').write_text('')
        (pkg / 'mod.py').write_text('from .other import x\nimport os\n')
        (pkg / 'other.py').write_text('x = 1\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'imports')
        time.sleep(3.1)  # stamps compare whole seconds: trusted 3 s after a change
        full = self.map()
        status = self.complete(full['generation'])
        edges = self.edges()
        def edge(source, target):
            return next((l for l in edges if l.startswith(f'edge /{source} imports {target} ')), None)
        self.assertIsNotNone(edge('web/src/a.ts', '/web/src/b.ts'), edges)
        self.assertIn('line=1', edge('web/src/a.ts', '/web/src/b.ts'))
        unresolved = edge('web/src/a.ts', '?react')
        self.assertIsNotNone(unresolved, edges)
        self.assertIn('line=2', unresolved)
        self.assertIn('reason=', unresolved)
        self.assertIsNotNone(edge('pkg/mod.py', '/pkg/other.py'), edges)
        self.assertIsNotNone(edge('pkg/mod.py', '?os'), edges)
        self.assertEqual(sum(1 for l in edges if l.startswith('edge /web/src/style.css')), 0, 'no code imports')
        # The target goes: the unchanged importer's edge no longer resolves.
        (web / 'b.ts').unlink()
        self.git('add', '-A')
        self.git('commit', '-qm', 'no b')
        full = self.map()
        status_read = self.complete(full['generation'])['files_read']
        if DEBUG:  # a release runtime has no knob to hold the watcher off
            self.assertEqual(status_read, 0)
        edges = self.edges()
        self.assertIsNone(edge('web/src/a.ts', '/web/src/b.ts'), edges)
        self.assertIsNotNone(edge('web/src/a.ts', '?./b'), edges)
        # It comes back: resolved again.
        (web / 'b.ts').write_text('export const b = 2;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'b again')
        full = self.map()
        self.complete(full['generation'])
        edges = self.edges()
        self.assertIsNotNone(edge('web/src/a.ts', '/web/src/b.ts'), edges)
        self.assertIsNone(edge('web/src/a.ts', '?./b'), edges)
        self.assertEqual(status['state'], 'complete')

    def test_rust_modules_resolve_through_a_typical_workspace(self):
        # MS2: a workspace manifest with sections the strict analyzer refuses,
        # attributes and a build script: `mod` is exact, paths are likely.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        (self.repo / 'Cargo.toml').write_text('[workspace]\nmembers = ["app"]\n[profile.release]\nlto = true\n')
        src = self.repo / 'app' / 'src'
        src.mkdir(parents=True)
        (self.repo / 'app' / 'Cargo.toml').write_text('[package]\nname = "app"\nversion = "0.1.0"\nedition = "2021"\n[dev-dependencies]\n[features]\nx = []\n')
        (self.repo / 'app' / 'build.rs').write_text('fn main() {}\n')
        (src / 'main.rs').write_text('#![allow(dead_code)]\nmod util;\nuse crate::util::helper;\nfn main() { helper(); }\n')
        (src / 'util.rs').write_text('#[derive(Debug)]\npub struct S;\npub fn helper() {}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'rust')
        time.sleep(3.1)
        self.complete(self.map()['generation'])
        edges = self.edges()
        line = next((l for l in edges if l.startswith('edge /app/src/main.rs imports /app/src/util.rs ')), '')
        self.assertIn('confidence=exact', line, edges)

    def test_python_scripts_import_their_neighbours(self):
        # MS3: a folder of scripts (no package): a sibling import is likely.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        tools = self.repo / 'tools'
        tools.mkdir()
        (tools / 'run.py').write_text('import helper\ndef main():\n    import other\n')
        (tools / 'helper.py').write_text('x = 1\n')
        (tools / 'other.py').write_text('y = 1\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'scripts')
        time.sleep(3.1)
        self.complete(self.map()['generation'])
        edges = self.edges()
        for target in ('/tools/helper.py', '/tools/other.py'):
            line = next((l for l in edges if l.startswith(f'edge /tools/run.py imports {target} ')), '')
            self.assertIn('confidence=likely', line, edges)

    def test_workspace_packages_resolve_by_name(self):
        # MS4: a monorepo's bare import of a member (no workspace: range,
        # no exports) is likely; its own relative import stays exact.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        (self.repo / 'package.json').write_text(json.dumps({'private': True, 'workspaces': ['apps/*', 'packages/*']}) + '\n')
        web = self.repo / 'apps' / 'web'
        lib = self.repo / 'packages' / 'lib'
        web.mkdir(parents=True)
        lib.mkdir(parents=True)
        (web / 'package.json').write_text(json.dumps({'name': 'web', 'dependencies': {'@acme/lib': '*'}}) + '\n')
        (web / 'tsconfig.json').write_text(json.dumps({'compilerOptions': {'moduleResolution': 'bundler'}}) + '\n')
        (web / 'a.ts').write_text("import { x } from '@acme/lib/util';\nimport { b } from './b';\n")
        (web / 'b.ts').write_text('export const b = 1;\n')
        (lib / 'package.json').write_text(json.dumps({'name': '@acme/lib'}) + '\n')
        (lib / 'util.ts').write_text('export const x = 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'monorepo')
        time.sleep(3.1)
        self.complete(self.map()['generation'])
        edges = self.edges()
        def edge(source, target):
            return next((l for l in edges if l.startswith(f'edge /{source} imports {target} ')), '')
        self.assertIn('confidence=likely', edge('apps/web/a.ts', '/packages/lib/util.ts'), edges)
        self.assertIn('confidence=exact', edge('apps/web/a.ts', '/apps/web/b.ts'), edges)

    def test_swift_references_are_exact_or_likely(self):
        # MS1: an annotation in a clean file is exact; a call is likely; a file
        # no target claims resolves in its folder's module, likely.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        (self.repo / 'Package.swift').write_text(
            'import PackageDescription\nlet package = Package(name: "Demo", targets: [.target(name: "Demo")])\n')
        demo = self.repo / 'Sources' / 'Demo'
        demo.mkdir(parents=True)
        (demo / 'A.swift').write_text('let c: C? = nil\nfunc make() { _ = B() }\n')
        (demo / 'B.swift').write_text('struct B {}\n')
        (demo / 'C.swift').write_text('struct C {}\n')
        tools = self.repo / 'Tools'
        tools.mkdir()
        (tools / 'Run.swift').write_text('let r = Runner()\n')
        (tools / 'Runner.swift').write_text('struct Runner {}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'swift')
        time.sleep(3.1)
        self.complete(self.map()['generation'])
        edges = self.edges()
        def edge(source, target):
            return next((l for l in edges if l.startswith(f'edge /{source} imports {target} ')), None)
        self.assertIn('confidence=exact', edge('Sources/Demo/A.swift', '/Sources/Demo/C.swift') or '', edges)
        self.assertIn('confidence=likely', edge('Sources/Demo/A.swift', '/Sources/Demo/B.swift') or '', edges)
        self.assertIn('confidence=likely', edge('Tools/Run.swift', '/Tools/Runner.swift') or '', edges)

    def test_java_imports_are_exact_and_same_package_names_likely(self):
        # N7: an import of a type one file declares is exact; a type of the
        # file's own package it names is likely; the JDK makes no edge.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        base = self.repo / 'src' / 'main' / 'java' / 'org' / 'x'
        (base / 'owner').mkdir(parents=True)
        (base / 'model').mkdir(parents=True)
        (base / 'owner' / 'Owner.java').write_text(
            'package org.x.owner;\nimport org.x.model.Person;\nimport java.util.List;\n'
            'public class Owner extends Person { Pet pet; }\n')
        (base / 'owner' / 'Pet.java').write_text('package org.x.owner;\npublic class Pet {}\n')
        (base / 'model' / 'Person.java').write_text('package org.x.model;\npublic class Person {}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'java')
        time.sleep(3.1)
        self.complete(self.map()['generation'])
        edges = self.edges()
        def edge(source, target):
            return next((l for l in edges if l.startswith(f'edge /{source} imports {target} ')), '')
        root = 'src/main/java/org/x'
        self.assertIn('confidence=exact', edge(f'{root}/owner/Owner.java', f'/{root}/model/Person.java'), edges)
        self.assertIn('confidence=likely', edge(f'{root}/owner/Owner.java', f'/{root}/owner/Pet.java'), edges)
        self.assertFalse([l for l in edges if l.startswith(f'edge /{root}/model/Person.java ')], edges)

    def test_kotlin_and_java_import_each_other(self):
        # N8: a Kotlin file's import of a Java class and of a Kotlin top-level
        # function are exact; a bare call of its own package's function is
        # likely; a Gradle Kotlin script makes none.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        root = self.repo / 'src'
        for folder in ('org/x', 'org/y', 'org/z'):
            (root / folder).mkdir(parents=True)
        (root / 'org/x/Person.java').write_text('package org.x;\npublic class Person {}\n')
        (root / 'org/y/Owner.kt').write_text(
            'package org.y\nimport org.x.Person\nimport org.z.slugify\nclass Owner : Person() { val s = slugify("a"); val n = local() }\n')
        (root / 'org/y/Local.kt').write_text('package org.y\nfun local() = 1\n')
        (root / 'org/z/Text.kt').write_text('package org.z\nfun slugify(s: String) = s\n')
        (self.repo / 'build.gradle.kts').write_text('plugins { java }\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'kotlin')
        time.sleep(3.1)
        self.complete(self.map()['generation'])
        edges = self.edges()
        def edge(source, target):
            return next((l for l in edges if l.startswith(f'edge /{source} imports {target} ')), '')
        self.assertIn('confidence=exact', edge('src/org/y/Owner.kt', '/src/org/x/Person.java'), edges)
        self.assertIn('confidence=exact', edge('src/org/y/Owner.kt', '/src/org/z/Text.kt'), edges)
        self.assertIn('confidence=likely', edge('src/org/y/Owner.kt', '/src/org/y/Local.kt'), edges)
        self.assertFalse([l for l in edges if l.startswith('edge /build.gradle.kts ')], edges)

    @unittest.skipUnless(DEBUG, 'holding the change watcher off needs a debug runtime')
    def test_a_new_map_reads_only_the_files_that_changed(self):
        # Only this test's maps build bases (the change watcher's own runs would
        # come at times it doesn't control; debug knob), as in the owner test.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        self.fixture(300)
        # Files changed in the two seconds before a build aren't trusted by stamp
        # (whole seconds: 3 s after the change).
        time.sleep(3.1)
        full = self.map()
        self.assertEqual(self.complete(full['generation'])['files_read'], 301)
        changed = self.repo / 'src' / 'pkg001' / 'mod00150.py'
        changed.write_text('value = 999\n')
        time.sleep(3.1)
        full = self.map()
        status = self.complete(full['generation'])
        self.assertEqual(status['files_read'], 1, status)
        digest = 'sha256:' + hashlib.sha256(changed.read_bytes()).hexdigest()
        line = next(l for l in self.dump().splitlines() if l.startswith('file /src/pkg001/mod00150.py '))
        self.assertIn(f'digest={digest}', line)
        # A same-size rewrite is seen (its times change), and only it is read.
        changed.write_text('value = 998\n')
        time.sleep(3.1)
        full = self.map()
        self.assertEqual(self.complete(full['generation'])['files_read'], 1)
        digest = 'sha256:' + hashlib.sha256(changed.read_bytes()).hexdigest()
        line = next(l for l in self.dump().splitlines() if l.startswith('file /src/pkg001/mod00150.py '))
        self.assertIn(f'digest={digest}', line)
        # (A file changed just before a build keeps no stamp: base.rs's unit test.)

    @unittest.skipUnless(DEBUG, 'the batch delay exists only in debug runtimes')
    def test_a_killed_indexer_resumes_to_the_same_dump(self):
        self.fixture(1500)
        full = self.map()
        self.complete(full['generation'])
        expected = self.dump()
        self.forget_database()
        self.client = client_with(self.directory, {'ATLAS_CODEGRAPH_BATCH_DELAY_MS': '250'})
        self.client.call('hello')
        # The app's own refresh at launch finds the map unchanged (P0.13): the
        # base follows the restored map.
        self.assertEqual(self.map(automatic=True)['generation'], full['generation'])
        building = self.wait_for(lambda: (s := self.status()) and s['state'] == 'building' and s['files_done'] >= 512 and s,
                                 message='a build two batches in')
        [pid] = self.indexers()
        os.kill(pid, signal.SIGKILL)
        # The next child goes on from its last committed batch.
        seen = []
        def finished():
            status = self.status()
            if status and status['state'] in ('building', 'complete') and status['generation'] == full['generation']:
                seen.append(status['files_done'])
            return status and status['state'] == 'complete' and self.indexers() and self.indexers() != [pid]
        self.wait_for(finished, message='the build after the kill')
        self.assertGreaterEqual(min(seen), building['files_done'], seen)
        self.assertEqual(self.dump(), expected)

    @unittest.skipUnless(DEBUG, 'the batch delay exists only in debug runtimes')
    def test_an_update_serves_the_last_index_and_goes_on_after_a_new_map(self):
        # PL26: an index another extractor made (an older Noon's) stays served
        # while this one's is built beside it, and a new map during the update
        # doesn't read again the files the update already read.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        self.fixture(1500)
        time.sleep(3.1)
        full = self.map()
        self.complete(full['generation'])
        def served():
            with closing(sqlite3.connect(f'file:{self.database()}?mode=ro', uri=True)) as db:
                return db.execute('SELECT extractor FROM meta').fetchone()[0], db.execute('SELECT count(*) FROM files').fetchone()[0]
        extractor, files = served()
        self.client.close()
        with closing(sqlite3.connect(self.database())) as db:
            db.execute("UPDATE meta SET extractor = 'pl26-older.v0'")
            db.commit()
        self.client = client_with(self.directory, {'ATLAS_CODEGRAPH_BATCH_DELAY_MS': '250',
                                                   'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': str(3600 * 1000)})
        self.client.call('hello')
        self.map(automatic=True)
        building = self.wait_for(lambda: (s := self.status()) and s.get('updating') and s['state'] == 'building'
                                 and s['files_done'] >= 512 and s, message='an update two batches in')
        # The last complete index is served whole meanwhile.
        self.assertEqual(served(), ('pl26-older.v0', files))
        self.assertTrue((self.folder() / 'codegraph-next.sqlite3').exists())
        [pid] = self.indexers()
        os.kill(pid, signal.SIGKILL)
        # A new map while the update is cut off: only what the update hadn't read
        # (and the changed file) is read.
        (self.repo / 'src' / 'pkg000' / 'mod00001.py').write_text('value = 999\n')
        self.git('commit', '-qam', 'change')
        time.sleep(3.1)
        newer = self.map()
        self.assertGreater(newer['generation'], full['generation'])
        done = self.complete(newer['generation'])
        self.assertNotIn('updating', done)
        self.assertLessEqual(done['files_read'], files - building['files_done'] + 1, (done, building))
        self.assertEqual(served(), (extractor, files))
        for leftover in ('', '-wal', '-shm'):
            self.assertFalse((self.folder() / f'codegraph-next.sqlite3{leftover}').exists(), leftover)

    @unittest.skipUnless(DEBUG, 'the memory limit override exists only in debug runtimes')
    def test_a_recycled_indexer_finishes_the_same_base(self):
        self.fixture(1100)
        full = self.map()
        self.complete(full['generation'])
        expected = self.dump()
        self.forget_database()
        # Past a 1 MiB limit the child exits after each batch.
        self.client = client_with(self.directory, {'ATLAS_CODEGRAPH_RSS_LIMIT_MB': '1'})
        self.client.call('hello')
        self.map(automatic=True)
        self.complete(full['generation'])
        self.assertEqual(self.dump(), expected)
        # LM10a review: the symbol pass, cut by a recycle after each batch,
        # is sent to the next child until it ends.
        self.wait_for(lambda: (s := self.status()) and 'symbols' not in s, timeout=120,
                      message='the symbols made')
        for n in (0, 550, 1099):
            path = f'src/pkg{n // 100:03}/mod{n:05}.py'
            reply = self.client.call('project.map.symbols', {'id': self.project, 'path': path})
            self.assertEqual((reply['status'], reply['symbols']), ('complete', [['value', 'constant', 1, 1, None]]), path)

    @unittest.skipUnless(DEBUG, 'the delays exist only in debug runtimes')
    def test_a_map_run_pauses_base_work(self):
        self.restart({'ATLAS_CODEGRAPH_BATCH_DELAY_MS': '200'})
        self.fixture(2000)
        full = self.map()
        self.wait_for(lambda: (s := self.status()) and s['state'] == 'building' and s['files_done'] > 0, message='building')
        self.restart({'ATLAS_CODEGRAPH_BATCH_DELAY_MS': '200', 'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '3000'})
        self.map(automatic=True)
        building = self.wait_for(lambda: (s := self.status()) and s['state'] == 'building' and s,
                                 message='building again')
        self.client.call('project.architecture.refresh', {'id': self.project})
        paused = self.wait_for(lambda: (s := self.status()) and s['state'] == 'paused' and s, timeout=10, message='paused')
        time.sleep(1.2)
        still = self.status()
        self.assertEqual((still['state'], still['files_done']), ('paused', paused['files_done']))
        self.assertEqual(self.client.call('project.architecture.read', {'id': self.project})['job']['state'], 'running')
        # When the map is made, base work goes on, for the new map.
        newer = self.wait_for(lambda: (r := self.client.call('project.architecture.read', {'id': self.project}))['job']['state'] == 'idle'
                              and r['full']['generation'] > full['generation'] and r['full'], timeout=30, message='the new map')
        self.complete(newer['generation'])
        self.assertGreater(building['files_done'], 0)

    @unittest.skipUnless(DEBUG, 'the batch delay exists only in debug runtimes')
    def test_removing_the_project_deletes_its_code_graph(self):
        self.restart({'ATLAS_CODEGRAPH_BATCH_DELAY_MS': '300'})
        self.fixture(1500)
        self.map()
        self.wait_for(lambda: (s := self.status()) and s['state'] == 'building' and s['files_done'] > 0, message='building')
        [pid] = self.indexers()
        self.client.call('project.remove', {'id': self.project})
        self.wait_for(lambda: not self.folder().exists(), timeout=5, message='the folder removed')
        time.sleep(1.5)
        self.assertFalse(self.folder().exists(), 'nothing made again')
        self.assertIsNone(self.status())
        # The child let go of the database.
        held = subprocess.run(['/usr/sbin/lsof', '-p', str(pid), '-Fn'], capture_output=True, text=True).stdout
        self.assertNotIn('codegraph.sqlite3', held)
        self.assertTrue(self.alive(pid), 'the child serves the other projects')

    def test_the_indexer_ends_with_its_runtime(self):
        self.fixture(20)
        full = self.map()
        self.complete(full['generation'])
        [pid] = self.wait_for(self.indexers, message='the indexer')
        os.kill(self.client.process.pid, signal.SIGKILL)
        self.client.process.wait()
        self.client.close()  # its pipes (the process is gone)
        self.wait_for(lambda: not self.alive(pid), timeout=5, message='the indexer to exit')
        self.client = runtime.Client(self.directory)
        self.client.call('hello')

    @unittest.skipUnless(DEBUG, 'the batch delay exists only in debug runtimes')
    def test_an_indexer_that_keeps_crashing_is_left_stopped(self):
        self.restart({'ATLAS_CODEGRAPH_BATCH_DELAY_MS': '400'})
        self.fixture(2000)
        self.map()
        killed = []
        for _ in range(4):
            [pid] = self.wait_for(lambda: [p for p in self.indexers() if p not in killed], message='an indexer')
            killed.append(pid)
            os.kill(pid, signal.SIGKILL)
        status = self.wait_for(lambda: (s := self.status()) and s['state'] == 'failed' and s, timeout=10, message='stopped')
        self.assertEqual(status.get('reason'), 'indexer_stopped')
        time.sleep(1)
        self.assertEqual(self.indexers(), [])

    @unittest.skipUnless(DEBUG, 'a stuck parse is made only in debug runtimes')
    def test_a_parse_that_never_ends_costs_its_file_and_not_the_index(self):
        # A grammar's scanner can loop where no time limit is asked about. Five
        # such files, more than the crashes the indexer survives.
        self.restart({'ATLAS_TEST_STUCK_PARSE': 'neverEnds', 'ATLAS_TEST_STUCK_MS': '700'})
        for i in range(5):
            (self.repo / f'Stuck{i}.kt').write_text(f'val neverEnds = {i}\n')
        self.fixture(20)
        status = self.complete(self.map()['generation'])
        self.assertGreaterEqual(status['files_total'], 25)
        self.assertEqual(len(self.stuck()), 5)

    @unittest.skipUnless(DEBUG, 'a stuck parse is made only in debug runtimes')
    def test_a_parse_that_never_ends_costs_the_map_one_run(self):
        self.restart({'ATLAS_TEST_STUCK_PARSE': 'neverEnds', 'ATLAS_TEST_STUCK_MS': '700'})
        (self.repo / 'stuck.py').write_text('neverEnds = 1\n')
        self.fixture(20)
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_for(lambda: self.job()['state'] == 'failed', message='the run that was stuck')
        self.assertEqual(len(self.stuck()), 1)
        self.complete(self.map()['generation'])

    def job(self):
        return self.client.call('project.architecture.read', {'id': self.project})['job']

    def stuck(self):
        """The contents noted, past the version line."""
        return (self.directory / 'stuck-parses-v1').read_text().splitlines()[1:]


if __name__ == '__main__':
    unittest.main()
