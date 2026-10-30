#!/usr/bin/env python3
"""GP3: the project's own repository: status, and fetch, pull, push and switch
as the user's Git. Disposable repositories, a local bare "origin" and private
runtime data only; nothing reaches the network (a refused port and a local
HTTP server stand in for remotes needing credentials).
"""
import http.server
import json
import os
import signal
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import unittest
import uuid

import test_runtime as runtime

QUIET = ['-c', 'core.hooksPath=/dev/null', '-c', 'commit.gpgsign=false',
         '-c', 'user.email=other@example.invalid', '-c', 'user.name=Other']


class RepositoryTests(unittest.TestCase):
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    login_runtime = runtime.RuntimeTests.login_runtime
    FINDER_PATH = runtime.RuntimeTests.FINDER_PATH

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-gp3-')
        self.root = Path(self.temp.name).resolve()
        self.origin = self.root / 'origin.git'
        subprocess.run(['/usr/bin/git', 'init', '-q', '--bare', '-b', 'main', str(self.origin)], check=True)
        self.repo = self.root / 'project with spaces'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'main')
        self.configure(self.repo)
        self.hooks = self.root / 'hooks'
        self.hooks.mkdir()
        self.git('config', 'core.hooksPath', str(self.hooks))
        (self.repo / 'README.md').write_text('fixture\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.git('remote', 'add', 'origin', str(self.origin))
        self.git('push', '-q', '-u', 'origin', 'main')
        self.other = self.root / 'other'
        subprocess.run(['/usr/bin/git', 'clone', '-q', str(self.origin), str(self.other)], check=True)
        self.directory = self.root / 'state'
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        self.project = self.client.call('project.add', {'path': str(self.repo)})['id']

    # Helpers

    @staticmethod
    def configure(repo):
        for key, value in [('user.email', 'atlas-tests@example.invalid'), ('user.name', 'Atlas Tests'),
                           ('commit.gpgsign', 'false'), ('tag.gpgsign', 'false')]:
            subprocess.run(['/usr/bin/git', '-C', str(repo), 'config', key, value], check=True)

    def ogit(self, *args):
        """Git in the other clone, which plays a collaborator."""
        return subprocess.check_output(['/usr/bin/git', *QUIET, '-C', str(self.other), *args],
                                       stderr=subprocess.STDOUT).decode().strip()

    def bare(self, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(self.origin), *args],
                                       stderr=subprocess.STDOUT).decode().strip()

    def collaborator_pushes(self, name='theirs.txt'):
        self.ogit('pull', '-q', '--ff-only')
        (self.other / name).write_text('from the other clone\n')
        self.ogit('add', '-A')
        self.ogit('commit', '-qm', f'Add {name}')
        self.ogit('push', '-q', 'origin', 'HEAD:main')
        return self.ogit('rev-parse', 'HEAD')

    def local_commit(self, name='mine.txt'):
        (self.repo / name).write_text('local\n')
        self.git('add', '-A')
        self.git('commit', '-qm', f'Add {name}')
        return self.git('rev-parse', 'HEAD')

    def hook(self, name, body):
        path = self.hooks / name
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def status(self, client=None, project=None):
        return (client or self.client).call('project.repository.status', {'id': project or self.project})

    def operate(self, operation, client=None, project=None, **params):
        return (client or self.client).call('project.repository.operate',
                                            dict(id=project or self.project, operation=operation, **params),
                                            timeout=40)

    def wait(self, client=None, project=None, seconds=40):
        client = client or self.client
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            record = client.call('project.repository.operation', {'id': project or self.project})
            if record is not None and record['state'] not in ('running', 'running_detached'):
                return record
            time.sleep(.05)
        self.fail(f'operation still running: {record}')

    def run_operation(self, operation, client=None, project=None, **params):
        reply = self.operate(operation, client=client, project=project, **params)
        self.assertEqual(reply['result'], 'started', reply)
        record = self.wait(client=client, project=project)
        self.assertEqual(record['operation_id'], reply['operation_id'])
        return record

    def task(self, command='true'):
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='GP3 fixture',
                                               provider='Shell', program='/bin/sh', args=['-c', command]))
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            state = next(s for s in self.client.call('snapshot')['sessions'] if s['id'] == identity)
            if state['state'] == 'exited' and state.get('base_commit'):
                return state, Path(state['workspace'])
            time.sleep(.04)
        self.fail(f'task did not start: {state}')

    def locks(self):
        common = Path(self.git('rev-parse', '--path-format=absolute', '--git-common-dir'))
        return sorted(str(p.relative_to(common)) for p in common.rglob('*.lock'))

    def assertNoProcess(self, pattern):
        time.sleep(.2)
        self.assertEqual(subprocess.run(['/usr/bin/pgrep', '-f', pattern], capture_output=True).stdout, b'',
                         f'{pattern} was stopped')

    # Tests

    def test_capabilities_and_status_fields(self):
        capabilities = self.client.call('hello')['capabilities']
        self.assertIn('repository_panel_v1', capabilities)
        self.assertIn('repository_operations_v1', capabilities)
        self.assertIn('repository_operations_v2', capabilities)
        self.assertIsNone(self.client.call('project.repository.operation', {'id': self.project}))
        status = self.status()
        head = self.git('rev-parse', 'HEAD')
        self.assertEqual((status['head'], status['branch'], status['detached']), (head, 'main', False))
        self.assertEqual(status['upstream'], {'remote': 'origin', 'branch': 'main', 'ref': 'origin/main',
                                              'ahead': 0, 'behind': 0, 'gone': False})
        self.assertEqual(status['remotes'], [{'name': 'origin', 'url': str(self.origin)}])
        self.assertEqual(status['dirty'], {'staged': 0, 'unstaged': 0, 'unmerged': 0, 'untracked': 0,
                                           'untracked_truncated': False})
        self.assertEqual([c['subject'] for c in status['commits']], ['fixture'])
        commit = status['commits'][0]
        self.assertEqual((commit['sha'], commit['author'], commit['parents']), (head, 'Atlas Tests', []))
        self.assertIn('HEAD -> main', commit['refs'])
        self.assertIn('origin/main', commit['refs'])
        self.assertEqual(status['branches'], [{'name': 'main', 'sha': head, 'upstream': 'origin/main',
                                               'upstream_gone': False, 'ahead': 0, 'behind': 0, 'current': True,
                                               'checked_out_at': str(self.repo), 'task_id': None}])
        self.assertEqual((status['remote_branches'], status['branches_truncated'], status['operation']), (1, False, None))
        self.assertIsNone(status['last_fetch'])
        self.assertLessEqual(abs(status['observed_at'] / 1000 - time.time()), 30)
        # Ahead and behind: a local commit, and one the collaborator pushed (after a fetch).
        self.collaborator_pushes()
        self.local_commit()
        status = self.status()
        self.assertEqual((status['upstream']['ahead'], status['upstream']['behind']), (1, 0))
        self.assertEqual(self.run_operation('fetch')['state'], 'succeeded')
        status = self.status()
        self.assertEqual((status['upstream']['ahead'], status['upstream']['behind']), (1, 1))
        self.assertEqual((status['branches'][0]['ahead'], status['branches'][0]['behind']), (1, 1))
        self.assertIsNotNone(status['last_fetch'])
        self.assertEqual(status['operation']['operation'], 'fetch')
        self.assertNotIn('output', status['operation'])
        # The working tree's counts.
        (self.repo / 'README.md').write_text('staged\n')
        self.git('add', 'README.md')
        (self.repo / 'mine.txt').write_text('unstaged\n')
        (self.repo / 'new.txt').write_text('untracked\n')
        (self.repo / 'other new.txt').write_text('untracked\n')
        self.assertEqual(self.status()['dirty'], {'staged': 1, 'unstaged': 1, 'unmerged': 0, 'untracked': 2,
                                                  'untracked_truncated': False})
        # Remote URLs never show credentials, queries or fragments.
        self.git('remote', 'add', 'creds', 'https://user:token@example.com/x.git?y=1#z')
        remotes = self.status()['remotes']
        self.assertEqual(remotes[1], {'name': 'creds', 'url': 'https://example.com/x.git'})
        self.assertNotIn('token', json.dumps(self.status()))
        # Detached: no branch.
        self.git('checkout', '-q', '--detach')
        status = self.status()
        self.assertEqual((status['branch'], status['detached'], status['upstream']), (None, True, None))

    def test_task_branches_name_their_task_and_worktree(self):
        session, workspace = self.task()
        self.git('branch', 'atlas/not-a-task')
        branches = {b['name']: b for b in self.status()['branches']}
        task = branches[session['branch']]
        self.assertEqual(task['task_id'], session['id'])
        self.assertEqual(os.path.realpath(task['checked_out_at']), os.path.realpath(workspace))
        self.assertFalse(task['current'])
        self.assertIsNone(branches['atlas/not-a-task']['task_id'])
        self.assertIsNone(branches['atlas/not-a-task']['checked_out_at'])

    def test_fetch_then_pull_fast_forwards(self):
        before = self.git('rev-parse', 'HEAD')
        theirs = self.collaborator_pushes()
        fetched = self.run_operation('fetch')
        self.assertEqual(fetched['state'], 'succeeded', fetched)
        self.assertEqual(fetched['command'], 'git fetch --prune origin')
        self.assertEqual(fetched['changed'], {'head_before': before, 'head_after': before,
                                              'upstream_before': before, 'upstream_after': theirs})
        self.assertIn('$ git fetch --prune origin', fetched['output'])
        self.assertEqual(fetched['exit_code'], 0)
        self.assertEqual(self.git('rev-parse', 'HEAD'), before, 'fetch never moves HEAD')
        self.assertEqual(self.status()['upstream']['behind'], 1)
        pulled = self.run_operation('pull')
        self.assertEqual(pulled['state'], 'succeeded', pulled)
        self.assertEqual(pulled['command'], 'git fetch --prune origin && git merge --ff-only origin/main')
        self.assertEqual((pulled['changed']['head_before'], pulled['changed']['head_after']), (before, theirs))
        self.assertEqual(self.git('rev-parse', 'HEAD'), theirs)
        self.assertEqual((self.repo / 'theirs.txt').read_text(), 'from the other clone\n')
        self.assertEqual(self.git('status', '--porcelain'), '')
        # Nothing new: still succeeds, changes nothing.
        again = self.run_operation('pull')
        self.assertEqual((again['state'], again['changed']['head_after']), ('succeeded', theirs))
        self.assertIsNotNone(again['finished_at'])

    def test_pull_refused_when_dirty_or_detached_and_never_merges_diverged_work(self):
        self.collaborator_pushes()
        (self.repo / 'README.md').write_text('uncommitted\n')
        reply = self.operate('pull')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'dirty'), reply)
        record = self.client.call('project.repository.operation', {'id': self.project})
        self.assertEqual((record['state'], record['reason']), ('refused', 'dirty'))
        self.git('checkout', '-q', 'README.md')
        # Diverged: Noon only fast-forwards, whatever pull.rebase says.
        mine = self.local_commit()
        # Untracked files are allowed (Git refuses itself if one would be overwritten).
        (self.repo / 'scratch.txt').write_text('untracked\n')
        for rebase in ('false', 'true', 'merges'):
            self.git('config', 'pull.rebase', rebase)
            self.git('config', 'pull.ff', 'true')
            record = self.run_operation('pull')
            self.assertEqual((record['state'], record['reason']), ('failed', 'diverged'), record)
            self.assertEqual(self.git('rev-parse', 'HEAD'), mine, 'HEAD unchanged')
            self.assertEqual(self.git('rev-list', '--count', 'HEAD'), '2', 'no merge or rebase commit')
            self.assertEqual(self.git('status', '--porcelain'), '?? scratch.txt')
        self.git('checkout', '-q', '--detach')
        reply = self.operate('pull')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'detached'), reply)
        self.git('switch', '-q', '-c', 'lonely')
        reply = self.operate('pull')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'no_upstream'), reply)

    def test_pull_stops_when_an_untracked_file_would_be_overwritten(self):
        self.collaborator_pushes('clash.txt')
        (self.repo / 'clash.txt').write_text('my untracked work\n')
        head = self.git('rev-parse', 'HEAD')
        record = self.run_operation('pull')
        self.assertEqual((record['state'], record['reason'], record['paths']),
                         ('refused', 'would_overwrite', ['clash.txt']), record)
        self.assertEqual(self.git('rev-parse', 'HEAD'), head)
        self.assertEqual((self.repo / 'clash.txt').read_text(), 'my untracked work\n')

    def make_clashing_commit(self, repo, run):
        (repo / '.env').write_text('FROM_UPSTREAM=1\n')
        (repo / 'build').write_text('a tracked file named build\n')
        (repo / 'cache').mkdir(exist_ok=True)
        (repo / 'cache' / '.ENV').write_text('upstream\n')
        run('add', '-f', '.env', 'build', 'cache/.ENV')
        run('commit', '-qm', 'Force-add ignored paths')

    def write_ignored_work(self):
        (self.repo / '.gitignore').write_text('.env\nbuild/\ncache/\n')
        self.git('add', '.gitignore')
        self.git('commit', '-qm', 'Ignore local files')
        (self.repo / '.env').write_text('MY_SECRET=keepme\n')
        (self.repo / 'build').mkdir()
        (self.repo / 'build' / 'out.bin').write_text('build output\n')
        (self.repo / 'cache').mkdir()
        (self.repo / 'cache' / '.env').write_text('lower-case local\n')

    def assertIgnoredWorkKept(self, head):
        self.assertEqual(self.git('rev-parse', 'HEAD'), head)
        self.assertEqual((self.repo / '.env').read_text(), 'MY_SECRET=keepme\n')
        self.assertEqual((self.repo / 'build' / 'out.bin').read_text(), 'build output\n')
        self.assertIn('.env', os.listdir(self.repo / 'cache'))
        self.assertEqual((self.repo / 'cache' / '.env').read_text(), 'lower-case local\n')

    def test_pull_and_switch_never_overwrite_ignored_files(self):
        self.write_ignored_work()
        self.git('push', '-q', 'origin', 'main')
        # Pull: the collaborator force-adds the paths the project ignores.
        self.ogit('pull', '-q', '--ff-only')
        self.make_clashing_commit(self.other, self.ogit)
        self.ogit('push', '-q', 'origin', 'HEAD:main')
        head = self.git('rev-parse', 'HEAD')
        record = self.run_operation('pull')
        self.assertEqual((record['state'], record['reason']), ('refused', 'would_overwrite'), record)
        self.assertEqual(sorted(record['paths']), ['.env', 'build', 'cache/.ENV'], record)
        self.assertIn('.env', record['detail'])
        self.assertIgnoredWorkKept(head)
        # Switch: a local branch that tracks the same paths.
        self.git('switch', '-q', '-c', 'tracks-ignored')
        (self.repo / '.env').rename(self.root / 'env-aside')
        (self.repo / 'build').rename(self.root / 'build-aside')
        (self.repo / 'cache' / '.env').rename(self.root / 'cache-aside')
        self.make_clashing_commit(self.repo, self.git)
        self.git('switch', '-q', 'main')
        (self.root / 'env-aside').rename(self.repo / '.env')
        (self.root / 'build-aside').rename(self.repo / 'build')
        (self.repo / 'cache').mkdir(exist_ok=True)
        (self.root / 'cache-aside').rename(self.repo / 'cache' / '.env')
        reply = self.operate('switch', branch='tracks-ignored', confirmed=True)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'would_overwrite'), reply)
        self.assertEqual(sorted(reply['paths']), ['.env', 'build', 'cache/.ENV'], reply)
        record = self.client.call('project.repository.operation', {'id': self.project})
        self.assertEqual((record['state'], sorted(record['paths'])), ('refused', ['.env', 'build', 'cache/.ENV']))
        self.assertIgnoredWorkKept(head)

    def test_push_needs_confirmation_sets_upstream_and_never_forces(self):
        reply = self.operate('push')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'not_confirmed'), reply)
        self.assertIn('force', self.client.call('project.repository.operate', dict(
            id=self.project, operation='push', confirmed=True, force=True), error=True))
        # A new branch: pushed with an upstream.
        self.git('switch', '-q', '-c', 'feature')
        feature = self.local_commit('feature.txt')
        record = self.run_operation('push', confirmed=True)
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertEqual(record['command'], 'git push --set-upstream origin feature')
        self.assertEqual(self.bare('rev-parse', 'refs/heads/feature'), feature)
        self.assertEqual(self.git('rev-parse', '--abbrev-ref', 'feature@{upstream}'), 'origin/feature')
        self.assertEqual((record['changed']['upstream_before'], record['changed']['upstream_after']), (None, feature))
        # With an upstream: pushes HEAD to it.
        more = self.local_commit('more.txt')
        record = self.run_operation('push', confirmed=True)
        self.assertEqual((record['state'], record['command']), ('succeeded', 'git push origin refs/heads/feature:refs/heads/feature'))
        self.assertEqual(self.bare('rev-parse', 'refs/heads/feature'), more)
        self.assertEqual(self.status()['upstream']['ahead'], 0)
        # Behind the remote: rejected, never forced; the remote keeps its commit.
        self.git('switch', '-q', 'main')
        theirs = self.collaborator_pushes()
        self.local_commit('diverging.txt')
        record = self.run_operation('push', confirmed=True)
        self.assertEqual((record['state'], record['reason']), ('failed', 'rejected'), record)
        self.assertIn('rejected', record['output'])
        self.assertIn('never force', record['detail'])
        self.assertNotEqual(record['exit_code'], 0)
        self.assertEqual(self.bare('rev-parse', 'refs/heads/main'), theirs)
        # Tags aren't pushed with the branch.
        self.git('config', 'push.followTags', 'true')
        self.git('switch', '-q', 'feature')
        self.git('tag', '-a', '-m', 'v1', 'v1')
        self.local_commit('tagged.txt')
        self.assertEqual(self.run_operation('push', confirmed=True)['state'], 'succeeded')
        self.assertEqual(self.bare('tag'), '')
        # A pre-push hook runs (the user's Git) and can refuse.
        self.hook('pre-push', 'echo "pre-push says no" >&2; exit 1')
        self.local_commit('hooked.txt')
        record = self.run_operation('push', confirmed=True)
        self.assertEqual(record['state'], 'failed', record)
        self.assertIn('pre-push says no', record['output'])

    def confirmed(self):
        """What a confirmation showing the current status would send (v2)."""
        status = self.status()
        return dict(expected_branch=status['branch'], expected_head=status['head'],
                    expected_upstream=(status['upstream'] or {}).get('ref') or '')

    def test_push_and_pull_are_bound_to_what_was_confirmed(self):
        main = self.local_commit('confirmed.txt')
        origin_main = self.bare('rev-parse', 'refs/heads/main')
        shown = self.confirmed()
        self.assertEqual(shown, dict(expected_branch='main', expected_head=main, expected_upstream='origin/main'))
        # Another branch checked out in Terminal after the sheet opened: refused,
        # nothing pushed (that branch isn't published either).
        self.git('switch', '-q', '-c', 'experiment')
        self.local_commit('experiment.txt')
        reply = self.operate('push', confirmed=True, **shown)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'branch_changed'), reply)
        self.assertIn('experiment', reply['detail'])
        self.assertEqual(self.bare('rev-parse', 'refs/heads/main'), origin_main)
        self.assertNotIn('experiment', self.bare('for-each-ref', '--format=%(refname)'))
        self.assertEqual(self.client.call('project.repository.operation', {'id': self.project})['state'], 'refused')
        # A commit added to the branch after the confirmation: refused, nothing pushed.
        self.git('switch', '-q', 'main')
        later = self.local_commit('later.txt')
        reply = self.operate('push', confirmed=True, **shown)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'head_moved'), reply)
        self.assertEqual(self.bare('rev-parse', 'refs/heads/main'), origin_main)
        reply = self.operate('pull', **shown)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'head_moved'), reply)
        # Another upstream than the one shown.
        reply = self.operate('push', confirmed=True, **dict(self.confirmed(), expected_upstream='fork/main'))
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'upstream_changed'), reply)
        # Confirmed as it is: exactly that commit goes, even if the branch moves
        # while the push runs (a pre-push hook commits on it).
        shown = self.confirmed()
        self.assertEqual(shown['expected_head'], later)
        self.hook('pre-push', f'git -C "{self.repo}" -c core.hooksPath=/dev/null commit -q --allow-empty -m during-push')
        record = self.run_operation('push', confirmed=True, **shown)
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertEqual(record['command'], f'git push origin {later}:refs/heads/main')
        self.assertEqual(self.bare('rev-parse', 'refs/heads/main'), later, 'the confirmed commit, not the later one')
        self.assertNotEqual(self.git('rev-parse', 'main'), later)
        self.hook('pre-push', 'exit 0')
        # Publishing a new branch by its commit still sets the upstream.
        self.git('switch', '-q', '-c', 'feature')
        feature = self.local_commit('feature.txt')
        shown = self.confirmed()
        self.assertEqual(shown['expected_upstream'], '')
        record = self.run_operation('push', confirmed=True, **shown)
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertEqual(self.bare('rev-parse', 'refs/heads/feature'), feature)
        self.assertEqual(self.git('rev-parse', '--abbrev-ref', 'feature@{upstream}'), 'origin/feature')
        self.assertIsNone(record['reason'], record)
        # A pull confirmed as it is runs.
        self.git('switch', '-q', 'main')
        theirs_parent = self.git('rev-parse', 'main')
        self.ogit('fetch', '-q')
        self.ogit('reset', '-q', '--hard', theirs_parent)
        (self.other / 'theirs.txt').write_text('theirs\n')
        self.ogit('add', '-A'); self.ogit('commit', '-qm', 'theirs')
        self.ogit('push', '-q', '-f', 'origin', 'HEAD:main')
        theirs = self.ogit('rev-parse', 'HEAD')
        record = self.run_operation('pull', **self.confirmed())
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertEqual(self.git('rev-parse', 'HEAD'), theirs)
        # Malformed expectations are errors, and fetch takes none.
        self.assertIn('expected', self.client.call('project.repository.operate', dict(
            id=self.project, operation='fetch', expected_branch='main'), error=True))
        self.assertIn('commit id', self.client.call('project.repository.operate', dict(
            id=self.project, operation='push', confirmed=True, expected_head='abc'), error=True))

    def test_switch_only_to_free_local_branches(self):
        self.git('branch', 'topic')
        reply = self.operate('switch', branch='topic')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'not_confirmed'), reply)
        record = self.run_operation('switch', branch='topic', confirmed=True)
        self.assertEqual(record['state'], 'succeeded', record)
        self.assertEqual((record['changed']['branch_before'], record['changed']['branch_after']), ('main', 'topic'))
        self.assertEqual(self.git('symbolic-ref', 'HEAD'), 'refs/heads/topic')
        self.assertEqual(self.operate('switch', branch='topic', confirmed=True)['reason'], 'already_current')
        # Only existing local branches, by their exact name (APFS finds `MAIN` as `main`).
        for name in ('MAIN', 'nonexistent', 'origin/main'):
            reply = self.operate('switch', branch=name, confirmed=True)
            self.assertEqual((reply['result'], reply['reason']), ('refused', 'branch_not_found'), name)
        self.assertEqual(self.git('symbolic-ref', 'HEAD'), 'refs/heads/topic')
        # Dirty: refused, nothing changed.
        (self.repo / 'README.md').write_text('uncommitted\n')
        reply = self.operate('switch', branch='main', confirmed=True)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'dirty'), reply)
        self.assertEqual((self.repo / 'README.md').read_text(), 'uncommitted\n')
        self.git('checkout', '-q', 'README.md')
        # A task's branch is checked out in its workspace.
        session, workspace = self.task()
        reply = self.operate('switch', branch=session['branch'], confirmed=True)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'checked_out_elsewhere'), reply)
        self.assertEqual(os.path.realpath(reply['path']), os.path.realpath(workspace))
        self.assertEqual(self.git('symbolic-ref', 'HEAD'), 'refs/heads/topic')
        # An untracked file the target tracks: Git refuses; reported, nothing changed.
        self.git('switch', '-q', '-c', 'tracks-it')
        self.local_commit('clash.txt')
        self.git('switch', '-q', 'topic')
        (self.repo / 'clash.txt').write_text('my untracked work\n')
        reply = self.operate('switch', branch='tracks-it', confirmed=True)
        self.assertEqual((reply['result'], reply['reason'], reply['paths']),
                         ('refused', 'would_overwrite', ['clash.txt']), reply)
        self.assertEqual(self.git('symbolic-ref', 'HEAD'), 'refs/heads/topic')
        self.assertEqual((self.repo / 'clash.txt').read_text(), 'my untracked work\n')

    def test_one_operation_at_a_time_and_cancel_interrupts_first(self):
        marker = self.root / 'interrupted'
        self.hook('pre-push', f'trap \'echo interrupted > "{marker}"; exit 130\' INT\n'
                              'echo waiting\nwhile :; do sleep 0.05; done # gp3-slow-hook')
        self.local_commit()
        remote_before = self.bare('rev-parse', 'refs/heads/main')
        reply = self.operate('push', confirmed=True)
        self.assertEqual(reply['result'], 'started', reply)
        deadline = time.monotonic() + 10
        while 'waiting' not in self.client.call('project.repository.operation', {'id': self.project})['output']:
            self.assertLess(time.monotonic(), deadline, 'live output shows the hook')
            time.sleep(.05)
        running = self.client.call('project.repository.operation', {'id': self.project})
        self.assertEqual((running['state'], running['finished_at']), ('running', None))
        self.assertEqual(self.status()['operation']['state'], 'running')
        busy = self.operate('fetch')
        self.assertEqual((busy['result'], busy['reason']), ('refused', 'busy'), busy)
        started = time.monotonic()
        self.assertEqual(self.client.call('project.repository.cancel', {'id': self.project}), {'cancelled': True})
        record = self.wait()
        self.assertLess(time.monotonic() - started, 4, 'it ended on SIGINT')
        self.assertEqual((record['state'], record['reason']), ('cancelled', 'cancelled'), record)
        self.assertEqual(marker.read_text(), 'interrupted\n', 'SIGINT first')
        self.assertNoProcess('gp3-slow-hook')
        self.assertEqual(self.locks(), [])
        self.assertEqual(self.bare('rev-parse', 'refs/heads/main'), remote_before)
        self.assertEqual(self.client.call('project.repository.cancel', {'id': self.project}), {'cancelled': False})
        # The busy refusal never replaced the record of the cancelled push.
        self.assertEqual(record['operation_id'], reply['operation_id'])

    @staticmethod
    def slow_filter(repo):
        """A smudge filter that takes a second per file, like Git LFS
        downloading during a checkout."""
        for key, value in [('filter.slow.smudge', 'sleep 1; cat'), ('filter.slow.clean', 'cat')]:
            subprocess.run(['/usr/bin/git', '-C', str(repo), 'config', key, value], check=True)

    @staticmethod
    def slow_files(repo, run, count=4):
        (repo / '.gitattributes').write_text('*.dat filter=slow\n')
        for i in range(count):
            (repo / f'f{i}.dat').write_text(f'slow {i}\n')
        run('add', '-A')
        run('commit', '-qm', 'Slow files')

    def test_cancel_never_stops_a_pull_while_it_updates_files(self):
        self.slow_filter(self.repo)
        self.ogit('pull', '-q', '--ff-only')
        self.slow_files(self.other, self.ogit)
        self.ogit('push', '-q', 'origin', 'HEAD:main')
        theirs = self.ogit('rev-parse', 'HEAD')
        reply = self.operate('pull')
        self.assertEqual(reply['result'], 'started', reply)
        deadline = time.monotonic() + 15
        while '$ git merge' not in (record := self.client.call('project.repository.operation', {'id': self.project}))['output']:
            self.assertLess(time.monotonic(), deadline, record)
            time.sleep(.02)
        self.assertEqual((record['state'], record['cancellable']), ('running', False), record)
        self.assertEqual(self.client.call('project.repository.cancel', {'id': self.project}), {'cancelled': False})
        record = self.wait()
        self.assertEqual((record['state'], record['reason']), ('succeeded', None), record)
        self.assertEqual(self.git('rev-parse', 'HEAD'), theirs)
        self.assertEqual(self.git('status', '--porcelain'), '')
        self.assertEqual((self.repo / 'f3.dat').read_text(), 'slow 3\n')

    def slow_pull_started(self, count):
        """A pull whose merge checks out `count` slow-smudged files, started and
        in its update step. Returns the commit it moves to."""
        self.slow_filter(self.repo)
        self.ogit('pull', '-q', '--ff-only')
        self.slow_files(self.other, self.ogit, count=count)
        self.ogit('push', '-q', 'origin', 'HEAD:main')
        reply = self.operate('pull')
        self.assertEqual(reply['result'], 'started', reply)
        deadline = time.monotonic() + 15
        while '$ git merge' not in self.client.call('project.repository.operation', {'id': self.project})['output']:
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.02)
        return self.ogit('rev-parse', 'HEAD'), reply['operation_id']

    def merge_processes(self):
        out = subprocess.run(['/usr/bin/pgrep', '-f', 'merge --ff-only --no-autostash --no-edit --no-progress'],
                             capture_output=True).stdout.split()
        return [int(pid) for pid in out]

    def markers(self):
        return sorted(p.name for p in (self.directory / 'repository-operations').glob('*.json'))

    def restart(self):
        self.client = runtime.Client(self.directory)
        self.client.call('hello')

    def test_git_finishes_an_update_after_shutdown_and_the_next_runtime_reports_it(self):
        theirs, operation_id = self.slow_pull_started(20)
        started = time.monotonic()
        self.assertEqual(self.client.call('shutdown', timeout=30), {'stopped': True})
        self.client.process.stdin.close()
        self.client.process.wait(timeout=30)
        self.assertLess(time.monotonic() - started, 16, 'one bounded wait')
        self.client.close()
        self.assertTrue(self.merge_processes(), 'the update outlasts the runtime')
        self.assertEqual(self.markers(), [f'{self.project}.json'])
        # A runtime started meanwhile says Git is finishing, and keeps the project busy.
        self.restart()
        record = self.client.call('project.repository.operation', {'id': self.project})
        self.assertEqual(record['operation_id'], operation_id)
        seen = set()
        deadline = time.monotonic() + 60
        while record['state'] in ('running', 'running_detached'):
            seen.add(record['state'])
            if record['state'] == 'running_detached' and 'busy' not in seen:
                reply = self.operate('fetch')
                self.assertEqual((reply['result'], reply['reason']), ('refused', 'busy'), reply)
                self.assertEqual(self.client.call('project.repository.cancel', {'id': self.project}), {'cancelled': False})
                seen.add('busy')
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.1)
            record = self.client.call('project.repository.operation', {'id': self.project})
        self.assertIn('running_detached', seen)
        self.assertEqual((record['state'], record['reason']), ('succeeded', 'finished_after_restart'), record)
        self.assertEqual(self.status()['operation']['state'], 'succeeded')
        self.assertIn('$ git merge', record['output'])
        self.assertEqual(self.git('rev-parse', 'HEAD'), theirs)
        self.assertEqual(self.git('status', '--porcelain'), '', 'fully updated, nothing left over')
        self.assertEqual((self.repo / 'f19.dat').read_text(), 'slow 19\n')
        self.assertEqual(self.markers(), [], 'a success leaves no marker')

    def test_an_update_stopped_while_the_runtime_was_gone_is_reported_after_restart(self):
        theirs, operation_id = self.slow_pull_started(20)
        head = self.git('rev-parse', 'HEAD')
        time.sleep(3)
        # The runtime dies outright, then its Git is stopped (as a crash or a
        # forced quit would leave things).
        self.client.process.kill()
        self.client.process.wait(timeout=10)
        self.client.close()
        pids = self.merge_processes()
        self.assertTrue(pids)
        for pid in pids:
            try:
                os.killpg(os.getpgid(pid), signal.SIGINT)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + 15
        while self.merge_processes():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.1)
        self.restart()
        record = self.wait()
        self.assertEqual(record['operation_id'], operation_id)
        self.assertEqual((record['state'], record['reason']), ('failed', 'interrupted_update'), record)
        self.assertIn(f'git merge --ff-only {theirs}', record['detail'])
        # Found by a later runtime: edits made since can be among the changes,
        # so the user checks before restoring anything (no blanket restore).
        self.assertIn('before restoring anything', record['detail'])
        self.assertNotIn('git restore', record['detail'])
        self.assertTrue(record['paths'], record)
        self.assertTrue(set(record['paths']) <= {'.gitattributes'} | {f'f{i}.dat' for i in range(20)}, record)
        self.assertEqual(self.git('rev-parse', 'HEAD'), head)
        # Kept across restarts until the project's next operation.
        self.client.close()
        self.restart()
        again = self.client.call('project.repository.operation', {'id': self.project})
        self.assertEqual((again['operation_id'], again['reason']), (operation_id, 'interrupted_update'))
        self.assertEqual(self.status()['operation']['reason'], 'interrupted_update')
        self.assertEqual(self.run_operation('fetch')['state'], 'succeeded')
        self.assertEqual(self.markers(), [])

    def test_head_moved_after_an_interrupted_update_is_reported_first(self):
        theirs, operation_id = self.slow_pull_started(20)
        time.sleep(3)
        self.client.process.kill()
        self.client.process.wait(timeout=10)
        self.client.close()
        for pid in self.merge_processes():
            try:
                os.killpg(os.getpgid(pid), signal.SIGINT)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + 15
        while self.merge_processes():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.1)
        # Someone commits in Terminal before Noon reopens: HEAD is neither where
        # the update started nor where it was going, and the partly updated
        # files are still there. HEAD moving is reported, not a partial update.
        moved = self.git('commit-tree', 'HEAD^{tree}', '-p', 'HEAD', '-m', 'elsewhere')
        self.git('update-ref', 'refs/heads/main', moved)
        self.assertNotEqual(self.git('status', '--porcelain'), '', 'partly updated files remain')
        self.restart()
        record = self.wait()
        self.assertEqual(record['operation_id'], operation_id)
        self.assertEqual((record['state'], record['reason']), ('failed', 'unexpected_head'), record)
        self.assertNotIn('git restore', record['detail'])
        self.assertEqual(record['changed']['head_after'], moved)
        self.assertNotEqual(moved, theirs)

    def test_a_slow_operation_is_stopped_at_its_deadline(self):
        env = dict(os.environ, ATLAS_TEST_REPOSITORY_DEADLINE_MS='1500')
        client = runtime.Client(self.root / 'state-deadline', env=env)
        self.addCleanup(client.close)
        client.call('hello')
        repo = self.root / 'second'
        subprocess.run(['/usr/bin/git', 'clone', '-q', str(self.origin), str(repo)], check=True)
        self.configure(repo)
        subprocess.run(['/usr/bin/git', '-C', str(repo), 'config', 'core.hooksPath', str(self.hooks)], check=True)
        project = client.call('project.add', {'path': str(repo)})['id']
        self.hook('pre-push', "trap '' INT\nwhile :; do sleep 0.05; done # gp3-deadline-hook")
        (repo / 'x.txt').write_text('x\n')
        subprocess.run(['/usr/bin/git', '-C', str(repo), 'add', '-A'], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(repo), 'commit', '-qm', 'x'], check=True)
        reply = self.operate('push', client=client, project=project, confirmed=True)
        self.assertEqual(reply['result'], 'started', reply)
        record = self.wait(client=client, project=project, seconds=20)
        self.assertEqual((record['state'], record['reason']), ('failed', 'timeout'), record)
        self.assertNoProcess('gp3-deadline-hook')
        # A switch stopped at its deadline while files were written: reported as
        # a partly updated checkout, with the new files and how to finish.

        def rgit(*args):
            return subprocess.check_output(['/usr/bin/git', '-C', str(repo), *args]).decode().strip()
        self.slow_filter(repo)
        head = rgit('rev-parse', 'HEAD')
        rgit('switch', '-q', '-c', 'slow')
        self.slow_files(repo, rgit, count=6)
        rgit('switch', '-q', 'main')
        reply = self.operate('switch', client=client, project=project, branch='slow', confirmed=True)
        self.assertEqual(reply['result'], 'started', reply)
        record = self.wait(client=client, project=project, seconds=30)
        self.assertEqual((record['state'], record['reason']), ('failed', 'interrupted_update'), record)
        self.assertIn('git switch slow', record['detail'])
        self.assertIn('partly updated', record['detail'])
        self.assertTrue(record['paths'], record)
        self.assertTrue(set(record['paths']) <= {'.gitattributes'} | {f'f{i}.dat' for i in range(6)}, record)
        self.assertEqual(rgit('rev-parse', 'HEAD'), head)
        self.assertEqual(rgit('symbolic-ref', 'HEAD'), 'refs/heads/main')

    def test_credentials_and_unreachable_remotes_fail_fast_without_prompts(self):
        class Unauthorized(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(401)
                self.send_header('WWW-Authenticate', 'Basic realm="gp3"')
                self.send_header('Content-Length', '0')
                self.end_headers()

            def log_message(self, *args):
                pass
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Unauthorized)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        port = server.server_address[1]
        home_tools = 'export PATH="$HOME/tools:$PATH"\n'
        prompts = 'export GIT_ASKPASS="$HOME/askpass"\nexport SSH_ASKPASS="$HOME/askpass"\n'
        client, project, home = self.login_runtime(home_tools + prompts)
        repo = Path(next(p for p in client.call('snapshot')['projects'] if p['id'] == project)['path'])
        asked = self.root / 'asked'
        (home / 'askpass').write_text(f'#!/bin/sh\necho "$@" >> "{asked}"\necho secret\n')
        (home / 'askpass').chmod(0o755)

        def rgit(*args):
            subprocess.run(['/usr/bin/git', '-C', str(repo), *args], check=True)
        # No credential helper (Apple's Git configures the keychain's system-wide).
        rgit('config', 'credential.helper', '')
        rgit('config', 'core.askPass', str(home / 'askpass'))
        rgit('remote', 'add', 'origin', f'http://127.0.0.1:{port}/x.git')
        started = time.monotonic()
        record = self.run_operation('fetch', client=client, project=project)
        self.assertLess(time.monotonic() - started, 15)
        self.assertEqual((record['state'], record['reason']), ('failed', 'auth_failed'), record)
        self.assertIn('terminal prompts disabled', record['output'])
        self.assertFalse(asked.exists(), 'no password window or helper was asked')
        # A port nothing listens on.
        rgit('remote', 'set-url', 'origin', 'https://127.0.0.1:1/x.git')
        started = time.monotonic()
        record = self.run_operation('fetch', client=client, project=project)
        self.assertLess(time.monotonic() - started, 15)
        self.assertEqual((record['state'], record['reason']), ('failed', 'remote_unreachable'), record)
        # ssh runs in batch mode (never asks), unless the user chose their own ssh command.
        tools = home / 'tools'
        tools.mkdir()
        ssh_args = self.root / 'ssh-args'
        (tools / 'ssh').write_text(f'#!/bin/sh\necho "$@" >> "{ssh_args}"\necho "fake ssh: no route" >&2\nexit 255\n')
        (tools / 'ssh').chmod(0o755)
        rgit('remote', 'set-url', 'origin', 'ssh://git@example.invalid/x.git')
        record = self.run_operation('fetch', client=client, project=project)
        self.assertEqual(record['state'], 'failed', record)
        self.assertIn('BatchMode=yes', ssh_args.read_text())
        ssh_args.unlink()
        own = self.root / 'own-ssh'
        own.write_text(f'#!/bin/sh\necho own "$@" >> "{ssh_args}"\nexit 255\n')
        own.chmod(0o755)
        rgit('config', 'core.sshCommand', str(own))
        record = self.run_operation('fetch', client=client, project=project)
        self.assertEqual(record['state'], 'failed', record)
        self.assertTrue(ssh_args.read_text().startswith('own '))
        self.assertNotIn('BatchMode', ssh_args.read_text())
        self.assertFalse(asked.exists())

    def test_fetch_without_a_remote_is_refused(self):
        self.git('remote', 'rename', 'origin', 'upstream-only')
        self.git('branch', '--unset-upstream')
        reply = self.operate('fetch')
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'no_remote'), reply)
        reply = self.operate('push', confirmed=True)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'no_remote'), reply)
        # With an upstream on another remote, that remote is fetched.
        self.git('branch', '--set-upstream-to=upstream-only/main')
        record = self.run_operation('fetch')
        self.assertEqual((record['state'], record['command']), ('succeeded', 'git fetch --prune upstream-only'))
        self.client.call('project.repository.operate', dict(id=str(uuid.uuid4()), operation='fetch'), error=True)

    def test_merges_and_repository_operations_exclude_each_other(self):
        session, workspace = self.task()
        (workspace / 'feature.txt').write_text('feature\n')
        subprocess.run(['/usr/bin/git', *QUIET, '-C', str(workspace), 'add', '-A'], check=True)
        subprocess.run(['/usr/bin/git', *QUIET, '-C', str(workspace), 'commit', '-qm', 'Feature'], check=True)
        self.git('branch', 'topic')
        self.hook('pre-merge-commit', 'sleep 2')
        check = self.client.call('session.integration.preflight', {'id': session['id']})
        self.assertEqual(check['result'], 'clean', check)
        request = dict(id=session['id'], target_ref=check['target_ref'], expected_source=check['source_commit'],
                       expected_target=check['target_commit'], request_id=str(uuid.uuid4()))
        self.client.call('session.integration.merge', request)
        for operation, params in [('switch', dict(branch='topic', confirmed=True)), ('pull', {}),
                                  ('push', dict(confirmed=True))]:
            reply = self.operate(operation, **params)
            self.assertEqual((reply['result'], reply['reason']), ('refused', 'merging'), (operation, reply))
        # Fetch only updates remote-tracking branches: it may run beside a merge.
        self.assertEqual(self.operate('fetch')['result'], 'started')
        deadline = time.monotonic() + 30
        while self.client.call('session.integration.status', {'request_id': request['request_id']})['state'] in ('requested', 'merging'):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        self.assertEqual(self.client.call('session.integration.status', {'request_id': request['request_id']})['state'], 'completed')
        self.assertEqual(self.wait()['state'], 'succeeded')
        # A push in progress refuses a merge into the project.
        (self.hooks / 'pre-merge-commit').unlink()
        self.hook('pre-push', 'sleep 3 # gp3-merge-exclusion')
        (workspace / 'second.txt').write_text('second\n')
        subprocess.run(['/usr/bin/git', *QUIET, '-C', str(workspace), 'add', '-A'], check=True)
        subprocess.run(['/usr/bin/git', *QUIET, '-C', str(workspace), 'commit', '-qm', 'Second'], check=True)
        self.assertEqual(self.operate('push', confirmed=True)['result'], 'started')
        check = self.client.call('session.integration.preflight', {'id': session['id']})
        request = dict(id=session['id'], target_ref=check['target_ref'], expected_source=check['source_commit'],
                       expected_target=check['target_commit'], request_id=str(uuid.uuid4()))
        self.assertIn('push', self.client.call('session.integration.merge', request, error=True))
        self.assertEqual(self.wait()['state'], 'succeeded')

    def test_shutdown_during_an_operation_leaves_no_lock(self):
        marker = self.root / 'interrupted'
        self.hook('pre-push', f'trap \'echo interrupted > "{marker}"; exit 130\' INT\n'
                              'echo waiting\nwhile :; do sleep 0.05; done # gp3-shutdown-hook')
        self.local_commit()
        remote_before = self.bare('rev-parse', 'refs/heads/main')
        self.assertEqual(self.operate('push', confirmed=True)['result'], 'started')
        deadline = time.monotonic() + 10
        while 'waiting' not in self.client.call('project.repository.operation', {'id': self.project})['output']:
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        started = time.monotonic()
        self.client.close()
        self.assertLess(time.monotonic() - started, 8)
        self.assertEqual(marker.read_text(), 'interrupted\n')
        self.assertNoProcess('gp3-shutdown-hook')
        self.assertEqual(self.locks(), [])
        self.assertEqual(self.bare('rev-parse', 'refs/heads/main'), remote_before)
        # Operations are kept in memory only.
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        self.assertIsNone(self.client.call('project.repository.operation', {'id': self.project}))


if __name__ == '__main__':
    unittest.main()
