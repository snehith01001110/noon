#!/usr/bin/env python3
"""Workspace writes by any program become activity (AM4): real runtime, PTY and watcher."""
import base64
import json
import os
from pathlib import Path
import signal
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime
import test_git_activity as git_activity

SOURCE = 'workspace_watch'


def file_id(path):
    return base64.b64encode(os.fsencode(path)).decode()


class WorkspaceWatchTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    events = git_activity.GitActivityTests.events
    wait_event = git_activity.GitActivityTests.wait_event
    command = git_activity.GitActivityTests.command

    def start_shell(self, command=None):
        session = git_activity.GitActivityTests.start_shell(self, command)
        self.wait_event(session, SOURCE, 'observer_state', 'available')
        return session

    def edits(self, session, after=0):
        return [base64.b64decode(e['file_id']).decode() for e in self.events(session)
                if e['seq'] > after and (e['source'], e['kind']) == (SOURCE, 'edit')]

    def last_seq(self, session):
        return max((e['seq'] for e in self.events(session)), default=0)

    def test_saves_become_edits_and_repeated_saves_repeat(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        (workspace/'README.md').write_text('first\n')
        first = self.wait_event(session, SOURCE, 'edit', 'write', 'README.md')
        self.assertEqual(first['file_id'], file_id('README.md'))
        time.sleep(.5)
        (workspace/'README.md').write_text('second\n')
        self.wait_event(session, SOURCE, 'edit', 'write', 'README.md', after=first['seq'])
        mark = self.last_seq(session)
        for index in range(10):
            (workspace/'README.md').write_text(f'burst {index}\n')
            time.sleep(.01)
        time.sleep(1)
        self.assertIn(len(self.edits(session, mark)), (1, 2))
        # A shell command's write counts too: whoever writes is observed.
        self.command(session, 'printf more >> notes.txt')
        self.wait_event(session, SOURCE, 'edit', 'write', 'notes.txt')

    def test_ignored_symlinks_nested_git_outside_and_deletions_never_edit(self):
        (self.repo/'.gitignore').write_text('build/\n*.log\n')
        self.git('add', '.gitignore')
        self.git('commit', '-qm', 'ignore rules')
        session = self.start_shell()
        workspace = Path(session['workspace'])
        mark = self.last_seq(session)
        (workspace/'build').mkdir()
        (workspace/'build/out.o').write_text('x')
        (workspace/'app.log').write_text('x')
        (workspace/'link').symlink_to(workspace/'README.md')
        nested = workspace/'vendor/lib'
        nested.mkdir(parents=True)
        subprocess.run(['/usr/bin/git', 'init', '-q', str(nested)], check=True)
        (nested/'x.c').write_text('x')
        outside = self.root/'outside.txt'
        outside.write_text('x')
        (workspace/'README.md').unlink()
        (workspace/'control.txt').write_text('x')
        self.wait_event(session, SOURCE, 'edit', 'write', 'control.txt', after=mark)
        time.sleep(1)
        self.assertEqual(self.edits(session, mark), ['control.txt'])

    def test_two_sessions_keep_their_own_workspaces(self):
        first = self.start_shell()
        second = self.start_shell()
        (Path(first['workspace'])/'one.txt').write_text('1')
        (Path(second['workspace'])/'two.txt').write_text('2')
        self.wait_event(first, SOURCE, 'edit', 'write', 'one.txt')
        self.wait_event(second, SOURCE, 'edit', 'write', 'two.txt')
        time.sleep(.6)
        self.assertEqual(self.edits(first), ['one.txt'])
        self.assertEqual(self.edits(second), ['two.txt'])

    def test_a_burst_past_the_cap_is_a_gap_and_the_terminal_stays_responsive(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        started = time.monotonic()
        for index in range(200):
            (workspace/f'f{index:03}.txt').write_text('x')
        self.wait_event(session, SOURCE, 'observer_gap', 'tracking_limit')
        time.sleep(1.5)
        seconds = time.monotonic() - started
        self.assertLessEqual(len(self.edits(session)), 16 * seconds + 16)
        self.command(session, 'printf ok')
        mark = self.last_seq(session)
        time.sleep(1.1)
        (workspace/'late.txt').write_text('x')
        self.wait_event(session, SOURCE, 'edit', 'write', 'late.txt', after=mark)

    def test_stop_is_prompt_while_a_background_loop_writes(self):
        session = self.start_shell("(while :; do printf x >> busy.txt; sleep 0.01; done) & "
                                   "printf 'PID:%s:retained\\n' \"$$\"; while IFS= read -r line; do eval \"$line\"; done")
        self.wait_event(session, SOURCE, 'edit', 'write', 'busy.txt')
        started = time.monotonic()
        self.client.call('session.stop', {'id': session['id']})
        self.assertLess(time.monotonic() - started, .7)
        self.wait_state(session['id'], {'stopped'})

    def test_a_supervisor_killed_mid_burst_leaves_later_tasks_observed(self):
        session = self.start_shell("(while :; do printf x >> busy.txt; sleep 0.005; done) & "
                                   "printf 'PID:%s:retained\\n' \"$$\"; while IFS= read -r line; do eval \"$line\"; done")
        self.wait_event(session, SOURCE, 'edit', 'write', 'busy.txt')
        children = subprocess.run(['pgrep', '-P', str(self.client.process.pid)], capture_output=True, text=True).stdout.split()
        supervisors = [int(pid) for pid in children if subprocess.run(['ps', '-p', pid, '-o', 'command='],
                       capture_output=True, text=True).stdout.strip() == str(runtime.BINARY) + ' supervise']
        self.assertEqual(len(supervisors), 1)
        os.kill(supervisors[0], signal.SIGKILL)
        self.wait_state(session['id'], {'failed', 'interrupted', 'exited'})
        # The runtime and a restarted runtime both observe new tasks from scratch.
        second = self.start_shell()
        (Path(second['workspace'])/'after-kill.txt').write_text('x')
        self.wait_event(second, SOURCE, 'edit', 'write', 'after-kill.txt')
        self.client.call('session.stop', {'id': second['id']})
        self.wait_state(second['id'], {'stopped'})
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        third = self.start_shell()
        (Path(third['workspace'])/'after-restart.txt').write_text('x')
        self.wait_event(third, SOURCE, 'edit', 'write', 'after-restart.txt')

    def test_a_hooked_write_is_seen_by_the_hook_and_the_workspace(self):
        fake = self.root/'activity-provider'
        fake.write_text('''#!/usr/bin/env python3
import json, os, pathlib, subprocess, sys, tty
if sys.argv[1:]==['--version']:
    print('2.1.289 (Claude Code)');sys.exit(0)
tty.setcbreak(sys.stdin.fileno())
plugin=pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
identity=sys.argv[sys.argv.index('--session-id')+1]
hooks=json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
def emit(event):
    event.setdefault('session_id',identity)
    command=hooks[event['hook_event_name']][0]['hooks'][0]['command']
    result=subprocess.run(command,shell=True,input=json.dumps(event).encode(),capture_output=True)
    assert result.returncode==0,result
emit({'hook_event_name':'UserPromptSubmit'})
for count,line in enumerate(sys.stdin,1):
    event=json.loads(line)
    if event.pop('fixture_action',None)=='write':
        pathlib.Path(event['tool_input']['file_path']).write_text(event['tool_input']['content'])
    emit(event)
    print(f'ACK:{count}',flush=True)
''')
        fake.chmod(0o700)
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project,
            title='Watcher and hook fixture', provider='Claude Code', program=str(fake), args=[], integration='claude_hooks'))
        self.wait_state(session['id'], {'running'})
        self.wait_event(session, SOURCE, 'observer_state', 'available')
        # The fake reports its prompt only after its terminal mode is set, which
        # flushes earlier input.
        self.wait_event(session, 'claude_hooks', 'provider_state', 'working')
        target = Path(session['workspace'])/'new.txt'
        packet = json.dumps(dict(hook_event_name='PostToolUse', tool_name='Write', tool_use_id='write',
            tool_input={'file_path': str(target), 'content': 'SECRET_WRITE'}, fixture_action='write')).encode()+b'\n'
        self.client.call('session.input', {'id': session['id'], 'data': base64.b64encode(packet).decode()})
        hook = self.wait_event(session, 'claude_hooks', 'edit', 'Write', 'new.txt')
        watched = self.wait_event(session, SOURCE, 'edit', 'write', 'new.txt')
        self.assertEqual(hook['file_id'], watched['file_id'])

    def test_events_never_carry_the_workspace_path_or_contents(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        (workspace/'secret.txt').write_text('SECRET_CONTENT')
        self.wait_event(session, SOURCE, 'edit', 'write', 'secret.txt')
        text = json.dumps(self.events(session))
        self.assertNotIn(str(workspace), text)
        self.assertNotIn(str(self.root), text)
        self.assertNotIn('SECRET_CONTENT', text)


if __name__ == '__main__':
    unittest.main()
