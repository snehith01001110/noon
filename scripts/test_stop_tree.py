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

    def with_a_server(self):
        """A running task whose agent started a server in a session of its own."""
        marks = self.root / 'marks'; marks.mkdir()
        session, _ = self.launch(f"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{marks}/server\"); print F $$; close F; sleep 600' & "
                                 f"echo $$ > {marks}/agent; sleep 600")
        self.wait_state(session['id'], {'running'})
        pids = {name: self.pid(marks / name) for name in ('agent', 'server')}
        for pid in pids.values():
            self.addCleanup(lambda pid=pid: os.kill(pid, signal.SIGKILL) if alive(pid) else None)
        return session, pids, self.supervisor()

    def supervisor(self):
        out = subprocess.run(['ps', '-axo', 'pid=,ppid=,command='], capture_output=True, text=True).stdout
        rows = [line.split(None, 2) for line in out.splitlines()]
        found, = [int(r[0]) for r in rows if r[1] == str(self.client.process.pid) and 'supervise' in r[2]]
        return found

    def ended(self, pids, seconds=8):
        until = time.monotonic() + seconds
        while time.monotonic() < until and any(alive(p) for p in pids.values()):
            time.sleep(.05)
        self.assertEqual({n: alive(p) for n, p in pids.items()}, {n: False for n in pids})

    def test_a_signal_to_the_supervisor_ends_what_the_agent_started(self):
        for signaled in (signal.SIGTERM, signal.SIGHUP):
            with self.subTest(signaled=signaled):
                session, pids, supervisor = self.with_a_server()
                os.kill(supervisor, signaled)
                self.ended(pids | {'supervisor': supervisor})
                self.wait_state(session['id'], {'interrupted'})
                (self.root / 'marks').rename(self.root / f'marks-{signaled}')

    def test_a_signal_to_noon_and_its_supervisors_ends_what_the_agents_started(self):
        # As one to the whole process group arrives: the runtime goes at once.
        _, pids, supervisor = self.with_a_server()
        os.kill(self.client.process.pid, signal.SIGTERM); os.kill(supervisor, signal.SIGTERM)
        self.ended(pids | {'supervisor': supervisor})
        self.client.process.wait(timeout=12)

    def test_a_runtime_that_reads_nothing_and_is_killed_late(self):
        # The usual "TERM, wait, KILL" on a runtime that hangs: the supervisor's own events
        # are stuck, and its patience ends while another of its threads ends the servers.
        for wait in (2, 2.5):
            with self.subTest(wait=wait):
                marks = self.root / 'marks'; marks.mkdir()
                serve = lambda name, ignore: (f"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); {ignore} open(F, \">{marks}/{name}\"); print F $$; close F; "
                                              f"open(STDOUT, \">/dev/null\"); sleep 600' & ")
                session, _ = self.launch(serve('server', '') + serve('stubborn', '$SIG{TERM} = \"IGNORE\";') + "yes; sleep 600")
                self.wait_state(session['id'], {'running'})
                pids = {name: self.pid(marks / name) for name in ('server', 'stubborn')}
                for pid in pids.values():
                    self.addCleanup(lambda pid=pid: os.kill(pid, signal.SIGKILL) if alive(pid) else None)
                supervisor = self.supervisor()
                noon = self.client.process.pid
                os.kill(noon, signal.SIGSTOP); time.sleep(1)
                os.kill(noon, signal.SIGTERM); os.kill(supervisor, signal.SIGTERM)
                time.sleep(wait); os.kill(noon, signal.SIGKILL)
                self.ended(pids | {'supervisor': supervisor})
                self.client.close(); self.client = runtime.Client(self.directory)
                marks.rename(self.root / f'marks-{wait}')

    def test_a_signal_after_the_agent_went_by_itself_leaves_its_servers(self):
        marks = self.root / 'marks'; marks.mkdir()
        session, _ = self.launch(f"/usr/bin/perl -MPOSIX -e 'POSIX::setsid(); open(F, \">{marks}/server\"); print F $$; close F; open(STDOUT, \">/dev/null\"); sleep 600' & "
                                 f"while [ ! -e {marks}/go ]; do sleep .1; done; head -c 100000 /dev/zero | tr '\\0' x; echo > {marks}/done; exit 0")
        self.wait_state(session['id'], {'running'})
        server = self.pid(marks / 'server')
        self.addCleanup(lambda: os.kill(server, signal.SIGKILL) if alive(server) else None)
        supervisor = self.supervisor()
        os.kill(self.client.process.pid, signal.SIGSTOP)
        try:
            (marks / 'go').touch(); time.sleep(1.5)
            self.assertTrue((marks / 'done').exists())
            os.kill(supervisor, signal.SIGTERM)
            self.ended({'supervisor': supervisor})
            self.assertTrue(alive(server), 'its own exit leaves them')
        finally:
            os.kill(self.client.process.pid, signal.SIGCONT)

    def test_a_runtime_that_is_killed_takes_what_the_agents_started_with_it(self):
        _, pids, supervisor = self.with_a_server()
        os.kill(self.client.process.pid, signal.SIGKILL); self.client.process.wait(timeout=12)
        self.ended(pids | {'supervisor': supervisor})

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
