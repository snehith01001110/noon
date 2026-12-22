"""PL4: Noon's task workspaces are Git worktrees, and each agent trusts a worktree
when it trusts the repository's own folder: one "yes" per project (or none, when
the user already runs the agent there), so Noon records no trust itself. This
checks that the installed agents still behave so. Each runs its own terminal
interface in a pseudo-terminal, in a worktree of a fresh repository, with a
private home (CLAUDE_CONFIG_DIR, CODEX_HOME: never the user's settings, no
account, no model request), and the folders are removed after.

`asks_in_worktree(agent, root_trusted)` is whether it asks to trust the folder."""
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


def asks_in_worktree(agent, root_trusted, program=None):
    import shutil
    root = Path(tempfile.mkdtemp(prefix=f'noon-trust-probe-{agent}-')).resolve()
    try:
        repo = root / 'repo'
        repo.mkdir()
        git = lambda *a: subprocess.run(['/usr/bin/git', *a], cwd=repo, check=True, capture_output=True)
        git('init', '-q', '-b', 'main')
        (repo / 'README').write_text('x\n')
        git('add', '.')
        git('-c', 'user.email=probe@example.invalid', '-c', 'user.name=probe', 'commit', '-qm', 'x')
        workspace = root / 'workspaces' / 'task'
        git('worktree', 'add', '-q', '-b', 'atlas/task', str(workspace))
        env = dict(os.environ, TERM='xterm-256color', HOME=str(root))
        for name in ('ANTHROPIC_API_KEY', 'OPENAI_API_KEY', 'CODEX_API_KEY'):
            env.pop(name, None)
        if agent == 'claude':
            config = root / 'config'
            config.mkdir()
            state = {'hasCompletedOnboarding': True, 'theme': 'dark', 'numStartups': 3}
            if root_trusted:
                state['projects'] = {str(repo): {'hasTrustDialogAccepted': True}}
            (config / '.claude.json').write_text(json.dumps(state))
            env.update(CLAUDE_CONFIG_DIR=str(config), DISABLE_AUTOUPDATER='1')
            text = screen([program or 'claude'], workspace, env).lower()
            return 'is this a project you created or one you trust' in text or 'trust this folder' in text or 'trust this repository' in text
        home = root / 'codex-home'
        home.mkdir()
        settings = ('model = "x"\nmodel_provider = "stand-in"\ncheck_for_update_on_startup = false\n'
                    '[model_providers.stand-in]\nname = "stand-in"\nbase_url = "http://127.0.0.1:9/v1"\n'
                    'wire_api = "responses"\nrequires_openai_auth = false\n')
        if root_trusted:
            settings += f'[projects.{json.dumps(str(repo))}]\ntrust_level = "trusted"\n'
        (home / 'config.toml').write_text(settings)
        env.update(CODEX_HOME=str(home))
        # --no-daemon, as Noon starts it: otherwise Codex starts an app-server daemon
        # from this private home that outlives the probe.
        return 'trust this folder?' in screen([program or 'codex', '--no-daemon'], workspace, env).lower()
    finally:
        # Anything still running from this private home (it shouldn't be) is ended
        # before the folder goes.
        found = subprocess.run(['/usr/bin/pgrep', '-f', str(root)], capture_output=True, text=True).stdout.split()
        for pid in found:
            try:
                os.kill(int(pid), 9)
            except (ProcessLookupError, ValueError):
                pass
        shutil.rmtree(root, ignore_errors=True)
