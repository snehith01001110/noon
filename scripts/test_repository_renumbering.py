#!/usr/bin/env python3
"""RID1: after a restart, macOS can number the volume differently, and every
recorded directory then has another device number with the same inode. A task
made before the restart, or after it in a project registered before, is
resumed, cleaned up and its interrupted cleanup finished as before. The
renumbering is what `test_repository_identity`'s `renumber` does to the
runtime's database and ISO's state, with the runtime stopped. Disposable
repositories, private data."""
import json
import time
import unittest
import uuid
from pathlib import Path

import test_runtime as runtime
import test_repository_identity as identity
import test_workspace_cleanup_finish as cleanup_finish


class RenumberingTests(unittest.TestCase):
    setUp = cleanup_finish.FinishCleanupTests.setUp
    tearDown = cleanup_finish.FinishCleanupTests.tearDown
    git = cleanup_finish.FinishCleanupTests.git
    wgit = cleanup_finish.FinishCleanupTests.wgit
    iso = cleanup_finish.FinishCleanupTests.iso
    entry = cleanup_finish.FinishCleanupTests.entry
    launch = cleanup_finish.FinishCleanupTests.launch
    state = cleanup_finish.FinishCleanupTests.state
    wait_state = cleanup_finish.FinishCleanupTests.wait_state
    output = cleanup_finish.FinishCleanupTests.output
    ended = cleanup_finish.FinishCleanupTests.ended
    call_commit = cleanup_finish.FinishCleanupTests.call_commit
    request_for = cleanup_finish.FinishCleanupTests.request_for
    tracked = cleanup_finish.FinishCleanupTests.tracked
    interrupted = cleanup_finish.FinishCleanupTests.interrupted
    status = cleanup_finish.FinishCleanupTests.status
    finish = cleanup_finish.FinishCleanupTests.finish
    assert_whole = cleanup_finish.FinishCleanupTests.assert_whole
    clean_normally = cleanup_finish.FinishCleanupTests.clean_normally
    database = identity.RepositoryIdentityTests.database
    renumber = identity.RepositoryIdentityTests.renumber

    def restart_renumbered(self, kill=False):
        if kill:
            self.client.process.kill()
            self.client.process.wait(timeout=5)
            self.client.close()  # its pipes (the process is gone)
        else:
            self.client.close()
        self.assertGreater(self.renumber(), 2)
        self.client = runtime.Client(self.directory)
        self.client.call('hello')

    def restart(self):
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')

    def cleaned(self, s):
        _, r = self.request_for(s)
        answer = self.call_commit(r)
        self.assertEqual(answer['kind'], 'removed', answer)
        self.assertFalse(Path(s['workspace']).exists())
        self.assertEqual(self.status(s)['kind'], 'removed')
        # Replayed after another restart.
        self.restart()
        self.assertEqual(self.status(s)['kind'], 'removed')

    def test_a_task_made_before_the_renumbering_is_cleaned_up(self):
        s = self.ended()
        self.restart_renumbered()
        self.cleaned(s)

    def test_a_task_made_after_the_renumbering_is_cleaned_up(self):
        self.ended()
        self.restart_renumbered()
        s = self.ended()
        self.cleaned(s)

    def test_an_interrupted_cleanup_is_finished_across_the_renumbering(self):
        s, _, files = self.interrupted()
        self.restart_renumbered()
        status = self.status(s)
        self.assertEqual(status['kind'], 'needs_attention')
        self.assertTrue(status['finishable'], status)
        self.assertEqual(self.finish(s)['kind'], 'readmitted')
        self.assert_whole(s, files)
        self.clean_normally(s)

    def test_a_task_interrupted_by_the_restart_resumes(self):
        fake = self.root/'fake-claude-resume'
        fake.write_text('''#!/usr/bin/env python3
import json, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
print('ARGS:'+json.dumps(sys.argv[1:]), flush=True)
command = hooks['SessionStart'][0]['hooks'][0]['command']
subprocess.run(command, shell=True, input=json.dumps({'hook_event_name': 'SessionStart', 'session_id': identity,
               'source': 'resume' if resumed else 'startup'}).encode(), check=True)
for line in sys.stdin:
    print('GOT:'+line.strip(), flush=True)
''')
        fake.chmod(0o700)
        start = dict(id=str(uuid.uuid4()), project_id=self.project, title='resume me', provider='Claude Code',
                     program=str(fake), args=[], integration='claude_hooks')
        session = self.client.call('session.start', start)
        self.wait_state(session['id'], {'running'})
        deadline = time.monotonic() + 10
        while b'ARGS:' not in self.output(session['id']) and time.monotonic() < deadline:
            time.sleep(.05)
        self.restart_renumbered(kill=True)
        self.assertEqual(self.state(session['id'])['state'], 'interrupted')
        self.assertEqual(self.client.call('session.resume', {'id': session['id']})['state'], 'running')
        deadline = time.monotonic() + 10
        while b'"--resume"' not in self.output(session['id']) and time.monotonic() < deadline:
            time.sleep(.05)
        self.assertIn(b'"--resume"', self.output(session['id']))


if __name__ == '__main__':
    unittest.main()
