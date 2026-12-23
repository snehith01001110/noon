#!/usr/bin/env python3
"""NL4: what counts as work in unusual workspaces (worktrees whose link is gone, moved or
unreadable, union merges, a squash followed by taking main), and what no longer keeps one
(Git's file watchers inside it, Git LFS in a failed creation, very deep folders)."""
import hashlib, os, subprocess, time, unittest
from pathlib import Path
import test_auto_free as free


class WorkspaceLossTests(unittest.TestCase):
    for name in ('setUp', 'tearDown', 'ended', 'launch', 'state', 'wait_state', 'git', 'wgit', 'iso', 'output', 'build_output', 'restart',
                 'merged', 'gone', 'status', 'kind', 'assert_freed', 'reason', 'nested', 'unfinished', 'cut_short'):
        locals()[name] = vars(free.AutoFreeTests)[name]
    del name

    def at(self, folder, *args):
        return subprocess.run(['git', '-C', str(folder), '-c', 'user.name=T', '-c', 'user.email=t@example.invalid', *args], check=True, capture_output=True, text=True).stdout

    def commit(self, s, name, text):
        (Path(s['workspace']) / name).write_text(text); self.wgit(s, 'add', name); self.wgit(s, 'commit', '-qm', name)

    def exclude(self):
        (self.repo / '.git/info/exclude').write_text('build/\n')

    def test_a_worktree_inside_without_its_link_is_work(self):
        for spoil, why in ((Path.unlink, 'lost its .git file'), (lambda link: link.chmod(0), "couldn't be read")):
            with self.subTest(why):
                if why == "couldn't be read" and os.geteuid() == 0: self.skipTest('root reads everything')
                s = self.ended(why); tree = self.nested(s, f'target/{len(why)}'); self.merged(s); (tree / 'README.md').write_text('only here'); spoil(tree / '.git')
                self.restart(); self.reason(s, why); self.assertEqual((tree / 'README.md').read_text(), 'only here')

    def test_what_is_staged_in_a_worktree_moved_away_is_work(self):
        s = self.ended('moved'); tree = self.nested(s); self.merged(s); away = self.root / 'mine'; tree.rename(away)
        (away / 'staged.txt').write_text('v1\n'); self.at(away, 'add', 'staged.txt'); (away / 'staged.txt').write_text('v2\n')
        self.restart(); self.reason(s, 'it has 1 uncommitted file'); self.assertEqual(self.at(away, 'show', ':staged.txt'), 'v1\n')

    def test_a_deletion_in_a_union_merged_file_is_not_called_merged(self):
        (self.repo / '.gitattributes').write_text('*.md merge=union\n'); (self.repo / 'C.md').write_text('a\nb\nc\n'); self.git('add', '.'); self.git('commit', '-qm', 'c')
        s = self.ended('union'); self.commit(s, 'C.md', 'a\nc\n'); (self.repo / 'C.md').write_text('a\nB2\nc\n'); self.git('commit', '-qam', 'edit b')
        self.restart(); self.reason(s, 'not merged into main'); self.assertIn(s['branch'], self.git('for-each-ref'))

    def test_a_squashed_task_that_took_main_afterwards_goes(self):
        s = self.ended('squash'); self.commit(s, 'feature.txt', 'f\n'); undone = self.ended('undone'); self.commit(undone, 'u.txt', 'u\n'); self.wgit(undone, 'revert', '--no-edit', 'HEAD')
        self.git('merge', '-q', '--squash', s['branch']); self.git('commit', '-qm', 'squashed')
        for each in (s, undone): self.wgit(each, 'merge', '-q', '--no-edit', 'main')
        (self.repo / 'later.txt').write_text('l\n'); self.git('add', '.'); self.git('commit', '-qm', 'later')
        self.restart(); self.assert_freed(s); self.reason(undone, 'not merged into main')

    @unittest.skipUnless(os.uname().sysname == 'Darwin', "Git's file watcher runs on macOS and Windows")
    def test_file_watchers_inside_it_are_asked_to_end(self):
        self.exclude(); s = self.ended('watched'); tree = self.nested(s, 'target/wip'); clone = Path(s['workspace']) / 'build/dep'; self.merged(s)
        subprocess.run(['git', 'clone', '-q', str(self.repo), str(clone)], check=True)
        for each in (tree, clone):
            self.at(each, '-c', 'core.fsmonitor=true', 'fsmonitor--daemon', 'start')
            self.addCleanup(lambda each=each: each.exists() and subprocess.run(['git', '-C', str(each), 'fsmonitor--daemon', 'stop'], capture_output=True))
        self.restart(ATLAS_TEST_AUTO_FREE_IN_USE_MS='500'); self.assert_freed(s)

    def test_large_files_git_wrote_in_a_failed_creation_are_not_work(self):
        body = b'large content\n' * 50; oid = hashlib.sha256(body).hexdigest(); store = self.repo / '.git/lfs/objects' / oid[:2] / oid[2:4]
        (self.repo / '.gitattributes').write_text('*.bin filter=lfs diff=lfs merge=lfs -text\n')
        (self.repo / 'a.bin').write_text(f'version https://git-lfs.github.com/spec/v1\noid sha256:{oid}\nsize {len(body)}\n')
        store.mkdir(parents=True); (store / oid).write_bytes(body)
        s = self.unfinished(lambda p: (p / 'a.bin').write_bytes(body)); self.restart(); self.assert_freed(s, state='failed')

    def test_a_creation_stopped_before_its_commit_was_written_goes(self):
        s = self.unfinished(lambda p: [subprocess.run(['rm', '-r', str(f)]) for f in p.iterdir() if f.name != '.git'])
        (self.repo / '.git/worktrees' / s['id'] / 'HEAD').write_text('0' * 40 + '\n'); self.restart(); self.assert_freed(s, state='failed')

    def test_folders_of_any_depth_go(self):
        self.exclude(); s = self.merged(self.ended('deep')); here = os.getcwd(); build = Path(s['workspace']) / 'build'; build.mkdir()
        os.chdir(build)
        try:
            for _ in range(130): os.mkdir('d' * 20); os.chdir('d' * 20)
            for _ in range(130): os.chmod('.', 0o555); os.chdir('..')
        finally: os.chdir(here)
        self.restart(); self.assert_freed(s)

    def test_a_freeing_cut_short_drops_another_repositorys_record_too(self):
        self.exclude(); other = self.root / 'other'; subprocess.run(['git', 'init', '-q', str(other)], check=True); self.at(other, 'commit', '-q', '--allow-empty', '-m', 'x')
        s = self.merged(self.ended('cut')); self.at(other, 'worktree', 'add', '-q', '--detach', str(Path(s['workspace']) / 'build/tree'))
        record = other / '.git/worktrees/tree'; self.cut_short(s, renamed=True)
        (self.directory / 'removing' / f'records-{s["id"]}').write_bytes(os.fsencode(record) + b'\0' + os.fsencode(other / '.git') + b'\0')
        self.restart(); self.assert_freed(s); self.assertFalse(record.exists()); self.assertTrue((other / '.git/HEAD').exists())


if __name__ == '__main__':
    unittest.main()
