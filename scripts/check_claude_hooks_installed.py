#!/usr/bin/env python3
"""Whether the installed Claude Code works with Noon's hooks, end to end
(AG-R4c, the twin of `check_codex_hooks_installed.py`).

Run this after a Claude Code update. It needs no account and changes no
settings. Claude Code is started through Noon's runtime with Noon's
session-only hook plugin (`integration: claude_hooks`, `--plugin-dir`,
`--session-id`), in a throwaway repository and private app data. A small
wrapper then:
- clears every inherited `ANTHROPIC*` and `CLAUDE*` variable (the provider
  switches such as Bedrock or Vertex, keys, tokens, session markers) and
  `AWS_BEARER_TOKEN_BEDROCK`;
- sets print mode (`-p`), a stand-in model on 127.0.0.1 (`NO_PROXY` for it),
  a dummy key and a private `CLAUDE_CONFIG_DIR`.

It refuses to run where managed settings could override that: the
`/Library/Application Support/ClaudeCode` folder (`managed-settings.json`,
`managed-settings.d`) or a configuration profile
(`/Library/Managed Preferences/[<user>/]com.anthropic.claudecode.plist`).

1. The installed version is recorded.
2. The stand-in asks for a `Read` of the workspace's README.md, then for a
   command that needs permission (`touch …`), then answers "done". Noon
   observes, from Claude's own hooks: ready, working, the Read's start and
   its return as the read of README.md, the command's approval request (the
   `approval` state), and review.
3. The turn's requests reached the stand-in.
4. N11: Claude's SessionStart payload names its `source` (`startup` here),
   by which Noon follows the task into a conversation `/clear` or `/resume`
   starts (print mode can't run either; the runtime suite fakes them).
5. AC2, what Noon tells Claude: the task above, alone in its project, sent
   nothing of Noon's to the model. Then the project is mapped, a shell task
   changes README.md, and a second Claude task's requests carry Noon's brief
   from its first request (another task runs) and Noon's note in the
   request after its Read of README.md (another task changed that file).
6. SK0: a skill named in the first message (`/<skill> <arguments>`, Noon's
   instructions) runs in Claude Code's own terminal interface, from the
   repository and from the user's folder (`agent_skill_probe.py`).
7. PN3: in its own terminal interface, an approval answered with a number,
   Return, "No" or Esc, and two asked at once, reads in Noon as it is within a
   second and a half, and so does an interrupted turn with a prompt queued (`agent_answer_probe.py`; about 15 seconds).

What print mode leaves out, and only the real-agent tier (`verify.sh agents`,
AG-R1, on the user's account) covers: the interactive terminal the app runs,
the folder-trust dialog, and the `Notification` hook (`permission_prompt`,
`idle_prompt`) behind Needs input.

    check_claude_hooks_installed.py [--claude PATH]

Uses Runtime/target/debug/atlas-runtime, or ATLAS_RUNTIME. Exit 0 when every
step passes, 1 otherwise."""
import argparse
import base64
import os
import pwd
import http.server
import json
from pathlib import Path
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

PROMPT = 'Read README.md and tell me its first line.'


class StandInModel(http.server.BaseHTTPRequestHandler):
    """The Messages API, streamed: a `Read` of README.md for the task's prompt,
    then "done" once its result comes back; "ok" for anything else Claude
    asks (a title, a summary)."""
    requests = 0
    workspace = None
    # AC2: every Messages request body, in order.
    bodies = []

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
        if self.path.startswith('/v1/messages') and 'count_tokens' not in self.path:
            StandInModel.bodies.append(request)
        if not self.path.startswith('/v1/messages') or 'count_tokens' in self.path:
            return self.reply(json.dumps({'input_tokens': 1}).encode(), 'application/json')
        text = json.dumps(request)
        tools = {t.get('name') for t in request.get('tools') or [] if isinstance(t, dict)}
        # The task's turn: the request offering tools, with the prompt.
        turn = PROMPT in text and 'Read' in tools
        results = sum(1 for m in request.get('messages') or [] if isinstance(m.get('content'), list)
                      for c in m['content'] if isinstance(c, dict) and c.get('type') == 'tool_result')
        workspace = StandInModel.workspace
        if turn and results == 0 and workspace:
            block = {'type': 'tool_use', 'id': f'toolu_{uuid.uuid4().hex[:12]}', 'name': 'Read', 'input': {}}
            delta = {'type': 'input_json_delta', 'partial_json': json.dumps({'file_path': f'{workspace}/README.md'})}
            stop = 'tool_use'
        elif turn and results == 1 and 'Bash' in tools:
            # A command outside `--allowedTools`: what print mode does with it.
            block = {'type': 'tool_use', 'id': f'toolu_{uuid.uuid4().hex[:12]}', 'name': 'Bash', 'input': {}}
            delta = {'type': 'input_json_delta',
                     'partial_json': json.dumps({'command': 'touch noon-approval-check.txt', 'description': 'A check'})}
            stop = 'tool_use'
        else:
            block = {'type': 'text', 'text': ''}
            delta = {'type': 'text_delta', 'text': 'done' if results else 'ok'}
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


HOOK_CONTEXT = 'hook additional context: '


def noon_texts(body):
    """What Noon's hooks told Claude in a request: Claude Code 2.1 sends a
    hook's `additionalContext` as a system-role message (`SessionStart hook
    additional context: …`, `PostToolUse:Read hook additional context: …`),
    each to the next blank line; those naming "Noon:"."""
    found = []
    for message in body.get('messages') or []:
        content = message.get('content')
        blocks = [content] if isinstance(content, str) else [
            c.get('text', '') for c in content or [] if isinstance(c, dict)]
        for text in blocks:
            for part in text.split(HOOK_CONTEXT)[1:]:
                segment = part.split('\n\n', 1)[0]
                if segment.startswith('Noon:'):
                    found.append(segment)
    return found


def told_with_another(tests, wrapper, check):
    """AC2: a second Claude task, with a shell task that changed README.md
    running beside it, gets the brief and, after reading README.md, a note."""
    target = tests.client.call('project.architecture.refresh', {'id': tests.project})['generation']
    deadline = time.monotonic() + 120
    while time.monotonic() < deadline:
        job = tests.client.call('project.architecture.read', {'id': tests.project})['job']
        base = tests.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(tests.project) or {}
        if job['state'] == 'idle' and job['generation'] >= target and base.get('state') == 'complete':
            break
        time.sleep(.2)
    other = tests.client.call('session.start', {
        'id': str(uuid.uuid4()), 'project_id': tests.project, 'title': 'Edit the readme', 'provider': 'Shell',
        'program': '/bin/sh', 'args': ['-c', 'printf "edited\\n" >> README.md; exec sleep 120']}, timeout=60)
    deadline, changed = time.monotonic() + 30, False
    while time.monotonic() < deadline and not changed:
        live = tests.client.call('project.map.live', {'id': tests.project})['sessions']
        changed = any(s['session'] == other['id'] and any(f[0] == 'README.md' for f in s['files']) for s in live)
        time.sleep(.2)
    check(changed, "the shell task's change to README.md is in its overlay")
    StandInModel.bodies = []
    session = tests.client.call('session.start', {
        'id': str(uuid.uuid4()), 'project_id': tests.project, 'title': PROMPT, 'provider': 'Claude Code',
        'program': str(wrapper), 'args': [], 'integration': 'claude_hooks'}, timeout=60)
    StandInModel.workspace = str(Path(tests.state(session['id'])['workspace']).resolve())
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and tests.state(session['id'])['state'] not in ('exited', 'stopped', 'failed'):
        time.sleep(.2)
    turn = [b for b in StandInModel.bodies if PROMPT in json.dumps(b) and b.get('tools')]
    first = noon_texts(turn[0]) if turn else []
    check(any('Noon: 1 other task runs on this project.' in t for t in first),
          "the task's first request carries Noon's brief", json.dumps(first)[:400])
    def has_read(body):
        return any(c.get('type') == 'tool_result' for m in body.get('messages') or [] if isinstance(m.get('content'), list)
                   for c in m['content'] if isinstance(c, dict))
    after = [b for b in turn if has_read(b)]
    notes = [t for t in noon_texts(after[0]) if ' README.md ' in t and 'modified' in t] if after else []
    check(any('Noon: ' in t and 'modified README.md' in t for t in notes),
          'the request after its Read of README.md carries the note', json.dumps(notes)[:400])
    print('  told:', json.dumps(first + notes)[:600])
    tests.client.call('session.stop', {'id': other['id']})


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--claude', default=shutil.which('claude'), help='the Claude Code to check (default: claude on PATH)')
    options = parser.parse_args()
    if not options.claude:
        sys.exit('claude is not on PATH')
    # The program the app runs (PATH's, not the version its link points to).
    options.claude = str(Path(options.claude).absolute())
    # Managed settings apply inside Claude, after the wrapper's clean-up: their
    # `env` could send the turn to a real (billed) provider.
    managed = [Path('/Library/Application Support/ClaudeCode'),
               Path('/Library/Managed Preferences/com.anthropic.claudecode.plist'),
               Path('/Library/Managed Preferences') / pwd.getpwuid(os.getuid()).pw_name / 'com.anthropic.claudecode.plist']
    present = [str(p) for p in managed if p.exists()]
    if present:
        sys.exit(f"managed Claude Code settings exist ({', '.join(present)}): they could send the check to a real model; not run")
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
        # N11: a second plugin that only keeps each SessionStart payload, to
        # see the `source` Noon follows `/clear` and `/resume` by.
        probe = root / 'session-start-probe'
        (probe / '.claude-plugin').mkdir(parents=True)
        (probe / 'hooks').mkdir()
        (probe / '.claude-plugin' / 'plugin.json').write_text(json.dumps({'name': 'noon-check-probe', 'version': '0.1.0'}))
        starts = root / 'session-starts.jsonl'
        # And each Stop payload: the effort Noon follows (`agent_choice`).
        stops = root / 'stops.jsonl'
        keep = lambda path: [{'hooks': [{'type': 'command', 'command': f'cat >> {shlex.quote(str(path))}; echo >> {shlex.quote(str(path))}', 'timeout': 2}]}]
        (probe / 'hooks' / 'hooks.json').write_text(json.dumps({'hooks': {'SessionStart': keep(starts), 'Stop': keep(stops)}}))
        # Print mode, the stand-in model, a dummy key and a private config, set
        # after the task's environment so nothing of the user's is used.
        wrapper = root / 'claude'
        wrapper.write_text(f"""#!/bin/sh
# Nothing of the user's: every inherited Anthropic or Claude variable goes
# (provider switches, keys, tokens, session markers), then the stand-in's.
for name in $(env | sed -nE 's/^((ANTHROPIC|CLAUDE)[A-Za-z0-9_]*)=.*/\\1/p'); do unset "$name"; done
unset AWS_BEARER_TOKEN_BEDROCK
export ANTHROPIC_BASE_URL={shlex.quote(f'http://127.0.0.1:{server.server_address[1]}')}
export ANTHROPIC_API_KEY=stand-in
export CLAUDE_CONFIG_DIR={shlex.quote(str(config))}
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
export DISABLE_TELEMETRY=1 DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
exec {shlex.quote(options.claude)} -p --allowedTools Read --plugin-dir {shlex.quote(str(probe))} "$@"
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
                'program': str(wrapper), 'args': [], 'integration': 'claude_hooks', 'agent_options': ['--effort', 'high']}, timeout=60)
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
            check(reported[:2] == ['ready', 'working'] and reported[-1:] == ['review'],
                  'the hooks report ready, working, then review', json.dumps(reported))
            # A file tool's return is its read (`provider.rs` `activity_for`).
            check(observed.index(('tool_started', 'Read')) < observed.index(('read', 'Read'))
                  if ('tool_started', 'Read') in observed and ('read', 'Read') in observed else False,
                  "the Read tool's start, then its return as the read", json.dumps(observed))
            readme = base64.b64encode(b'README.md').decode()
            check(any(e['kind'] == 'read' and e.get('file_id') == readme for e in events if e.get('source') == 'claude_hooks'),
                  'the read names the workspace\'s README.md')
            check(('approval_requested', 'Bash') in observed and 'approval' in reported,
                  "the command's approval request reaches Noon (the approval state)", json.dumps(observed))
            # Print mode denies it; a version that ran it instead is noticed.
            workspace = Path(StandInModel.workspace)
            check(not (workspace / 'noon-approval-check.txt').exists(), 'print mode denied the command')
            check('review' in agent, 'the finished turn reads review', json.dumps(agent))
            payloads = [json.loads(line) for line in (starts.read_text().splitlines() if starts.exists() else []) if line.strip()]
            first = next((p for p in payloads if p.get('session_id') == session['id']), {})
            check(first.get('source') == 'startup',
                  "SessionStart names its source (N11: Noon follows `/clear` and `/resume` by it)",
                  json.dumps(sorted(first))[:300])
            ended = [json.loads(line) for line in (stops.read_text().splitlines() if stops.exists() else []) if line.strip()]
            stop = next((p for p in ended if p.get('session_id') == session['id']), {})
            check((stop.get('effort') or {}).get('level') == 'high',
                  "a Stop payload names the task's effort (`agent_choice`: `/effort` is followed by it)",
                  json.dumps(sorted(stop))[:300])
            check(StandInModel.requests >= 3, "the turn's requests reached the stand-in", str(StandInModel.requests))
            told_alone = [t for b in StandInModel.bodies for t in noon_texts(b)]
            check(not told_alone, 'a task alone in its project is told nothing by Noon', json.dumps(told_alone)[:300])
            told_with_another(tests, wrapper, check)
        finally:
            tests.tearDown()
    server.shutdown()
    # SK0: a skill named in the first message (the task box's text) runs, from the
    # repository (committed, so in the task's worktree) and from the user's own folder.
    import agent_skill_probe
    skills = agent_skill_probe.skills_in_first_message('claude', StandInModel, options.claude)
    check(skills['project'] and skills['personal'] and not skills['control'],
          "a skill named as /skill arguments in the first message runs, project and personal (SK0)", json.dumps(skills))
    # PN3: what Noon says once an approval is answered; no hook tells of a yes.
    import agent_answer_probe
    tests = runtime.RuntimeTests()
    tests.setUp()
    try:
        with tempfile.TemporaryDirectory(prefix='noon-answer-') as folder:
            answered = agent_answer_probe.answers(options.claude, tests, folder)
    finally:
        tests.tearDown()
    soon = lambda case, answer: [state for at, state in answered[case].get('said', [[]] * 4)[answer] if at < 1.5][-1:]
    ran = {case: answered[case].get('ran') for case in answered}
    check([soon(c, 0) for c in ('number', 'return', 'refuse', 'esc')] == [['working'], ['working'], ['ready'], ['ready']]
          and [ran[c] for c in ('number', 'return', 'refuse', 'esc')] == [1, 1, 0, 0],
          'an approval is answered when its key is pressed (PN3)', json.dumps(answered))
    check(soon('two', 0) == ['approval'] and soon('two', 1) in (['working'], ['review']),
          'of two approvals asked at once, each answer settles one (PN3)', json.dumps(answered['two']))
    check(soon('queued', 3) == ['working'], 'interrupted with a prompt queued, it goes on with that (PN3)', json.dumps(answered['queued']))
    # PL4: trusting the repository's folder covers Noon's task workspaces (worktrees),
    # so the agent asks once per project and Noon records no trust itself.
    import agent_trust_probe
    alone, covered = (agent_trust_probe.asks_in_worktree('claude', trusted, options.claude) for trusted in (False, True))
    check(alone and not covered, "trusting the repository's folder covers a task's workspace (PL4)",
          json.dumps({'asks_untrusted': alone, 'asks_with_root_trusted': covered}))
    # PL5: the options Noon's Model and Mode menus pass are still offered
    # (Core/Sources/AtlasCore/AgentOptions.swift, checked on Claude Code 2.1.325).
    import re as _re, subprocess as _subprocess
    help_text = ' '.join(_subprocess.run([options.claude, '--help'], capture_output=True, text=True, timeout=30).stdout.split())
    modes = _re.search(r'--permission-mode <mode>.*?\(choices: ([^)]*)\)', help_text)
    choices = set(_re.findall(r'"([A-Za-z]+)"', modes.group(1))) if modes else set()
    aliases = _re.search(r'--model <model>.*?\(e\.g\. ([^)]*)\)', help_text)
    named = set(_re.findall(r"'([a-z]+)'", aliases.group(1))) if aliases else set()
    check({'plan', 'manual', 'acceptEdits', 'auto'} <= choices and {'fable', 'opus', 'sonnet'} <= named,
          "Claude Code still offers the permission modes and model names Noon passes (PL5)",
          json.dumps({'choices': sorted(choices), 'aliases': sorted(named)}))
    # EF1: the effort levels Noon's Effort menu passes (checked on Claude Code 2.1.327).
    effort = _re.search(r'--effort <level>.*?\(([^)]*)\)', help_text)
    levels = {word.strip() for word in effort.group(1).split(',')} if effort else set()
    check({'low', 'medium', 'high', 'xhigh', 'max'} <= levels,
          "Claude Code still takes --effort with the levels Noon passes (EF1)", json.dumps(sorted(levels)))
    print('All checks passed.' if not failures else f'{len(failures)} check(s) failed.')
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
