#!/usr/bin/env python3
"""Codex metadata contract fixtures; never launch an authenticated provider."""
import base64
import json
import os
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime

BINARY = runtime.BINARY
Client = runtime.Client


class CodexActivityTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def fake_provider(self, version='0.160.0', hooks=True, probe_delay=0, feature_padding=0):
        fake = self.root / 'fake-codex'
        body = fake.with_suffix('.py')
        body.write_text('''import json, os, pathlib, shlex, subprocess, sys, tomllib, tty
fixture = pathlib.Path(sys.argv.pop(1))
fixture.with_suffix('.argv').write_text(json.dumps(sys.argv[1:]))
hooks = {}
for index, arg in enumerate(sys.argv):
    # Codex splits -c paths on dots. Plugin keys may include @, which a
    # whole TOML document would require quoted. Only parse hook declarations.
    if arg == '-c' and sys.argv[index+1].startswith('hooks.'):
        hooks.update(tomllib.loads(sys.argv[index+1])['hooks'])
if not hooks:
    print('TERMINAL_FALLBACK', flush=True)
    for line in sys.stdin: print('ECHO:'+line.strip(), flush=True)
    sys.exit()
tty.setcbreak(sys.stdin.fileno())
fixture.with_suffix('.commands').write_text(json.dumps({k:v[0]['hooks'][0]['command'] for k,v in hooks.items()}))
fixture.with_suffix('.env').write_text(json.dumps({k:v for k,v in os.environ.items() if k.startswith('ATLAS_CODEX_')}))
counter = 0
def emit(event):
    global counter
    counter += 1
    pad = event.pop('pad_bytes', 0)
    if pad: event['tool_response'] = {'content':[{'type':'image','data':'A'*pad}]}
    event.setdefault('session_id', 'provider-thread')
    event.setdefault('turn_id', 'turn-one')
    event.setdefault('cwd', os.getcwd())
    command = hooks[event['hook_event_name']][0]['hooks'][0]['command']
    # Through a shell, as Codex runs hooks (with the user's shell, `-c`): the
    # program is `$ATLAS_CODEX_HOOK`.
    result = subprocess.run(['/bin/sh', '-c', command], input=json.dumps(event).encode(), capture_output=True)
    # AC2: a hook prints nothing, or one line telling the agent about the
    # project's other tasks (another task runs beside this one in some tests).
    told = result.stdout.decode().splitlines()
    assert result.returncode == 0 and result.stderr == b'' and (
        not told or (len(told) == 1 and set(json.loads(told[0])) == {'hookSpecificOutput'})), result
    print('ACK:'+str(counter)+':'+str(os.getpid())+':retained-marker', flush=True)
def spawn(seconds, own):
    # Codex starts a command in a session of its own, an MCP server in a group of its own.
    subprocess.Popen(['/bin/sleep', str(seconds)], start_new_session=own == 'session',
                     process_group=0 if own == 'group' else None)
    print('ACK:spawn', flush=True)
emit({'hook_event_name':'SessionStart', 'source':'startup'})
emit({'hook_event_name':'UserPromptSubmit'})
print('PROMPT:'+sys.argv[-1], flush=True)
for line in sys.stdin:
    event = json.loads(line)
    spawn(**event['spawn']) if 'spawn' in event else emit(event)
''')
        # Metadata probes do not pay Python interpreter/import startup costs.
        fake.write_text('''#!/bin/sh
/bin/sleep PROBE_DELAY
case \"$*\" in
  --version) echo 'codex-cli VERSION'; exit 0;;
  '--no-daemon --help') echo '--config [PROMPT]'; exit 0;;
  'debug models --bundled') exec /bin/cat CATALOG;;
  'features list')
    printf '%FEATURE_PADDINGs\\n' ''
    echo 'hooks stable ENABLED'; exit 0;;
esac
exec python3 BODY \"$0\" \"$@\"
'''.replace('PROBE_DELAY', str(probe_delay)).replace('FEATURE_PADDING', str(feature_padding)).replace('VERSION', version).replace('ENABLED', 'true' if hooks else 'false').replace('BODY', shlex.quote(str(body))).replace('CATALOG', shlex.quote(str(fake.with_suffix('.catalog')))))
        fake.chmod(0o700)
        return fake

    def start_codex(self, fake=None, **overrides):
        fake = fake or self.fake_provider()
        args = dict(id=str(uuid.uuid4()), project_id=self.project,
                    title='-literal $(touch injected)\nsecond line', provider='Codex',
                    program=str(fake), args=[], integration='codex_hooks')
        args.update(overrides)
        session = self.client.call('session.start', args)
        self.wait_state(session['id'], {'running'})
        self.wait_agent(session, 'working')
        return session, args

    def test_a_model_or_effort_changed_in_the_terminal_is_kept_on_the_task(self):
        # `agent_choice`: Codex's hooks name its model; its `/model` picker saves the
        # effort in its configuration (the active profile's first), read at a session's
        # start and a turn's end. The first values are the baseline; only a change is
        # kept, and a subagent's model isn't the task's.
        home = self.root / 'codex-home'
        home.mkdir()
        config = home / 'config.toml'
        config.write_text('model_reasoning_effort = "low"\n')
        fake = self.fake_provider()
        body = fake.with_suffix('.py')
        body.write_text(body.read_text().replace('fixture = pathlib.Path', f'os.environ["CODEX_HOME"] = {str(home)!r}\nfixture = pathlib.Path', 1))
        session, _ = self.start_codex(fake, agent_options=['--model', 'gpt-5.5'])
        self.emit(session, 'Stop', model='gpt-5.5')
        first = self.state(session['id'])
        self.assertEqual((first.get('agent_model'), first.get('agent_effort')), (None, None))
        self.emit(session, 'UserPromptSubmit', turn_id='turn-two', model='gpt-5.4')
        config.write_text('profile = "work"\nmodel_reasoning_effort = "low"\n[profiles.work]\nmodel_reasoning_effort = "high"\n')
        self.emit(session, 'Stop', turn_id='turn-two', model='gpt-5.4')
        # A subagent's model, after the turn, changes nothing.
        self.emit(session, 'PreToolUse', turn_id='turn-two', agent_id='sub-1', tool_name='Bash', tool_use_id='call-1',
                  model='gpt-5.4-mini', tool_input={'command': 'true'})
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and self.state(session['id']).get('agent_effort') is None:
            time.sleep(.05)
        record = self.state(session['id'])
        self.assertEqual((record.get('agent_model'), record.get('agent_effort')), ('gpt-5.4', 'high'))
        self.assertIsInstance(record.get('agent_choice_at'), int)
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'stopped', 'exited'})

    def wait_agent(self, session, expected):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            state = self.state(session['id'])
            if state.get('agent_state') == expected:
                return state
            time.sleep(.02)
        self.fail(f'expected {expected}: {state}')

    def emit(self, session, name, **fields):
        before = self.output(session['id']).count(b'ACK:')
        raw = json.dumps(dict(hook_event_name=name, **fields)).encode() + b'\n'
        self.client.call('session.input', {'id':session['id'], 'data':base64.b64encode(raw).decode()})
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if self.output(session['id']).count(b'ACK:') > before:
                # Drain the supervisor's bounded poll without assuming ACK order.
                time.sleep(.05)
                return
            time.sleep(.02)
        self.fail('hook fixture did not acknowledge: ' + name)

    def events(self):
        # Every page: workspace writes (AM4) share the journal.
        records, cursor = [], None
        while True:
            page = self.client.call('activity.read', {'cursor': cursor})
            records.extend(page['events'])
            if not page['has_more']:
                return records
            cursor = page['next_cursor']

    def plugin_provider(self):
        home = self.root / 'private codex'
        home.mkdir()
        config = home / 'config.toml'
        config.write_text('model = "fixture"\n')
        path = os.pathsep.join([str(Path(shutil.which('python3')).parent), '/usr/bin', '/bin', '/usr/sbin', '/sbin'])
        (self.root / '.zprofile').write_text(f'export PATH={shlex.quote(path)}\n')
        env = dict(HOME=str(self.root), ZDOTDIR=str(self.root), CODEX_HOME=str(home), PATH=path)
        self.client.close()
        self.client = Client(self.directory, env=env)
        fake = self.fake_provider('0.180.0')
        fake.write_text(fake.read_text().replace("echo 'hooks stable true'", """
    if grep -q 'plugins = false' "$CODEX_HOME/config.toml"; then
        echo 'plugins stable false'
    else
        echo 'plugins stable true'
    fi
    echo 'hooks stable true'"""))
        return fake, home, env

    def test_codex_plugin_is_private_to_a_chat_and_recreated_on_resume(self):
        fake, home, env = self.plugin_provider()
        cache = home / 'plugins/cache'
        config = home / 'config.toml'

        def declaration(session):
            argv = json.loads(fake.with_suffix('.argv').read_text())
            self.assertIn('tui.terminal_title=["thread-title"]', argv)
            self.assertFalse(any(a.startswith('mcp_servers.') for a in argv))
            key, = [a for a in argv if a.startswith('plugins.noon@')]
            path = cache / key.split('@')[1].removesuffix('.enabled=true')
            self.assertTrue(path.is_symlink())
            self.assertEqual(path.resolve().parent, self.directory / 'codex-plugins')
            mcp = json.loads((path / 'noon/local/.mcp.json').read_text())
            args = mcp['mcpServers']['noon']['args']
            self.assertEqual(args[args.index('--session') + 1], session['id'])
            self.assertEqual(args[args.index('--project') + 1], self.project)
            self.assertTrue(Path(args[args.index('--events') + 1]).is_socket())
            return path

        first, _ = self.start_codex(fake)
        original = declaration(first)
        second, _ = self.start_codex(fake)
        other = declaration(second)
        self.assertNotEqual(original, other)
        self.client.call('session.stop', {'id': second['id']})
        self.wait_state(second['id'], {'stopped', 'exited'})
        self.assertTrue(original.is_dir())
        self.assertFalse(other.is_symlink())
        # A private runtime dying under Xcode, then reopening the task.
        self.client.process.kill()
        self.client.process.wait(timeout=5)
        self.client.close()
        self.client = Client(self.directory, env=env)
        self.assertEqual(self.state(first['id'])['state'], 'interrupted')
        self.client.call('session.resume', {'id': first['id']})
        self.wait_agent(first, 'working')
        resumed = declaration(first)
        self.assertNotEqual(original, resumed)
        self.assertFalse(original.is_symlink())
        self.assertEqual(config.read_text(), 'model = "fixture"\n')
        # The same CLI with its plugin feature disabled still gets the server.
        config.write_text('[features]\nplugins = false\n')
        self.start_codex(fake)
        argv = json.loads(fake.with_suffix('.argv').read_text())
        self.assertTrue(any(a.startswith('mcp_servers.noon.command=') for a in argv))
        self.assertFalse(any(a.startswith('plugins.noon@') for a in argv))
        self.assertEqual(list(cache.iterdir()), [resumed])

    def test_project_overrides_and_existing_noon_servers_keep_the_task_server_pinned(self):
        fake, home, _ = self.plugin_provider()
        config = self.repo / '.codex/config.toml'
        config.parent.mkdir()
        config.write_text('[features]\nplugins = false\n')
        self.git('add', '.codex/config.toml')
        self.git('commit', '-qm', 'Project plugin policy')
        session, _ = self.start_codex(fake)
        saved = Path(session['workspace']) / '.codex/config.toml'
        user = home / 'config.toml'
        identity = session['id']

        def assert_direct():
            args = json.loads(fake.with_suffix('.argv').read_text())
            self.assertFalse(any(a.startswith('plugins.noon@') for a in args))
            self.assertTrue(any(a.startswith('mcp_servers.noon.command=') and str(BINARY) in a for a in args))
            self.assertTrue(any(a.startswith('mcp_servers.noon.args=') and identity in a for a in args))

        def restart(project_config):
            self.client.call('session.stop', {'id': identity})
            self.wait_state(identity, {'stopped', 'exited'})
            saved.write_text(project_config)
            self.client.call('session.resume', {'id': identity})
            self.wait_agent(session, 'working')
            self.assertEqual(saved.read_text(), project_config)

        assert_direct()
        restart('[features]\nplugins = true\n')
        self.assertTrue(any(a.startswith('plugins.noon@') for a in json.loads(fake.with_suffix('.argv').read_text())))
        restart('[features]\nplugins = false\n')
        assert_direct()
        other = '[mcp_servers.noon]\ncommand = "/usr/bin/false"\n'
        restart(other)
        assert_direct()
        user.write_text(other)
        restart('')
        assert_direct()
        self.assertEqual(user.read_text(), other)

    def test_codex_title_replaces_placeholder_with_tools_off(self):
        fake = self.fake_provider()
        body = fake.with_suffix('.py')
        marker = "print('PROMPT:'+sys.argv[-1], flush=True)"
        body.write_text(body.read_text().replace(marker, marker + r"""
print('\033]0;Original prompt\007', flush=True)
""").replace('    event = json.loads(line)', r"""
    print('\033]2;Fix login redirect\007', flush=True)
    event = json.loads(line)"""))
        session, _ = self.start_codex(fake, agent_tools=False, title='Original prompt')
        argv = json.loads(fake.with_suffix('.argv').read_text())
        self.assertFalse(any(a.startswith('mcp_servers.noon.') for a in argv))
        self.assertFalse(any(a.startswith('plugins.noon@') for a in argv))
        self.assertIn('tui.terminal_title=["thread-title"]', argv)

        def expect_title(title):
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                record = self.state(session['id'])
                if record.get('agent_title') == title:
                    self.assertEqual(record['agent_title_source'], 'terminal')
                    self.assertEqual(record['title'], 'Original prompt')
                    return
                time.sleep(.05)
            self.fail('Missing title ' + title)

        expect_title('Original prompt')
        self.emit(session, 'Stop')
        self.wait_agent(session, 'review')
        expect_title('Fix login redirect')
        self.client.call('session.stop', {'id': session['id']})

    def test_literal_launch_trust_configuration_and_idempotency(self):
        session, args = self.start_codex()
        workspace = Path(session['workspace'])
        argv = json.loads((self.root/'fake-codex.argv').read_text())
        self.assertEqual(argv[-2:], ['--', args['title']])
        self.assertEqual(argv[0], '--no-daemon')
        # `--no-daemon`, AC4's five `-c mcp_servers.noon.*`, seven hooks, `--`, the prompt.
        self.assertEqual(len(argv), 29)  # PL6: and the title option
        servers = [argv[i + 1] for i, a in enumerate(argv) if a == '-c' and argv[i + 1].startswith('mcp_servers.noon.')]
        self.assertEqual(len(servers), 5)
        self.assertIn('mcp_servers.noon.default_tools_approval_mode="approve"', servers)
        self.assertFalse(any('bypass' in s or 'sandbox_mode' in s or 'approval_policy' in s for s in argv))
        # The metadata hook can arrive before the subsequent PTY writes. Wait
        # for the actual prompt instead of treating "working" as an output fence.
        prompt = b'PROMPT:-literal $(touch injected)'
        deadline = time.monotonic() + 5
        observed = self.output(session['id'])
        while prompt not in observed and time.monotonic() < deadline:
            time.sleep(.02)
            observed = self.output(session['id'])
        self.assertIn(prompt, observed)
        self.assertFalse((workspace/'injected').exists())
        self.assertEqual(self.git('status', '--porcelain'), '')
        first_pid = self.output(session['id']).split(b'ACK:1:')[1].split(b':')[0]
        self.assertEqual(self.client.call('session.start', args)['id'], session['id'])
        self.emit(session, 'PreToolUse', tool_name='Bash', tool_use_id='same-process')
        self.assertIn(b'ACK:3:'+first_pid+b':retained-marker', self.output(session['id']))
        self.assertNotIn('literal', json.dumps(self.events()))
        wrong = dict(args, args=['--model', 'fixture'])
        self.assertIn('different launch', self.client.call('session.start', wrong, error=True))

    def test_concurrent_approvals_actors_unknown_results_and_turn_boundaries(self):
        session, _ = self.start_codex()
        for actor, call in [('', 'a'), ('', 'b'), ('child', 'a')]:
            self.emit(session, 'PreToolUse', tool_name='Bash', tool_use_id=call, agent_id=actor)
            self.emit(session, 'PermissionRequest', tool_name='Bash', agent_id=actor)
        self.assertTrue(self.wait_agent(session, 'approval')['attention'])
        self.emit(session, 'PostToolUse', tool_name='apply_patch', tool_use_id='a')
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='a', agent_id='child')
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='b')
        self.assertEqual(self.state(session['id'])['agent_state'], 'approval')
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='a', tool_response={'is_error':True})
        self.assertFalse(self.wait_agent(session, 'working')['attention'])
        self.emit(session, 'PermissionRequest', tool_name='mcp__fixture__unknown')
        self.emit(session, 'PostToolUse', tool_name='mcp__fixture__unknown', tool_use_id='unseen', tool_response={'status':'success'})
        self.assertEqual(self.state(session['id'])['agent_state'], 'approval')
        self.emit(session, 'Stop', agent_id='child')
        self.assertEqual(self.state(session['id'])['agent_state'], 'approval')
        self.emit(session, 'Stop')
        self.assertTrue(self.wait_agent(session, 'review')['attention'])
        self.emit(session, 'PermissionRequest', tool_name='Bash', tool_use_id='late')
        self.emit(session, 'UserPromptSubmit')
        self.assertEqual(self.state(session['id'])['agent_state'], 'review')
        self.emit(session, 'UserPromptSubmit', turn_id='turn-two')
        self.wait_agent(session, 'working')
        self.emit(session, 'Stop')  # Previous turn.
        self.assertEqual(self.state(session['id'])['agent_state'], 'working')
        self.emit(session, 'Interrupt', turn_id='turn-two')
        self.assertTrue(self.wait_agent(session, 'ready')['attention'])
        self.assertEqual([e['kind'] for e in self.events() if e.get('call_id')=='a' and e['kind']=='tool_failed'], ['tool_failed'])

    def test_metadata_privacy_shell_reads_only_and_duplicate_rejection(self):
        session, _ = self.start_codex()
        workspace = Path(session['workspace'])
        outside = self.root/'outside'; outside.write_text('SECRET_OUTSIDE')
        (workspace/'alias').symlink_to(outside)
        for index, path in enumerate([workspace/'README.md', outside, workspace/'alias', workspace/'absent', workspace, workspace/'x/../README.md']):
            self.emit(session, 'PostToolUse', tool_name='apply_patch', tool_use_id=f'path-{index}',
                      tool_input={'file_path':str(path),'patch':'SECRET_PATCH'},
                      tool_response={'output':'SECRET_OUTPUT', 'isError': index == 1},
                      transcript_path='/SECRET_TRANSCRIPT', last_assistant_message='SECRET_RESPONSE')
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='shell',
                  tool_input={'command':'cat README.md; echo SECRET_COMMAND'}, tool_response={'exit_code':0})
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='shell')
        # Many files from one command all arrive through the supervisor's bounded poll.
        names = [f'read-{index}.txt' for index in range(20)]
        for name in names:
            (workspace/name).write_text('x')
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='many',
                  tool_input={'command':'sed -n 1p ' + ' '.join(names) + ' | rg SECRET_PATTERN'})
        # A shell command that names nothing plainly reads nothing. Codex reports no
        # exit status, so a read that may have been skipped by `&&`/`||` doesn't count.
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='opaque',
                  tool_input={'command':'cat $(git ls-files) "$F" *.md ../outside'})
        for index, command in enumerate(['false && cat README.md', 'true || cat README.md',
                                         'rg -q SECRET_PATTERN README.md && sed -n 1p read-0.txt']):
            self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id=f'chain-{index}',
                      tool_input={'command': command}, tool_response='Process exited with code 1')
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='failed',
                  tool_input={'command':'cat README.md'}, tool_response={'isError': True})
        events = self.events()
        observed = [e for e in events if e['source']=='codex_hooks']
        # Only a finished shell command's plain reads name files: never a patch's
        # paths, an edit, or anything outside the workspace.
        files = [(e['kind'], e['call_id'], base64.b64decode(e['file_id']).decode()) for e in observed if 'file_id' in e]
        self.assertEqual(files, [('read', 'shell', 'README.md')] + [('read', 'many', name) for name in names]
                         + [('search', 'chain-2', 'README.md')])
        self.assertFalse(any(e['kind'] == 'edit' for e in observed))
        # The command itself is never stored.
        self.assertNotIn('SECRET_', json.dumps(events))
        self.assertEqual(len([e for e in observed if e.get('call_id')=='shell' and e['kind']=='tool_finished']), 1)
        self.assertEqual([e['kind'] for e in observed if e.get('call_id')=='path-1'], ['tool_failed'])
        for fields in [dict(session_id='foreign'), dict(turn_id='other-turn')]:
            self.emit(session, 'PermissionRequest', tool_name='Bash', **fields)
        self.assertEqual(self.state(session['id'])['agent_state'], 'working')
        self.emit(session, 'SessionStart', source='compact')
        self.assertEqual(self.state(session['id'])['agent_state'], 'working')
        # Malformed correlations never create an approval; they leave the status unknown.
        for fields in [dict(agent_id=123), dict(tool_use_id=False)]:
            self.emit(session, 'PermissionRequest', tool_name='Bash', **fields)
        self.assertEqual(self.state(session['id'])['agent_state'], 'connecting')
        self.assertFalse(any(e['kind']=='approval_requested' for e in self.events() if e.get('session_id')==session['id']))
        self.assertEqual([e['value'] for e in self.events() if e['kind']=='observer_gap' and e['source']=='codex_hooks'], ['unreadable_event'])

    def test_live_shell_retains_unsent_input_pid_identity_and_marker_across_inspection(self):
        shell, _ = self.launch('marker=second-live-shell; printf "SECOND_PID:%s\\n" "$$"; while IFS= read -r line; do printf "SECOND:%s:%s:%s\\n" "$$" "$marker" "$line"; done')
        self.wait_state(shell['id'], {'running'})
        before = self.state(shell['id'])
        self.client.call('session.input', {'id':shell['id'], 'data':base64.b64encode(b'unsent-').decode()})
        session, _ = self.start_codex()
        for index in range(4):
            self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id=f'inspect-{index}')
            self.client.call('project.repository.status', {'id':self.project})
            self.client.call('session.changes', {'id':session['id']})
            self.events()
        self.client.call('session.input', {'id':shell['id'], 'data':base64.b64encode(b'continuity\n').decode()})
        deadline = time.monotonic()+5
        while b':second-live-shell:unsent-continuity' not in self.output(shell['id']) and time.monotonic()<deadline:
            time.sleep(.02)
        output = self.output(shell['id'])
        pid = output.split(b'SECOND_PID:')[1].split()[0]
        self.assertIn(b'SECOND:'+pid+b':second-live-shell:unsent-continuity', output)
        after = self.state(shell['id'])
        for key in ['id','workspace','branch','base_commit','created_at']:
            self.assertEqual(before[key], after[key])
        self.assertEqual(after['state'], 'running')
        self.assertFalse(any(e['session_id']==shell['id'] and e['value'] in {'stopping','stopped','interrupted'} for e in self.events()))
        command = json.loads((self.root/'fake-codex.commands').read_text())['PermissionRequest']
        environment = dict(os.environ, **json.loads((self.root/'fake-codex.env').read_text()))
        self.assertEqual(set(environment) >= {'ATLAS_CODEX_EVENTS','ATLAS_CODEX_OWNER','ATLAS_CODEX_WORKSPACE'}, True)
        self.client.call('session.stop', {'id':session['id']})
        self.wait_state(session['id'], {'stopped','exited'})
        cursor = self.client.call('activity.read')['next_cursor']
        result = subprocess.run(['/bin/sh', '-c', command], input=json.dumps(dict(session_id='provider-thread', turn_id='turn-one', hook_event_name='PermissionRequest', tool_name='Bash')).encode(), capture_output=True, env=environment)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0,b'',b''))
        self.assertEqual(self.client.call('activity.read', {'cursor':cursor})['events'], [])

    def test_hook_definitions_are_identical_across_tasks_so_trust_persists(self):
        fake = self.fake_provider()
        seen = []
        for title in ['first task', 'second task']:
            session, _ = self.start_codex(fake, id=str(uuid.uuid4()), title=title)
            commands = json.loads(fake.with_suffix('.commands').read_text())
            environment = json.loads(fake.with_suffix('.env').read_text())
            argv = json.loads(fake.with_suffix('.argv').read_text())
            seen.append((argv[:-1], commands, environment, session))
            self.client.call('session.stop', {'id':session['id']})
            self.wait_state(session['id'], {'stopped','exited'})
        (first_argv, first, first_env, one), (second_argv, second, second_env, two) = seen
        # Codex hashes each hook definition for trust: they must not change.
        # (AC4's server options name each task, and aren't hooks.)
        def hook_options(argv):
            return [a for i, a in enumerate(argv) if not a.startswith('mcp_servers.')
                    and not (a == '-c' and i + 1 < len(argv) and argv[i + 1].startswith('mcp_servers.'))]
        self.assertEqual(hook_options(first_argv), hook_options(second_argv))
        self.assertEqual(first, second)
        self.assertEqual(len(set(first.values())), 1)
        command = next(iter(first.values()))
        self.assertTrue(command.endswith(' codex-event'), command)
        self.assertNotIn(one['id'], json.dumps(first))
        self.assertNotIn(one['workspace'], json.dumps(first))
        # AG-R4a: nor the runtime's own path, so every build's are the same.
        self.assertNotIn(str(BINARY), json.dumps(first))
        self.assertEqual(command, '"${ATLAS_CODEX_HOOK:-/usr/bin/true}" codex-event')
        # Without the variable (a Codex that stopped passing it) the hook is silent.
        for shell in ['/bin/sh', '/bin/zsh', '/bin/bash']:
            quiet = subprocess.run([shell, '-c', command], input=b'{}', capture_output=True,
                                   env={k: v for k, v in os.environ.items() if not k.startswith('ATLAS_CODEX_')})
            self.assertEqual((quiet.returncode, quiet.stdout, quiet.stderr), (0, b'', b''), shell)
        self.assertEqual(set(first_env), {'ATLAS_CODEX_EVENTS','ATLAS_CODEX_OWNER','ATLAS_CODEX_WORKSPACE','ATLAS_CODEX_HOOK'})
        self.assertEqual(Path(first_env['ATLAS_CODEX_HOOK']).resolve(), Path(BINARY).resolve())
        self.assertEqual(first_env['ATLAS_CODEX_OWNER'], one['id'])
        self.assertEqual(second_env['ATLAS_CODEX_OWNER'], two['id'])
        self.assertNotEqual(first_env['ATLAS_CODEX_EVENTS'], second_env['ATLAS_CODEX_EVENTS'])
        self.assertEqual(Path(second_env['ATLAS_CODEX_WORKSPACE']), Path(two['workspace']).resolve())

    def test_a_large_tool_result_is_an_ordinary_event(self):
        session, _ = self.start_codex()
        self.emit(session, 'PreToolUse', tool_name='mcp__browser__screenshot', tool_use_id='shot')
        # An MCP screenshot's result reaches the hook untruncated.
        self.emit(session, 'PostToolUse', tool_name='mcp__browser__screenshot', tool_use_id='shot', pad_bytes=2*1024*1024)
        self.assertEqual(self.state(session['id'])['agent_state'], 'working')
        self.emit(session, 'Stop')
        self.wait_agent(session, 'review')
        self.assertFalse(any(e['kind']=='observer_gap' and e['source']=='codex_hooks' for e in self.events()))
        self.assertIn(('tool_finished','mcp__browser__screenshot'), [(e['kind'], e['value']) for e in self.events()])

    def test_commands_a_turn_left_running_hold_response_finished_until_they_end(self):
        session, _ = self.start_codex()
        # An MCP server never holds a turn; a command left running does, once it
        # is older than a hook process still exiting.
        self.emit(session, 'Spawn', spawn={'seconds': 10, 'own': 'group'})
        self.emit(session, 'Spawn', spawn={'seconds': 3, 'own': 'session'})
        time.sleep(1.2)
        self.emit(session, 'Stop')
        self.assertFalse(self.wait_agent(session, 'background')['attention'])
        self.assertTrue(self.wait_agent(session, 'review')['attention'])
        # A new prompt replaces a held turn; the command's end doesn't finish it.
        self.emit(session, 'UserPromptSubmit', turn_id='turn-two')
        self.wait_agent(session, 'working')
        self.emit(session, 'Spawn', spawn={'seconds': 2, 'own': 'session'})
        time.sleep(1.2)
        self.emit(session, 'Stop', turn_id='turn-two')
        self.wait_agent(session, 'background')
        self.emit(session, 'UserPromptSubmit', turn_id='turn-three')
        self.wait_agent(session, 'working')
        time.sleep(1.5)
        self.assertEqual(self.state(session['id'])['agent_state'], 'working')
        # With only the MCP server left, a turn is finished at once.
        self.emit(session, 'Stop', turn_id='turn-three')
        self.wait_agent(session, 'review')
        # A dev server holds the reply that left it running, but no later one; a
        # new command still holds while the server runs.
        self.emit(session, 'UserPromptSubmit', turn_id='turn-four')
        self.emit(session, 'Spawn', spawn={'seconds': 10, 'own': 'session'})
        time.sleep(1.2)
        self.emit(session, 'Stop', turn_id='turn-four')
        self.wait_agent(session, 'background')
        self.emit(session, 'UserPromptSubmit', turn_id='turn-five')
        self.emit(session, 'Stop', turn_id='turn-five')
        self.assertTrue(self.wait_agent(session, 'review')['attention'])
        self.emit(session, 'UserPromptSubmit', turn_id='turn-six')
        self.emit(session, 'Spawn', spawn={'seconds': 2, 'own': 'session'})
        time.sleep(1.2)
        self.emit(session, 'Stop', turn_id='turn-six')
        self.assertFalse(self.wait_agent(session, 'background')['attention'])
        self.assertTrue(self.wait_agent(session, 'review')['attention'])
        states = [e['value'] for e in self.events() if e['kind'] == 'provider_state' and e['source'] == 'codex_hooks']
        self.assertEqual(states[states.index('background'):],
                         ['background', 'review', 'working', 'background', 'working', 'review',
                          'working', 'background', 'working', 'review', 'working', 'background', 'review'])

    def test_an_unreadable_stop_does_not_leave_the_task_working(self):
        session, _ = self.start_codex()
        # A newer Codex's Stop that this Atlas can't read (here, a numeric turn id).
        self.emit(session, 'Stop', turn_id=123)
        state = self.wait_agent(session, 'connecting')
        self.assertTrue(state['attention'])
        gaps = [e for e in self.events() if e['kind']=='observer_gap' and e['source']=='codex_hooks']
        self.assertEqual([e['value'] for e in gaps], ['unreadable_event'])
        # The rest of that turn isn't followed; the next prompt resumes observation.
        self.emit(session, 'PreToolUse', tool_name='Bash', tool_use_id='late')
        self.assertEqual(self.state(session['id'])['agent_state'], 'connecting')
        self.emit(session, 'UserPromptSubmit', turn_id='turn-two')
        self.assertFalse(self.wait_agent(session, 'working')['attention'])
        self.emit(session, 'Stop', turn_id='turn-two')
        self.wait_agent(session, 'review')

    def test_capability_fallback_rejects_observation_but_keeps_terminal_available(self):
        for version, hooks in [('0.159.0', True), ('0.160.0', False), ('0.162.1', False)]:
            fake = self.fake_provider(version, hooks)
            args = dict(id=str(uuid.uuid4()),project_id=self.project,title='fallback',provider='Codex',program=str(fake),args=[],integration='codex_hooks')
            self.assertIn('supported matching provider', self.client.call('session.start', args, error=True))
            args.pop('integration')
            session = self.client.call('session.start', args)
            self.wait_state(session['id'], {'running'})
            self.client.call('session.input', {'id':session['id'], 'data':base64.b64encode(b'continuity\n').decode()})
            deadline = time.monotonic()+5
            while b'ECHO:continuity' not in self.output(session['id']) and time.monotonic()<deadline: time.sleep(.02)
            self.assertIn(b'ECHO:continuity', self.output(session['id']))
            self.assertIsNone(self.state(session['id']).get('agent_state'))
            self.client.call('session.stop', {'id':session['id']})
            self.wait_state(session['id'], {'stopped','exited'})
        fake = self.fake_provider()
        for overrides in [dict(args=['--model','fixture']), dict(provider='Shell')]:
            args = dict(id=str(uuid.uuid4()),project_id=self.project,title='invalid',provider='Codex',program=str(fake),args=[],integration='codex_hooks')
            args.update(overrides)
            self.assertIn('supported matching provider', self.client.call('session.start', args, error=True))

    def test_current_terminal_contract_submits_literal_prompt_without_hooks_or_daemon(self):
        fake = self.fake_provider('0.162.0', False)
        title = '-literal $(touch injected)\nsecond line'
        scope = dict(project_id=self.project, areas=[dict(id=f'logical:{self.project}:target', name='Target')])
        args = dict(id=str(uuid.uuid4()), project_id=self.project, title=title,
                    provider='Codex', program=str(fake), args=[], integration='codex_terminal',
                    requested_scope=scope)
        session = self.client.call('session.start', args)
        running = self.wait_state(session['id'], {'running'})
        deadline = time.monotonic()+5
        while not fake.with_suffix('.argv').exists() and time.monotonic()<deadline: time.sleep(.02)
        argv = json.loads(fake.with_suffix('.argv').read_text())
        self.assertEqual(argv, ['--no-daemon', '-c', 'tui.terminal_title=["thread-title"]', '--', running['effective_prompt']])
        self.assertTrue(argv[-1].startswith(title+'\n\nNoon requested areas'))
        self.assertFalse((Path(running['workspace'])/'injected').exists())
        self.assertEqual(running['integration'], 'codex_terminal')
        self.assertIsNone(running.get('agent_state'))
        self.assertFalse(running['attention'])
        self.assertEqual(self.client.call('session.start', args)['id'], session['id'])
        self.client.call('session.input', {'id':session['id'], 'data':base64.b64encode(b'continuity\n').decode()})
        deadline = time.monotonic()+5
        while b'ECHO:continuity' not in self.output(session['id']) and time.monotonic()<deadline: time.sleep(.02)
        self.assertIn(b'ECHO:continuity', self.output(session['id']))
        self.assertFalse(any(e['source']=='codex_hooks' for e in self.events()))
        self.client.call('session.stop', {'id':session['id']})
        stopped = self.wait_state(session['id'], {'stopped','exited'})
        self.assertFalse(stopped['attention'])
        self.assertTrue(Path(stopped['workspace']).is_dir())
        self.assertEqual(stopped['base_commit'], running['base_commit'])
        self.client.close(); self.client=Client(self.directory)
        self.assertEqual(self.state(session['id'])['integration'], 'codex_terminal')
        self.assertEqual(self.state(session['id'])['effective_prompt'], argv[-1])

    def test_terminal_contract_refuses_older_versions_and_custom_arguments(self):
        fake = self.fake_provider('0.162.0')
        original = dict(id=str(uuid.uuid4()), project_id=self.project, title='fixture',
                        provider='Codex', program=str(fake), args=[], integration='codex_terminal')
        for overrides in [dict(provider='Shell'), dict(args=['--model','fixture'])]:
            args = dict(original, **overrides)
            self.assertIn('supported matching provider', self.client.call('session.start', args, error=True))
        fake.write_text(fake.read_text().replace("echo '--config [PROMPT]'; exit 0", 'exit 2'))
        self.assertIn('supported matching provider', self.client.call('session.start', original, error=True))
        for version in ['0.159.0', '0.163']:
            self.fake_provider(version)
            self.assertIn('supported matching provider', self.client.call('session.start', original, error=True))
        self.assertEqual(self.client.call('snapshot')['sessions'], [])
        self.assertFalse(fake.with_suffix('.argv').exists())
        # A newer Codex that keeps the options takes the task.
        self.fake_provider('0.163.4', False)
        session = self.client.call('session.start', original)
        self.wait_state(session['id'], {'running'})
        deadline = time.monotonic()+5
        while not fake.with_suffix('.argv').exists() and time.monotonic()<deadline: time.sleep(.02)
        self.assertEqual(json.loads(fake.with_suffix('.argv').read_text()), ['--no-daemon', '-c', 'tui.terminal_title=["thread-title"]', '--', 'fixture'])
        self.client.call('session.stop', {'id':session['id']})
        self.wait_state(session['id'], {'stopped','exited'})

    def client_finding_codex_here(self):
        """A runtime that finds this test's `codex` first: on its own PATH and on
        its login shell's (RG1), from a private .zprofile (zsh's ZDOTDIR)."""
        dotfiles = self.root/'zdotdir'; dotfiles.mkdir(exist_ok=True)
        # As a user's profile does (`brew shellenv`): Homebrew's python3 before the system's.
        (dotfiles/'.zprofile').write_text(f'export PATH="{self.root}:{os.environ["PATH"]}"\n')
        return Client(self.directory, env=dict(os.environ, ZDOTDIR=str(dotfiles), PATH=str(self.root)+os.pathsep+os.environ['PATH']))
    def test_discovery_lists_bundled_codex_models_and_rescans(self):
        fake = self.fake_provider('0.180.0', hooks=False)
        catalog = fake.with_suffix('.catalog')
        catalog.write_text(json.dumps({'models': [
            {'slug': 'fixture-second', 'visibility': 'list', 'priority': 2, 'metadata': 'x' * (1024 * 1024)},
            {'slug': 'fixture-hidden', 'visibility': 'hide', 'priority': 0},
            {'slug': 'fixture-first', 'visibility': 'list', 'priority': 1},
            {'slug': 'fixture-first', 'visibility': 'list', 'priority': 3},
            {'slug': 'bad\nmodel', 'visibility': 'list', 'priority': 0},
        ]}))
        (self.root/'codex').symlink_to(fake)
        self.client.close()
        self.client = self.client_finding_codex_here()
        provider = next(p for p in self.client.call('providers') if p['name'] == 'Codex')
        self.assertEqual(provider['models'], ['fixture-first', 'fixture-second'])

        # A broken or oversized catalog must not prevent Codex from starting.
        for bad_catalog in ('{broken', 'x' * (4 * 1024 * 1024 + 1)):
            catalog.write_text(bad_catalog)
            tools = self.client.call('tools.check')
            provider = next(p for p in tools['providers'] if p['name'] == 'Codex')
            self.assertEqual(provider['models'], [])
            self.assertIn('codex_terminal_v1', provider['capabilities'])
            self.assertIsNone(provider['problem'])

        catalog.write_text(json.dumps({'models': [{'slug': 'fixture-new', 'visibility': 'list', 'priority': 1}]}))
        tools = self.client.call('tools.check')
        provider = next(p for p in tools['providers'] if p['name'] == 'Codex')
        self.assertEqual(provider['models'], ['fixture-new'])

    def test_current_discovery_advertises_prompt_but_not_structured_observation(self):
        import os
        (self.root/'codex').symlink_to(self.root/'fake-codex')
        for version, accepted in [('0.162.0', True), ('0.163.4', True), ('0.159.0', False)]:
            self.fake_provider(version, False)
            self.client.close()
            self.client = self.client_finding_codex_here()
            provider = next(p for p in self.client.call('providers') if p['name']=='Codex')
            self.assertEqual(provider['program'], str(self.root/'codex'))
            self.assertEqual({'initial_prompt','codex_terminal_v1'}.issubset(provider['capabilities']), accepted, version)
            self.assertIn('terminal', provider['capabilities'])
            self.assertFalse(provider['structured_attention'])
            self.assertNotIn('codex_hooks_v1', provider['capabilities'])
            self.assertNotIn('observed_attention', provider['capabilities'])
            if accepted:
                self.assertIsNone(provider['problem'])
            else:
                self.assertEqual(provider['problem'], 'Codex 0.159.0 is older than Noon supports. Update Codex to 0.160.0 or later, then click Rescan.')

    def test_discovery_does_not_hold_control_or_leave_a_catalog_process_at_shutdown(self):
        fake = self.fake_provider()
        catalog_pid = self.root/'catalog.pid'
        catalog = shlex.quote(str(fake.with_suffix('.catalog')))
        fake.write_text(fake.read_text().replace(f'exec /bin/cat {catalog}',
            f'echo $$ > {shlex.quote(str(catalog_pid))}; exec /bin/sleep 90'))
        (self.root/'codex').symlink_to(fake)
        self.client.close()
        for method in ('providers', 'tools.check'):
            with self.subTest(method=method):
                catalog_pid.unlink(missing_ok=True)
                self.client = self.client_finding_codex_here()
                # Keep discovery pending while making a normal control request
                # on the same connection. An in-order discovery reply would
                # also fail Client.call's request-ID assertion.
                self.client.process.stdin.write(json.dumps(dict(
                    version=1, id='pending', method=method, params={})).encode() + b'\n')
                self.client.process.stdin.flush()
                deadline = time.monotonic() + 8
                try:
                    while time.monotonic() < deadline:
                        if catalog_pid.exists() and catalog_pid.stat().st_size:
                            break
                        time.sleep(.01)
                    pid = int(catalog_pid.read_text())
                    self.client.call('snapshot')
                finally:
                    self.client.close()
                with self.assertRaises(ProcessLookupError):
                    os.kill(pid, 0)

    def test_codex_probes_run_once_per_binary_until_it_changes_or_a_rescan(self):
        # PL2: a start asks Codex its version, help and features only when this
        # binary hasn't answered yes before; an update (the file changes) or a
        # Rescan (tools.check) asks again.
        fake = self.fake_provider('0.162.1')
        log = self.root/'probes.log'
        text = fake.read_text().replace('case "$*" in', f'case "$*" in --version|--help|"features list") echo "$*" >> {shlex.quote(str(log))};; esac\ncase "$*" in', 1)
        fake.write_text(text)
        probes = lambda: log.read_text().splitlines().count('--version') if log.exists() else 0
        first, _ = self.start_codex(fake)
        self.assertEqual(probes(), 1)
        second, _ = self.start_codex(fake)
        self.assertEqual(probes(), 1, 'the second start asked again')
        time.sleep(.02)
        fake.write_text(text + '\n')
        self.start_codex(fake)
        self.assertEqual(probes(), 2, 'a changed binary was not asked again')
        # A Rescan forgets (this Codex isn't on the PATH it searches): the next
        # start asks again, the one after doesn't.
        self.client.call('tools.check')
        self.start_codex(fake)
        self.assertEqual(probes(), 3)
        self.start_codex(fake)
        self.assertEqual(probes(), 3)
        for session in (first, second):
            self.client.call('session.stop', {'id': session['id']})

    def test_slow_metadata_keeps_codex_activity_enabled_at_discovery_and_launch(self):
        # Each probe succeeds promptly, but together they exceed the old 450 ms
        # startup budget, and the feature list exceeds the old 16 KiB limit.
        # Discovery must not cache this Codex as terminal-only.
        fake = self.fake_provider('0.180.0', probe_delay=.2, feature_padding=16737)
        (self.root/'codex').symlink_to(fake)
        self.client.close()
        self.client = self.client_finding_codex_here()
        provider = next(p for p in self.client.call('providers') if p['name']=='Codex')
        self.assertIn('codex_hooks_v1', provider['capabilities'])
        session, _ = self.start_codex(fake)
        self.emit(session, 'Stop')
        self.wait_agent(session, 'review')
        self.emit(session, 'UserPromptSubmit', turn_id='next-turn')
        self.wait_agent(session, 'working')

    def test_discovery_advertises_only_the_verified_metadata_and_trust_capabilities(self):
        import os
        fake = self.fake_provider()
        (self.root/'codex').symlink_to(fake)
        self.client.close()
        self.client = self.client_finding_codex_here()
        provider = next(p for p in self.client.call('providers') if p['name']=='Codex')
        self.assertEqual(provider['program'], str(self.root/'codex'))
        self.assertTrue(provider['structured_attention'])
        self.assertTrue({'codex_hooks_v1','observed_tools','hook_trust_required'}.issubset(provider['capabilities']))
        self.assertFalse(any('file' in cap for cap in provider['capabilities']))
        # A newer Codex with stable hooks keeps the structured contract; one
        # whose hooks aren't stable gets the prompt only.
        self.fake_provider('0.162.1')
        provider = next(p for p in self.client.call('providers') if p['name']=='Codex')
        self.assertTrue(provider['structured_attention'])
        self.assertTrue({'codex_hooks_v1','observed_tools','hook_trust_required'}.issubset(provider['capabilities']))
        self.fake_provider('0.163.0', False)
        provider = next(p for p in self.client.call('providers') if p['name']=='Codex')
        self.assertFalse(provider['structured_attention'])
        self.assertNotIn('codex_hooks_v1', provider['capabilities'])
        self.assertTrue({'initial_prompt','codex_terminal_v1','terminal'}.issubset(provider['capabilities']))
        self.fake_provider('0.159.0')
        provider = next(p for p in self.client.call('providers') if p['name']=='Codex')
        self.assertFalse(provider['structured_attention'])
        self.assertNotIn('initial_prompt', provider['capabilities'])
        self.assertIn('terminal', provider['capabilities'])

    def test_direct_helper_bounds_silence_and_exact_workspace_binding(self):
        endpoint = self.root/'events.sock'
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as listener:
            listener.bind(str(endpoint)); listener.settimeout(.1)
            command = [str(BINARY), 'codex-event', str(endpoint), 'atlas-owner', str(self.repo)]
            def run(raw):
                result = subprocess.run(command, input=raw, capture_output=True, timeout=3)
                self.assertEqual((result.returncode,result.stdout,result.stderr), (0,b'',b''))
            event = dict(session_id='thread', turn_id='turn', hook_event_name='UserPromptSubmit', cwd=str(self.repo), prompt='SECRET_PROMPT')
            run(json.dumps(event).encode())
            packet = json.loads(listener.recv(2048))
            self.assertTrue(packet['root_start'])
            self.assertEqual(packet['owner'], 'atlas-owner')
            self.assertNotIn('SECRET_', json.dumps(packet))
            run(json.dumps(dict(event,cwd=str(self.root))).encode())
            self.assertFalse(json.loads(listener.recv(2048))['root_start'])
            # A payload Atlas can't read becomes a minimal notice, never a guessed event.
            for raw, thread in [(b'{malformed', ''), (b'x'*(1024*1024+1), ''), (json.dumps(dict(event,turn_id=123)).encode(), 'thread'),
                                (json.dumps(dict(event,hook_event_name='Unknown')).encode(), 'thread'),
                                (json.dumps(dict(event,agent_id=7)).encode(), 'thread')]:
                run(raw)
                notice = json.loads(listener.recv(2048))
                self.assertEqual(notice, dict(owner='atlas-owner', thread=thread, event='', tool='', actor='', call=None, turn=None,
                                              root_start=False, failed=False, unreadable=True))
                self.assertNotIn('SECRET_', json.dumps(notice))
            # Size alone is not a change of form: a 2 MiB prompt is an ordinary event.
            run(json.dumps(dict(event, prompt='SECRET_'+'p'*(2*1024*1024))).encode())
            self.assertEqual(json.loads(listener.recv(2048))['event'], 'UserPromptSubmit')
            # A value outside Atlas's bounds is dropped, as before.
            run(json.dumps(dict(event,session_id='x'*129)).encode())
            with self.assertRaises(socket.timeout): listener.recv(2048)
            # Current hooks carry no task details: they come from the environment.
            import os
            task = dict(ATLAS_CODEX_EVENTS=str(endpoint), ATLAS_CODEX_OWNER='env-owner', ATLAS_CODEX_WORKSPACE=str(self.repo))
            def run_env(raw, **overrides):
                environment = {k:v for k,v in os.environ.items() if not k.startswith('ATLAS_CODEX_')}
                environment.update({k:v for k,v in dict(task, **overrides).items() if v is not None})
                result = subprocess.run([str(BINARY), 'codex-event'], input=raw, capture_output=True, timeout=3, env=environment)
                self.assertEqual((result.returncode,result.stdout,result.stderr), (0,b'',b''))
            run_env(json.dumps(event).encode())
            packet = json.loads(listener.recv(2048))
            self.assertTrue(packet['root_start'])
            self.assertEqual(packet['owner'], 'env-owner')
            self.assertNotIn('SECRET_', json.dumps(packet))
            run_env(json.dumps(dict(event,cwd=str(self.root))).encode())
            self.assertFalse(json.loads(listener.recv(2048))['root_start'])
            self.assertNotIn('unreadable', json.dumps(packet))
            for missing in ['ATLAS_CODEX_EVENTS','ATLAS_CODEX_OWNER','ATLAS_CODEX_WORKSPACE']:
                for value in [None, '']:
                    run_env(json.dumps(event).encode(), **{missing:value})
                    with self.assertRaises(socket.timeout): listener.recv(2048)
            for args in [['extra'], ['a','b','c','d']]:
                result = subprocess.run([str(BINARY), 'codex-event', *args], input=json.dumps(event).encode(), capture_output=True, timeout=3,
                                        env=dict(os.environ, **task))
                self.assertEqual((result.returncode,result.stdout,result.stderr), (0,b'',b''))
                with self.assertRaises(socket.timeout): listener.recv(2048)

    def test_invalid_launch_is_rejected_before_executing_capability_probes(self):
        import os
        fake = self.fake_provider()
        marker = fake.with_suffix('.probed')
        fake.write_text(fake.read_text().replace('#!/bin/sh\n',
            '#!/bin/sh\necho ran > '+shlex.quote(str(marker))+'\n', 1))
        for fields in [dict(project_id=str(uuid.uuid4())),
                       dict(program=os.path.relpath(fake, Path.cwd())),
                       dict(draft_id=str(uuid.uuid4()))]:
            with self.subTest(fields=fields):
                marker.unlink(missing_ok=True)
                args = dict(id=str(uuid.uuid4()), project_id=self.project, title='invalid launch',
                            provider='Codex', program=str(fake), args=[], integration='codex_hooks')
                args.update(fields)
                self.client.call('session.start', args, error=True)
                self.assertFalse(marker.exists(), 'invalid launch executed the selected program')

    def test_ambiguous_approval_stays_visible_until_a_root_boundary(self):
        session, _ = self.start_codex()
        scenarios = [
            [('PermissionRequest', {}), ('PreToolUse', {'tool_use_id':'known'}),
             ('PermissionRequest', {}), ('PostToolUse', {'tool_use_id':'known'})],
            [('PreToolUse', {'tool_use_id':'known'}), ('PermissionRequest', {'tool_use_id':'unknown'}),
             ('PostToolUse', {'tool_use_id':'known'})],
            [('PreToolUse', {'tool_use_id':'known'}), ('PreToolUse', {}),
             ('PermissionRequest', {}), ('PostToolUse', {'tool_use_id':'known'})],
            [('PreToolUse', {'tool_use_id':'known'}), ('PermissionRequest', {'tool_use_id':'known'}),
             ('PreToolUse', {'tool_use_id':'known','tool_name':'apply_patch'}),
             ('PostToolUse', {'tool_use_id':'known'})],
        ]
        for index, steps in enumerate(scenarios):
            turn = 'turn-one' if index == 0 else f'turn-{index}'
            if index:
                self.emit(session, 'UserPromptSubmit', turn_id=turn)
                self.assertFalse(self.wait_agent(session, 'working')['attention'])
            for name, fields in steps:
                self.emit(session, name, **dict({'turn_id':turn,'tool_name':'Bash'}, **fields))
            self.assertTrue(self.wait_agent(session, 'approval')['attention'])
            self.emit(session, 'Stop', turn_id=turn)
            self.wait_agent(session, 'review')
        gaps = [e for e in self.events() if e['kind']=='observer_gap' and e['source']=='codex_hooks']
        self.assertEqual([e['value'] for e in gaps], ['correlation_conflict'])
        self.emit(session, 'UserPromptSubmit', turn_id='recovered')
        for call in ['unrelated','approved']:
            self.emit(session, 'PreToolUse', turn_id='recovered',tool_name='Bash',tool_use_id=call)
        self.emit(session, 'PermissionRequest', turn_id='recovered',tool_name='Bash',tool_use_id='approved')
        self.wait_agent(session, 'approval')
        self.emit(session, 'PostToolUse', turn_id='recovered',tool_name='Bash',tool_use_id='approved')
        self.assertFalse(self.wait_agent(session, 'working')['attention'])
        self.assertEqual(self.state(session['id'])['state'], 'running')

    def test_existing_runtime_database_survives_additive_codex_journal_and_restart(self):
        self.client.close()
        import os
        archive = os.environ.get('ATLAS_PREVIOUS_CODEX_RUNTIME')
        if not archive:
            self.client = Client(self.directory)
            self.skipTest('set ATLAS_PREVIOUS_CODEX_RUNTIME to the actual pre-G11-C archive')
        previous = Path(archive)
        self.assertTrue(previous.is_file(), 'retain the actual pre-G11-C runtime archive')
        self.directory = self.root/'old-state'
        current_binary = runtime.BINARY
        try:
            runtime.BINARY = previous
            old = Client(self.directory)
            try:
                old.call('hello')
                self.project = old.call('project.add', {'path':str(self.repo)})['id']
            finally:
                old.close()
        finally:
            runtime.BINARY = current_binary
        self.client = Client(self.directory)
        fake = self.fake_provider()
        params = dict(id=str(uuid.uuid4()),project_id=self.project,title='Legacy binding refusal',provider='Codex',program=str(fake),args=[],integration='codex_hooks')
        self.assertIn('Add Project',self.client.call('session.start',params,error=True))
        self.assertEqual(self.client.call('project.add',{'path':str(self.repo)})['id'],self.project)
        session, _ = self.start_codex(fake=fake)
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='persisted')
        self.client.call('session.stop', {'id':session['id']})
        before = self.wait_state(session['id'], {'stopped','exited'})
        events = self.events()
        self.client.close(); self.client = Client(self.directory)
        after = self.state(session['id'])
        for key in ['id','workspace','branch','base_commit','created_at','integration']:
            self.assertEqual(before[key], after[key])
        self.assertEqual(self.events(), events)
        self.assertEqual(len([e for e in self.events() if e.get('call_id')=='persisted']), 1)


if __name__ == '__main__':
    unittest.main(verbosity=2)
