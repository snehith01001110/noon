#!/usr/bin/env python3
"""CL0: observer folders in /tmp never outlive their process.

A runtime start removes this user's atlas-git-/atlas-hooks-/atlas-codex- folders
whose socket has no listener; a folder with a live socket is kept.
"""
import os, secrets, socket, tempfile, time, unittest
from pathlib import Path
import test_runtime as runtime

def folder(prefix, sock, live, contents=()):
    # The runtime's own form: letters and digits after the prefix.
    path = Path('/tmp') / (prefix + secrets.token_hex(3))
    os.mkdir(path, 0o700)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    s.bind(str(path / sock))
    if not live:
        s.close(); s = None
    for name in contents:
        (path / name).parent.mkdir(exist_ok=True); (path / name).write_text('{}')
    old = time.time() - 3600
    os.utime(path, (old, old))
    return path, s

def remove(path):
    if path.exists():
        for child in sorted(path.rglob('*'), reverse=True):
            child.rmdir() if child.is_dir() else child.unlink()
        path.rmdir()

class PrivateTmpTests(unittest.TestCase):
    def test_runtime_start_sweeps_dead_observer_folders_and_keeps_live_ones(self):
        dead_git, _ = folder('atlas-git-', 'trace.sock', False)
        dead_hooks, _ = folder('atlas-hooks-', 'events.sock', False, ['hooks/hooks.json'])
        live, listener = folder('atlas-codex-', 'events.sock', True)
        other = Path(tempfile.mkdtemp(prefix='atlas-review-', dir='/tmp'))
        data = tempfile.TemporaryDirectory(prefix='atlas-cl0-')
        try:
            client = runtime.Client(Path(data.name))
            client.call('hello')
            self.assertFalse(dead_git.exists())
            self.assertFalse(dead_hooks.exists())
            self.assertTrue((live / 'events.sock').exists())
            self.assertTrue(other.exists())
            client.close()
        finally:
            listener.close()
            for path in (dead_git, dead_hooks, live, other):
                remove(path)
            data.cleanup()

if __name__ == '__main__':
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(PrivateTmpTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    raise SystemExit(not result.wasSuccessful())
