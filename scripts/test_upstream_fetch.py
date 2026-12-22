#!/usr/bin/env python3
"""Noon fetches a project's upstream branch by itself while a pushed task isn't in it
yet, so a pull request merged on GitHub shows without a Fetch. Real runtime and Git;
a bare origin stands for GitHub, a second clone for its Merge button."""
import os

# Every pace of the background fetch (5 minutes, 15 s, …) shortened to this.
os.environ['ATLAS_TEST_UPSTREAM_FETCH_MS'] = '200'
import subprocess
import time
import unittest

import test_repository as repository


class UpstreamFetchTests(unittest.TestCase):
    for _name in ('setUp', 'tearDown', 'git', 'configure', 'ogit', 'bare', 'collaborator_pushes', 'task',
                  'operate', 'wait', 'hook', 'run_operation', 'status', 'locks', 'assertNoProcess'):
        locals()[_name] = repository.RepositoryTests.__dict__.get(_name) or getattr(repository.RepositoryTests, _name)
    del _name

    def pushed_task(self, push=True):
        command = 'echo work > work.txt && git add -A && git commit -qm Work'
        if push:  # Under a name of the agent's own, as `gh pr create` may.
            command += ' && git push -q origin HEAD:refs/heads/feature/work'
        session, workspace = self.task(command)
        self.assertEqual(session['exit_code'], 0, session)
        return session, workspace

    def merge_on_github(self):
        self.ogit('fetch', '-q', 'origin')
        self.ogit('merge', '-q', '--no-ff', '-m', 'Merge pull request #1', 'origin/feature/work')
        self.ogit('push', '-q', 'origin', 'HEAD:main')
        return self.ogit('rev-parse', 'HEAD')

    def git_locks(self):
        """Lock files Git left (Noon keeps two of its own there)."""
        return [name for name in self.locks() if not name.startswith('atlas-')]

    def tracking(self):
        return self.git('rev-parse', 'origin/main')

    def until(self, condition, what, seconds=10):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if condition():
                return
            time.sleep(.05)
        self.fail(what)

    def upload_pack(self, body):
        """What answers this repository's fetches; each one logged."""
        log = self.root / 'fetches'
        script = self.root / 'upload-pack'
        script.write_text(f'#!/bin/sh\necho x >> "{log}"\n{body}\n')
        script.chmod(0o755)
        self.git('config', 'remote.origin.uploadpack', str(script))
        return lambda: len(log.read_text().split()) if log.exists() else 0

    def test_a_pull_request_merged_on_github_shows_by_itself(self):
        session, _ = self.pushed_task()
        self.ogit('tag', 'v1')
        self.ogit('push', '-q', 'origin', 'v1', 'HEAD:refs/heads/unrelated')
        (self.repo / 'README.md').write_text('being edited\n')
        fetch_head = self.repo / '.git' / 'FETCH_HEAD'
        before = (self.git('rev-parse', 'main'), self.git('status', '--porcelain'), self.git('tag'),
                  fetch_head.exists())
        merged = self.merge_on_github()
        self.until(lambda: self.tracking() == merged, 'origin/main never moved')
        changes = self.client.call('session.changes', {'id': session['id']})
        upstream = changes['target_upstream']
        self.assertEqual((upstream['commit'], upstream['contains_own'], changes['ahead']), (merged, True, 1), changes)
        self.assertEqual((self.git('rev-parse', 'main'), self.git('status', '--porcelain'), self.git('tag'),
                          fetch_head.exists()), before)
        self.assertNotIn('origin/unrelated', self.git('branch', '-r'))
        self.assertEqual(self.git_locks(), [])
        self.assertIsNone(self.client.call('project.repository.operation', {'id': self.project}))
        # Nothing waits any more: a later commit there isn't fetched.
        time.sleep(1)
        self.collaborator_pushes()
        time.sleep(1.5)
        self.assertEqual(self.tracking(), merged)

    def test_a_branch_deleted_right_after_its_merge_is_still_awaited(self):
        """Push, merge and delete in one turn, before Noon first looks: the push seen
        in the workspace (Trace2) is all that says the task was pushed."""
        other = self.other
        self.configure(other)
        session, _ = self.task(
            'echo work > work.txt && git add -A && git commit -qm Work && git config noon.autoFetch false'
            ' && git push -q origin HEAD:refs/heads/feature/work'
            f' && git -C "{other}" pull -q --no-rebase --no-ff --no-edit origin feature/work'
            f' && git -C "{other}" push -q origin HEAD:main'
            ' && git push -q origin --delete feature/work')
        self.assertEqual(session['exit_code'], 0, session)
        merged = self.bare('rev-parse', 'main')
        self.assertNotIn('feature/work', self.git('branch', '-r'))
        self.assertNotEqual(self.tracking(), merged)
        self.git('config', '--unset', 'noon.autoFetch')
        self.until(lambda: self.tracking() == merged, 'origin/main never moved')

    def test_a_squash_merge_ends_the_wait(self):
        fetches = self.upload_pack('exec git-upload-pack "$@"')
        self.pushed_task()
        self.ogit('fetch', '-q', 'origin')
        self.ogit('merge', '-q', '--squash', 'origin/feature/work')
        self.ogit('commit', '-qm', 'Work (#1)')
        self.ogit('push', '-q', 'origin', 'HEAD:main')
        merged = self.ogit('rev-parse', 'HEAD')
        self.until(lambda: self.tracking() == merged, 'origin/main never moved')
        time.sleep(1)
        before = fetches()
        time.sleep(1.5)
        self.assertEqual(fetches(), before)

    def test_only_the_tracking_ref_moves_and_no_hook_runs(self):
        self.pushed_task()
        self.git('config', 'noon.autoFetch', 'never')
        self.git('branch', 'mirror')
        mirror = self.git('rev-parse', 'mirror')
        self.git('config', '--add', 'remote.origin.fetch', '+refs/heads/main:refs/heads/mirror')
        self.hook('reference-transaction', f'echo ran >> "{self.root}/hook-ran"')
        merged = self.merge_on_github()
        time.sleep(1)
        self.assertNotEqual(self.tracking(), merged)
        (self.root / 'hook-ran').unlink(missing_ok=True)
        self.git('config', '--unset', 'noon.autoFetch')
        self.until(lambda: self.tracking() == merged, 'origin/main never moved')
        self.assertEqual(self.git('rev-parse', 'mirror'), mirror)
        self.assertFalse((self.root / 'hook-ran').exists())

    def test_nothing_is_fetched_without_a_pushed_task_or_when_turned_off(self):
        fetches = self.upload_pack('exec git-upload-pack "$@"')
        self.pushed_task(push=False)
        time.sleep(1.5)
        self.assertEqual(fetches(), 0)
        self.git('config', 'noon.autoFetch', 'false')
        self.pushed_task()
        time.sleep(1.5)
        self.assertEqual(fetches(), 0)
        self.git('config', '--unset', 'noon.autoFetch')
        self.until(fetches, 'never fetched once turned on')

    def test_failures_wait_longer_each_time(self):
        fetches = self.upload_pack('exit 1')
        self.pushed_task()
        self.until(fetches, 'never tried')
        time.sleep(5)
        # 0.4, 0.8, 1.6, 3.2 s apart; at 0.2 s apart there would be about 20.
        self.assertIn(fetches(), range(3, 6))

    def test_the_users_own_fetch_goes_first(self):
        hang = self.root / 'hang'
        hang.write_text('')
        fetches = self.upload_pack(f'if [ -e "{hang}" ]; then exec sleep 547; fi\nexec git-upload-pack "$@"')
        self.pushed_task()
        self.until(fetches, 'never tried')
        merged = self.merge_on_github()
        hang.unlink()
        started = time.monotonic()
        record = self.run_operation('fetch')
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertLess(time.monotonic() - started, 10)
        self.assertEqual(self.tracking(), merged)
        self.assertNoProcess('sleep 547')

    def test_shutdown_stops_a_fetch(self):
        fetches = self.upload_pack('exec sleep 548')
        self.pushed_task()
        self.until(fetches, 'never tried')
        started = time.monotonic()
        self.client.call('shutdown', timeout=20)
        self.assertLess(time.monotonic() - started, 10)
        self.assertNoProcess('sleep 548')
        self.assertEqual(self.git_locks(), [])


if __name__ == '__main__':
    unittest.main()
