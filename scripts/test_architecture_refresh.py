#!/usr/bin/env python3
"""SM13.1: the map refreshes after repository changes without a request. A
private runtime with a real Git fixture; debug intervals keep it fast."""
import time
import unittest

import test_runtime as runtime
from test_architecture_worker import DEBUG, client_with


@unittest.skipUnless(DEBUG, 'interval overrides exist only in debug runtimes')
class ArchitectureRefreshTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git

    def restart(self, env):
        self.client.close()
        self.client = client_with(self.directory, env)
        self.client.call('hello')

    def generation(self):
        state = self.client.call('project.architecture.read', {'id': self.project})
        return state.get('full', {}).get('generation', 0), state['job']['state']

    def wait_generation(self, target, timeout=20):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            generation, state = self.generation()
            if generation >= target and state == 'idle':
                return generation
            time.sleep(.05)
        self.fail(f'no generation {target}: {self.generation()}')

    def test_edits_refresh_the_map_and_ignored_output_does_not(self):
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        (self.repo / '.gitignore').write_text('node_modules/\n')
        (self.repo / 'src').mkdir()
        (self.repo / 'src' / 'main.py').write_text('print(1)\n')
        (self.repo / 'node_modules' / 'pkg').mkdir(parents=True)
        (self.repo / 'node_modules' / 'pkg' / 'index.js').write_text('x')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        # The status rides along with activity reads.
        status = self.client.call('activity.read', {'limit': 1})['architecture'][self.project]
        self.assertEqual((status['generation'], status['state']), (first, 'idle'))
        # Output under a directory the last run found ignored never starts a run.
        for i in range(20):
            (self.repo / 'node_modules' / 'pkg' / f'f{i}.js').write_text('x')
        time.sleep(2.5)
        self.assertEqual(self.generation()[0], first)
        # An edit refreshes the map without a request.
        (self.repo / 'src' / 'main.py').write_text('print(2)\n')
        second = self.wait_generation(first + 1)
        # So does a new source directory, untracked.
        (self.repo / 'services').mkdir()
        (self.repo / 'services' / 'api.py').write_text('print(3)\n')
        third = self.wait_generation(second + 1)
        # And a commit (the index and HEAD change).
        self.git('add', '-A')
        self.git('commit', '-qm', 'edit')
        self.wait_generation(third + 1)

    def test_reconciliation_and_removal(self):
        self.restart({'ATLAS_ARCHITECTURE_RECONCILE_MS': '1500', 'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        # Without any change a reconciliation run still happens.
        self.wait_generation(first + 1, timeout=10)
        self.client.call('project.remove', {'id': self.project})
        self.assertNotIn(self.project, self.client.call('activity.read', {'limit': 1})['architecture'])
        (self.repo / 'README.md').write_text('after removal\n')
        time.sleep(2.5)
        self.assertNotIn(self.project, self.client.call('activity.read', {'limit': 1})['architecture'])


if __name__ == '__main__':
    unittest.main()
