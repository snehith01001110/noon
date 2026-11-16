#!/usr/bin/env python3
"""PL4: trust once per project. A private HOME (never the user's): with the
project's agents trusted, a Claude Code task's workspace gets
`projects[<workspace>].hasTrustDialogAccepted` in that home's `.claude.json`
(nothing else changes, and Workspace Cleanup removes it again), and a Codex task
gets one `-c projects={...}` option; not asked or "keep asking", neither. A
missing or damaged settings file is never created or changed."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
import uuid

import test_runtime as runtime

FAKE_CLAUDE = '''#!/usr/bin/env python3
import json, os, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
identity = sys.argv[sys.argv.index('--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
subprocess.run(hooks['SessionStart'][0]['hooks'][0]['command'], shell=True,
               input=json.dumps({'hook_event_name':'SessionStart','session_id':identity,'source':'startup'}).encode())
config = pathlib.Path(os.environ['HOME'])/'.claude.json'
try: projects = json.loads(config.read_text()).get('projects', {})
except Exception: projects = {}
here = os.path.realpath(os.getcwd())
print('TRUSTED:' + str(bool(projects.get(here, {}).get('hasTrustDialogAccepted'))), flush=True)
for line in sys.stdin: pass
'''
FAKE_CODEX = '''#!/bin/sh
case "$*" in
  --version) echo 'codex-cli 0.169.0'; exit 0;;
  --help) echo '--no-daemon --config [PROMPT]'; exit 0;;
  'features list') echo 'hooks stable true'; exit 0;;
esac
printf '%s\\n' "$@" > "$ARGV_LOG"
sleep 60
'''


class AgentTrustTests(unittest.TestCase):
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-agent-trust-')
        self.root = Path(self.temp.name).resolve()
        self.home = self.root / 'home'
        self.home.mkdir()
        self.config = self.home / '.claude.json'
        self.original = '{\n  "numStartups": 4,\n  "projects": {\n    "/somewhere/else": {"allowedTools": ["Read"]}\n  }\n}\n'
        self.config.write_text(self.original)
        self.repo = self.root / 'repo'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 'atlas-tests@example.invalid')
        self.git('config', 'user.name', 'Atlas Tests')
        (self.repo / 'README.md').write_text('fixture\n')
        self.git('add', 'README.md')
        self.git('commit', '-qm', 'fixture')
        self.fake = self.root / 'claude'
        self.fake.write_text(FAKE_CLAUDE)
        self.fake.chmod(0o700)
        self.codex = self.root / 'codex'
        self.codex.write_text(FAKE_CODEX)
        self.codex.chmod(0o700)
        self.argv = self.root / 'codex-argv'
        self.directory = self.root / 'state'
        env = dict(os.environ, HOME=str(self.home), ARGV_LOG=str(self.argv))
        env.pop('CLAUDE_CONFIG_DIR', None)
        env.pop('CODEX_HOME', None)
        self.client = runtime.Client(self.directory, env=env)
        self.client.call('hello')
        self.project = self.client.call('project.add', {'path': str(self.repo)})['id']

    def tearDown(self):
        self.client.close()
        self.temp.cleanup()

    def project_trust(self):
        return next(p for p in self.client.call('snapshot')['projects'] if p['id'] == self.project).get('agent_trust')

    def claude_task(self):
        identity = str(uuid.uuid4())
        self.client.call('session.start', dict(id=identity, project_id=self.project, title='trust me', provider='Claude Code',
                                               program=str(self.fake), args=[], integration='claude_hooks'))
        self.wait_state(identity, {'running'})
        deadline = time.monotonic() + 10
        while b'TRUSTED:' not in self.output(identity) and time.monotonic() < deadline:
            time.sleep(.05)
        return identity, self.output(identity)

    def stop(self, identity):
        self.client.call('session.stop', {'id': identity})
        return self.wait_state(identity, {'stopped', 'exited'})

    def test_claude_code_trusts_only_when_the_project_says_so_and_forgets_at_cleanup(self):
        self.assertIn('agent_trust_v1', self.client.call('hello')['capabilities'])
        self.assertEqual(self.project_trust(), 'unset')
        # Not asked yet: nothing written.
        task, text = self.claude_task()
        self.assertIn(b'TRUSTED:False', text)
        self.assertEqual(self.config.read_text(), self.original)
        self.stop(task)
        # "Keep asking": nothing written.
        self.client.call('project.agent_trust.set', {'id': self.project, 'trusted': False})
        self.assertEqual(self.project_trust(), 'ask')
        task, text = self.claude_task()
        self.assertIn(b'TRUSTED:False', text)
        self.assertEqual(self.config.read_text(), self.original)
        self.stop(task)
        # Trusted: the workspace's one key, the rest byte for byte.
        self.client.call('project.agent_trust.set', {'id': self.project, 'trusted': True})
        self.assertEqual(self.project_trust(), 'trusted')
        task, text = self.claude_task()
        self.assertIn(b'TRUSTED:True', text)
        workspace = self.state(task)['workspace']
        edited = self.config.read_text()
        entry = json.dumps(workspace) + ':{"hasTrustDialogAccepted":true},'
        self.assertEqual(edited, self.original.replace('"projects": {', '"projects": {' + entry, 1))
        session = self.stop(task)
        # Workspace Cleanup takes the entry with the workspace: the original bytes.
        preview = self.client.call('session.workspace.cleanup.preview', {'id': task, 'target_ref': 'refs/heads/main'})
        self.assertTrue(preview['eligible'], preview)
        request = dict(version=1, request_id=str(uuid.uuid4()), confirmed=True, session_id=task, workspace=session['workspace'],
                       branch=session['branch'], base_commit=session['base_commit'], expected_head=preview['workspace_head'],
                       target_ref=preview['target_ref'], expected_target=preview['target_commit'])
        result = self.client.call('session.workspace.cleanup.commit', {'request': request, 'external_writers_closed': True}, timeout=35)
        self.assertEqual(result['kind'], 'removed', result)
        self.assertEqual(self.config.read_text(), self.original)

    def test_a_missing_or_damaged_settings_file_is_left_alone(self):
        self.client.call('project.agent_trust.set', {'id': self.project, 'trusted': True})
        self.config.unlink()
        task, text = self.claude_task()
        self.assertIn(b'TRUSTED:False', text)
        self.assertFalse(self.config.exists(), 'created a settings file')
        self.stop(task)
        self.config.write_text('{"projects": {broken')
        task, text = self.claude_task()
        self.assertEqual(self.config.read_text(), '{"projects": {broken')
        self.stop(task)

    def test_codex_gets_one_trust_option_only_when_trusted(self):
        def start():
            self.argv.unlink(missing_ok=True)
            identity = str(uuid.uuid4())
            self.client.call('session.start', dict(id=identity, project_id=self.project, title='trust me', provider='Codex',
                                                   program=str(self.codex), args=[], integration='codex_terminal'))
            self.wait_state(identity, {'running'})
            deadline = time.monotonic() + 10
            while not self.argv.exists() and time.monotonic() < deadline:
                time.sleep(.05)
            return identity, self.argv.read_text().splitlines()
        task, argv = start()
        self.assertFalse(any(a.startswith('projects=') for a in argv), argv)
        self.stop(task)
        self.client.call('project.agent_trust.set', {'id': self.project, 'trusted': True})
        task, argv = start()
        workspace = os.path.realpath(self.state(task)['workspace'])
        self.assertIn(f'projects={{"{workspace}"={{trust_level="trusted"}}}}', argv)
        self.assertLess(argv.index('-c'), argv.index('--'), argv)
        self.stop(task)
        # The user's own Codex settings were never written.
        self.assertFalse((self.home / '.codex' / 'config.toml').exists())


if __name__ == '__main__':
    unittest.main()
