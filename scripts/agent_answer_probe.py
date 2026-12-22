"""PN3: what the installed Claude Code does when an approval is answered in its own terminal
interface, as Noon's runtime tells it (`provider/waiting.rs`). Claude Code has no hook for
the answer, so Noon goes by the key; this checks the keys and that the dialogs come one by
one, the oldest first. A stand-in model on 127.0.0.1 asks for commands that need
permission; private settings, no account.

`answers(claude, tests)` -> {case: [(seconds since the answer, what Noon says)]}, and
whether each command ran."""
import base64
import http.server
import json
import shlex
import threading
import time
import uuid
from pathlib import Path

# What is asked for, and the keys that answer each dialog, one after another.
CASES = {'number': (1, [b'1']), 'return': (1, [b'\r']), 'esc': (1, [b'\x1b']), 'refuse': (1, [b'4']),
         'two': (2, [b'1', b'1']),
         # Approved; a prompt typed while the command runs; Esc: Claude Code sends that prompt at once.
         'queued': (1, [b'1', b'and then', b'\r', b'\x1b'])}
LONG = 6
EVENTS = ['UserPromptSubmit', 'PreToolUse', 'PermissionRequest', 'PermissionDenied', 'PostToolUse', 'PostToolUseFailure',
          'PostToolBatch', 'Notification', 'Stop', 'StopFailure', 'Interrupt']
SCREENS = None  # a list, to look at the dialogs


class Asking(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, body, kind='application/json'):
        self.send_response(200)
        self.send_header('content-type', kind)
        self.send_header('content-length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.reply(b'{}')

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers.get('content-length') or 0)) or b'{}')
        if not self.path.startswith('/v1/messages') or 'count_tokens' in self.path:
            return self.reply(b'{"input_tokens": 1}')
        text = json.dumps(request.get('messages'))
        # The prompt itself: Noon's brief names the other cases too.
        said = [b.get('text', '') if isinstance(b, dict) else '' for m in request.get('messages') or []
                for b in ([{'text': m['content']}] if isinstance(m.get('content'), str) else m.get('content') or [])]
        case = next((c for c in CASES if any(t.strip() == f'noon-answer-{c}' for t in said)), None)
        tools = {t.get('name') for t in request.get('tools') or []}
        blocks, stop = [({'type': 'text', 'text': ''}, {'type': 'text_delta', 'text': 'done'})], 'end_turn'
        if case == 'queued' and any(t.strip() == 'and then' for t in said):
            time.sleep(LONG)
        elif case and 'Bash' in tools and '"tool_result"' not in text:
            stop, blocks = 'tool_use', []
            for n in range(CASES[case][0]):
                name, command = 'Bash', json.dumps({'command': f'sleep {LONG}; touch ran-{n}.txt', 'description': 'A check'})
                if case == 'two':  # commands ask one after another, reads side by side
                    name, command = 'Read', json.dumps({'file_path': ['/etc/hosts', '/etc/services'][n]})
                blocks.append(({'type': 'tool_use', 'id': f'toolu_{uuid.uuid4().hex[:12]}', 'name': name, 'input': {}},
                               {'type': 'input_json_delta', 'partial_json': command}))
        message = {'id': f'msg_{uuid.uuid4().hex[:8]}', 'type': 'message', 'role': 'assistant', 'model': request.get('model', 'x'),
                   'content': [], 'stop_reason': None, 'stop_sequence': None, 'usage': {'input_tokens': 1, 'output_tokens': 1}}
        if not request.get('stream'):
            return self.reply(json.dumps(dict(message, content=[{'type': 'text', 'text': 'done'}], stop_reason='end_turn')).encode())
        events = [('message_start', {'message': message})]
        for index, (block, delta) in enumerate(blocks):
            events += [('content_block_start', {'index': index, 'content_block': block}),
                       ('content_block_delta', {'index': index, 'delta': delta}), ('content_block_stop', {'index': index})]
        events += [('message_delta', {'delta': {'stop_reason': stop, 'stop_sequence': None}, 'usage': {'output_tokens': 1}}), ('message_stop', {})]
        self.reply(''.join(f'event: {name}\ndata: {json.dumps(dict(data, type=name))}\n\n' for name, data in events).encode(), 'text/event-stream')


def answers(claude, tests, folder, cases=CASES):
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Asking)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    config = Path(folder) / 'answer-config'
    config.mkdir()
    (config / '.claude.json').write_text(json.dumps({
        'hasCompletedOnboarding': True, 'theme': 'dark', 'numStartups': 3,
        'customApiKeyResponses': {'approved': ['stand-in'], 'rejected': []},
        'projects': {str(Path(tests.repo).resolve()): {'hasTrustDialogAccepted': True}}}))
    # Asks for a command, as its auto mode wouldn't.
    (config / 'settings.json').write_text(json.dumps({
        'permissions': {'defaultMode': 'default'},
        'hooks': {event: [{'hooks': [{'type': 'command', 'timeout': 2, 'command':
                  f'python3 -c \'import json,sys,time; d=json.load(sys.stdin); print(json.dumps([time.time(), d["session_id"], d["hook_event_name"], d.get("tool_name") or d.get("notification_type") or ""]))\' >> {shlex.quote(str(folder))}/hooks.jsonl'}]}]
                  for event in EVENTS}}))
    wrapper = Path(folder) / 'claude-answering'
    wrapper.write_text(f"""#!/bin/sh
for name in $(env | sed -nE 's/^((ANTHROPIC|CLAUDE)[A-Za-z0-9_]*)=.*/\\1/p'); do unset "$name"; done
unset AWS_BEARER_TOKEN_BEDROCK
export ANTHROPIC_BASE_URL=http://127.0.0.1:{server.server_address[1]} ANTHROPIC_API_KEY=stand-in
export CLAUDE_CONFIG_DIR={shlex.quote(str(config))} NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
export DISABLE_TELEMETRY=1 DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
exec {shlex.quote(str(claude))} "$@"
""")
    wrapper.chmod(0o755)
    lock, found, keyed = threading.Lock(), {}, {}

    def call(*args, **more):
        with lock:
            return tests.client.call(*args, **more)

    def state(session):
        with lock:
            return tests.state(session).get('agent_state')

    def run(case, session):
        deadline = time.monotonic() + 30
        while state(session['id']) != 'approval':
            if time.monotonic() > deadline:
                with lock:
                    found[case] = {'never asked': tests.output(session['id'])[-600:].decode(errors='replace')}
                return
            time.sleep(.1)
        said = []
        keys = cases[case][1]
        for index, key in enumerate(keys):
            # As a person would; the dialog is drawn. While the command runs, for the queued prompt.
            quick = case == 'queued' and index > 0
            time.sleep(.3 if quick else 1.5)
            call('session.input', {'id': session['id'], 'data': base64.b64encode(key).decode()})
            if SCREENS is not None:
                with lock:
                    SCREENS.append((case, key, tests.output(session['id'])))
            answered = time.monotonic()
            keyed[session['id']] = keyed.get(session['id'], []) + [time.time()]
            said.append([])
            while time.monotonic() - answered < ((.6 if case == 'queued' else 1.5) if index < len(keys) - 1 else LONG + 3):
                now = state(session['id'])
                if not said[-1] or said[-1][-1][1] != now:
                    said[-1].append((round(time.monotonic() - answered, 1), now))
                time.sleep(.1)
        log = Path(folder) / 'hooks.jsonl'
        hooks = [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []
        hooks = [(round(at - keyed[session['id']][0], 1), event, detail) for at, owner, event, detail in hooks if owner == session['id']]
        found[case] = {'said': said, 'hooks': hooks, 'ran': len(list(Path(session['workspace']).glob('ran-*.txt')))}
    try:
        threads = []
        for case in cases:
            session = tests.client.call('session.start', {
                'id': str(uuid.uuid4()), 'project_id': tests.project, 'title': f'noon-answer-{case}', 'provider': 'Claude Code',
                'program': str(wrapper), 'args': [], 'integration': 'claude_hooks'}, timeout=60)
            session['workspace'] = tests.state(session['id'])['workspace']
            threads.append(threading.Thread(target=run, args=(case, session)))
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        return found
    finally:
        server.shutdown()
