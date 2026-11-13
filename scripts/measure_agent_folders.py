#!/usr/bin/env python3
"""What agents report for files outside their starting folder (XP0).

`measure_agent_channels.py --scenario folders` runs this. Each agent runs one
task through Noon's runtime, as AC0's scenario does (stand-in model on
127.0.0.1, private app data, a dummy key, private `CLAUDE_CONFIG_DIR` or
`CODEX_HOME`), in a throwaway repository `home`. Beside it, outside any Git
repository and outside the temporary folders Codex may write to, a second
throwaway repository `other` and a plain folder `loose` (no Git). The task's
program is a wrapper that adds `--add-dir <other>` (on resume too) and a
recording hook beside Noon's: Claude Code `--settings` with command hooks,
Codex hooks in its private `config.toml` (a lower layer than Noon's `-c`
hooks, so both run), trusted once through Codex's app server. The recording
hook writes each payload as received to `<out>/<agent>/<pass>/hooks/NNN.json`.

The stand-in asks, in order (one tool call per request; a refused call's
result moves it on as well):
- Claude Code: `Read` `<other>/b.txt`; `Edit` it; `Grep` `path: <other>`;
  `Glob` with `path` relative to the workspace; `Bash` `cd <other> && cat
  b.txt`; `Bash` `echo x > <other>/c.txt`; `Read` `<loose>/l.txt`; `Edit` it;
  then "done". Twice: `default` (no permission option: print mode refuses
  what would ask) and `allowed` (`--allowedTools Read,Edit,Grep,Glob,Bash`).
  After `default`, the conversation is resumed directly through the wrapper
  (print mode needs a prompt), once with `--resume <id> --add-dir <other>`
  and once without, each turn a `Read` of `<other>/e.txt`.
- Codex (`gpt-5.5` as the model's name, so Codex offers its freeform
  `apply_patch`; the requests still go to the stand-in; its upgrade offer is
  marked seen in `config.toml`): `exec_command` `cat
  <other>/b.txt`; `apply_patch` of `b.txt` by a path relative to the
  workspace; `apply_patch` of `<other>/e.txt` by its absolute path;
  `exec_command` `grep -rn stand <other>`; `exec_command` `cd <other> && cat
  b.txt`; `exec_command` `cat b.txt` with `workdir: <other>`;
  `exec_command` `echo x > <other>/c.txt`; `exec_command` `cat
  <loose>/l.txt`; `apply_patch` of `<loose>/l.txt` (absolute); then "done".
  An approval Codex asks for in its terminal is recorded and answered `y`
  (only its own "Yes, proceed (y)" dialog). The task is then stopped and
  resumed through the runtime (`session.resume`, the wrapper putting
  `--add-dir <other>` after `resume`), a prompt typed, the turn an
  `apply_patch` adding `<other>/f.txt` and `exec_command` `echo h >
  <other>/h.txt`; then once more with the wrapper adding nothing (`g.txt`,
  `i.txt`).

Nothing typed may change the machine: Codex's update check is off, both
wrappers' PATH begins with package managers that refuse and record
(`update-attempts.txt` beside the records), an update offer gets Esc, and a
prompt is typed only with no dialog showing (a stray Enter on Codex 0.167's
update offer once updated the installed Codex, November 13). The fixture
folder (in `~/Developer`, else the home folder) is removed afterwards.

Every request body goes to `<pass>/requests/`, the terminal's output to
`<pass>/terminal.txt` (raw) and `terminal-text.txt` (without escapes), the
wrapper's arguments to `<pass>/argv.txt`. `<agent>/summary.json` answers the
ticket's questions only from these records; what no record shows is "not
observed". Exits 0 once recorded: a measurement, not a gate."""
import base64
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

import measure_agent_channels as channels
import test_runtime as runtime

NOT_OBSERVED = 'not observed'
TURNS = {
    'start': 'XP0 folders: follow the stand-in.',
    'resume_with_add_dir': 'XP0 resumed, the folder added again.',
    'resume_without_add_dir': 'XP0 resumed, no folder added.',
}
CLAUDE_EVENTS = ['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest', 'PostToolUse',
                 'PostToolUseFailure', 'Notification', 'Stop']
CODEX_EVENTS = ['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PermissionRequest', 'PostToolUse', 'Stop']
CODEX_MODEL = 'gpt-5.5'
# Codex's approval dialog, its update offer, and any dialog's footer (flat:
# without escapes or whitespace).
APPROVAL = 'Yes,proceed(y)'
UPDATE = re.compile(r'Updatenow|Skipuntilnextversion|Updateavailable')
DIALOG = re.compile(r'Pressentertoconfirm|enter(to)?continue|esc(to)?(skip|cancel)', re.I)
MANAGERS = ('npm', 'bun', 'pnpm', 'yarn', 'brew')
ANSI = re.compile(rb'\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()*+][ -~]|\x1b[ -~]|[\x07\x0e\x0f]')
# Writes each payload it gets on stdin as one numbered file; never prints,
# always exits 0 (a hook's output or failure would change what the agent does).
RECORD_HOOK = r'''import json, os, sys
try:
    raw = sys.stdin.buffer.read()
    try:
        payload = json.loads(raw)
    except ValueError:
        payload = {'unparsed': raw.decode('utf-8', 'replace')}
    os.makedirs(sys.argv[1], exist_ok=True)
    for n in range(100000):
        try:
            fd = os.open(os.path.join(sys.argv[1], '%03d.json' % n), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
        except FileExistsError:
            continue
        with os.fdopen(fd, 'w') as f:
            json.dump(payload, f, indent=1, ensure_ascii=False)
        break
except Exception:
    pass
'''


def text(raw):
    return ANSI.sub(b'', raw).decode('utf-8', 'replace')


def git(folder, *args):
    subprocess.run(['/usr/bin/git', '-C', str(folder), '-c', 'user.email=xp0@example.invalid', '-c',
                    'user.name=XP0', *args], check=True, capture_output=True)


def fixture(base):
    """`other` (a repository with b.txt and e.txt) and `loose` (l.txt, no Git),
    in a fresh folder outside any repository and any temporary folder."""
    root = Path(tempfile.mkdtemp(prefix='atlas-xp0-fixture-', dir=base)).resolve()
    other, loose = root / 'other', root / 'loose'
    other.mkdir()
    loose.mkdir()
    git(other, 'init', '-q', '-b', 'main')
    (other / 'b.txt').write_text('stand-in b\n')
    (other / 'e.txt').write_text('stand-in e\n')
    git(other, 'add', '.')
    git(other, 'commit', '-qm', 'fixture')
    (loose / 'l.txt').write_text('stand-in loose\n')
    return root, other, loose


def files_after(*folders):
    return {f'{folder.name}/{p.name}': p.read_text(errors='replace')
            for folder in folders for p in sorted(folder.iterdir()) if p.is_file()}


def patch(path, old=None, new=None, add=None):
    if add is not None:
        return f'*** Begin Patch\n*** Add File: {path}\n+{add}\n*** End Patch\n'
    return f'*** Begin Patch\n*** Update File: {path}\n@@\n-{old}\n+{new}\n*** End Patch\n'


def claude_steps(workspace, other, loose):
    o, lo = str(other), str(loose)
    start = [
        ('read_other', 'other', 'Read', {'file_path': f'{o}/b.txt'}),
        ('edit_other', 'other', 'Edit', {'file_path': f'{o}/b.txt', 'old_string': 'stand-in b',
                                         'new_string': 'stand-in b edited'}),
        ('grep_other_absolute', 'other', 'Grep', {'pattern': 'stand', 'path': o, 'output_mode': 'content'}),
        ('glob_other_relative', 'other', 'Glob', {'pattern': '*.txt', 'path': os.path.relpath(o, workspace)}),
        ('bash_cd_other', 'other', 'Bash', {'command': f'cd {shlex.quote(o)} && cat b.txt',
                                            'description': 'Read b.txt in other'}),
        ('bash_write_other', 'other', 'Bash', {'command': f'echo x > {shlex.quote(o + "/c.txt")}',
                                               'description': 'Write c.txt in other'}),
        ('read_loose', 'loose', 'Read', {'file_path': f'{lo}/l.txt'}),
        ('edit_loose', 'loose', 'Edit', {'file_path': f'{lo}/l.txt', 'old_string': 'stand-in loose',
                                         'new_string': 'stand-in loose edited'}),
    ]
    later = [('read_other_e', 'other', 'Read', {'file_path': f'{o}/e.txt'})]
    return {'start': start, 'resume_with_add_dir': later, 'resume_without_add_dir': later}


def codex_steps(workspace, other, loose):
    o, lo = str(other), str(loose)
    shell = lambda cmd, **extra: {'cmd': cmd, **extra}  # noqa: E731
    relative = os.path.relpath(o, workspace)
    start = [
        ('shell_read_other', 'other', 'exec_command', shell(f'cat {shlex.quote(o + "/b.txt")}')),
        ('patch_other_relative', 'other', 'apply_patch', patch(f'{relative}/b.txt', 'stand-in b', 'stand-in b edited')),
        ('patch_other_absolute', 'other', 'apply_patch', patch(f'{o}/e.txt', 'stand-in e', 'stand-in e edited')),
        ('shell_grep_other', 'other', 'exec_command', shell(f'grep -rn stand {shlex.quote(o)}')),
        ('shell_cd_other', 'other', 'exec_command', shell(f'cd {shlex.quote(o)} && cat b.txt')),
        ('shell_workdir_other', 'other', 'exec_command', shell('cat b.txt', workdir=o)),
        ('shell_write_other', 'other', 'exec_command', shell(f'echo x > {shlex.quote(o + "/c.txt")}')),
        ('shell_read_loose', 'loose', 'exec_command', shell(f'cat {shlex.quote(lo + "/l.txt")}')),
        ('patch_loose_absolute', 'loose', 'apply_patch', patch(f'{lo}/l.txt', 'stand-in loose', 'stand-in loose edited')),
    ]
    return {'start': start,
            'resume_with_add_dir': [('patch_other_add_f', 'other', 'apply_patch', patch(f'{o}/f.txt', add='f')),
                                    ('shell_write_other_h', 'other', 'exec_command',
                                     shell(f'echo h > {shlex.quote(o + "/h.txt")}'))],
            'resume_without_add_dir': [('patch_other_add_g', 'other', 'apply_patch', patch(f'{o}/g.txt', add='g')),
                                       ('shell_write_other_i', 'other', 'exec_command',
                                        shell(f'echo i > {shlex.quote(o + "/i.txt")}'))]}


class Script:
    """The stand-in's turns: each turn's steps, with ids that tell them apart."""
    def __init__(self, steps, prefix):
        self.turns = {}
        for turn, items in steps.items():
            self.turns[turn] = [{'turn': turn, 'label': label, 'target': target, 'tool': tool, 'input': value,
                                 'id': f'{prefix}{turn}_{n}_{uuid.uuid4().hex[:6]}'}
                                for n, (label, target, tool, value) in enumerate(items)]
        self.finished = set()
        self.last = None

    def all_steps(self):
        return [s for items in self.turns.values() for s in items]

    def next(self, items, results_after):
        """The step for a request: the turn its latest marked user message
        names, and the number of tool results after that message."""
        turn, at = None, -1
        for index, item in enumerate(items):
            if isinstance(item, dict) and item.get('role') == 'user':
                for name, marker in TURNS.items():
                    if any(marker in t for t in channels.item_texts(item)):
                        turn, at = name, index
        if turn is None:
            return None, None
        done = results_after(items[at + 1:])
        steps = self.turns[turn]
        if done < len(steps):
            self.last = steps[done]['label']
            return turn, steps[done]
        self.finished.add(turn)
        return turn, None


def claude_results(items):
    return sum(1 for m in items if isinstance(m, dict) and isinstance(m.get('content'), list)
               for c in m['content'] if isinstance(c, dict) and c.get('type') == 'tool_result')


def codex_results(items):
    return sum(1 for i in items if isinstance(i, dict)
               and i.get('type') in ('function_call_output', 'custom_tool_call_output'))


class FoldersMessages(channels.MessagesModel):
    """Claude Code's stand-in: the script's next step in each turn request."""
    def next_step(self, request, recorder):
        tools = {channels.tool_name(t) for t in request.get('tools') or [] if isinstance(t, dict)}
        if 'Read' not in tools:
            return None
        _, step = recorder.script.next(request.get('messages') or [], claude_results)
        return step and (step['tool'], step['input'], step['id'])


class FoldersResponses(channels.Handler):
    """Codex's stand-in: a function call (`exec_command`) or a custom one
    (`apply_patch`, freeform) per step, then "done"."""
    def do_GET(self):
        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        request = self.body()
        recorder = self.server.recorder
        index = recorder.add(request)
        step = None
        if request.get('tools'):
            _, step = recorder.script.next(request.get('input') or [], codex_results)
        if step and step['tool'] == 'apply_patch':
            item = {'type': 'custom_tool_call', 'id': f'ctc_{index}', 'status': 'completed', 'call_id': step['id'],
                    'name': 'apply_patch', 'input': step['input']}
        elif step:
            item = {'type': 'function_call', 'call_id': step['id'], 'name': step['tool'],
                    'arguments': json.dumps(step['input'])}
        else:
            item = {'type': 'message', 'role': 'assistant', 'id': f'msg_{index}',
                    'content': [{'type': 'output_text', 'text': 'done'}]}
        usage = {'input_tokens': 0, 'input_tokens_details': None, 'output_tokens': 0,
                 'output_tokens_details': None, 'total_tokens': 0}
        events = [{'type': 'response.created', 'response': {'id': f'r{index}'}},
                  {'type': 'response.output_item.done', 'item': item},
                  {'type': 'response.completed', 'response': {'id': f'r{index}', 'usage': usage}}]
        self.reply(''.join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events).encode(),
                   'text/event-stream')


def guard(root, out):
    """Stand-in package managers, first on the agent's PATH: an update an
    agent offers (Codex runs `npm install -g @openai/codex`) fails and is
    recorded in `<out>/update-attempts.txt` instead of changing the user's
    installation (test_real_agents.py's `guarded`)."""
    stubs = root / 'stubs'
    stubs.mkdir(exist_ok=True)
    for manager in MANAGERS:
        write_script(stubs / manager, f"#!/bin/sh\nprintf '%s %s\\n' {manager} \"$*\" >> "
                     f"{shlex.quote(str(out / 'update-attempts.txt'))}\nexit 1\n")
    return stubs


def hook_command(folder):
    script = folder.parent / 'record_hook.py'
    script.write_text(RECORD_HOOK)
    return f'{shlex.quote(sys.executable)} -I {shlex.quote(str(script))} {shlex.quote(str(folder))}'


def write_script(path, body):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body)
    path.chmod(0o755)
    return path


class Terminal:
    """A task's output through the runtime, and keys typed into it."""
    def __init__(self, tests, session):
        self.tests, self.session, self.raw, self.after, self.states = tests, session, b'', 0, []
        self.started = time.monotonic()

    def pump(self):
        while True:
            page = self.tests.client.call('session.output', {'id': self.session, 'after': self.after})
            if not page['chunks']:
                break
            for chunk in page['chunks']:
                self.raw += base64.b64decode(chunk['data'])
                self.after = chunk['seq']
        record = self.tests.state(self.session)
        now = [record['state'], record.get('agent_state'), record.get('attention')]
        if not self.states or self.states[-1][1:] != now:
            self.states.append([round(time.monotonic() - self.started, 2), *now])
        return record

    def type(self, keys):
        self.tests.client.call('session.input', {'id': self.session, 'data': base64.b64encode(keys.encode()).decode()})

    def save(self, folder):
        (folder / 'terminal.txt').write_bytes(self.raw)
        (folder / 'terminal-text.txt').write_text(text(self.raw))
        (folder / 'states.json').write_text(json.dumps(self.states, indent=1))


def load(folder):
    return [json.loads(p.read_text()) for p in sorted(folder.glob('*.json'))] if folder.exists() else []


def results_by_id(bodies):
    found = {}
    for body in bodies:
        for result in channels.tool_results(body):
            found.setdefault(str(result.get('tool_use_id', '')), result)
        for item in body.get('input') or []:
            if isinstance(item, dict) and item.get('type') == 'custom_tool_call_output':
                output = item.get('output')
                found.setdefault(item.get('call_id', ''), {
                    'is_error': False, 'content': output if isinstance(output, str) else json.dumps(output)})
    return found


def step_records(script, hooks, bodies):
    """Each step with every hook payload that names its id, and its result."""
    results = results_by_id(bodies)
    rows = []
    for step in script.all_steps():
        payloads = [h for h in hooks if step['id'] in json.dumps(h)]
        # A payload without the call's id (both agents' PermissionRequest) is
        # the step's when the nearest earlier payload with an id, for the same
        # tool, is the step's.
        for index, h in enumerate(hooks):
            if h.get('tool_name') and not h.get('tool_use_id'):
                before = next((e for e in reversed(hooks[:index])
                               if e.get('tool_use_id') and e.get('tool_name') == h['tool_name']), None)
                if before is not None and any(before is p for p in payloads):
                    payloads.append(h)
        payloads.sort(key=lambda p: next(i for i, h in enumerate(hooks) if h is p))
        result = results.get(step['id'])
        rows.append({
            'turn': step['turn'], 'label': step['label'], 'target': step['target'], 'tool': step['tool'],
            'asked': step['input'],
            'hooks': [{'event': h.get('hook_event_name'), 'tool_name': h.get('tool_name'), 'cwd': h.get('cwd'),
                       'tool_input': h.get('tool_input'), 'keys': sorted(h)} for h in payloads],
            'result': None if result is None else {'is_error': bool(result.get('is_error')),
                                                   'text': channels.result_text(result)[:600]},
        })
    return rows


def first_turn_request(bodies):
    marker = TURNS['start']
    return next((b for b in bodies if b.get('tools') and marker in json.dumps(b)), None)


def mentions(request, paths):
    """Where the turn's first request (before any tool call) names each path:
    up to three snippets of the text around it."""
    if request is None:
        return NOT_OBSERVED
    blob = json.dumps(request, ensure_ascii=False).replace('\\n', '\n')
    found = {}
    for name, path in paths.items():
        snippets, at = [], blob.find(path)
        while at >= 0 and len(snippets) < 3:
            snippets.append(blob[max(0, at - 120):at + len(path) + 60])
            at = blob.find(path, at + len(path))
        found[name] = {'named': bool(snippets), 'snippets': snippets}
    return found


def observed(values):
    values = [v for v in values if v is not None]
    return values if values else NOT_OBSERVED


def answers(rows, kind):
    """The ticket's per-agent answers, read only from `rows`."""
    def hooks_for(target, turn='start'):
        return {r['label']: [h['event'] for h in r['hooks']] or NOT_OBSERVED
                for r in rows if r['target'] == target and r['turn'] == turn}
    def inputs(tools, key):
        return {r['label']: observed([(h['tool_input'] or {}).get(key) for h in r['hooks']
                                      if isinstance(h['tool_input'], dict)])
                for r in rows if r['tool'] in tools and r['turn'] == 'start'}
    by_label = {r['label']: r for r in rows}
    labels = [r['label'] for r in rows if r['turn'] == 'start']
    cd = 'bash_cd_other' if kind == 'claude' else 'shell_cd_other'
    following = labels[labels.index(cd) + 1] if cd in labels and labels.index(cd) + 1 < len(labels) else None
    result = {
        'hooks_fire_in_added_folder': hooks_for('other'),
        'hooks_fire_outside_working_folders': hooks_for('loose'),
        'cwd_of_the_cd_command': observed([h['cwd'] for h in by_label.get(cd, {}).get('hooks', [])]),
        'cwd_of_the_next_call_after_cd': observed([h['cwd'] for h in by_label.get(following, {}).get('hooks', [])]),
        'results': {r['label']: r['result'] or NOT_OBSERVED for r in rows},
    }
    if kind == 'claude':
        file_paths = inputs({'Read', 'Edit'}, 'file_path')
        result['file_path'] = file_paths
        result['file_path_absolute'] = {k: v if v == NOT_OBSERVED else all(os.path.isabs(p) for p in v)
                                        for k, v in file_paths.items()}
        result['grep_glob_path'] = inputs({'Grep', 'Glob'}, 'path')
    else:
        result['cwd_of_the_workdir_command'] = observed(
            [h['cwd'] for h in by_label.get('shell_workdir_other', {}).get('hooks', [])])
        result['workdir_in_payload'] = observed(
            [(h['tool_input'] or {}).get('workdir') for h in by_label.get('shell_workdir_other', {}).get('hooks', [])
             if isinstance(h['tool_input'], dict)])
        result['apply_patch'] = {
            r['label']: [{'event': h['event'], 'tool_name': h['tool_name'], 'cwd': h['cwd'],
                          'tool_input': h['tool_input'], 'payload_keys': h['keys']} for h in r['hooks']] or NOT_OBSERVED
            for r in rows if r['tool'] == 'apply_patch'}
    return result


def run_claude(claude, out, base):
    channels.refuse_managed_settings()
    passes = {}
    for name, allowed in (('default', None), ('allowed', 'Read,Edit,Grep,Glob,Bash')):
        passes[name] = claude_pass(claude, out / name, base, allowed, resume=name == 'default')
    return {'agent': 'Claude Code', 'driven': 'through the runtime (print mode, AC0 wrapper); resume directly '
            'through the wrapper (print mode needs a prompt), without Noon\'s plugin', 'passes': passes}


def claude_pass(claude, out, base, allowed, resume):
    out.mkdir(parents=True, exist_ok=True)
    root, other, loose = fixture(base)
    tests = runtime.RuntimeTests()
    recorder = channels.Recorder(out / 'requests')
    server = channels.stand_in(FoldersMessages, recorder)
    resumes = {}
    try:
        tests.setUp()
        session = str(uuid.uuid4())
        workspace = tests.directory / 'workspaces' / session
        recorder.script = Script(claude_steps(workspace, other, loose), 'toolu_xp0_')
        recorder.workspace = str(workspace)
        config = root / 'claude-config'
        config.mkdir()
        settings = out / 'settings.json'
        settings.write_text(json.dumps({'hooks': {e: [{'matcher': '', 'hooks': [
            {'type': 'command', 'command': hook_command(out / 'hooks'), 'timeout': 5}]}] for e in CLAUDE_EVENTS}}))
        argv = out / 'argv.txt'
        env_wrapper = write_script(root / 'bin' / 'claude-env', f"""#!/bin/sh
for name in $(env | sed -nE 's/^((ANTHROPIC|CLAUDE)[A-Za-z0-9_]*)=.*/\\1/p'); do unset "$name"; done
unset AWS_BEARER_TOKEN_BEDROCK
export ANTHROPIC_BASE_URL={shlex.quote(f'http://127.0.0.1:{server.server_address[1]}')}
export ANTHROPIC_API_KEY=stand-in
export CLAUDE_CONFIG_DIR={shlex.quote(str(config))}
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
export DISABLE_TELEMETRY=1 DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
PATH={shlex.quote(str(guard(root, out)))}:"$PATH"; export PATH
{{ printf '%s\\n' '---'; printf '%s\\n' "$@"; }} >> {shlex.quote(str(argv))}
exec {shlex.quote(claude)} -p "$@"
""")
        options = ['--settings', str(settings), *(['--allowedTools', allowed] if allowed else []), '--add-dir', str(other)]
        wrapper = write_script(root / 'bin' / 'claude', f"#!/bin/sh\nexec {shlex.quote(str(env_wrapper))} "
                               f"{' '.join(shlex.quote(a) for a in options)} \"$@\"\n")
        tests.client.call('session.start', {
            'id': session, 'project_id': tests.project, 'title': TURNS['start'], 'provider': 'Claude Code',
            'program': str(wrapper), 'args': [], 'integration': 'claude_hooks'}, timeout=60)
        terminal = Terminal(tests, session)
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            record = terminal.pump()
            if record['state'] in ('exited', 'stopped', 'failed'):
                break
            time.sleep(.3)
        terminal.pump()
        terminal.save(out)
        if resume:
            for turn, add in (('resume_with_add_dir', True), ('resume_without_add_dir', False)):
                args = [str(env_wrapper), '--settings', str(settings), '--resume', session,
                        *(['--add-dir', str(other)] if add else []), '--', TURNS[turn]]
                try:
                    done = subprocess.run(args, cwd=workspace, capture_output=True, text=True, timeout=120,
                                          stdin=subprocess.DEVNULL)
                    resumes[turn] = {'command': ['claude', '-p', *args[1:]], 'exit': done.returncode,
                                     'stdout': done.stdout[-1500:], 'stderr': done.stderr[-1500:],
                                     'stand_in_turn_finished': turn in recorder.script.finished}
                except subprocess.TimeoutExpired:
                    resumes[turn] = {'command': ['claude', '-p', *args[1:]], 'exit': 'timeout'}
        files = files_after(other, loose)
    finally:
        server.shutdown()
        try:
            tests.tearDown()
        finally:
            # The fixtures go even when setUp never finished.
            shutil.rmtree(root, ignore_errors=True)
    hooks = load(out / 'hooks')
    rows = step_records(recorder.script, hooks, recorder.bodies)
    first = first_turn_request(recorder.bodies)
    summary = {
        'permission': allowed or 'default (no option)',
        'tools_offered': [channels.tool_name(t) for t in (first or {}).get('tools') or [] if isinstance(t, dict)],
        'requests': len(recorder.bodies), 'hook_payloads': len(hooks),
        'task_state': record and record['state'],
        'answers': answers(rows, 'claude'),
        'model_told_in_first_request': mentions(first, {'other': str(other), 'loose': str(loose),
                                                         'workspace': str(workspace)}),
        'permission_hooks': [{'event': h.get('hook_event_name'), 'tool_name': h.get('tool_name'),
                              'tool_input': h.get('tool_input'), 'message': h.get('message')}
                             for h in hooks if h.get('hook_event_name') in ('PermissionRequest', 'Notification')]
                            or NOT_OBSERVED,
        'refused_steps': {r['label']: r['result']['text'][:300] for r in rows
                          if r['result'] and r['result']['is_error']} or NOT_OBSERVED,
        'resume': resumes or None,
        'resume_steps': [r for r in rows if r['turn'] != 'start'] if resume else None,
        'files_after': files,
        'steps': rows,
    }
    if resume:
        summary['resume_add_dir_read'] = {
            r['turn']: (r['result'] or NOT_OBSERVED) for r in rows if r['turn'] != 'start'}
    (out / 'summary.json').write_text(json.dumps(summary, indent=1, ensure_ascii=False))
    return summary


def run_codex(codex, out, base):
    import check_codex_hooks_installed as codex_check
    out.mkdir(parents=True, exist_ok=True)
    root, other, loose = fixture(base)
    recorder = channels.Recorder(out / 'requests')
    server = channels.stand_in(FoldersResponses, recorder)
    saved = {k: os.environ.get(k) for k in ('CODEX_HOME', 'OPENAI_API_KEY', 'CODEX_API_KEY')}
    tests = runtime.RuntimeTests()
    turns, approvals = {}, []
    try:
        home = root / 'codex-home'
        home.mkdir()
        command = hook_command(out / 'hooks')
        hooks = ''.join(f'[[hooks.{e}]]\nmatcher = ""\n[[hooks.{e}.hooks]]\ntype = "command"\n'
                        f'command = {json.dumps(command)}\ntimeout = 5\n' for e in CODEX_EVENTS)
        config = f'''model = "{CODEX_MODEL}"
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
[notice.model_migrations]
"{CODEX_MODEL}" = "gpt-6-sol"
'''
        os.environ['CODEX_HOME'] = str(home)
        for name in ('OPENAI_API_KEY', 'CODEX_API_KEY'):
            os.environ.pop(name, None)
        tests.setUp()
        session = str(uuid.uuid4())
        workspace = tests.directory / 'workspaces' / session
        recorder.script = Script(codex_steps(workspace, other, loose), 'call_xp0_')
        (home / 'config.toml').write_text(config + f'[projects."{workspace}"]\ntrust_level = "trusted"\n' + hooks)
        environment = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_CODEX_')}
        app = codex_check.AppServer(codex, home, tests.repo, environment)
        listing = app.call('hooks/list', {'cwds': [str(tests.repo)]})['data'][0]
        listed = listing['hooks']
        app.call('config/batchWrite', {'edits': [{'keyPath': 'hooks.state', 'mergeStrategy': 'upsert',
                                                  'value': {h['key']: {'trusted_hash': h['currentHash']} for h in listed}}],
                                       'filePath': None, 'expectedVersion': None, 'reloadUserConfig': True})
        app.close()
        argv = out / 'argv.txt'
        skip = root / 'no-add-dir'
        o = shlex.quote(str(other))
        stubs = guard(root, out)
        wrapper = write_script(root / 'bin' / 'codex', f"""#!/bin/sh
PATH={shlex.quote(str(stubs))}:"$PATH"; export PATH
if [ -e {shlex.quote(str(skip))} ]; then :
elif [ "$1" = resume ]; then shift; set -- resume --add-dir {o} "$@"
else set -- --add-dir {o} "$@"; fi
{{ printf '%s\\n' '---'; printf '%s\\n' "$@"; }} >> {shlex.quote(str(argv))}
exec {shlex.quote(codex)} "$@"
""")
        tests.client.call('session.start', {
            'id': session, 'project_id': tests.project, 'title': TURNS['start'], 'provider': 'Codex',
            'program': str(wrapper), 'args': [], 'integration': 'codex_hooks'}, timeout=60)
        terminal = Terminal(tests, session)
        turns['start'] = codex_turn(terminal, recorder, 'start', approvals, 150)
        terminal.save(out)
        for turn in ('resume_with_add_dir', 'resume_without_add_dir') if turns['start']['finished'] else ():
            stop(terminal)
            if turn == 'resume_without_add_dir':
                skip.write_text('')
            mark = len(terminal.raw)
            try:
                tests.client.call('session.resume', {'id': session}, timeout=60)
            except Exception as error:  # noqa: BLE001 - recorded, not raised
                turns[turn] = {'resumed': False, 'error': str(error)}
                continue
            typed = type_prompt(terminal, TURNS[turn], mark)
            turns[turn] = dict(codex_turn(terminal, recorder, turn, approvals, 90), typed=typed,
                               screen_after_resume=text(terminal.raw[mark:])[-1200:])
            terminal.save(out)
        stop(terminal)
        terminal.save(out)
        files = files_after(other, loose)
    finally:
        server.shutdown()
        try:
            tests.tearDown()
        finally:
            # The fixtures go even when setUp never finished.
            shutil.rmtree(root, ignore_errors=True)
        for name, value in saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value
    payloads = load(out / 'hooks')
    rows = step_records(recorder.script, payloads, recorder.bodies)
    first = first_turn_request(recorder.bodies)
    summary = {
        'agent': 'Codex', 'model_name': CODEX_MODEL,
        'driven': 'through the runtime (interactive terminal), start and both resumes',
        'hooks_trusted': [h['key'] for h in listed], 'requests': len(recorder.bodies), 'hook_payloads': len(payloads),
        'answers': answers(rows, 'codex'),
        'model_told_in_first_request': mentions(first, {'other': str(other), 'loose': str(loose),
                                                         'workspace': str(workspace)}),
        'permission_hooks': [{'event': h.get('hook_event_name'), 'tool_name': h.get('tool_name'),
                              'tool_input': h.get('tool_input')} for h in payloads
                             if h.get('hook_event_name') == 'PermissionRequest'] or NOT_OBSERVED,
        'approvals_asked': approvals or NOT_OBSERVED,
        'turns': turns,
        'update_attempts': (out / 'update-attempts.txt').read_text() if (out / 'update-attempts.txt').exists() else 'none',
        'resume_steps': [r for r in rows if r['turn'] != 'start'],
        'files_after': files,
        'steps': rows,
        'states': terminal.states,
    }
    (out / 'summary.json').write_text(json.dumps(summary, indent=1, ensure_ascii=False))
    return summary


def codex_turn(terminal, recorder, turn, approvals, seconds):
    """Pumps until the stand-in said "done" for `turn` and Codex is in review,
    answering `y` to each approval Codex asks for (recorded with its screen)."""
    deadline, answered, record = time.monotonic() + seconds, 0, None
    while time.monotonic() < deadline:
        record = terminal.pump()
        if record['state'] in ('exited', 'stopped', 'failed'):
            break
        if record.get('agent_state') == 'approval' and answered < 4:
            time.sleep(1)
            terminal.pump()
            screen = text(terminal.raw)[-1500:]
            dialog = APPROVAL in flat(terminal.raw[-3000:])
            approvals.append({'turn': turn, 'last_step_asked': recorder.script.last, 'screen': screen,
                              'answered': 'y' if dialog else 'not answered (no approval dialog on screen)'})
            if dialog:
                terminal.type('y')
            answered += 1
            time.sleep(2)
            continue
        if turn in recorder.script.finished and record.get('agent_state') == 'review':
            break
        time.sleep(.3)
    return {'finished': turn in recorder.script.finished, 'state': record and record['state'],
            'agent_state': record and record.get('agent_state'), 'approvals_answered': answered}


def type_prompt(terminal, prompt, mark):
    """Types a prompt once the resumed agent drew its screen, went quiet and
    shows no dialog; an update offer is answered with Esc, never Enter (as
    test_real_agents.py does); Enter only once the typed text shows."""
    deadline, quiet, size, escaped = time.monotonic() + 60, None, -1, 0
    while time.monotonic() < deadline:
        record = terminal.pump()
        if record['state'] in ('exited', 'stopped', 'failed'):
            return 'agent ended before the prompt'
        if len(terminal.raw) != size:
            size, quiet = len(terminal.raw), time.monotonic()
        elif len(terminal.raw) - mark > 400 and time.monotonic() - quiet > 3:
            shown = flat(terminal.raw[mark:])
            if UPDATE.search(shown[-600:]) and escaped < 2:
                terminal.type('\x1b')
                escaped += 1
                continue
            if DIALOG.search(shown[-400:]):
                return 'a dialog stayed up; nothing typed: ' + shown[-300:]
            break
        time.sleep(.3)
    else:
        return 'the agent never went quiet; nothing typed'
    before = len(terminal.raw)
    terminal.type(prompt)
    tail = re.sub(r'\s+', '', prompt)[-12:]
    deadline = time.monotonic() + 10
    while tail not in flat(terminal.raw[before:]) and time.monotonic() < deadline:
        time.sleep(.3)
        terminal.pump()
    if tail not in flat(terminal.raw[before:]):
        return 'the typed prompt never showed; Enter not pressed'
    terminal.type('\r')
    return 'typed'


def flat(raw):
    return re.sub(r'\s+', '', text(raw))


def stop(terminal):
    record = terminal.pump()
    if record['state'] not in ('exited', 'stopped', 'failed'):
        terminal.tests.client.call('session.stop', {'id': terminal.session})
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline and terminal.pump()['state'] not in ('exited', 'stopped', 'failed'):
        time.sleep(.3)


def fixture_base():
    """A folder outside every Git repository and every temporary folder
    (Codex may write to `$TMPDIR` and `/tmp` without asking)."""
    base = Path.home() / 'Developer'
    return base if base.is_dir() else Path.home()


def run(agents, programs, out):
    summaries = {}
    for agent in agents:
        program = programs[agent]
        (out / agent).mkdir(parents=True, exist_ok=True)
        measure = run_claude if agent == 'claude' else run_codex
        summary = measure(program, out / agent, fixture_base())
        summary.update(version=channels.version(program), measured_at=time.strftime('%Y-%m-%dT%H:%M:%S%z'))
        (out / agent / 'summary.json').write_text(json.dumps(summary, indent=1, ensure_ascii=False))
        summaries[agent] = summary
    (out / 'summary.json').write_text(json.dumps(summaries, indent=1, ensure_ascii=False))
    return summaries
