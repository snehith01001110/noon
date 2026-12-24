#!/usr/bin/env python3
"""Whether the installed Codex works with Atlas's hooks, end to end.

Run this after a Codex update, with `check_codex_hooks_upstream.py`. It needs
no account and changes no settings: Codex runs with a private CODEX_HOME whose
model provider is a stand-in server on 127.0.0.1, in a throwaway repository.
(Codex itself may still fetch its plugin catalog.)

1. Codex lists Atlas's seven hook definitions with no warnings or errors.
2. Trust given once, as the user would at "Hooks need review", covers a task
   started afterwards: the definitions are identical for every task.
3. In a turn that asks to approve a shell command, Atlas's hook delivers
   session start, the prompt, the tool's start, the approval request, its
   return, the file the command read (README.md) and the finished turn to the
   task's socket, from the environment.
4. A task started through Atlas's runtime (`integration: codex_hooks`) is
   observed: ready, working, the tool's start and return, the read of
   README.md, and review.
5. A turn that leaves a command running (Codex's exec returns while it
   sleeps) shows "Running in background" (`background`) until the command
   ends, then review.
6. AC2, what Noon tells Codex: the project is mapped, a shell task changes
   README.md, and a Codex task whose command reads README.md gets Noon's
   brief and, after the command, Noon's note, in its model requests.
7. SK0: a skill mentioned in the first message (`$<skill>`, Noon's
   instructions) runs in Codex's own terminal interface, from the repository
   and from the user's folder (`agent_skill_probe.py`).
8. PL6: Codex publishes a generated title with and without Noon's tools.
   With tools, the same task must also receive the answer to noon_status.
   The private home retains its config and no task plugin links after exit.

    check_codex_hooks_installed.py [--codex PATH]

Uses Runtime/target/debug/atlas-runtime, or ATLAS_RUNTIME. Exit 0 when every
step passes, 1 otherwise."""
import argparse
import base64
import http.server
import json
import os
from pathlib import Path
import queue
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_runtime import BINARY, Client  # noqa: E402

EVENTS = ['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest', 'PostToolUse', 'Stop', 'Interrupt']


class StandInModel(http.server.BaseHTTPRequestHandler):
    """Ask for one tool call, then answer. Handle Codex's title turn separately."""
    requests = 0
    call_noon = False
    arguments = {'cmd': 'echo atlas-hooks-check; cat README.md'}
    # AC2: every request body, in order.
    bodies = []

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get('content-length') or 0))
        # Title requests can race the main turn. Keep their count separate.
        request = json.loads(raw or b'{}')
        schema = (request.get('text') or {}).get('format') or {}
        title_request = 'title' in (schema.get('schema') or {}).get('properties', {})
        if not title_request:
            StandInModel.bodies.append(request)
            StandInModel.requests += 1
        number = StandInModel.requests
        item = ({'type': 'function_call', 'call_id': 'atlas-check-call', 'name': 'exec_command',
                 'arguments': json.dumps(StandInModel.arguments)} if number == 1 else
                {'type': 'message', 'role': 'assistant', 'id': 'atlas-check-message',
                 'content': [{'type': 'output_text', 'text': 'done'}]})
        if title_request:
            item = {'type': 'message', 'role': 'assistant', 'id': 'atlas-title',
                    'content': [{'type': 'output_text', 'text': '{"title":"Check installed hooks"}'}]}
        elif number == 1 and StandInModel.call_noon:
            item = {'type': 'function_call', 'call_id': 'atlas-noon-status',
                    'namespace': 'mcp__noon', 'name': 'noon_status', 'arguments': '{}'}
        usage = {'input_tokens': 0, 'input_tokens_details': None, 'output_tokens': 0,
                 'output_tokens_details': None, 'total_tokens': 0}
        events = [{'type': 'response.created', 'response': {'id': f'r{number}'}},
                  {'type': 'response.output_item.done', 'item': item},
                  {'type': 'response.completed', 'response': {'id': f'r{number}', 'usage': usage}}]
        body = ''.join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events).encode()
        self.send_response(200)
        self.send_header('content-type', 'text/event-stream')
        self.send_header('content-length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def noon_texts(body):
    """The texts naming "Noon:" in a Responses request's input."""
    found = []
    for item in body.get('input') or []:
        content = item.get('content') if isinstance(item, dict) else None
        for c in content if isinstance(content, list) else []:
            text = c.get('text', '') if isinstance(c, dict) else ''
            if 'Noon:' in text:
                found.append(text)
    return found


def told_by_noon(client, project, session, codex, check):
    """AC2: Codex's requests carry Noon's brief and note."""
    target = client.call('project.architecture.refresh', {'id': project})['generation']
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline:
        job = client.call('project.architecture.read', {'id': project})['job']
        base = client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(project) or {}
        if job['state'] == 'idle' and job['generation'] >= target and base.get('state') == 'complete':
            break
        time.sleep(.2)
    other = client.call('session.start', {
        'id': str(uuid.uuid4()), 'project_id': project, 'title': 'Edit the readme', 'provider': 'Shell',
        'program': '/bin/sh', 'args': ['-c', 'printf "edited\\n" >> README.md; exec sleep 120']})
    deadline, changed = time.monotonic() + 30, False
    while time.monotonic() < deadline and not changed:
        live = client.call('project.map.live', {'id': project})['sessions']
        changed = any(s['session'] == other['id'] and any(f[0] == 'README.md' for f in s['files']) for s in live)
        time.sleep(.2)
    check(changed, "the shell task's change to README.md is in its overlay")
    StandInModel.requests, StandInModel.bodies = 0, []
    StandInModel.arguments = {'cmd': 'cat README.md'}
    client.call('session.start', dict(id=session, project_id=project, title='atlas hooks check', provider='Codex',
                                      program=codex, args=[], integration='codex_hooks'))
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        current = next(s for s in client.call('snapshot')['sessions'] if s['id'] == session)
        if current.get('agent_state') == 'review' or current['state'] in ('exited', 'stopped'):
            break
        time.sleep(.1)
    first = noon_texts(StandInModel.bodies[0]) if StandInModel.bodies else []
    check(any('Noon: 1 other task runs on this project.' in t for t in first),
          "the task's first request carries Noon's brief", json.dumps(first)[:400])
    after = [b for b in StandInModel.bodies
             if any(i.get('type') == 'function_call_output' for i in b.get('input') or [] if isinstance(i, dict))]
    notes = [t for t in noon_texts(after[0]) if ' README.md ' in t and 'modified' in t] if after else []
    check(any('modified README.md' in t for t in notes),
          'the request after its command read README.md carries the note', json.dumps(notes)[:400])
    print('  told:', json.dumps(first + notes)[:600])
    advice = [e for e in client.call('activity.read', {'limit': 128})['events']
              if e.get('session_id') == session and e['kind'] == 'advice']
    check([e['value'] for e in advice] == ['brief', 'note'], 'the journal records the brief and the note',
          json.dumps([(e['value'], e.get('text', '')[:60]) for e in advice]))
    client.call('session.stop', {'id': session})
    client.call('session.stop', {'id': other['id']})


def hook_arguments():
    """The definitions Atlas passes (Runtime/src/codex.rs, Observer::args):
    the same for every runtime build, the program in `ATLAS_CODEX_HOOK`."""
    command = json.dumps('"${ATLAS_CODEX_HOOK:-/usr/bin/true}" codex-event')
    arguments = []
    for event in EVENTS:
        arguments += ['-c', f'hooks.{event}=[{{matcher="",hooks=[{{type="command",command={command},timeout=2}}]}}]']
    return arguments


class AppServer:
    """Codex's app server over stdio. A reader thread approves each command
    Codex asks about, so a turn runs while the caller waits elsewhere."""
    def __init__(self, codex, home, cwd, environment):
        self.process = subprocess.Popen([codex, *hook_arguments(), 'app-server'], cwd=cwd,
                                        env=dict(environment, CODEX_HOME=str(home)), stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.next = 0
        self.approvals = 0
        self.lock = threading.Lock()
        self.replies = queue.Queue()
        threading.Thread(target=self.read, daemon=True).start()
        self.call('initialize', {'clientInfo': {'name': 'atlas-hooks-check', 'title': None, 'version': '0'}})
        self.send({'method': 'initialized'})

    def read(self):
        for line in self.process.stdout:
            message = json.loads(line)
            if 'method' in message and 'id' in message:
                self.approvals += 1
                self.send({'id': message['id'], 'result': {'decision': 'accept'}})
            elif 'id' in message:
                self.replies.put(message)
        self.replies.put(None)

    def send(self, message):
        with self.lock:
            self.process.stdin.write(json.dumps(message) + '\n')
            self.process.stdin.flush()

    def call(self, method, params):
        self.next += 1
        self.send({'id': self.next, 'method': method, 'params': params})
        while True:
            try:
                message = self.replies.get(timeout=30)
            except queue.Empty:
                raise RuntimeError(f'{method}: no reply from Codex')
            if message is None:
                raise RuntimeError(f'{method}: Codex closed the connection')
            if message.get('id') == self.next:
                if 'error' in message:
                    raise RuntimeError(f'{method}: {message["error"]}')
                return message['result']

    def atlas_hooks(self, cwd):
        listing = self.call('hooks/list', {'cwds': [str(cwd)]})['data'][0]
        hooks = [hook for hook in listing['hooks'] if 'codex-event' in json.dumps(hook)]
        return listing, hooks

    def close(self):
        self.process.stdin.close()
        self.process.terminate()
        self.process.wait(timeout=10)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--codex', default=shutil.which('codex'), help='the Codex to check (default: codex on PATH)')
    options = parser.parse_args()
    if not options.codex or not BINARY.exists():
        print('Needs an installed Codex and a built runtime (cargo build --manifest-path Runtime/Cargo.toml).', file=sys.stderr)
        return 1
    options.codex = os.path.abspath(options.codex)
    with tempfile.TemporaryDirectory(prefix='atlas-hooks-check-', dir='/tmp') as temp:
        root = Path(temp).resolve()
        home = root / 'codex-home'
        home.mkdir()
        # The runtime resolves the login environment. Keep both the CLI and
        # that shell away from real settings, startup scripts and credentials.
        path = os.pathsep.join([str(Path(options.codex).parent), str(Path(sys.executable).parent),
                                '/usr/bin', '/bin', '/usr/sbin', '/sbin'])
        (root / '.zprofile').write_text(f'export PATH={shlex.quote(path)}\n')
        environment = dict(HOME=str(root), ZDOTDIR=str(root), CODEX_HOME=str(home),
                           PATH=path, LANG='en_US.UTF-8', NO_PROXY='127.0.0.1,localhost')
        with patch.dict(os.environ, environment, clear=True):
            return check_installed(options, root, home, environment)


def check_installed(options, root, home, environment):
    version = subprocess.run([options.codex, '--version'], capture_output=True, text=True).stdout.strip()
    print(f'{version}, runtime {BINARY}')
    model = http.server.ThreadingHTTPServer(('127.0.0.1', 0), StandInModel)
    threading.Thread(target=model.serve_forever, daemon=True).start()
    failures = []

    def check(passed, label, detail=''):
        print(('PASS ' if passed else 'FAIL ') + label + (f': {detail}' if detail and not passed else ''))
        if not passed:
            failures.append(label)

    try:
        repo = root / 'repo'
        repo.mkdir()
        for arguments in [['init', '-q', '-b', 'main'], ['config', 'user.email', 'atlas-check@example.invalid'],
                          ['config', 'user.name', 'Atlas Check']]:
            subprocess.run(['/usr/bin/git', '-C', str(repo), *arguments], check=True)
        (repo / 'README.md').write_text('fixture\n')
        subprocess.run(['/usr/bin/git', '-C', str(repo), 'add', 'README.md'], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(repo), 'commit', '-qm', 'fixture'], check=True)
        state = root / 'state'
        state.mkdir()
        session, left_running, told = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
        title_sessions = {tools: str(uuid.uuid4()) for tools in (False, True)}
        workspace = state / 'workspaces' / session
        # The stand-in model, and the task's workspace trusted as a folder so
        # Codex doesn't ask about it.
        (home / 'config.toml').write_text(f'''model = "atlas-check"
model_provider = "atlas-check"
[model_providers.atlas-check]
name = "atlas-check"
base_url = "http://127.0.0.1:{model.server_address[1]}/v1"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
supports_websockets = false
requires_openai_auth = false
[projects."{workspace}"]
trust_level = "trusted"
[projects."{state / 'workspaces' / left_running}"]
trust_level = "trusted"
[projects."{state / 'workspaces' / told}"]
trust_level = "trusted"
''')
        with (home / 'config.toml').open('a') as config:
            for identity in title_sessions.values():
                config.write(f'[projects."{state / "workspaces" / identity}"]\ntrust_level = "trusted"\n')
        server = AppServer(options.codex, home, repo, environment)
        listing, hooks = server.atlas_hooks(repo)
        check(sorted(h['eventName'] for h in hooks) == sorted(e[0].lower() + e[1:] for e in EVENTS)
              and not listing.get('warnings') and not listing.get('errors'),
              'Codex lists Atlas’s seven hooks with no warnings or errors',
              json.dumps({'hooks': len(hooks), 'warnings': listing.get('warnings'), 'errors': listing.get('errors')}))
        server.call('config/batchWrite', {'edits': [{'keyPath': 'hooks.state', 'mergeStrategy': 'upsert',
                                                     'value': {h['key']: {'trusted_hash': h['currentHash']} for h in hooks}}],
                                          'filePath': None, 'expectedVersion': None, 'reloadUserConfig': True})
        server.close()
        endpoint = root / 'later.sock'
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        listener.bind(str(endpoint))
        listener.settimeout(.2)
        # AG-R4a: the later task runs another build of the runtime (a copy at
        # another path, as Noon.app's beside a Play build): the definitions
        # are the same, so the trust given once covers it, and its hooks run it.
        other_build = root / 'another build' / 'atlas-runtime'
        other_build.parent.mkdir()
        shutil.copy2(BINARY, other_build)
        later = AppServer(options.codex, home, repo, dict(environment, ATLAS_CODEX_EVENTS=str(endpoint),
                                                          ATLAS_CODEX_OWNER='later-task', ATLAS_CODEX_WORKSPACE=str(repo),
                                                          ATLAS_CODEX_HOOK=str(other_build)))
        _, trusted = later.atlas_hooks(repo)
        check(len(trusted) == len(EVENTS) and all(h['trustStatus'] == 'trusted' for h in trusted),
              'trust given once covers a later task run by another runtime build',
              json.dumps([h['trustStatus'] for h in trusted]))
        thread = later.call('thread/start', {'cwd': str(repo)})['thread']['id']
        later.call('turn/start', {'threadId': thread, 'approvalPolicy': 'untrusted',
                                  'input': [{'type': 'text', 'text': 'atlas hooks check', 'text_elements': []}]})
        packets, deadline = [], time.monotonic() + 15
        while time.monotonic() < deadline and not any(p['event'] == 'Stop' for p in packets):
            try:
                packets.append(json.loads(listener.recv(4096)))
            except socket.timeout:
                pass
        later.close()
        listener.close()
        # `agent_choice`: the model each root payload names reaches the task (its own
        # packet, after the event's); `/model` is followed by it.
        models = {p['text'] for p in packets if p['owner'] == 'later-task' and p['event'] == 'Choice' and p['tool'] == 'model'}
        check(models == {'atlas-check'}, "Codex's payloads name the task's model (`agent_choice`)", json.dumps(sorted(models)))
        packets = [p for p in packets if p['event'] != 'Choice']
        delivered = [(p['event'], p['tool']) for p in packets if p['owner'] == 'later-task']
        print(f'  delivered: {delivered}')
        check(delivered == [('SessionStart', ''), ('UserPromptSubmit', ''), ('PreToolUse', 'Bash'),
                            ('PermissionRequest', 'Bash'), ('PostToolUse', 'Bash'), ('ShellRead', 'Bash'), ('Stop', '')]
              and later.approvals == 1 and packets[0]['root_start'] and packets[1]['root_start'],
              'every hook Atlas reads reaches the task’s socket, including the approval request')
        read_files = [base64.b64decode(p['file']).decode() for p in packets if p['event'] == 'ShellRead']
        check(read_files == ['README.md'], 'the file the shell command read follows its return', json.dumps(read_files))
        StandInModel.requests = 0

        client = Client(state, env=environment)
        try:
            client.call('hello')
            project = client.call('project.add', {'path': str(repo)})['id']
            provider = next(p for p in client.call('providers') if p['name'] == 'Codex')
            check('codex_hooks_v1' in provider['capabilities'] and provider['problem'] is None,
                  'Atlas offers this Codex its hooks', json.dumps(provider))
            client.call('session.start', dict(id=session, project_id=project, title='atlas hooks check',
                                              provider='Codex', program=options.codex, args=[], integration='codex_hooks'))
            states, deadline = [], time.monotonic() + 45
            while time.monotonic() < deadline:
                current = next(s for s in client.call('snapshot')['sessions'] if s['id'] == session)
                agent = current.get('agent_state')
                if not states or states[-1] != agent:
                    states.append(agent)
                if agent == 'review' or current['state'] in ('exited', 'stopped'):
                    break
                time.sleep(.1)
            observed = [e for e in client.call('activity.read')['events']
                        if e.get('session_id') == session and e.get('source') == 'codex_hooks']
            events = [(e['kind'], e['value']) for e in observed]
            print(f'  observed: {events}')
            check(states[-1:] == ['review'] and 'background' not in states,
                  'the task reaches “review” from Codex’s own hooks', json.dumps(states))
            expected = [('provider_state', 'ready'), ('provider_state', 'working'), ('tool_started', 'Bash'),
                        ('tool_finished', 'Bash'), ('read', 'Bash'), ('provider_state', 'review')]
            remaining = iter(events)
            check(all(any(step == event for event in remaining) for step in expected),
                  'ready, working, the tool, its read and the finished turn are observed in order')
            reads = [base64.b64decode(e['file_id']).decode() for e in observed if e['kind'] == 'read']
            check(reads == ['README.md'], 'the read names the workspace’s README.md', json.dumps(reads))
            def task_snapshot(identity):
                return next(s for s in client.call('snapshot')['sessions'] if s['id'] == identity)

            finished = {'exited', 'stopped', 'failed'}

            def stop_and_wait(identity):
                state = task_snapshot(identity)['state']
                if state in finished:
                    return
                if state != 'stopping':
                    client.call('session.stop', {'id': identity})
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    if task_snapshot(identity)['state'] in finished:
                        return
                    time.sleep(.1)
                raise RuntimeError(f'Title probe task {identity} did not stop')

            stop_and_wait(session)
            before = (home / 'config.toml').read_bytes()
            for tools, identity in title_sessions.items():
                StandInModel.requests, StandInModel.bodies = 0, []
                StandInModel.call_noon = tools
                client.call('session.start', dict(id=identity, project_id=project, title='atlas title probe',
                                                  provider='Codex', program=options.codex, args=[],
                                                  integration='codex_hooks', agent_tools=tools))
                try:
                    deadline = time.monotonic() + 35
                    while time.monotonic() < deadline:
                        task = task_snapshot(identity)
                        if task['state'] in finished or (
                            task.get('agent_state') == 'review' and task.get('agent_title') == 'Check installed hooks'
                        ):
                            break
                        time.sleep(.2)
                    check(task.get('agent_state') == 'review',
                          f'The title probe reaches Review with cross-task tools {"on" if tools else "off"}')
                    check(task.get('agent_title') == 'Check installed hooks'
                          and task.get('agent_title_source') == 'terminal'
                          and task['title'] == 'atlas title probe',
                          f'Codex publishes its generated title with cross-task tools {"on" if tools else "off"}')
                    first = StandInModel.bodies[0] if StandInModel.bodies else {}
                    offered = {tool.get('name') for namespace in first.get('tools', [])
                               if namespace.get('name') == 'mcp__noon' for tool in namespace.get('tools', [])}
                    check(offered == ({'noon_file', 'noon_find', 'noon_status'} if tools else set()),
                          'The first turn offers exactly the requested Noon tools', repr(offered))
                    if tools:
                        result = any(item.get('type') == 'function_call_output'
                                     and item.get('call_id') == 'atlas-noon-status'
                                     and 'Your task:' in str(item.get('output'))
                                     for body in StandInModel.bodies[1:] for item in body.get('input', []))
                        asked = any(e.get('session_id') == identity and e['kind'] == 'asked'
                                    and e['value'] == 'noon_status'
                                    for e in client.call('activity.read')['events'])
                        check(result and asked, 'The same chat receives a real noon_status reply for its task')
                finally:
                    StandInModel.call_noon = False
                    stop_and_wait(identity)
            check((home / 'config.toml').read_bytes() == before,
                  'Launching the two title probes leaves Codex settings unchanged')
            check(not list((home / 'plugins/cache').glob('noon-atlas-codex-*'))
                  and not list((state / 'codex-plugins').glob('noon-atlas-codex-*')),
                  'Stopping the title probes removes their temporary plugin files and links')

            StandInModel.requests = 0
            StandInModel.arguments = {'cmd': 'sleep 8', 'yield_time_ms': 1500}
            client.call('session.start', dict(id=left_running, project_id=project, title='atlas hooks check',
                                              provider='Codex', program=options.codex, args=[], integration='codex_hooks'))
            states, started, deadline = [], time.monotonic(), time.monotonic() + 60
            while time.monotonic() < deadline:
                current = next(s for s in client.call('snapshot')['sessions'] if s['id'] == left_running)
                agent = current.get('agent_state')
                if not states or states[-1][0] != agent:
                    states.append((agent, round(time.monotonic() - started, 1), current['attention']))
                if agent == 'review' or current['state'] in ('exited', 'stopped'):
                    break
                time.sleep(.1)
            print(f'  states (state, seconds, attention): {states}')
            held = [s for s in states if s[0] == 'background']
            check(held and not held[0][2] and states[-1][0] == 'review' and states[-1][2]
                  and states[-1][1] - held[0][1] >= 4,
                  'a command the turn left running holds “review” until it ends', json.dumps(states))
            client.call('session.stop', {'id': left_running})
            told_by_noon(client, project, told, options.codex, check)
        finally:
            client.close()
        check(StandInModel.requests >= 2, 'every model request went to the stand-in server', str(StandInModel.requests))
    except Exception as error:
        check(False, 'the check ran', f'{type(error).__name__}: {error}')
    finally:
        model.shutdown()
        model.server_close()
    # SK0: a skill named in the first message (the task box's text) runs, from the
    # repository (committed, so in the task's worktree) and from the user's own folder.
    import agent_skill_probe
    skills = agent_skill_probe.skills_in_first_message('codex', StandInModel, options.codex)
    check(skills['project'] and skills['personal'] and not skills['control'],
          "a skill named as $skill in the first message runs, project and personal (SK0)", json.dumps(skills))
    # PL4: trusting the repository's folder covers Noon's task workspaces (worktrees),
    # so the agent asks once per project and Noon records no trust itself.
    import agent_trust_probe
    alone, covered = (agent_trust_probe.asks_in_worktree('codex', trusted, options.codex) for trusted in (False, True))
    check(alone and not covered, "trusting the repository's folder covers a task's workspace (PL4)",
          json.dumps({'asks_untrusted': alone, 'asks_with_root_trusted': covered}))
    # PL5: Codex still parses each mode's options (Core/Sources/AtlasCore/AgentOptions.swift,
    # checked on Codex 0.169.0), for a new task and a resume.
    import subprocess as _subprocess
    refused = []
    for sandbox, approval in (('read-only', 'never'), ('read-only', 'on-request'), ('workspace-write', 'on-request'), ('workspace-write', 'never')):
        for prefix in ([], ['resume']):
            argv = [options.codex, *prefix, '--model', 'x', '--sandbox', sandbox, '--ask-for-approval', approval, '--help']
            if _subprocess.run(argv, capture_output=True, timeout=30).returncode != 0:
                refused.append(' '.join(argv[1:-1]))
    check(not refused, "Codex still takes each mode's sandbox and approval options (PL5)", json.dumps(refused))
    # EF1: Codex parses the effort override for a new task and a resume, and every
    # level Noon's Effort menu offers is one its bundled catalog lists for some model
    # (`--bundled` reads no account and sends nothing; checked on Codex 0.169.0).
    effort_refused = [' '.join(argv[1:-1]) for argv in ([options.codex, *prefix, '-c', 'model_reasoning_effort="high"', '--help']
                                                         for prefix in ([], ['resume']))
                      if _subprocess.run(argv, capture_output=True, timeout=30).returncode != 0]
    catalog = _subprocess.run([options.codex, 'debug', 'models', '--bundled'], capture_output=True, text=True, timeout=30)
    try:
        listed = {level.get('effort') for model in json.loads(catalog.stdout).get('models', [])
                  for level in model.get('supported_reasoning_levels') or [] if isinstance(level, dict)}
    except ValueError:
        listed = set()
    check(not effort_refused and {'low', 'medium', 'high', 'xhigh', 'max'} <= listed,
          "Codex still takes model_reasoning_effort with the levels Noon passes (EF1)",
          json.dumps({'refused': effort_refused, 'listed': sorted(filter(None, listed))}))
    print('All checks passed.' if not failures else f'{len(failures)} check(s) failed.')
    return 0 if not failures else 1


if __name__ == '__main__':
    sys.exit(main())
