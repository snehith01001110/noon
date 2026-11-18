"""SK0: what each agent does with a skill named in the first message Noon sends
it (the instructions, its last argument). Each agent runs its own terminal
interface in a pseudo-terminal, as Noon starts it (`claude --session-id … --
<instructions>`, `codex --no-daemon -- <instructions>`), in a worktree of a
fresh repository, with a private home (CLAUDE_CONFIG_DIR, CODEX_HOME: never the
user's settings or account) and the caller's stand-in model on 127.0.0.1. Each
skill's body holds a marker its description doesn't; the skill ran when its
marker (with its arguments, for Claude Code) reaches the model. A message naming
no skill is the control. The folders are removed after.

`skills_in_first_message(agent, stand_in)` -> {skill source: whether it ran}."""
import json
import os
import shutil
import subprocess
import tempfile
import uuid
from pathlib import Path

import agent_trust_probe

MARK = 'NOON-SKILL-MARKER'


def _skill(folder, name, body):
    folder.mkdir(parents=True)
    (folder / 'SKILL.md').write_text(f'---\nname: {name}\ndescription: A check skill.\n---\n{body}\n')


def skills_in_first_message(agent, stand_in, program=None):
    """`stand_in` is the caller's model server class (bodies, server_address set
    by `serve`); for Codex its `requests` is set past the tool call it asks for."""
    import http.server
    import threading
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), stand_in)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    root = Path(tempfile.mkdtemp(prefix=f'noon-skill-probe-{agent}-')).resolve()
    port = server.server_address[1]
    try:
        repo = root / 'repo'
        repo.mkdir()
        git = lambda *a: subprocess.run(['/usr/bin/git', *a], cwd=repo, check=True, capture_output=True)
        git('init', '-q', '-b', 'main')
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(('ANTHROPIC', 'CLAUDE')) and k not in ('OPENAI_API_KEY', 'CODEX_API_KEY', 'AWS_BEARER_TOKEN_BEDROCK')}
        env.update(TERM='xterm-256color', HOME=str(root), NO_PROXY='127.0.0.1,localhost', no_proxy='127.0.0.1,localhost')
        if agent == 'claude':
            config = root / 'config'
            # Committed in the repository (so in the task's worktree), and the user's own.
            sources = {'project': repo / '.claude' / 'skills', 'personal': config / 'skills'}
            for source, folder in sources.items():
                _skill(folder / f'noon-check-{source}', f'noon-check-{source}', f'{MARK}-{source} [$ARGUMENTS]')
            (config / '.claude.json').write_text(json.dumps({
                'hasCompletedOnboarding': True, 'theme': 'dark', 'numStartups': 3,
                'customApiKeyResponses': {'approved': ['stand-in'], 'rejected': []},
                'projects': {str(repo): {'hasTrustDialogAccepted': True}}}))
            env.update(CLAUDE_CONFIG_DIR=str(config), ANTHROPIC_API_KEY='stand-in', ANTHROPIC_BASE_URL=f'http://127.0.0.1:{port}',
                       DISABLE_TELEMETRY='1', DISABLE_AUTOUPDATER='1', CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC='1')
            messages = {source: f'/noon-check-{source} one two' for source in sources}
            ran = lambda text, source: f'{MARK}-{source} [one two]' in text
            command = lambda message: [program or 'claude', '--session-id', str(uuid.uuid4()), '--', message]
        else:
            home = root / 'codex-home'
            sources = {'project': repo / '.agents' / 'skills', 'personal': home / 'skills'}
            for source, folder in sources.items():
                _skill(folder / f'noon-check-{source}', f'noon-check-{source}', f'{MARK}-{source}')
            (home / 'config.toml').write_text(
                f'model = "atlas-check"\nmodel_provider = "atlas-check"\ncheck_for_update_on_startup = false\n'
                f'[model_providers.atlas-check]\nname = "atlas-check"\nbase_url = "http://127.0.0.1:{port}/v1"\n'
                f'wire_api = "responses"\nrequest_max_retries = 0\nstream_max_retries = 0\n'
                f'supports_websockets = false\nrequires_openai_auth = false\n'
                f'[projects.{json.dumps(str(repo))}]\ntrust_level = "trusted"\n')
            env.update(CODEX_HOME=str(home))
            messages = {source: f'Use ${"noon-check-" + source} now' for source in sources}
            ran = lambda text, source: f'{MARK}-{source}' in text
            command = lambda message: [program or 'codex', '--no-daemon', '--', message]
        (repo / 'README').write_text('x\n')
        git('add', '.')
        git('-c', 'user.email=probe@example.invalid', '-c', 'user.name=probe', 'commit', '-qm', 'x')
        workspace = root / 'workspaces' / 'task'
        git('worktree', 'add', '-q', '-b', 'atlas/task', str(workspace))
        result = {}
        for source, message in {**messages, 'control': 'Say hello'}.items():
            stand_in.bodies, stand_in.requests = [], 5
            agent_trust_probe.screen(command(message), workspace, env, seconds=20)
            text = json.dumps(stand_in.bodies)
            # The control fails on any marker at all, arguments or not.
            result[source] = MARK in text if source == 'control' else ran(text, source)
            result[f'{source}_requests'] = len(stand_in.bodies)
        return result
    finally:
        server.shutdown()
        found = subprocess.run(['/usr/bin/pgrep', '-f', str(root)], capture_output=True, text=True).stdout.split()
        for pid in found:
            try:
                os.kill(int(pid), 9)
            except (ProcessLookupError, ValueError):
                pass
        shutil.rmtree(root, ignore_errors=True)
