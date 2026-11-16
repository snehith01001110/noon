#!/usr/bin/env python3
"""PL5: a task's agent options (model, mode, others) reach the agent before Noon's
own options and before its instructions, are kept for Resume, and an option Noon
sets itself (or a bare `--`) is refused with nothing saved. Stand-in agents,
disposable repositories, private app data."""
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
        options = ['--model', 'opus', '--permission-mode', 'plan']
        session, params = self.start(options)
        self.wait_state(session['id'], {'running'})
        argv = self.argv(session['id'])
        self.assertEqual(argv[:4], options)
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
        self.assertEqual(resumed[:4], options)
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


if __name__ == '__main__':
    unittest.main()
