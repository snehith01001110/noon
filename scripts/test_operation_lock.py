#!/usr/bin/env python3
"""Concurrent creation in independent private runtimes sharing one fixture repository."""
import base64
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import threading
import time
import unittest
import uuid

import test_runtime as runtime


class OperationLockTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git

    def exercise(self, preexisting):
        for round_number in range(8):
            with self.subTest(round=round_number, preexisting=preexisting):
                repo = self.root / f'round-{round_number}'
                shutil.copytree(self.repo, repo)
                lock = repo / '.git/atlas-operation.lock'
                self.assertFalse(lock.exists())
                if preexisting:
                    lock.write_bytes(b'retained ordinary lock')
                before_inode = lock.stat().st_ino if preexisting else None
                clients = []
                try:
                    for index in range(2):
                        client = runtime.Client(self.root / f'data-{round_number}-{index}')
                        clients.append(client)
                        client.call('hello')
                    projects = [c.call('project.add', {'path': str(repo)})['id'] for c in clients]
                    baseline = subprocess.check_output(
                        ['/usr/bin/git', '-C', str(repo), 'rev-parse', 'HEAD'], text=True).strip()
                    identities = [str(uuid.uuid4()) for _ in clients]
                    barrier = threading.Barrier(2)

                    def start(index):
                        barrier.wait(timeout=5)
                        return clients[index].call('session.start', dict(
                            id=identities[index], project_id=projects[index],
                            title='Concurrent lock DEMO', provider='Shell', program='/bin/sh',
                            args=['-c', 'stty -echo; printf "PID:%s\\n" "$$"; '
                                  'while IFS= read -r line; do printf "REPLY:%s:%s\\n" "$$" "$line"; done']))

                    with ThreadPoolExecutor(max_workers=2) as pool:
                        futures = [pool.submit(start, i) for i in range(2)]
                        [future.result(timeout=12) for future in futures]

                    def state(index):
                        return next(s for s in clients[index].call('snapshot')['sessions']
                                    if s['id'] == identities[index])

                    def output(index):
                        page = clients[index].call('session.output', {'id': identities[index], 'after': 0})
                        return b''.join(base64.b64decode(c['data']) for c in page['chunks'])

                    def wait(index, predicate):
                        deadline = time.monotonic() + 8
                        while time.monotonic() < deadline:
                            current = state(index)
                            if predicate(current):
                                return current
                            if current['state'] == 'failed':
                                self.fail(f'creation failed: {current}')
                            time.sleep(.02)
                        self.fail(f'wait expired: {current}')

                    running = [wait(i, lambda s: s['state'] == 'running') for i in range(2)]
                    self.assertNotEqual(running[0]['workspace'], running[1]['workspace'])
                    self.assertNotEqual(running[0]['branch'], running[1]['branch'])
                    for i, session in enumerate(running):
                        self.assertEqual(session['base_commit'], baseline)
                        self.assertTrue(Path(session['workspace']).is_dir())
                        wait(i, lambda _: b'PID:' in output(i))
                    inode = lock.stat().st_ino
                    if preexisting:
                        self.assertEqual(inode, before_inode)
                    pids = [output(i).split(b'PID:', 1)[1].split()[0] for i in range(2)]
                    self.assertNotEqual(pids[0], pids[1])
                    clients[0].call('session.stop', {'id': identities[0]})
                    wait(0, lambda s: s['state'] == 'stopped')
                    self.assertEqual(state(1)['state'], 'running')
                    clients[1].call('session.input', {'id': identities[1],
                        'data': base64.b64encode(b'peer-stopped\n').decode()})
                    expected = b'REPLY:' + pids[1] + b':peer-stopped'
                    wait(1, lambda _: expected in output(1))
                    clients[1].call('session.stop', {'id': identities[1]})
                    wait(1, lambda s: s['state'] == 'stopped')
                    self.assertEqual(lock.stat().st_ino, inode)
                    self.assertEqual(subprocess.check_output(
                        ['/usr/bin/git', '-C', str(repo), 'status', '--porcelain']), b'')
                    self.assertEqual(subprocess.check_output(
                        ['/usr/bin/git', '-C', str(repo), 'rev-parse', 'HEAD'], text=True).strip(), baseline)
                finally:
                    for client in clients:
                        client.close()

    def test_simultaneous_creation_without_prior_common_lock(self):
        self.exercise(False)

    def test_simultaneous_creation_retains_existing_common_lock(self):
        self.exercise(True)


if __name__ == '__main__':
    unittest.main(verbosity=2)
