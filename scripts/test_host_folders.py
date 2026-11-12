#!/usr/bin/env python3
"""SH5: bounded read-only browsing on the owning computer's filesystem."""
import os
from pathlib import Path
import unittest
import test_runtime as runtime

class HostFolderTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git

    def test_folders_repositories_links_hidden_and_byte_order(self):
        root = self.root / 'browse'; root.mkdir()
        for name in ['zeta', 'Alpha', 'quoted \' folder', '.hidden']: (root / name).mkdir()
        (root / 'file.txt').write_text('not a folder')
        (root / 'linked').symlink_to(self.repo, target_is_directory=True)
        (root / '.git').mkdir()
        reply = self.client.call('host.folders', {'path': str(root)})
        self.assertIn('host_folders_v1', self.client.call('hello')['capabilities'])
        names = [f['name'] for f in reply['folders']]
        self.assertEqual(names, sorted(['zeta', 'Alpha', 'quoted \' folder', 'linked'], key=lambda s: s.encode()))
        link = next(f for f in reply['folders'] if f['name'] == 'linked')
        self.assertTrue(link['symlink']); self.assertTrue(link['git_repository']); self.assertTrue(link['readable'])
        self.assertFalse(reply['truncated'])
        self.assertTrue(self.client.call('host.folders', {'path': str(self.repo)})['git_repository'])
        hidden = self.client.call('host.folders', {'path': str(root), 'hidden': True})
        self.assertIn('.hidden', [f['name'] for f in hidden['folders']])
        self.assertNotIn('.git', [f['name'] for f in hidden['folders']])

    def test_rejects_relative_files_nul_and_git_metadata_including_symlinks(self):
        (self.root / 'file').write_text('file')
        link = self.root / 'git-link'; link.symlink_to(self.repo / '.git', target_is_directory=True)
        for path in ['relative', '/tmp/bad\x00path', str(self.root / 'file'), str(self.repo / '.git'), str(link)]:
            with self.subTest(path=path): self.client.call('host.folders', {'path': path}, error=True)
        self.client.call('host.folders', {'path': str(self.root), 'unknown': True}, error=True)
        self.assertIsInstance(self.client.call('snapshot'), dict)

    def test_listing_is_bounded_and_does_not_change_the_repository(self):
        root = self.root / 'many'; root.mkdir()
        for i in range(2010): (root / f'folder-{i:04}').mkdir()
        before = self.git('status', '--porcelain')
        reply = self.client.call('host.folders', {'path': str(root)})
        self.assertEqual(len(reply['folders']), 2000); self.assertTrue(reply['truncated'])
        names = [f['name'] for f in reply['folders']]
        self.assertEqual(names, sorted(names, key=lambda s: s.encode()))
        self.assertEqual(self.git('status', '--porcelain'), before)

if __name__ == '__main__': unittest.main()
