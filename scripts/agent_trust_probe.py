"""PL4: whether the installed agents still honour the way Noon records folder trust.
Each runs its own terminal interface in a pseudo-terminal, in a fresh repository,
with a private home (never the user's settings, no account, no model request):

- Claude Code: with `projects[<folder>].hasTrustDialogAccepted` set in its
  `.claude.json` it starts without "Is this a project you created or one you
  trust?"; without it, it asks.
- Codex: with `-c projects={"<folder>"={trust_level="trusted"}}` it starts without
  "Trust this folder?" and writes nothing to its `config.toml`; without, it asks.

`asks(agent, trusted)` returns (asked, settings_untouched)."""
import fcntl
import json
import os
import pty
import re
import select
import struct
import subprocess
import tempfile
import termios
import time
from pathlib import Path

ANSWERS = [(b']10;?', b'\x1b]10;rgb:ffff/ffff/ffff\x07'), (b']11;?', b'\x1b]11;rgb:0000/0000/0000\x07'),
           (b'[6n', b'\x1b[1;1R'), (b'[?u', b'\x1b[?0u'), (b'[c', b'\x1b[?62;22c')]


def screen(args, cwd, env, seconds=10):
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(cwd)
        os.execvpe(args[0], args, env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', 40, 120, 0, 0))
    out, end = b'', time.time() + seconds
    while time.time() < end:
        ready, _, _ = select.select([fd], [], [], 0.2)
        if ready:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            out += chunk
            for query, answer in ANSWERS:
                if query in chunk:
                    os.write(fd, answer)
    os.kill(pid, 9)
    os.waitpid(pid, 0)
    plain = re.sub(rb'\x1b\[[0-9;?<>=]*[A-Za-z]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)', b' ', out).decode(errors='replace')
    return re.sub(r'\s+', ' ', plain)


def asks(agent, trusted, program=None):
    root = Path(tempfile.mkdtemp(prefix=f'noon-trust-probe-{agent}-')).resolve()
    repo = root / 'repo'
    repo.mkdir()
    subprocess.run(['/usr/bin/git', '-C', str(repo), 'init', '-q'], check=True)
    env = dict(os.environ, TERM='xterm-256color')
    for name in ('ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'CODEX_API_KEY'):
        env.pop(name, None)
    if agent == 'claude':
        config = root / 'config'
        config.mkdir()
        state = {'hasCompletedOnboarding': True, 'theme': 'dark', 'numStartups': 3}
        if trusted:
            state['projects'] = {str(repo): {'hasTrustDialogAccepted': True}}
        (config / '.claude.json').write_text(json.dumps(state))
        before = (config / '.claude.json').read_text()
        env.update(CLAUDE_CONFIG_DIR=str(config), DISABLE_AUTOUPDATER='1')
        text = screen([program or 'claude'], repo, env).lower()
        asked = 'is this a project you created or one you trust' in text or 'trust this folder' in text
        return asked, True if not trusted else json.loads((config / '.claude.json').read_text()).get('projects', {}).get(str(repo), {}).get('hasTrustDialogAccepted') is True
    home = root / 'home'
    home.mkdir()
    settings = ('model = "x"\nmodel_provider = "stand-in"\ncheck_for_update_on_startup = false\n'
                '[model_providers.stand-in]\nname = "stand-in"\nbase_url = "http://127.0.0.1:9/v1"\n'
                'wire_api = "responses"\nrequires_openai_auth = false\n')
    (home / 'config.toml').write_text(settings)
    env.update(CODEX_HOME=str(home))
    args = [program or 'codex']
    if trusted:
        path = json.dumps(str(repo))
        args += ['-c', f'projects={{{path}={{trust_level="trusted"}}}}']
    text = screen(args, repo, env).lower()
    # Codex rewrites its own settings as it starts; what matters is no trust in them.
    return 'trust this folder?' in text, 'trust_level' not in (home / 'config.toml').read_text()
