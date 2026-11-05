#!/usr/bin/env python3
"""AG-R3: a terminal task (no provider state) looks busy from the runtime's
snapshot (`busy`), not the map: a write in its workspace while its terminal
printed, both within 5 s. The user's own save into an idle task's workspace,
and printing alone, don't count. Real runtime, real PTY sessions, real files."""
import base64
from pathlib import Path
import time
import unittest

import test_runtime as runtime
import test_workspace_watch as watch


class TerminalBusyTests(unittest.TestCase):
    setUp = watch.WorkspaceWatchTests.setUp
    setUp_runtime = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    events = watch.WorkspaceWatchTests.events
    wait_event = watch.WorkspaceWatchTests.wait_event
    start_shell = watch.WorkspaceWatchTests.start_shell

    def busy(self, session):
        return session['id'] in self.client.call('snapshot', {})['busy']

    def ever_busy(self, session, seconds):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if self.busy(session):
                return True
            time.sleep(.2)
        return False

    def send(self, session, line):
        self.client.call('session.input', {'id': session['id'], 'data': base64.b64encode(line.encode() + b'\n').decode()})

    def test_writing_while_printing_is_busy_and_a_save_or_printing_alone_is_not(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        # Past the shell's own start-up output.
        time.sleep(5.5)
        self.assertFalse(self.busy(session))

        # The user's editor saves into the idle task's workspace.
        (workspace/'README.md').write_text('saved by the user\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'README.md')
        self.assertFalse(self.ever_busy(session, 1.5), 'a save with nothing printed')

        # The agent writes files and prints its progress.
        self.send(session, 'i=0; while [ $i -lt 8 ]; do i=$((i+1)); echo "tick $i"; echo $i > "w$i.txt"; sleep 0.5; done')
        self.assertTrue(self.ever_busy(session, 4), 'writing while printing')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'w8.txt')
        # Quiet again 5 s after the last write.
        deadline = time.monotonic() + 8
        while self.busy(session) and time.monotonic() < deadline:
            time.sleep(.2)
        self.assertFalse(self.busy(session), 'idle again past the window')

        # Printing alone (a prompt typed, a redraw, a log) is no work on files.
        self.send(session, 'for i in 1 2 3 4 5 6; do echo "only printing $i"; sleep 0.5; done')
        self.assertFalse(self.ever_busy(session, 3.5), 'printing alone')

    def test_a_stopped_task_is_never_busy(self):
        session = self.start_shell()
        self.send(session, 'while :; do echo x > loop.txt; echo tick; sleep 0.2; done')
        self.assertTrue(self.ever_busy(session, 4))
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'stopped', 'exited'})
        self.assertFalse(self.busy(session))


if __name__ == '__main__':
    unittest.main()
