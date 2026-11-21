#!/usr/bin/env python3
"""PL11: Update from the project's branch: Noon merges `main` into a task's branch in
its workspace when that merge is clean, and refuses (nothing changed) on a conflict,
uncommitted files, a moved branch, or an agent at work. Disposable repositories and
private runtime data only; no installed agent runs."""
from pathlib import Path
import time
import unittest

import test_workspace_commit as commit


class WorkspaceUpdateTests(unittest.TestCase):
    setUp = commit.WorkspaceCommitTests.setUp
    tearDown = commit.WorkspaceCommitTests.tearDown
    git = commit.WorkspaceCommitTests.git
    state = commit.WorkspaceCommitTests.state
    wait_state = commit.WorkspaceCommitTests.wait_state
    output = commit.WorkspaceCommitTests.output
    login_runtime = commit.WorkspaceCommitTests.login_runtime
    FINDER_PATH = commit.WorkspaceCommitTests.FINDER_PATH
    task = commit.WorkspaceCommitTests.task
    wgit = commit.WorkspaceCommitTests.wgit
    short = commit.WorkspaceCommitTests.short
    hook = commit.WorkspaceCommitTests.hook
    fake_provider = commit.WorkspaceCommitTests.fake_provider
    start_codex = commit.WorkspaceCommitTests.start_codex
    wait_agent = commit.WorkspaceCommitTests.wait_agent
    emit = commit.WorkspaceCommitTests.emit

    def update(self, session, workspace, **override):
        params = dict(id=session['id'], target_ref='refs/heads/main',
                      expected_target=self.git('rev-parse', 'main').strip(),
                      expected_head=self.wgit(workspace, 'rev-parse', 'HEAD').strip())
        params.update(override)
        return self.client.call('session.git.update', params, timeout=60)

    def commit_in_task(self, workspace, name, text):
        (workspace / name).write_text(text)
        self.wgit(workspace, 'add', name)
        self.wgit(workspace, 'commit', '-qm', f'task: {name}')

    def commit_on_main(self, name, text):
        (self.repo / name).write_text(text)
        self.git('add', name)
        self.git('commit', '-qm', f'main: {name}')

    def snapshot(self, workspace):
        return (self.wgit(workspace, 'rev-parse', 'HEAD'), self.short(workspace),
                {p.name: p.read_bytes() for p in workspace.iterdir() if p.is_file()})

    def test_a_clean_update_makes_one_merge_commit_and_runs_no_hook(self):
        self.assertIn('workspace_update_v1', self.client.call('hello')['capabilities'])
        session, workspace = self.task()
        self.commit_in_task(workspace, 'feature.txt', 'feature\n')
        self.commit_on_main('upstream.txt', 'upstream\n')
        # A hook that would fail must not run: the merge commit is built, then fast-forwarded.
        self.hook('post-merge', 'echo hook-ran > "$PWD/hook-ran"; exit 1')
        before = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        main = self.git('rev-parse', 'main').strip()
        reply = self.update(session, workspace)
        self.assertEqual(reply['result'], 'ok', reply)
        head = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        self.assertEqual(reply['commit'], head)
        self.assertEqual(self.wgit(workspace, 'rev-parse', 'HEAD^1', 'HEAD^2').split(), [before, main])
        self.assertEqual(self.wgit(workspace, 'log', '-1', '--format=%s').strip(),
                         f"Merge branch 'main' into {session['branch']}")
        self.assertEqual(self.wgit(workspace, 'log', '-1', '--format=%an <%ae>').strip(), 'Atlas Tests <atlas-tests@example.invalid>')
        self.assertEqual((workspace / 'upstream.txt').read_text(), 'upstream\n')
        self.assertEqual(self.short(workspace), '')
        self.assertFalse((workspace / 'hook-ran').exists())
        # The project's branch is untouched, and a second update has nothing to do.
        self.assertEqual(self.git('rev-parse', 'main').strip(), main)
        again = self.update(session, workspace)
        self.assertEqual((again['result'], again['reason']), ('refused', 'up_to_date'), again)

    def test_an_update_of_a_running_task_journals_no_edit(self):
        """OG3: the files Noon's update writes in a running task's workspace
        aren't the agent's edits (its watcher is told), and the agent's own
        write afterwards is."""
        session, workspace = self.task('sleep 600')
        self.assertEqual(self.state(session['id'])['state'], 'running')
        for n in range(30):
            self.commit_on_main(f'upstream{n}.txt', f'upstream {n}\n')
        time.sleep(1.5)
        def edits():
            events = self.client.call('activity.read', {'limit': 128})['events']
            return [e for e in events if e.get('session_id') == session['id']
                    and (e['source'], e['kind']) == ('workspace_watch', 'edit')]
        before = len(edits())
        reply = self.update(session, workspace)
        self.assertEqual(reply['result'], 'ok', reply)
        self.assertTrue((workspace / 'upstream29.txt').exists())
        time.sleep(2)
        self.assertEqual(edits()[before:], [])
        (workspace / 'mine.txt').write_text('mine\n')
        deadline = time.monotonic() + 10
        while len(edits()) == before and time.monotonic() < deadline:
            time.sleep(.2)
        self.assertEqual(len(edits()), before + 1)

    def test_a_conflict_is_refused_with_its_files_and_nothing_changes(self):
        session, workspace = self.task()
        self.commit_in_task(workspace, 'README.md', 'the task\n')
        self.commit_on_main('README.md', 'the project\n')
        before = self.snapshot(workspace)
        objects = self.git('count-objects').strip()
        reply = self.update(session, workspace)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'conflicts'), reply)
        self.assertEqual(reply['paths'], ['README.md'])
        self.assertEqual(self.snapshot(workspace), before)
        self.assertEqual(self.wgit(workspace, 'rev-parse', '--abbrev-ref', 'HEAD').strip(), session['branch'])
        self.assertTrue(objects)

    def test_uncommitted_files_moved_branches_and_a_bad_request_are_refused(self):
        session, workspace = self.task()
        self.commit_on_main('upstream.txt', 'upstream\n')
        (workspace / 'draft.txt').write_text('not committed\n')
        reply = self.update(session, workspace)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'uncommitted'), reply)
        (workspace / 'draft.txt').unlink()
        # The commits shown must be the commits there.
        old_main = self.git('rev-parse', 'main').strip()
        self.commit_on_main('later.txt', 'later\n')
        reply = self.update(session, workspace, expected_target=old_main)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'moved'), reply)
        head = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        reply = self.update(session, workspace, expected_head='0' * 40)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'moved'), reply)
        self.assertEqual(self.wgit(workspace, 'rev-parse', 'HEAD').strip(), head)
        self.assertIn('full object ids', self.client.call('session.git.update', dict(
            id=session['id'], target_ref='main', expected_target='abc', expected_head=head), error=True))
        self.assertIn('local branches', self.client.call('session.git.update', dict(
            id=session['id'], target_ref='refs/tags/v1', expected_target=head, expected_head=head), error=True))
        # A workspace switched off its own branch isn't updated.
        self.wgit(workspace, 'switch', '-q', '--detach')
        reply = self.update(session, workspace)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'not_on_task_branch'), reply)

    def test_an_ignored_file_the_branch_now_tracks_is_never_replaced(self):
        # PL11 review: Git overwrites ignored files by default; the update refuses
        # instead, and nothing changes.
        session, workspace = self.task()
        (workspace / 'build.log').write_text('MY LOCAL LOG\n')  # ignored (*.log)
        self.commit_on_main('forced.txt', 'x\n')
        self.git('add', '-f', '.')
        (self.repo / 'build.log').write_text('upstream\n')
        self.git('add', '-f', 'build.log')
        self.git('commit', '-qm', 'main tracks build.log')
        before = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        reply = self.update(session, workspace)
        self.assertEqual((reply['result'], reply['reason']), ('failed', 'update_failed'), reply)
        self.assertEqual((workspace / 'build.log').read_text(), 'MY LOCAL LOG\n')
        self.assertEqual(self.wgit(workspace, 'rev-parse', 'HEAD').strip(), before)

    def test_a_runtime_stopped_in_the_middle_changes_nothing_and_a_new_one_updates(self):
        # Stopped after the merge commit was made and before the branch moved: only an
        # unreachable commit object exists; the next update works.
        import os, signal, threading
        import test_runtime as runtime
        session, workspace = self.task()
        self.commit_on_main('upstream.txt', 'upstream\n')
        before = self.wgit(workspace, 'rev-parse', 'HEAD').strip()
        self.client.close()
        self.client = runtime.Client(self.directory, env=dict(os.environ, ATLAS_TEST_UPDATE_PAUSE_MS='3000'))
        self.client.call('hello')
        result = {}
        def call():
            try: result['reply'] = self.update(session, workspace)
            except Exception as error: result['error'] = error
        thread = threading.Thread(target=call); thread.start()
        time.sleep(1.5)
        self.client.process.kill(); self.client.process.wait(10)
        thread.join(10)
        self.assertEqual(self.wgit(workspace, 'rev-parse', 'HEAD').strip(), before)
        self.assertEqual(self.short(workspace), '')
        self.assertFalse((workspace / 'upstream.txt').exists())
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        self.assertEqual(self.update(session, workspace)['result'], 'ok')
        self.assertTrue((workspace / 'upstream.txt').exists())

    def test_an_agent_at_work_is_never_updated_under_it(self):
        session, _ = self.start_codex()
        workspace = Path(session['workspace'])
        self.commit_on_main('upstream.txt', 'upstream\n')
        reply = self.update(session, workspace)
        self.assertEqual((reply['result'], reply['reason']), ('refused', 'agent_working'), reply)
        self.assertFalse((workspace / 'upstream.txt').exists())
        self.emit(session, 'Stop')
        self.wait_agent(session, 'review')
        self.assertEqual(self.update(session, workspace)['result'], 'ok')
        self.assertTrue((workspace / 'upstream.txt').exists())


if __name__ == '__main__':
    unittest.main()
