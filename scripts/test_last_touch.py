#!/usr/bin/env python3
"""AG-R2: each task's last touched file is kept by the runtime beside the
activity journal and sent in the snapshot (`last_touches`), so an agent stands
where it last worked after the journal let its records go, and after a restart:
real runtime, real PTY sessions, real files."""
import base64
import os
from pathlib import Path
import sqlite3
import time
import unittest

import test_runtime as runtime
import test_workspace_watch as watch


def file_id(path):
    return base64.b64encode(os.fsencode(path)).decode()


class LastTouchTests(unittest.TestCase):
    setUp = watch.WorkspaceWatchTests.setUp
    setUp_runtime = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    events = watch.WorkspaceWatchTests.events
    command = watch.WorkspaceWatchTests.command
    wait_event = watch.WorkspaceWatchTests.wait_event
    start_shell = watch.WorkspaceWatchTests.start_shell

    def last(self, session):
        return self.client.call('snapshot', {}).get('last_touches', {}).get(session['id'])

    def test_a_quiet_agent_keeps_its_place_after_its_records_and_a_restart(self):
        quiet, busy = self.start_shell(), self.start_shell()
        (Path(quiet['workspace'])/'quiet.txt').write_text('one write\n')
        edit = self.wait_event(quiet, 'workspace_watch', 'edit', 'write', 'quiet.txt')
        busy_workspace = Path(busy['workspace'])
        for index in range(12):
            (busy_workspace/f'busy-{index:02}.txt').write_text('x\n')
            time.sleep(.1)
        self.wait_event(busy, 'workspace_watch', 'edit', 'write', 'busy-11.txt')
        touch = self.last(quiet)
        self.assertEqual(touch, {'file_id': file_id('quiet.txt'), 'kind': 'edit', 'at': edit['at'], 'seq': edit['seq']})
        self.assertEqual(self.last(busy)['file_id'], file_id('busy-11.txt'))

        # The runtime ends without a shutdown; meanwhile the journal lets every
        # record of the quiet task go, as a flood from the busy one would (the
        # flood itself is the runtime's unit test: the watcher is rate-capped).
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        self.client.close()
        db = sqlite3.connect(self.directory/'atlas.sqlite3')
        with db:
            db.execute('DELETE FROM activity WHERE session_id=?', (quiet['id'],))
        db.close()
        self.client = runtime.Client(self.directory)
        self.assertEqual(self.state(quiet['id'])['state'], 'interrupted')
        self.assertFalse([e for e in self.events(quiet) if e['kind'] == 'edit'], 'its records are gone')
        self.assertEqual(self.last(quiet), touch, 'it still stands where it last worked')

        # A task started after the restart moves from its first write.
        later = self.start_shell()
        (Path(later['workspace'])/'after.txt').write_text('after the restart\n')
        self.wait_event(later, 'workspace_watch', 'edit', 'write', 'after.txt')
        self.assertEqual(self.last(later)['file_id'], file_id('after.txt'))
        self.assertEqual(self.last(quiet), touch)

    def test_records_naming_no_file_leave_no_touch(self):
        session = self.start_shell()
        self.command(session, "printf 'no file written\\n'")
        time.sleep(1)
        self.assertIsNone(self.last(session))


if __name__ == '__main__':
    unittest.main()
