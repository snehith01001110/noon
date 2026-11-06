#!/usr/bin/env python3
"""Whether the installed Claude Code works with Noon's hooks, end to end
(AG-R4c, the twin of `check_codex_hooks_installed.py`).

Run this after a Claude Code update. It needs no account and changes no
settings: Claude Code runs in print mode (`-p`) with a private
CLAUDE_CONFIG_DIR, a dummy API key and a stand-in model on 127.0.0.1, in a
throwaway repository and private app data. It is started through Noon's
runtime as the app starts it (`integration: claude_hooks`: Noon's
session-only hook plugin, `--plugin-dir`, `--session-id`); a small wrapper
adds `-p` and the stand-in's settings, set last, so no real key or login is
ever used.

1. The installed version is recorded.
2. The stand-in model asks for a `Read` of the workspace's README.md, then
   answers "done": Noon observes ready, working, the tool's start, its
   return as the read of README.md, and review, from Claude's own hooks.
3. Every request went to the stand-in (none elsewhere is needed).

    check_claude_hooks_installed.py [--claude PATH]

Uses Runtime/target/debug/atlas-runtime, or ATLAS_RUNTIME. Exit 0 when every
step passes, 1 otherwise."""
import argparse
import base64
import http.server
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_runtime as runtime  # noqa: E402

PROMPT = 'Read README.md and tell me its first line.'


class StandInModel(http.server.BaseHTTPRequestHandler):
    """The Messages API, streamed: a `Read` of README.md for the task's prompt,
    then "done" once its result comes back; "ok" for anything else Claude
    asks (a title, a summary)."""
    requests = 0
    workspace = None

    def log_message(self, *args):
        pass

    def reply(self, body, content_type):
        self.send_response(200)
        self.send_header('content-type', content_type)
        self.send_header('content-length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.reply(b'{}', 'application/json')

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get('content-length') or 0))
        StandInModel.requests += 1
        try:
            request = json.loads(raw or b'{}')
        except ValueError:
            request = {}
        if not self.path.startswith('/v1/messages') or 'count_tokens' in self.path:
            return self.reply(json.dumps({'input_tokens': 1}).encode(), 'application/json')
        text = json.dumps(request)
        last = (request.get('messages') or [{}])[-1]
        content = last.get('content') if isinstance(last.get('content'), list) else []
        answered = any(isinstance(c, dict) and c.get('type') == 'tool_result' for c in content)
        workspace = StandInModel.workspace
        found = re.search(r'Working directory: ([^\s"\\]+)', text)
        if found:
            workspace = found.group(1)
        if PROMPT in text and not answered and workspace:
            block = {'type': 'tool_use', 'id': f'toolu_{uuid.uuid4().hex[:12]}', 'name': 'Read', 'input': {}}
            delta = {'type': 'input_json_delta', 'partial_json': json.dumps({'file_path': f'{workspace}/README.md'})}
            stop = 'tool_use'
        else:
            block = {'type': 'text', 'text': ''}
            delta = {'type': 'text_delta', 'text': 'done' if answered else 'ok'}
            stop = 'end_turn'
        message = {'id': f'msg_{StandInModel.requests}', 'type': 'message', 'role': 'assistant',
                   'model': request.get('model', 'stand-in'), 'content': [], 'stop_reason': None,
                   'stop_sequence': None, 'usage': {'input_tokens': 1, 'output_tokens': 1}}
        if not request.get('stream'):
            final = dict(block)
            if final['type'] == 'tool_use':
                final['input'] = json.loads(delta['partial_json'])
            else:
                final['text'] = delta['text']
            body = dict(message, content=[final], stop_reason=stop)
            return self.reply(json.dumps(body).encode(), 'application/json')
        events = [
            ('message_start', {'type': 'message_start', 'message': message}),
            ('content_block_start', {'type': 'content_block_start', 'index': 0, 'content_block': block}),
            ('content_block_delta', {'type': 'content_block_delta', 'index': 0, 'delta': delta}),
            ('content_block_stop', {'type': 'content_block_stop', 'index': 0}),
            ('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': stop, 'stop_sequence': None},
                               'usage': {'output_tokens': 1}}),
            ('message_stop', {'type': 'message_stop'}),
        ]
        body = ''.join(f'event: {name}\ndata: {json.dumps(data)}\n\n' for name, data in events).encode()
        self.reply(body, 'text/event-stream')


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--claude', default=shutil.which('claude'), help='the Claude Code to check (default: claude on PATH)')
    options = parser.parse_args()
    if not options.claude:
        sys.exit('claude is not on PATH')
    failures = []

    def check(passed, label, detail=''):
        print(('PASS ' if passed else 'FAIL ') + label + (f': {detail}' if detail and not passed else ''))
        if detail and passed:
            print('  ' + detail)
        if not passed:
            failures.append(label)

    version = subprocess.run([options.claude, '--version'], capture_output=True, text=True, timeout=30).stdout.strip()
    print(f'{version}, runtime {runtime.BINARY}')
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), StandInModel)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    with tempfile.TemporaryDirectory(prefix='atlas-claude-check-') as temp:
        root = Path(temp).resolve()
        config = root / 'claude-config'
        config.mkdir()
        # Print mode, the stand-in model, a dummy key and a private config, set
        # after the task's environment so nothing of the user's is used.
        wrapper = root / 'claude'
        wrapper.write_text(f"""#!/bin/sh
export ANTHROPIC_BASE_URL='http://127.0.0.1:{server.server_address[1]}'
export ANTHROPIC_API_KEY='stand-in'
unset ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
export CLAUDE_CONFIG_DIR='{config}'
export DISABLE_TELEMETRY=1 DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
exec '{options.claude}' -p --allowedTools Read "$@"
""")
        wrapper.chmod(0o755)
        tests = runtime.RuntimeTests()
        tests.setUp()
        try:
            (tests.repo / 'README.md').write_text('stand-in readme\n')
            tests.git('add', 'README.md')
            tests.git('commit', '-qm', 'readme')
            session = tests.client.call('session.start', {
                'id': str(uuid.uuid4()), 'project_id': tests.project, 'title': PROMPT, 'provider': 'Claude Code',
                'program': str(wrapper), 'args': [], 'integration': 'claude_hooks'}, timeout=60)
            StandInModel.workspace = str(Path(tests.state(session['id'])['workspace']).resolve())
            states, deadline = [], time.monotonic() + 60
            while time.monotonic() < deadline:
                record = tests.state(session['id'])
                if not states or states[-1] != (record['state'], record.get('agent_state')):
                    states.append((record['state'], record.get('agent_state')))
                if record['state'] in ('exited', 'stopped', 'failed'):
                    break
                time.sleep(.2)
            events, cursor = [], None
            while True:
                page = tests.client.call('activity.read', {'limit': 128, **({'cursor': cursor} if cursor else {})})
                events += [e for e in page.get('events', []) if e.get('session_id') == session['id']]
                if not page.get('has_more'):
                    break
                cursor = page['next_cursor']
            observed = [(e['kind'], e['value']) for e in events if e.get('source') == 'claude_hooks']
            print('  states:', states)
            print('  observed:', observed)
            agent = [s for _, s in states if s]
            reported = [value for kind, value in observed if kind == 'provider_state']
            # Print mode ends fast: the feed has every state, the samples may not.
            check(reported[:3] == ['ready', 'working', 'review'] or reported[:2] == ['working', 'review'],
                  'the hooks report ready, working, then review', json.dumps(reported))
            # A file tool's return is its read (`provider.rs` `activity_for`).
            check(observed.index(('tool_started', 'Read')) < observed.index(('read', 'Read'))
                  if ('tool_started', 'Read') in observed and ('read', 'Read') in observed else False,
                  "the Read tool's start, then its return as the read", json.dumps(observed))
            readme = base64.b64encode(b'README.md').decode()
            check(any(e['kind'] == 'read' and e.get('file_id') == readme for e in events if e.get('source') == 'claude_hooks'),
                  'the read names the workspace\'s README.md')
            check('review' in agent, 'the finished turn reads review', json.dumps(agent))
            check(StandInModel.requests >= 2, 'the model requests went to the stand-in', str(StandInModel.requests))
        finally:
            tests.tearDown()
    server.shutdown()
    print('All checks passed.' if not failures else f'{len(failures)} check(s) failed.')
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
