#!/usr/bin/env python3
"""PL5: a task's agent options (model, mode, others) reach the agent before Noon's
own options and before its instructions, are kept for Resume, and an option Noon
sets itself (or a bare `--`) is refused with nothing saved. Stand-in agents,
disposable repositories, private app data."""
import base64
import json
from pathlib import Path
import time
import unittest
import uuid

import test_runtime as runtime

FAKE_CLAUDE = '''#!/usr/bin/env python3
import json, pathlib, subprocess, sys
print('ARGS:' + json.dumps(sys.argv[1:]), flush=True)
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
subprocess.run(hooks['SessionStart'][0]['hooks'][0]['command'], shell=True,
               input=json.dumps({'hook_event_name':'SessionStart','session_id':identity,'source':'resume' if resumed else 'startup'}).encode())
for line in sys.stdin: pass
'''


class AgentOptionsTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def argv(self, identity, nth=1):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            lines = [l for l in self.output(identity).decode(errors='replace').splitlines() if l.startswith('ARGS:')]
            if len(lines) >= nth:
                return json.loads(lines[nth - 1][5:])
            time.sleep(.05)
        self.fail('the agent never printed its arguments')

    def start(self, options, error=False):
        fake = self.root / 'claude'
        fake.write_text(FAKE_CLAUDE)
        fake.chmod(0o700)
        params = dict(id=str(uuid.uuid4()), project_id=self.project, title='do the thing', provider='Claude Code',
                      program=str(fake), args=[], integration='claude_hooks', agent_options=options)
        return self.client.call('session.start', params, error=error), params

    def test_options_come_first_are_kept_for_resume_and_noons_own_are_refused(self):
        # EF1: Effort's option travels with the model and mode.
        options = ['--model', 'opus', '--permission-mode', 'plan', '--effort', 'high']
        session, params = self.start(options)
        self.wait_state(session['id'], {'running'})
        argv = self.argv(session['id'])
        self.assertEqual(argv[:6], options)
        self.assertEqual(argv[-2:], ['--', 'do the thing'])
        self.assertLess(argv.index('--permission-mode'), argv.index('--plugin-dir'))
        # The same launch again is the same task; other options are another launch.
        self.assertEqual(self.client.call('session.start', params)['id'], session['id'])
        self.assertIn('different launch', self.client.call('session.start', dict(params, agent_options=['--model', 'sonnet']), error=True))
        # Resume keeps them.
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'stopped', 'exited'})
        self.assertEqual(self.client.call('session.resume', {'id': session['id']})['state'], 'running')
        resumed = self.argv(session['id'], 2)
        self.assertEqual(resumed[:6], options)
        self.assertIn('--resume', resumed)
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'stopped', 'exited'})
        # Noon's own options and a bare `--` are refused; nothing saved.
        before = {s['id'] for s in self.client.call('snapshot')['sessions']}
        for bad in (['--plugin-dir', '/x'], ['--session-id', 'x'], ['--resume'], ['--'], ['--mcp-config', '{}'],
                    ['-c', 'hooks.Stop=[]'], ['-c', 'mcp_servers.noon.command="x"'], ['--add-dir', '/x']):
            self.assertTrue(self.start(bad, error=True)[0], bad)
        self.assertEqual({s['id'] for s in self.client.call('snapshot')['sessions']}, before)
        # A plain command takes its own arguments, not agent options.
        plain = dict(id=str(uuid.uuid4()), project_id=self.project, title='x', provider='Shell', program='/bin/sh',
                     args=['-c', 'true'], agent_options=['--model', 'x'])
        self.assertIn('Claude Code and Codex', self.client.call('session.start', plain, error=True))


    def test_a_model_or_effort_changed_in_the_terminal_is_kept_on_the_task(self):
        # `agent_choice`: Claude Code's hooks name its effort; `/model` reaches no hook
        # but saves the model in its settings, read at a session's start and a turn's
        # end. The launched effort and the first saved model are the baseline; only a
        # later change is kept, and a subagent's effort isn't the task's.
        config = self.root / 'claude-config'
        config.mkdir()
        settings = config / 'settings.json'
        settings.write_text(json.dumps({'model': 'sonnet'}))
        fake = self.root / 'claude'
        fake.write_text(FAKE_CLAUDE.replace("subprocess.run(hooks['SessionStart']", f'''import os, time
os.environ['CLAUDE_CONFIG_DIR'] = {str(config)!r}
def hook(name, **fields):
    subprocess.run(hooks[name][0]['hooks'][0]['command'], shell=True,
                   input=json.dumps(dict(hook_event_name=name, session_id=identity, **fields)).encode())
subprocess.run(hooks['SessionStart']''').replace("for line in sys.stdin: pass\n", f'''hook('Stop', effort={{'level': 'high'}})
time.sleep(.3)
print('FIRST_TURN', flush=True)
time.sleep(.5)
hook('Stop', agent_id='sub-1', effort={{'level': 'low'}})
# Saved by another terminal, then a follow-up prompt typed here: the change was
# made before that typing, so it is only this task's baseline.
pathlib.Path({str(settings)!r}).write_text(json.dumps({{'model': 'haiku'}}))
print('SAVED_ELSEWHERE', flush=True)
sys.stdin.readline()
hook('Stop', effort={{'level': 'high'}})
print('SECOND_TURN', flush=True)
sys.stdin.readline()
pathlib.Path({str(settings)!r}).write_text(json.dumps({{'model': 'opus', 'modelSettings': {{}}}}))
print('SAVED_HERE', flush=True)
# The next prompt, typed key by key, before the turn ends.
sys.stdin.readline()
hook('Stop', effort={{'level': 'max'}})
time.sleep(.5)
'''))
        fake.chmod(0o700)
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='fix it', provider='Claude Code',
                                               program=str(fake), args=[], integration='claude_hooks',
                                               agent_options=['--effort', 'high']))
        deadline = time.monotonic() + 10
        while b'FIRST_TURN' not in self.output(identity) and time.monotonic() < deadline:
            time.sleep(.05)
        time.sleep(.2)
        first = self.state(identity)
        self.assertEqual((first.get('agent_model'), first.get('agent_effort'), first.get('agent_choice_at')), (None, None, None))
        deadline = time.monotonic() + 10
        while b'SAVED_ELSEWHERE' not in self.output(identity) and time.monotonic() < deadline:
            time.sleep(.05)
        # Past the second a file system's times may be rounded to.
        time.sleep(1.5)
        self.client.call('session.input', {'id': identity, 'data': base64.b64encode(b'a follow-up prompt\n').decode()})
        deadline = time.monotonic() + 10
        while b'SECOND_TURN' not in self.output(identity) and time.monotonic() < deadline:
            time.sleep(.05)
        time.sleep(.3)
        self.assertIsNone(self.state(identity).get('agent_model'))
        # The user types `/model opus` in this task's terminal.
        self.client.call('session.input', {'id': identity, 'data': base64.b64encode(b'/model opus\n').decode()})
        deadline = time.monotonic() + 10
        while b'SAVED_HERE' not in self.output(identity) and time.monotonic() < deadline:
            time.sleep(.05)
        time.sleep(1.5)
        for key in b'a prompt long enough to push older keystrokes out of a short log ' * 2 + b'\n':
            self.client.call('session.input', {'id': identity, 'data': base64.b64encode(bytes([key])).decode()})
        self.wait_state(identity, {'exited', 'stopped'})
        record = self.state(identity)
        self.assertEqual((record.get('agent_model'), record.get('agent_effort')), ('opus', 'max'))
        self.assertIsInstance(record.get('agent_choice_at'), int)
        # The snapshot the app reads carries them.
        shown = next(s for s in self.client.call('snapshot')['sessions'] if s['id'] == identity)
        self.assertEqual((shown.get('agent_model'), shown.get('agent_effort')), ('opus', 'max'))

    def test_the_agents_terminal_title_becomes_the_tasks_title(self):
        # PL6: an OSC title Claude sets (split across writes, with a spinner glyph)
        # is kept on the task; a bare product name and an id aren't titles; the
        # newest title is kept even when the agent ends within 2 s of the last one
        # sent (the review's case), and the terminal's bytes are unchanged.
        fake = self.root / 'claude'
        fake.write_text(FAKE_CLAUDE.replace("for line in sys.stdin: pass\n", """import time
out = sys.stdout.buffer
for chunk, pause in ((b'\\x1b]0;Claude Code\\x07', .3), (b'\\x1b]0;01a1e61b-b52e-74c2-92ab-dfb9d24f9baf\\x07', .3),
                     (b'\\x1b]2;\\xe2\\x9c\\xb3 Fix the lo', .2), (b'gin bug\\x1b\\\\', 1.0),
                     (b'\\x1b]0;\\xe2\\x9c\\xb3 Fix the login bug and its test\\x07', 0)):
    out.write(chunk); out.flush(); time.sleep(pause)
"""))
        fake.chmod(0o700)
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='fix it', provider='Claude Code',
                                               program=str(fake), args=[], integration='claude_hooks'))
        self.wait_state(identity, {'exited', 'stopped'})
        record = self.state(identity)
        self.assertEqual((record.get('agent_title'), record.get('agent_title_source')), ('Fix the login bug and its test', 'terminal'))
        self.assertIn(b'\x1b]2;\xe2\x9c\xb3 Fix the login bug\x1b\\', self.output(identity))

    def test_a_plain_commands_terminal_title_is_not_a_task_title(self):
        # PL6 review: a shell's or another program's tab title (a folder, a command)
        # isn't the agent's title; only Claude Code's and Codex's count.
        script = self.root / 'titled'
        script.write_text("#!/bin/sh\nprintf '\\033]0;user@host: ~/workspaces/x\\007'; sleep 0.5\n")
        script.chmod(0o700)
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='fix it', provider='Gemini CLI',
                                               program=str(script), args=[]))
        self.wait_state(identity, {'exited', 'stopped'})
        self.assertIsNone(self.state(identity).get('agent_title'))
        self.assertIn(b'\x1b]0;user@host', self.output(identity))

    def test_rename_names_the_task_and_an_ended_task_keeps_when_it_ended(self):
        # PL7: `session.rename` stores the user's own name (cleaned; empty clears it;
        # too long or a copy refused), and a task records when it ended, kept across
        # later saves (a rename) and cleared when it runs again.
        fake = self.root / 'claude'
        fake.write_text(FAKE_CLAUDE)
        fake.chmod(0o700)
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='fix it', provider='Claude Code',
                                               program=str(fake), args=[], integration='claude_hooks'))
        self.wait_state(identity, {'running'})
        self.assertIsNone(self.state(identity).get('ended_at'))
        renamed = self.client.call('session.rename', {'id': identity, 'title': '  Auth\u202e week\n  '})
        self.assertEqual(renamed['user_title'], 'Auth week')
        self.assertEqual(self.state(identity)['user_title'], 'Auth week')
        self.assertIn('200', self.client.call('session.rename', {'id': identity, 'title': 'x' * 201}, error=True))
        self.assertTrue(self.client.call('session.rename', {'id': 'nope', 'title': 'x'}, error=True))
        before = int(time.time() * 1000)
        self.client.call('session.stop', {'id': identity})
        ended = self.wait_state(identity, {'stopped', 'exited'})
        self.assertGreaterEqual(ended['ended_at'], before)
        self.assertEqual(ended['user_title'], 'Auth week')
        time.sleep(.05)
        self.client.call('session.rename', {'id': identity, 'title': ''})
        cleared = self.state(identity)
        self.assertNotIn('user_title', cleared)
        self.assertEqual(cleared['ended_at'], ended['ended_at'], 'a later save keeps when it ended')
        self.assertEqual(self.client.call('session.resume', {'id': identity})['state'], 'running')
        self.assertIsNone(self.state(identity).get('ended_at'))
        self.client.call('session.stop', {'id': identity})
        self.wait_state(identity, {'stopped', 'exited'})

if __name__ == '__main__':
    unittest.main()
