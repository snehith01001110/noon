#!/usr/bin/env python3
"""AM4: writes to a running task's workspace become `workspace_watch` edits for
every integration: real runtime, real PTY sessions, real files."""
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime
import test_git_activity as git_activity


def file_id(path):
    return base64.b64encode(os.fsencode(path)).decode()


class WorkspaceWatchTests(unittest.TestCase):
    setUp_runtime = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    launch = runtime.RuntimeTests.launch
    wait_output = runtime.RuntimeTests.wait_output
    events = git_activity.GitActivityTests.events
    command = git_activity.GitActivityTests.command
    wait_event = git_activity.GitActivityTests.wait_event

    def setUp(self):
        self.setUp_runtime()
        # Repository-local ignore rules decide what is output; a committed one so
        # every workspace has it.
        (self.repo/'.gitignore').write_text('build/\n*.log\n')
        (self.repo/'src').mkdir()
        (self.repo/'src/app.js').write_text('app\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'ignore rules')

    def start_shell(self):
        session = git_activity.GitActivityTests.start_shell(self, wait_available=False)
        self.wait_event(session, 'workspace_watch', 'observer_state', 'available')
        return session

    def edits(self, session, after=0):
        return [e for e in self.events(session) if e['seq'] > after and (e['source'], e['kind']) == ('workspace_watch', 'edit')]

    def mark(self, session):
        records = self.events(session)
        return records[-1]['seq'] if records else 0

    # OG3 reads Git's start and end from Trace2, which Noon projects from Git 2.54
    # (Debian 12's 2.39 isn't read: Git's writes there stay edits, a Known limit).
    @git_activity.requires_pinned_git
    def test_what_git_writes_in_the_workspace_isnt_an_edit(self):
        """OG3: a fast-forward bringing 200 files, a switch across 1,000, a
        reset --hard, a stash and its pop, run by the task in its terminal (so
        Trace2 sees them), journal no edit and no gap, ten times each; a file
        written two seconds after the last command ends is an edit again."""
        base = self.git('rev-parse', 'HEAD')
        self.git('switch', '-q', '-c', 'wide')
        for n in range(200):
            (self.repo/f'src/wide{n}.js').write_text(f'wide {n}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'wide')
        self.git('switch', '-q', '-c', 'thousand', base)
        for n in range(1000):
            (self.repo/f'src/many{n}.js').write_text(f'many {n}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'thousand')
        self.git('switch', '-q', 'main')
        session = self.start_shell()
        workspace = Path(session['workspace'])
        branch = session['branch']
        self.command(session, 'git status --short >/dev/null')
        time.sleep(1)
        before = self.mark(session)
        for _ in range(10):
            self.command(session, 'git merge -q --ff-only wide && git reset -q --hard ' + base)
            self.command(session, f'git switch -q --detach thousand && git switch -q {branch}')
        time.sleep(2)
        records = [e for e in self.events(session) if e['seq'] > before]
        self.assertEqual([e for e in records if e['source'] == 'workspace_watch' and e['kind'] in ('edit', 'observer_gap')], [])
        operations = [e['value'] for e in records if e['kind'] == 'git_operation']
        self.assertGreaterEqual(operations.count('merge:finished'), 10, operations)
        # A stash and its pop: the agent's own change is an edit, Git's aren't.
        (workspace/'src/app.js').write_text('mine\n')
        mine = self.wait_event(session, 'workspace_watch', 'edit', 'write', 'src/app.js', after=before)
        for _ in range(10):
            self.command(session, 'git stash -q && git stash pop -q')
        time.sleep(2)
        self.assertEqual(self.edits(session, mine['seq']), [])
        self.assertEqual((workspace/'src/app.js').read_text(), 'mine\n')
        # Two seconds after the last command, a write is the agent's again.
        self.command(session, 'sed -i.bak s/mine/later/ src/app.js && rm src/app.js.bak')
        later = self.wait_event(session, 'workspace_watch', 'edit', 'write', 'src/app.js', after=mine['seq'])
        # A merge Git refuses over 200 untracked files it would overwrite: its error
        # event is past the trace socket's datagram limit, so no exit arrives (OG3
        # review). The reader finds its process gone: the merge fails (a relist) and
        # the agent's next write is an edit within seconds, not ten minutes.
        for n in range(200):
            (workspace/f'src/wide{n}.js').write_text('mine\n')
        time.sleep(2)
        self.command(session, 'git merge -q wide 2>/dev/null; true')
        self.wait_event(session, 'git_trace2', 'git_operation', 'merge:failed', after=later['seq'])
        before = self.mark(session)
        time.sleep(1)
        (workspace/'src/app.js').write_text('after the refused merge\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'src/app.js', after=before)

    @git_activity.requires_pinned_git
    def test_a_merge_after_thousands_of_fixture_commands_isnt_an_edit(self):
        """MG3: a task that runs a test suite whose fixtures use Git inherits its trace
        target to them. After 5,000 such commands its own merge is still followed from
        start to finish, and what Git wrote is no edit."""
        self.git('switch', '-q', '-c', 'wide')
        for n in range(40):
            (self.repo/f'src/wide{n}.js').write_text(f'wide {n}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'wide')
        self.git('switch', '-q', 'main')
        fixture = self.root/'fixture'
        subprocess.run(['git', 'init', '-q', str(fixture)], check=True)
        session = self.start_shell()
        before = self.mark(session)
        for _ in range(20):
            self.command(session, f"seq 250 | xargs -P 8 -I N git -C '{fixture}' status >/dev/null")
        self.command(session, 'git merge -q --ff-only wide')
        self.wait_event(session, 'git_trace2', 'git_operation', 'merge:finished', after=before)
        time.sleep(2)
        records = [e for e in self.events(session) if e['seq'] > before]
        self.assertEqual([e for e in records if e['source'] == 'workspace_watch' and e['kind'] in ('edit', 'observer_gap')], [])
        self.assertEqual([e['value'] for e in records if e['kind'] == 'git_operation'],
                         ['merge:started', 'merge:finished'])

    def test_saves_become_edits_and_repeated_saves_repeat(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        (workspace/'README.md').write_text('one\n')
        first = self.wait_event(session, 'workspace_watch', 'edit', 'write', 'README.md')
        self.assertEqual(first['file_id'], file_id('README.md'))
        time.sleep(.5)
        # A second save of a file Git already reports dirty: git_status is silent,
        # the watcher isn't.
        (workspace/'README.md').write_text('two\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'README.md', after=first['seq'])
        time.sleep(.5)
        before = self.mark(session)
        for index in range(10):
            (workspace/'src/app.js').write_text(f'burst {index}\n')
            time.sleep(.01)
        time.sleep(1)
        burst = [e for e in self.edits(session, before) if e['file_id'] == file_id('src/app.js')]
        self.assertIn(len(burst), (1, 2), burst)

    def save(self, session, path, data, previous):
        """The user's own save through Noon (ED0)."""
        reply = self.client.call('files.write', dict(
            root={'session': session['id']}, id=file_id(path), base64=base64.b64encode(data).decode(),
            expected_digest=hashlib.sha256(previous).hexdigest()), timeout=30)
        self.assertEqual(reply['result'], 'written', reply)
        return reply

    def test_a_save_through_noon_is_not_an_edit(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        before = self.mark(session)
        self.save(session, 'README.md', b'saved by the user\n', b'fixture\n')
        (workspace/'control.txt').write_text('control\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'control.txt', after=before)
        time.sleep(1)
        files = {e['file_id'] for e in self.edits(session, before)}
        self.assertEqual(files, {file_id('control.txt')}, 'neither the save nor its temporary file')
        self.assertEqual((workspace/'README.md').read_text(), 'saved by the user\n')

    def test_a_write_after_the_save_window_is_an_edit_again(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        before = self.mark(session)
        self.save(session, 'README.md', b'saved by the user\n', b'fixture\n')
        # The window is 2 s from the save.
        time.sleep(2.5)
        self.assertEqual(self.edits(session, before), [])
        (workspace/'README.md').write_text('then the agent\n')
        edit = self.wait_event(session, 'workspace_watch', 'edit', 'write', 'README.md', after=before)
        self.assertEqual(edit['file_id'], file_id('README.md'))

    def test_ignored_symlinked_nested_internal_outside_and_deleted_paths_are_never_edits(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        before = self.mark(session)
        (workspace/'build').mkdir()
        (workspace/'build/out.o').write_text('ignored output\n')
        (workspace/'debug.log').write_text('ignored log\n')
        (workspace/'alias.md').symlink_to(workspace/'README.md')
        nested = workspace/'vendor/inner'
        nested.mkdir(parents=True)
        subprocess.run(['/usr/bin/git', 'init', '-q', str(nested)], check=True)
        (nested/'x.js').write_text('nested\n')
        (self.root/'outside.txt').write_text('outside the workspace\n')
        (workspace/'src/app.js').unlink()
        (workspace/'control.txt').write_text('control\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'control.txt', after=before)
        time.sleep(1)
        files = {e['file_id'] for e in self.edits(session, before)}
        self.assertEqual(files, {file_id('control.txt')})

    def test_writes_in_a_submodule_folder_never_drop_the_batch(self):
        # A declared submodule a new workspace never checks out: an empty folder.
        self.git('update-index', '--add', '--cacheinfo', f"160000,{self.git('rev-parse', 'HEAD')},vendor/lib")
        (self.repo/'.gitmodules').write_text('[submodule "lib"]\n\tpath = vendor/lib\n\turl = ../lib\n')
        self.git('add', '.gitmodules')
        self.git('commit', '-qm', 'submodule')
        session = self.start_shell()
        workspace = Path(session['workspace'])
        self.assertTrue((workspace/'vendor/lib').is_dir())
        before = self.mark(session)
        (workspace/'vendor/lib/x.c').write_text('inside the submodule\n')
        (workspace/'control.txt').write_text('control\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'control.txt', after=before)
        time.sleep(1)
        later = [e for e in self.events(session) if e['seq'] > before and e['source'] == 'workspace_watch']
        self.assertEqual({e['file_id'] for e in later if e['kind'] == 'edit'}, {file_id('control.txt')})
        self.assertEqual([e for e in later if e['kind'] == 'observer_gap'], [])

    def test_two_sessions_keep_their_own_workspaces(self):
        first = self.start_shell()
        second = self.start_shell()
        (Path(first['workspace'])/'README.md').write_text('first only\n')
        self.wait_event(first, 'workspace_watch', 'edit', 'write', 'README.md')
        time.sleep(1)
        self.assertEqual(self.edits(second), [])
        self.client.call('session.stop', {'id': first['id']})
        self.wait_state(first['id'], {'stopped'})
        (Path(second['workspace'])/'README.md').write_text('second\n')
        self.wait_event(second, 'workspace_watch', 'edit', 'write', 'README.md')

    def test_the_rate_cap_reports_a_gap_keeps_later_writes_and_the_terminal(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        before = self.mark(session)
        started = time.monotonic()
        for index in range(200):
            (workspace/f'many-{index:03}.txt').write_text('x\n')
        writing = time.monotonic() - started
        self.wait_event(session, 'workspace_watch', 'observer_gap', 'tracking_limit', after=before)
        time.sleep(1.5)
        elapsed = time.monotonic() - started
        count = len(self.edits(session, before))
        self.assertGreater(count, 0)
        self.assertLessEqual(count, 16 * (int(elapsed) + 1) + 16, (count, elapsed, writing))
        self.assertLess(count, 200)
        start = time.monotonic()
        self.command(session, "printf 'ok\\n'")
        self.assertLess(time.monotonic() - start, 5)
        time.sleep(1.2)
        later = self.mark(session)
        (workspace/'after.txt').write_text('after the burst\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'after.txt', after=later)

    def test_stop_is_prompt_while_a_loop_writes(self):
        session = self.start_shell()
        self.command(session, "(i=0; while :; do i=$((i+1)); printf '%s\\n' \"$i\" > \"loop-$((i % 40)).txt\"; done) &")
        self.wait_event(session, 'workspace_watch', 'edit', 'write')
        start = time.monotonic()
        self.client.call('session.stop', {'id': session['id']})
        self.assertLess(time.monotonic() - start, .7)
        self.wait_state(session['id'], {'stopped'})

    def test_a_hooked_write_is_both_a_hook_edit_and_a_workspace_edit(self):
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
    subprocess.run(command,shell=True,input=json.dumps(event).encode(),check=True,capture_output=True)
emit({'hook_event_name':'UserPromptSubmit'})
for count,line in enumerate(sys.stdin,1):
    event=json.loads(line)
    if event.pop('fixture_action',None)=='write':
        pathlib.Path(event['tool_input']['file_path']).write_text(event['tool_input']['content'])
    emit(event)
    print(f'ACK:{count}',flush=True)
''')
        fake.chmod(0o700)
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project, title='Hooked writer',
                                                         provider='Claude Code', program=str(fake), args=[], integration='claude_hooks'))
        self.wait_state(session['id'], {'running'})
        self.wait_event(session, 'workspace_watch', 'observer_state', 'available')
        # The fake's first hook comes after it set its terminal mode, which discards
        # input typed before it.
        self.wait_event(session, 'claude_hooks', 'provider_state', 'working')
        target = Path(session['workspace'])/'new.txt'
        packet = json.dumps(dict(hook_event_name='PostToolUse', tool_name='Write', tool_use_id='write',
                                 tool_input={'file_path': str(target), 'content': 'SECRET_WRITE'}, fixture_action='write')).encode() + b'\n'
        self.client.call('session.input', {'id': session['id'], 'data': base64.b64encode(packet).decode()})
        self.wait_output(session['id'], b'ACK:1')
        self.wait_event(session, 'claude_hooks', 'edit', 'Write', 'new.txt')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'new.txt')

    def test_serialized_events_never_name_the_workspace(self):
        session = self.start_shell()
        workspace = Path(session['workspace'])
        (workspace/'src/app.js').write_text('changed\n')
        (workspace/'SECRET_NAME.txt').write_text('SECRET_CONTENT\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'SECRET_NAME.txt')
        serialized = json.dumps(self.client.call('activity.read', {}))
        self.assertNotIn(session['workspace'], serialized)
        self.assertNotIn(str(self.root), serialized)
        self.assertNotIn('SECRET_CONTENT', serialized)

    def test_an_interrupted_task_observes_again_once_resumed(self):
        fake = self.root/'fake-claude-resume'
        fake.write_text('''#!/usr/bin/env python3
import json, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
print('ARGS:'+json.dumps(sys.argv[1:]), flush=True)
command=hooks['SessionStart'][0]['hooks'][0]['command']
subprocess.run(command,shell=True,input=json.dumps({'hook_event_name':'SessionStart','session_id':identity,'source':'resume' if resumed else 'startup'}).encode(),check=True)
for line in sys.stdin:
    print('GOT:'+line.strip(), flush=True)
''')
        fake.chmod(0o700)
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project, title='resume me',
                                                         provider='Claude Code', program=str(fake), args=[], integration='claude_hooks'))
        identity = session['id']
        self.wait_state(identity, {'running'})
        self.wait_event(session, 'workspace_watch', 'observer_state', 'available')
        workspace = Path(session['workspace'])
        # Kill the runtime (and with it the supervisor) in the middle of a burst.
        for index in range(30):
            (workspace/f'burst-{index}.txt').write_text('x\n')
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.assertEqual(self.state(identity)['state'], 'interrupted')
        interrupted = self.mark(session)
        self.client.call('session.resume', {'id': identity})
        self.wait_state(identity, {'running'})
        # The resumed supervisor starts a new watcher.
        before = self.wait_event(session, 'workspace_watch', 'observer_state', 'available', after=interrupted)['seq']
        (workspace/'after-resume.txt').write_text('observed again\n')
        self.wait_event(session, 'workspace_watch', 'edit', 'write', 'after-resume.txt', after=before)


if __name__ == '__main__':
    unittest.main()
