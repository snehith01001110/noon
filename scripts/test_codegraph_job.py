#!/usr/bin/env python3
"""LM2: the code graph's indexer child. A private runtime with a real Git
fixture: the base follows the newest map, a killed or recycled child resumes to
the same dump, a map run pauses base work, a removed project's code graph goes,
the child ends with its runtime, and a child that keeps crashing is left
stopped. Debug knobs slow batches down."""
import hashlib
import os
import signal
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

    def test_a_new_map_reads_only_the_files_that_changed(self):
        self.fixture(300)
        # Files changed in the two seconds before a build aren't trusted by stamp.
        time.sleep(2.5)
        full = self.map()
        self.assertEqual(self.complete(full['generation'])['files_read'], 301)
        changed = self.repo / 'src' / 'pkg001' / 'mod00150.py'
        changed.write_text('value = 999\n')
        time.sleep(2.5)
        full = self.map()
        status = self.complete(full['generation'])
        self.assertEqual(status['files_read'], 1, status)
        digest = 'sha256:' + hashlib.sha256(changed.read_bytes()).hexdigest()
        line = next(l for l in self.dump().splitlines() if l.startswith('file /src/pkg001/mod00150.py '))
        self.assertIn(f'digest={digest}', line)
        # A same-size rewrite is seen (its times change), and only it is read.
        changed.write_text('value = 998\n')
        time.sleep(2.5)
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


if __name__ == '__main__':
    unittest.main()
