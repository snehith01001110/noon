#!/usr/bin/env python3
"""What Noon adds to an agent's context, measured without an account (AC0).

Each agent runs one task through Noon's runtime as the app starts it, in a
throwaway repository with private app data, its model a stand-in on
127.0.0.1 that records every model request body to
`<out>/<agent>/requests/NNN.json`.

- **Claude Code** (`integration: claude_hooks`) runs behind the wrapper of
  `check_claude_hooks_installed.py`: no inherited Anthropic or Claude
  variables, print mode, a dummy key, a private `CLAUDE_CONFIG_DIR`. The
  stand-in (the Messages API) answers the task's turn with a `Read` of
  README.md, then "done"; anything else Claude asks (a title) gets "ok".
- **Codex** (`integration: codex_hooks`) runs as
  `check_codex_hooks_installed.py` runs it: a private `CODEX_HOME` whose
  model provider is the stand-in (the Responses API), the task's folder
  trusted in its configuration, and Noon's hooks trusted once through
  Codex's app server, as a user would at "Hooks need review". The turn is
  a shell command reading README.md (`exec_command`), then "done".

Where each agent puts an MCP server (measured on Claude Code 2.1.319 and
Codex 0.166.0 with `--stub-server`):
- Claude Code **defers** MCP tools: `tools[]` holds none of them, only their
  names, listed in the environment message after "Use ToolSearch … to load
  tool schemas before calling them:"; a model loads one with `ToolSearch`
  (`select:<name>`) before calling it. Server instructions are a paragraph
  under `## <server>` in "# MCP Server Instructions".
- Codex sends a server as one `namespace` tool named `mcp__<server>`, its
  tools nested, its `description` the server's instructions.

With `--call TOOL`, once the Read's result is back, the stand-in calls
`TOOL` (no arguments) before "done", loading it with `ToolSearch` first
when Claude Code deferred it. Print mode denies a tool `--allowedTools`
doesn't allow, so the summary's `called` says whether a pre-approval holds.
`--stub-server` declares `scripts/mcp_stub_server.py` (one `ping` tool, a
one-line instruction) as `noon` in each agent's wrapper or configuration;
`--approve-noon` pre-approves it as AC4 will (Claude `--allowedTools
mcp__noon__*`, Codex `default_tools_approval_mode = "approve"`). Once AC4
declares Noon's own server, the runtime does both and neither flag is
needed.

From the bodies it writes `<out>/<agent>/summary.json` and `<out>/summary.json`:
- `requests`: every model request (Claude's count_tokens calls apart);
  `turn_requests`: those offering tools (the task's turn);
- `tool_definitions`: characters of the tool definitions in the turn's
  first request, by MCP server (`mcp__<server>__<tool>`, `<server>__<tool>`,
  or Codex's `namespace` tool `mcp__<server>`) or `builtin`;
  `deferred_tools`: characters of the deferred tools' listed names, by server;
- `noon_tools_chars` (definitions sent), `noon_deferred_chars` (names
  listed) and `noon_standing_chars` (both: what every request carries);
- `noon_instructions_chars`: Claude's `## noon` paragraph, or Codex's
  `mcp__noon` namespace description (also inside `noon_tools_chars`);
- `noon_reminders`: each distinct text Noon's hooks told the agent, at the
  first request it appears in (later requests repeat the conversation):
  for Claude Code 2.1, a hook's context is a system-role message (`<Event>
  hook additional context: Noon: …`, to the next blank line); for Codex, a
  conversation text naming "Noon:";
- `system_chars`, `messages_chars`: the turn's first request, for scale
  (Claude's environment message is counted in both);
- `estimated_tokens`: Noon's parts at 4 characters a token.
JSON is counted compact (no spaces), as sent.

It exits 0 once the turns ran and the summaries are written: a measurement,
not a gate (exit 1 when nothing reached a stand-in). Before AC3–AC4 every
Noon part is zero: the baseline.

`--scenario folders` (XP0) measures instead what each agent reports for
files outside its starting folder and in a folder added with `--add-dir`
(`measure_agent_folders.py` says how); its default output is
build/XP0/<YYYYmmdd-HHMMSS>/.

    measure_agent_channels.py [--scenario context|folders]
                              [--agent claude|codex|both] [--claude PATH]
                              [--codex PATH] [--out DIR] [--call TOOL]
                              [--stub-server] [--approve-noon]

Uses Runtime/target/debug/atlas-runtime, or ATLAS_RUNTIME. Default output:
build/Agents/ac0/<YYYYmmdd-HHMMSS>/."""
import argparse
import http.server
import json
import os
from pathlib import Path
import pwd
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_runtime as runtime  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
PROMPT = 'Read README.md and tell me its first line.'
CHARS_PER_TOKEN = 4
# The stand-in's own tool calls, told apart by their ids.
CALL_ID = 'toolu_call_'
SEARCH_ID = 'toolu_search_'
STUB = ROOT / 'scripts' / 'mcp_stub_server.py'
STUB_INSTRUCTIONS = "Noon: a stand-in server's one-line instructions, to see where an agent puts them."
# Claude Code 2.1's prefix of a hook's context (a system-role message).
HOOK_CONTEXT = 'hook additional context: '
# Claude Code's line before its deferred tools' names.
DEFERRED_MARK = 'ToolSearch'


def compact(value):
    return json.dumps(value, separators=(',', ':'), ensure_ascii=False)


def tool_name(tool):
    """A tool definition's name (the Responses API may nest it in `function`)."""
    name = tool.get('name') or (tool.get('function') or {}).get('name') or tool.get('type') or ''
    return str(name)


def name_group(name):
    """`mcp__<server>__<tool>` or `<server>__<tool>` is its server's; any other
    name (no `__`) is built in."""
    rest = name[len('mcp__'):] if name.startswith('mcp__') else name
    return rest.split('__', 1)[0] if '__' in rest else 'builtin'


def tool_group(tool):
    """A definition's server; Codex's `namespace` tool `mcp__<server>` is its
    server's (its tools nested in it)."""
    name = tool_name(tool)
    if tool.get('type') == 'namespace' and name.startswith('mcp__'):
        return name[len('mcp__'):]
    return name_group(name)


def offered_names(tool):
    """The names a model may call: a tool's own, or for a Codex namespace each
    nested tool's as `<namespace>__<tool>`."""
    if tool.get('type') == 'namespace':
        return {f"{tool_name(tool)}__{tool_name(t)}" for t in tool.get('tools') or [] if isinstance(t, dict)}
    return {tool_name(tool)}


def item_texts(item):
    """The texts of a message's content (a string or a list of blocks)."""
    content = item.get('content')
    if isinstance(content, str):
        return [content]
    return [c.get('text', '') for c in content or [] if isinstance(c, dict) and isinstance(c.get('text'), str)]


def system_texts(request):
    """The system prompt's texts: the Messages API's `system` and system-role
    messages (Claude Code 2.1 sends its environment section as one); the
    Responses API's `instructions` and developer or system items (Codex)."""
    system = request.get('system')
    texts = [system] if isinstance(system, str) else [b.get('text', '') for b in system or [] if isinstance(b, dict)]
    if isinstance(request.get('instructions'), str):
        texts.append(request['instructions'])
    for message in [*(request.get('messages') or []), *(request.get('input') or [])]:
        if isinstance(message, dict) and message.get('role') in ('system', 'developer'):
            texts += item_texts(message)
    return texts


def noon_paragraph(text):
    """Claude Code's `## noon` section of "# MCP Server Instructions": the
    paragraph after the heading (the next block, "The following skills…", has
    no heading of its own). Noon's instructions are one paragraph."""
    start = text.find('\n## noon\n')
    if start < 0:
        return None
    body = text[start + 1:]
    end = body.find('\n\n')
    return body if end < 0 else body[:end]


def deferred_names(request):
    """The tools Claude Code deferred: the names listed after its ToolSearch
    line, up to the next blank line."""
    names = []
    for text in system_texts(request):
        at = text.find(DEFERRED_MARK)
        while at >= 0:
            line_end = text.find('\n', at)
            if line_end < 0:
                break
            if text[at:line_end].rstrip().endswith(':'):
                block_end = text.find('\n\n', line_end)
                block = text[line_end + 1:block_end if block_end >= 0 else len(text)]
                names += [n.strip() for n in block.splitlines() if n.strip() and ' ' not in n.strip()]
                break
            at = text.find(DEFERRED_MARK, line_end)
    return names


def text_blocks(request):
    """Every message text of the conversation, both APIs."""
    for message in [*(request.get('messages') or []), *(request.get('input') or [])]:
        if isinstance(message, dict) and message.get('type', 'message') == 'message':
            yield from item_texts(message)


def tool_results(request):
    """Tool results, as `{tool_use_id, content, is_error}`: the Messages API's
    `tool_result` blocks, the Responses API's `function_call_output` items."""
    results = [c for m in request.get('messages') or [] if isinstance(m.get('content'), list)
               for c in m['content'] if isinstance(c, dict) and c.get('type') == 'tool_result']
    for item in request.get('input') or []:
        if isinstance(item, dict) and item.get('type') == 'function_call_output':
            output = item.get('output')
            results.append({'tool_use_id': item.get('call_id', ''), 'is_error': False,
                            'content': output if isinstance(output, str) else json.dumps(output)})
    return results


def result_text(result):
    content = result.get('content')
    if isinstance(content, str):
        return content
    return ' '.join(c.get('text', '') or json.dumps(c) for c in content or [] if isinstance(c, dict))


def summarize(bodies, call=None, wrapped=True):
    """The summary of recorded request bodies (in order). `wrapped`: the agent
    puts injected context in `<system-reminder>` (Claude Code)."""
    turn = [b for b in bodies if b.get('tools')]
    first = turn[0] if turn else (bodies[0] if bodies else {})
    groups, deferred = {}, {}
    instructions, source = 0, 'none'
    for tool in first.get('tools') or []:
        if isinstance(tool, dict):
            group = tool_group(tool)
            groups[group] = groups.get(group, 0) + len(compact(tool))
            if group == 'noon' and tool.get('type') == 'namespace':
                instructions, source = len(tool.get('description') or ''), 'codex_namespace_description'
    for name in deferred_names(first):
        group = name_group(name)
        deferred[group] = deferred.get(group, 0) + len(name) + 1
    for text in system_texts(first):
        paragraph = noon_paragraph(text)
        if paragraph is not None:
            instructions, source = instructions + len(paragraph), 'claude_mcp_instructions'
    reminders, seen = [], set()
    for index, body in enumerate(bodies):
        for text in text_blocks(body):
            if wrapped:
                told = [p.split('\n\n', 1)[0] for p in text.split(HOOK_CONTEXT)[1:]]
                told = [t for t in told if t.startswith('Noon:')]
            else:
                told = [text] if 'Noon:' in text else []
            for segment in told:
                if segment not in seen:
                    seen.add(segment)
                    reminders.append({'request': index, 'chars': len(segment), 'text_prefix': segment[:80]})
    summary = {
        'requests': len(bodies),
        'turn_requests': len(turn),
        'tool_definitions': dict(sorted(groups.items())),
        'deferred_tools': dict(sorted(deferred.items())),
        'noon_tools_chars': groups.get('noon', 0),
        'noon_deferred_chars': deferred.get('noon', 0),
        'noon_standing_chars': groups.get('noon', 0) + deferred.get('noon', 0),
        'noon_instructions_chars': instructions,
        'noon_instructions_source': source,
        'noon_reminders': reminders,
        'system_chars': sum(len(t) for t in system_texts(first)),
        'messages_chars': len(compact(first.get('messages') or first.get('input') or [])),
    }
    summary['estimated_tokens'] = {
        'noon_standing': summary['noon_standing_chars'] / CHARS_PER_TOKEN,
        'noon_instructions': instructions / CHARS_PER_TOKEN,
        'noon_reminders': sum(r['chars'] for r in reminders) / CHARS_PER_TOKEN,
        'tool_definitions': {k: v / CHARS_PER_TOKEN for k, v in summary['tool_definitions'].items()},
    }
    if call:
        results = [r for b in bodies for r in tool_results(b) if str(r.get('tool_use_id', '')).startswith(CALL_ID)]
        loaded = any(call in offered_names(t) for b in turn for t in b.get('tools') or [] if isinstance(t, dict))
        listed = any(call in deferred_names(b) for b in turn)
        searched = any(str(r.get('tool_use_id', '')).startswith(SEARCH_ID) for b in bodies for r in tool_results(b))
        text = result_text(results[0]) if results else ''
        lowered = text.lower()
        summary['called'] = {'tool': call, 'offered': 'loaded' if loaded else 'deferred' if listed else False,
                             'searched': searched, 'answered': bool(results),
                             'is_error': bool(results and results[0].get('is_error')),
                             'denied': bool(results) and any(w in lowered for w in ('permission', 'rejected', 'denied')),
                             'result_prefix': text[:160]}
    return summary


class Recorder:
    """The bodies one stand-in received, saved as they arrive."""
    def __init__(self, folder, workspace=None, call=None):
        self.folder, self.workspace, self.call = folder, workspace, call
        self.bodies = []
        self.lock = threading.Lock()
        folder.mkdir(parents=True, exist_ok=True)

    def add(self, request):
        with self.lock:
            index = len(self.bodies)
            self.bodies.append(request)
            (self.folder / f'{index:03d}.json').write_text(json.dumps(request, indent=1, ensure_ascii=False))
            return index


def stand_in(handler, recorder):
    """A stand-in server on 127.0.0.1 recording into `recorder`."""
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), handler)
    server.recorder = recorder
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, body, content_type):
        self.send_response(200)
        self.send_header('content-type', content_type)
        self.send_header('content-length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        raw = self.rfile.read(int(self.headers.get('content-length') or 0))
        try:
            return json.loads(raw or b'{}')
        except ValueError:
            return {}


class MessagesModel(Handler):
    """The Messages API, streamed (Claude Code)."""

    def do_GET(self):
        self.reply(b'{}', 'application/json')

    def next_step(self, request, recorder):
        """The turn's script: Read README.md; with `call`, load it with
        ToolSearch when it is deferred, then call it; then "done"."""
        tools = {tool_name(t) for t in request.get('tools') or [] if isinstance(t, dict)}
        if not (PROMPT in json.dumps(request) and 'Read' in tools):
            return None
        results = tool_results(request)
        ids = [str(r.get('tool_use_id', '')) for r in results]
        if not results:
            return 'Read', {'file_path': f'{recorder.workspace}/README.md'}, f'toolu_{uuid.uuid4().hex[:12]}'
        call = recorder.call
        if call and not any(i.startswith(CALL_ID) for i in ids):
            if call in tools:
                return call, {}, f'{CALL_ID}{uuid.uuid4().hex[:12]}'
            if (call in deferred_names(request) and 'ToolSearch' in tools
                    and not any(i.startswith(SEARCH_ID) for i in ids)):
                return 'ToolSearch', {'query': f'select:{call}', 'max_results': 5}, f'{SEARCH_ID}{uuid.uuid4().hex[:12]}'
        return None

    def do_POST(self):
        request = self.body()
        if not self.path.startswith('/v1/messages') or 'count_tokens' in self.path:
            return self.reply(json.dumps({'input_tokens': 1}).encode(), 'application/json')
        recorder = self.server.recorder
        index = recorder.add(request)
        step = self.next_step(request, recorder) if recorder.workspace else None
        if step:
            name, arguments, identity = step
            block = {'type': 'tool_use', 'id': identity, 'name': name, 'input': {}}
            delta = {'type': 'input_json_delta', 'partial_json': json.dumps(arguments)}
            stop = 'tool_use'
        else:
            block = {'type': 'text', 'text': ''}
            delta = {'type': 'text_delta', 'text': 'done' if tool_results(request) else 'ok'}
            stop = 'end_turn'
        message = {'id': f'msg_{index}', 'type': 'message', 'role': 'assistant',
                   'model': request.get('model', 'stand-in'), 'content': [], 'stop_reason': None,
                   'stop_sequence': None, 'usage': {'input_tokens': 1, 'output_tokens': 1}}
        if not request.get('stream'):
            final = dict(block)
            if final['type'] == 'tool_use':
                final['input'] = json.loads(delta['partial_json'])
            else:
                final['text'] = delta['text']
            return self.reply(json.dumps(dict(message, content=[final], stop_reason=stop)).encode(), 'application/json')
        events = [
            ('message_start', {'type': 'message_start', 'message': message}),
            ('content_block_start', {'type': 'content_block_start', 'index': 0, 'content_block': block}),
            ('content_block_delta', {'type': 'content_block_delta', 'index': 0, 'delta': delta}),
            ('content_block_stop', {'type': 'content_block_stop', 'index': 0}),
            ('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': stop, 'stop_sequence': None},
                               'usage': {'output_tokens': 1}}),
            ('message_stop', {'type': 'message_stop'}),
        ]
        self.reply(''.join(f'event: {n}\ndata: {json.dumps(d)}\n\n' for n, d in events).encode(), 'text/event-stream')


class ResponsesModel(Handler):
    """The Responses API, streamed (Codex)."""

    def do_GET(self):
        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        request = self.body()
        recorder = self.server.recorder
        index = recorder.add(request)
        tools = {n for t in request.get('tools') or [] if isinstance(t, dict) for n in offered_names(t)}
        turn = PROMPT in json.dumps(request) and bool(tools)
        results = tool_results(request)
        called = any(str(r.get('tool_use_id', '')).startswith(CALL_ID) for r in results)
        if turn and not results:
            item = {'type': 'function_call', 'call_id': f'call_read_{index}', 'name': 'exec_command',
                    'arguments': json.dumps({'cmd': 'cat README.md'})}
        elif turn and not called and recorder.call and recorder.call in tools:
            # A namespaced tool is called by its namespace and its own name.
            namespace, _, own = recorder.call.rpartition('__')
            item = {'type': 'function_call', 'call_id': f'{CALL_ID}{index}', 'arguments': '{}',
                    **({'namespace': namespace, 'name': own} if namespace.startswith('mcp__') else {'name': recorder.call})}
        else:
            item = {'type': 'message', 'role': 'assistant', 'id': f'msg_{index}',
                    'content': [{'type': 'output_text', 'text': 'done' if results else 'ok'}]}
        usage = {'input_tokens': 0, 'input_tokens_details': None, 'output_tokens': 0,
                 'output_tokens_details': None, 'total_tokens': 0}
        events = [{'type': 'response.created', 'response': {'id': f'r{index}'}},
                  {'type': 'response.output_item.done', 'item': item},
                  {'type': 'response.completed', 'response': {'id': f'r{index}', 'usage': usage}}]
        self.reply(''.join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events).encode(),
                   'text/event-stream')


def refuse_managed_settings():
    """Managed settings apply inside Claude, after the wrapper's clean-up: their
    `env` could send the turn to a real (billed) provider."""
    managed = [Path('/Library/Application Support/ClaudeCode'),
               Path('/Library/Managed Preferences/com.anthropic.claudecode.plist'),
               Path('/Library/Managed Preferences') / pwd.getpwuid(os.getuid()).pw_name / 'com.anthropic.claudecode.plist']
    present = [str(p) for p in managed if p.exists()]
    if present:
        sys.exit(f"managed Claude Code settings exist ({', '.join(present)}): they could send the turn to a real model; not run")


def wait_finished(tests, session, seconds, done):
    """Polls the task until `done(record)` or it ends; returns its last record."""
    deadline, record = time.monotonic() + seconds, None
    while time.monotonic() < deadline:
        record = tests.state(session)
        if done(record) or record['state'] in ('exited', 'stopped', 'failed'):
            break
        time.sleep(.2)
    return record


def stub_command(log):
    return [sys.executable, str(STUB), str(log), STUB_INSTRUCTIONS]


def copies_of(tests, count):
    """XP10: `count` more disposable projects the task also works in."""
    also = []
    for n in range(count):
        repo = tests.root / f'other-{n}'
        repo.mkdir()
        for args in (['init', '-q', '-b', 'main'], ['-c', 'user.email=t@example.invalid', '-c', 'user.name=t',
                                                     'commit', '-q', '--allow-empty', '-m', 'init']):
            subprocess.run(['/usr/bin/git', '-C', str(repo), *args], check=True, capture_output=True)
        project = tests.client.call('project.add', {'path': str(repo)})['id']
        also.append({'id': str(uuid.uuid4()), 'project_id': project})
    return {'also': also} if also else {}


def guard_updates(root, out):
    """Package managers that refuse and record, first on PATH (XP0's incident)."""
    import measure_agent_folders as folders
    return str(folders.guard(root, out)) + os.pathsep + os.environ.get('PATH', '')


def measure_claude(claude, out, call=None, stub=False, approve=False, copies=0):
    """One Claude Code task through the runtime; returns its summary."""
    recorder = Recorder(out / 'requests', call=call)
    server = stand_in(MessagesModel, recorder)
    try:
        with tempfile.TemporaryDirectory(prefix='atlas-agent-channels-') as temp:
            root = Path(temp).resolve()
            config = root / 'claude-config'
            config.mkdir()
            extra = ['--allowedTools', 'Read']
            if stub:
                command = stub_command(out / 'stub.log')
                (root / 'mcp.json').write_text(json.dumps(
                    {'mcpServers': {'noon': {'command': command[0], 'args': command[1:]}}}))
                extra += ['--mcp-config', str(root / 'mcp.json')]
            if approve:
                extra += ['--allowedTools', 'mcp__noon__*']
            wrapper = root / 'claude'
            wrapper.write_text(f"""#!/bin/sh
for name in $(env | sed -nE 's/^((ANTHROPIC|CLAUDE)[A-Za-z0-9_]*)=.*/\\1/p'); do unset "$name"; done
unset AWS_BEARER_TOKEN_BEDROCK
export ANTHROPIC_BASE_URL={shlex.quote(f'http://127.0.0.1:{server.server_address[1]}')}
export ANTHROPIC_API_KEY=stand-in
export CLAUDE_CONFIG_DIR={shlex.quote(str(config))}
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
export DISABLE_TELEMETRY=1 DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
export PATH={shlex.quote(guard_updates(root, out))}
exec {shlex.quote(claude)} -p {' '.join(shlex.quote(a) for a in extra)} "$@"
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
                    'program': str(wrapper), 'args': [], 'integration': 'claude_hooks', **copies_of(tests, copies)}, timeout=60)
                recorder.workspace = str(Path(tests.state(session['id'])['workspace']).resolve())
                record = wait_finished(tests, session['id'], 90, lambda r: False)
            finally:
                tests.tearDown()
    finally:
        server.shutdown()
    summary = summarize(recorder.bodies, call)
    summary.update(agent='Claude Code', task_state=record and record['state'])
    return summary


def measure_codex(codex, out, call=None, stub=False, approve=False, copies=0):
    """One Codex task through the runtime; returns its summary."""
    import check_codex_hooks_installed as codex_check  # its app server and hook definitions
    recorder = Recorder(out / 'requests', call=call)
    server = stand_in(ResponsesModel, recorder)
    saved = {k: os.environ.get(k) for k in ('CODEX_HOME', 'OPENAI_API_KEY', 'CODEX_API_KEY', 'PATH')}
    try:
        with tempfile.TemporaryDirectory(prefix='atlas-agent-channels-') as temp:
            home = Path(temp).resolve() / 'codex-home'
            home.mkdir()
            config = f'''model = "noon-measure"
check_for_update_on_startup = false
model_provider = "noon-measure"
[model_providers.noon-measure]
name = "noon-measure"
base_url = "http://127.0.0.1:{server.server_address[1]}/v1"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
supports_websockets = false
requires_openai_auth = false
'''
            if stub:
                command = stub_command(out / 'stub.log')
                config += (f'[mcp_servers.noon]\ncommand = {json.dumps(command[0])}\n'
                           f'args = {json.dumps(command[1:])}\nstartup_timeout_sec = 5\n')
                if approve:
                    config += 'default_tools_approval_mode = "approve"\n'
            (home / 'config.toml').write_text(config)
            # The runtime passes its environment on to Codex.
            os.environ['CODEX_HOME'] = str(home)
            os.environ['PATH'] = guard_updates(home.parent, out)
            for name in ('OPENAI_API_KEY', 'CODEX_API_KEY'):
                os.environ.pop(name, None)
            tests = runtime.RuntimeTests()
            tests.setUp()
            try:
                (tests.repo / 'README.md').write_text('stand-in readme\n')
                tests.git('add', 'README.md')
                tests.git('commit', '-qm', 'readme')
                session = str(uuid.uuid4())
                workspace = tests.directory / 'workspaces' / session
                (home / 'config.toml').write_text(config + f'[projects."{workspace}"]\ntrust_level = "trusted"\n')
                # Noon's hooks trusted once, as at "Hooks need review" (they're
                # the same for every task).
                environment = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_CODEX_')}
                app = codex_check.AppServer(codex, home, tests.repo, environment)
                _, hooks = app.atlas_hooks(tests.repo)
                app.call('config/batchWrite', {'edits': [{'keyPath': 'hooks.state', 'mergeStrategy': 'upsert',
                                                          'value': {h['key']: {'trusted_hash': h['currentHash']} for h in hooks}}],
                                               'filePath': None, 'expectedVersion': None, 'reloadUserConfig': True})
                app.close()
                tests.client.call('session.start', {
                    'id': session, 'project_id': tests.project, 'title': PROMPT, 'provider': 'Codex',
                    'program': codex, 'args': [], 'integration': 'codex_hooks', **copies_of(tests, copies)}, timeout=60)
                recorder.workspace = str(workspace)
                record = wait_finished(tests, session, 60, lambda r: r.get('agent_state') == 'review')
                tests.client.call('session.stop', {'id': session})
            finally:
                tests.tearDown()
    finally:
        server.shutdown()
        for name, value in saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value
    summary = summarize(recorder.bodies, call, wrapped=False)
    summary.update(agent='Codex', task_state=record and record['state'], agent_state=record and record.get('agent_state'),
                   hooks_trusted=len(hooks))
    return summary


def version(program):
    return subprocess.run([program, '--version'], capture_output=True, text=True, timeout=30).stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--scenario', choices=['context', 'folders'], default='context',
                        help="what to measure: Noon's context (AC0) or files outside the starting folder (XP0)")
    parser.add_argument('--agent', choices=['claude', 'codex', 'both'], default='both')
    parser.add_argument('--claude', default=shutil.which('claude'), help='the Claude Code to measure (default: claude on PATH)')
    parser.add_argument('--codex', default=shutil.which('codex'), help='the Codex to measure (default: codex on PATH)')
    parser.add_argument('--out', type=Path, help='where to record (default: build/Agents/ac0/<time>)')
    parser.add_argument('--call', help='a tool the stand-in calls after the Read (mcp__noon__<tool>)')
    parser.add_argument('--stub-server', action='store_true', help='declare the stand-in MCP server as noon')
    parser.add_argument('--approve-noon', action='store_true', help="pre-approve noon's tools as AC4 will")
    parser.add_argument('--copies', type=int, default=0, help='other disposable projects the task also works in (XP10)')
    options = parser.parse_args()
    agents = ['claude', 'codex'] if options.agent == 'both' else [options.agent]
    default = ROOT / 'build' / ('XP0' if options.scenario == 'folders' else 'Agents/ac0')
    out = (options.out or default / time.strftime('%Y%m%d-%H%M%S')).resolve()
    out.mkdir(parents=True, exist_ok=True)
    if options.scenario == 'folders':
        import measure_agent_folders as folders
        programs = {}
        for agent in agents:
            if not getattr(options, agent):
                sys.exit(f'{agent} is not on PATH')
            programs[agent] = str(Path(getattr(options, agent)).absolute())
        summaries = folders.run(agents, programs, out)
        print(json.dumps({a: s.get('answers') or {p: v.get('answers') for p, v in s.get('passes', {}).items()}
                          for a, s in summaries.items()}, indent=1, ensure_ascii=False))
        print(f'recorded in {out}')
        reached = [p.get('requests') for s in summaries.values() for p in (s.get('passes') or {'': s}).values()]
        sys.exit(0 if all(reached) else 1)
    summaries = {}
    for agent in agents:
        program = getattr(options, agent)
        if not program:
            sys.exit(f'{agent} is not on PATH')
        # The program the app runs (PATH's, not the version its link points to).
        program = str(Path(program).absolute())
        (out / agent).mkdir(parents=True, exist_ok=True)
        measure = measure_claude if agent == 'claude' else measure_codex
        if agent == 'claude':
            refuse_managed_settings()
        summary = measure(program, out / agent, options.call, options.stub_server, options.approve_noon, options.copies)
        summary.update(version=version(program), measured_at=time.strftime('%Y-%m-%dT%H:%M:%S%z'),
                       stub_server=options.stub_server, approve_noon=options.approve_noon, copies=options.copies)
        (out / agent / 'summary.json').write_text(json.dumps(summary, indent=1, ensure_ascii=False))
        summaries[agent] = summary
    (out / 'summary.json').write_text(json.dumps(summaries, indent=1, ensure_ascii=False))
    print(json.dumps(summaries, indent=1, ensure_ascii=False))
    print(f'recorded in {out}')
    sys.exit(0 if all(s['requests'] for s in summaries.values()) else 1)


if __name__ == '__main__':
    main()
