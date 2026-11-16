#!/usr/bin/env python3
"""PL12: a task's branch pushed under a readable name (`session.branch.push`) and where
its work stands (`session.branch.status`), against a local bare "origin". Never forced:
a remote branch with other commits refuses it; a pre-push hook's refusal stands; a
commit made after the sheet never goes. "Its changes are in origin/main" holds after a
plain, squash or rebase merge, and not after a partial cherry-pick. Disposable
repositories and private runtime data only."""
from pathlib import Path
import subprocess
import time
import unittest
import uuid

import test_repository as repository
import test_runtime as runtime


class BranchPushTests(unittest.TestCase):
    setUp = repository.RepositoryTests.setUp
    tearDown = repository.RepositoryTests.tearDown
    git = repository.RepositoryTests.git
    login_runtime = repository.RepositoryTests.login_runtime
    FINDER_PATH = repository.RepositoryTests.FINDER_PATH
    configure = staticmethod(repository.RepositoryTests.configure)
    ogit = repository.RepositoryTests.ogit
    bare = repository.RepositoryTests.bare
    hook = repository.RepositoryTests.hook
    wait = repository.RepositoryTests.wait

    def task(self):
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='Fix the login bug',
                                               provider='Shell', program='/bin/sh', args=['-c', 'true']))
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            state = next(s for s in self.client.call('snapshot')['sessions'] if s['id'] == identity)
            if state['state'] == 'exited' and state.get('base_commit'):
                return state, Path(state['workspace'])
            time.sleep(.05)
        self.fail('task did not start')

    def wgit(self, workspace, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(workspace), *args], stderr=subprocess.STDOUT).decode().strip()

    def commit(self, workspace, name, text=None):
        (workspace / name).write_text(text or f'{name}\n')
        self.wgit(workspace, 'add', name)
        self.wgit(workspace, 'commit', '-qm', f'task: {name}')
        return self.wgit(workspace, 'rev-parse', 'HEAD')

    def push(self, session, head, branch='noon/fix-the-login-bug-ab12', confirmed=True):
        return self.client.call('session.branch.push', dict(id=session['id'], remote='origin', branch=branch,
                                                            expected_head=head, confirmed=confirmed), timeout=40)

    def status(self, session):
        return self.client.call('session.branch.status', {'id': session['id']}, timeout=40)

    def test_a_readable_name_is_created_then_new_commits_follow(self):
        self.assertIn('branch_push_v1', self.client.call('hello')['capabilities'])
        session, workspace = self.task()
        head = self.commit(workspace, 'fix.txt')
        before = self.status(session)
        self.assertEqual((before['head'], before['remote'], before['remote_url']), (head, 'origin', str(self.origin)))
        self.assertNotIn('pushed', before)
        reply = self.push(session, head)
        self.assertEqual(reply['result'], 'started', reply)
        record = self.wait()
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertEqual(record['command'], f'git push origin {head}:refs/heads/noon/fix-the-login-bug-ab12')
        self.assertEqual(self.bare('rev-parse', 'refs/heads/noon/fix-the-login-bug-ab12'), head)
        self.assertEqual(self.bare('tag'), '', 'no tags')
        stored = next(s for s in self.client.call('snapshot')['sessions'] if s['id'] == session['id'])
        self.assertEqual(stored['push_target'], {'remote': 'origin', 'branch': 'noon/fix-the-login-bug-ab12'})
        status = self.status(session)
        self.assertEqual((status['branch'], status['pushed'], status['ahead']), ('noon/fix-the-login-bug-ab12', head, 0))
        # Two new commits, then pushed again.
        self.commit(workspace, 'more.txt')
        later = self.commit(workspace, 'last.txt')
        self.assertEqual(self.status(session)['ahead'], 2)
        self.assertEqual(self.push(session, later)['result'], 'started')
        self.assertEqual(self.wait()['state'], 'succeeded')
        self.assertEqual(self.bare('rev-parse', 'refs/heads/noon/fix-the-login-bug-ab12'), later)

    def test_a_diverged_remote_a_hook_a_moved_commit_and_no_confirmation_are_refused(self):
        session, workspace = self.task()
        head = self.commit(workspace, 'fix.txt')
        # Not confirmed: nothing runs.
        self.assertEqual(self.push(session, head, confirmed=False)['reason'], 'not_confirmed')
        # A commit made after the sheet never goes: the commit shown is checked.
        later = self.commit(workspace, 'after.txt')
        self.assertEqual(self.push(session, head)['reason'], 'moved')
        # Someone else's commits on the remote branch: refused, never forced.
        self.ogit('switch', '-q', '-c', 'noon/fix-the-login-bug-ab12')
        (self.other / 'theirs.txt').write_text('theirs\n')
        self.ogit('add', '-A'); self.ogit('commit', '-qm', 'theirs')
        self.ogit('push', '-q', 'origin', 'noon/fix-the-login-bug-ab12')
        theirs = self.bare('rev-parse', 'refs/heads/noon/fix-the-login-bug-ab12')
        self.git('fetch', '-q', 'origin')
        self.assertEqual(self.push(session, later)['result'], 'started')
        record = self.wait()
        self.assertEqual((record['state'], record['reason']), ('failed', 'rejected'), record)
        self.assertEqual(self.bare('rev-parse', 'refs/heads/noon/fix-the-login-bug-ab12'), theirs)
        # A pre-push hook that refuses stands.
        # The hook runs in the task's workspace: it sees the pushed commit's files.
        self.hook('pre-push', 'test -f after.txt && echo "no pushing today" >&2; exit 1')
        self.assertEqual(self.push(session, later, branch='noon/other-name')['result'], 'started')
        record = self.wait()
        self.assertEqual(record['state'], 'failed', record)
        # A push that failed records nothing new on the task; the record says it was a task's.
        stored = next(s for s in self.client.call('snapshot')['sessions'] if s['id'] == session['id'])
        self.assertNotIn('push_target', stored)
        self.assertEqual(record['task']['branch'], 'noon/other-name')
        self.assertIn('no pushing today', record.get('output') or self.client.call('project.repository.operation', {'id': self.project}).get('output', ''))
        self.assertNotIn('noon/other-name', self.bare('for-each-ref', '--format=%(refname)'))
        # A name Git refuses.
        (self.hooks / 'pre-push').unlink()
        reply = self.push(session, later, branch='noon/bad..name')
        self.assertEqual(reply['reason'], 'bad_name', reply)

    def contained_after(self, merge):
        """The task's two commits merged into origin/main by `merge` in the other clone."""
        session, workspace = self.task()
        case = uuid.uuid4().hex[:6]
        first = self.commit(workspace, f'one-{case}.txt')
        second = self.commit(workspace, f'two-{case}.txt')
        self.assertEqual(self.push(session, second, branch=f'noon/case-{uuid.uuid4().hex[:4]}')['result'], 'started')
        self.assertEqual(self.wait()['state'], 'succeeded')
        self.ogit('fetch', '-q', 'origin')
        self.ogit('switch', '-q', 'main')
        merge(first, second)
        self.ogit('push', '-q', 'origin', 'main')
        self.git('fetch', '-q', 'origin')
        return self.status(session)

    def test_its_changes_are_in_origin_main_after_plain_squash_and_rebase_merges_not_a_partial_pick(self):
        plain = self.contained_after(lambda first, second: self.ogit('merge', '-q', '--no-ff', '-m', 'merge', second))
        self.assertEqual((plain['base'], plain['contained']), ('origin/main', True), plain)
        squash = self.contained_after(lambda first, second: (self.ogit('merge', '-q', '--squash', second),
                                                             self.ogit('commit', '-qm', 'squashed')))
        self.assertTrue(squash['contained'], squash)
        rebased = self.contained_after(lambda first, second: self.ogit('cherry-pick', f'{first}~1..{second}'))
        self.assertTrue(rebased['contained'], rebased)
        partial = self.contained_after(lambda first, second: self.ogit('cherry-pick', first))
        self.assertFalse(partial['contained'], partial)


if __name__ == '__main__':
    unittest.main()
