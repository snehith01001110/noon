#!/usr/bin/env python3
"""PL22: Stop ends what the agent started. A task's command in a session of its own
(a dev server, with a child), and a daemon that double-forked away from the agent
after being seen, both end when the task is stopped; the snapshot counts the commands
Stop will also end; a process that merely works in the workspace (the user's own
shell or editor) is never signalled. Disposable repositories and private data."""
import os, signal, subprocess, time, unittest
from pathlib import Path
import test_runtime as runtime


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    out = subprocess.run(['ps', '-o', 'stat=', '-p', str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(out) and not out.startswith('Z')


class StopTreeTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def pid(self, path, seconds=10):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if path.exists() and path.read_text().strip().isdigit():
                return int(path.read_text())
            time.sleep(.05)
        self.fail(f'no pid in {path}')

    def test_commands_in_their_own_sessions_and_a_daemon_end_with_stop(self):
        # The server and its child, the daemon and the quick one: three sessions of their own.
        marks = self.root / 'marks'; marks.mkdir()
        server = (f"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{marks}/server\"); print F $$; close F; "
                  f"if (!fork) {{ open(G, \">{marks}/child\"); print G $$; close G; sleep 600; exit }} sleep 600' &")
        daemon = (f"/usr/bin/perl -MPOSIX -e 'if (!fork) {{ POSIX::setsid(); if (!fork) {{ open(F, \">{marks}/daemon\"); "
                  f"print F $$; close F; sleep 600; exit }} sleep 2; exit }} wait' &")
        # A command that leaves the tree at once: a shell's `&` of a setsid program, the
        # shell gone before any look (found by the marker it inherited).
        quick = (f"/bin/sh -c \"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \\\">{marks}/quick\\\"); "
                 f"print F \\$\\$; close F; sleep 600' & exit 0\";")
        session, _ = self.launch(f'{server} {daemon} {quick} sleep 600')
        self.wait_state(session['id'], {'running'})
        pids = {name: self.pid(marks / name) for name in ('server', 'child', 'daemon', 'quick')}
        # The user's own shell in the workspace: never signalled.
        bystander = subprocess.Popen(['/bin/sleep', '600'], cwd=session['workspace'])
        self.addCleanup(lambda: (bystander.kill(), bystander.wait()))
        # The commands Stop Task… will also end: the server and the daemon's session.
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and self.client.call('snapshot').get('commands', {}).get(session['id'], 0) < 3:
            time.sleep(.1)
        self.assertEqual(self.client.call('snapshot')['commands'].get(session['id']), 3)
        time.sleep(2.5)  # the daemon's parent has left: it is outside the agent's tree now
        self.assertTrue(all(alive(p) for p in pids.values()))
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'stopped', 'exited', 'interrupted'})
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and any(alive(p) for p in pids.values()):
            time.sleep(.05)
        self.assertEqual({n: alive(p) for n, p in pids.items()}, {n: False for n in pids})
        self.assertTrue(alive(bystander.pid), 'a process in the workspace is never signalled by its folder')
        snapshot = self.client.call('snapshot')
        self.assertNotIn(session['id'], snapshot.get('commands', {}))
        self.assertNotIn(session['id'], snapshot.get('left_after_stop', {}))

    def test_an_agent_that_exits_by_itself_leaves_its_commands_as_before(self):
        # Only Stop ends them: an agent's own exit (a finished script) leaves them.
        marks = self.root / 'marks'; marks.mkdir()
        session, _ = self.launch(f"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{marks}/server\"); print F $$; close F; sleep 600' & sleep 1")
        server = self.pid(marks / 'server')
        self.addCleanup(lambda: os.kill(server, signal.SIGKILL) if alive(server) else None)
        self.wait_state(session['id'], {'exited'})
        time.sleep(1)
        self.assertTrue(alive(server))


if __name__ == '__main__':
    unittest.main()
