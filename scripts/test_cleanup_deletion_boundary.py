#!/usr/bin/env python3
"""Disposable reproductions of cleanup hazards; no Atlas deletion API is exposed.

These are counterexamples to proposed mechanisms, not acceptance tests proving
that production cleanup is safe. All repositories and writes are private.
"""
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import unittest


class DeletionBoundaryTests(unittest.TestCase):
    def setUp(self):
        fixtures = Path(__file__).resolve().parents[1] / "build/test-fixtures"
        fixtures.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(prefix="cleanup-boundary-", dir=fixtures)
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.repo = self.root / "source"
        self.repo.mkdir()
        self.workspace = self.root / "workspace"
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null",
                        GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0")
        self.git(self.repo, "init", "-q", "-b", "main")
        self.git(self.repo, "config", "user.name", "Atlas Fixture")
        self.git(self.repo, "config", "user.email", "fixture@example.invalid")
        (self.repo / "tracked.txt").write_bytes(b"committed fixture\n")
        (self.repo / ".gitignore").write_bytes(b"ignored-result\n.DS_Store\n")
        (self.repo / ".gitattributes").write_bytes(b"tracked.txt !filter\n")
        self.git(self.repo, "add", ".")
        self.git(self.repo, "commit", "-qm", "fixture")
        self.head = self.git(self.repo, "rev-parse", "HEAD").stdout.strip()
        self.git(self.repo, "worktree", "add", "-q", "-b", "fixture", str(self.workspace))

    def git(self, path, *args, check=True):
        return subprocess.run(
            ["/usr/bin/git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
             "-C", str(path), *args], env=self.env, capture_output=True,
            check=check, timeout=15)

    def source_preserved(self):
        self.assertEqual((self.repo / "tracked.txt").read_bytes(), b"committed fixture\n")
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD").stdout.strip(), self.head)
        self.assertEqual(self.git(self.repo, "rev-parse", "refs/heads/fixture").stdout.strip(), self.head)

    def test_clean_positive_normal_git_removal_preserves_source_and_branch(self):
        self.git(self.repo, "worktree", "remove", str(self.workspace))
        self.assertFalse(self.workspace.exists())
        self.source_preserved()

    def test_normal_git_removal_deletes_ignored_files_saved_after_clean_preview(self):
        self.assertEqual(self.git(self.workspace, "status", "--porcelain").stdout, b"")
        for name in ("ignored-result", ".DS_Store"):
            (self.workspace / name).write_bytes(b"new unsaved fixture data\n")
        self.assertEqual(self.git(self.workspace, "status", "--porcelain").stdout, b"")
        self.git(self.repo, "worktree", "remove", str(self.workspace))
        self.assertFalse(self.workspace.exists())
        self.source_preserved()

    def test_normal_git_removal_executes_filter_added_after_raw_content_check(self):
        self.assertEqual(self.git(self.workspace, "hash-object", "--no-filters", "tracked.txt").stdout,
                         self.git(self.repo, "rev-parse", "HEAD:tracked.txt").stdout)
        marker = self.root / "filter-ran"
        helper = self.root / "filter.py"
        helper.write_text("import pathlib,sys\npathlib.Path(sys.argv[1]).write_text('ran')\n"
                          "sys.stdout.buffer.write(sys.stdin.buffer.read())\n")
        command = " ".join(shlex.quote(str(p)) for p in (sys.executable, helper, marker))
        self.git(self.repo, "config", "filter.fixture.clean", command)
        (self.workspace / ".gitattributes").write_bytes(b"tracked.txt filter=fixture\n")
        result = self.git(self.repo, "worktree", "remove", str(self.workspace), check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(marker.read_text(), "ran")
        self.assertEqual((self.workspace / "tracked.txt").read_bytes(), b"committed fixture\n")
        self.source_preserved()

    def test_directory_rename_does_not_exclude_existing_open_file_writer(self):
        # A private staging directory solves pathname replacement, but does not
        # revoke open handles held by another editor/process. A final clean
        # check followed by unlink still has a check-to-effect interval.
        original = self.workspace / "tracked.txt"
        with original.open("r+b") as writer:
            staged = self.root / "private-staging"
            self.workspace.rename(staged)
            candidate = staged / "tracked.txt"
            checked = candidate.stat()
            self.assertEqual(candidate.read_bytes(), b"committed fixture\n")
            writer.seek(0)
            writer.write(b"later editor save\n")
            writer.truncate()
            writer.flush()
            os.fsync(writer.fileno())
            self.assertEqual(candidate.stat().st_ino, checked.st_ino)
            self.assertEqual(candidate.read_bytes(), b"later editor save\n")
            candidate.unlink()
            writer.seek(0)
            self.assertEqual(writer.read(), b"later editor save\n")
            self.assertFalse(candidate.exists())
        self.source_preserved()


if __name__ == "__main__":
    unittest.main(verbosity=2)
