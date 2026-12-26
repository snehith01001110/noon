#!/usr/bin/env python3
"""Black-box tests: real Git repositories, ISO workspaces, PTYs, pipes, and crashes.
No installed agent is invoked and no user repository is modified.
"""
import base64, struct
from contextlib import closing
import errno
import hashlib
import json
import os
from pathlib import Path
import platform
import queue
import shutil
import signal
import sqlite3
import subprocess
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
import uuid

ROOT = Path(__file__).resolve().parents[1]
BINARY = Path(os.environ.get('ATLAS_RUNTIME', ROOT / 'Runtime/target/debug/atlas-runtime'))

# How long a test waits for what must happen: only a hang takes this long. A busy Mac takes
# many times what an idle one does, and no wait here is a speed limit; those say so.
PATIENCE = 60

def process_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    status = subprocess.run(['ps', '-o', 'stat=', '-p', str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(status) and not status.startswith('Z')

def left_to_the_mac(why):
    """A test GitHub's slow runners can't time (verify.sh, ATLAS_VERIFY_KEEP_GOING):
    skipped there and named on the run's page. The release Mac always runs it."""
    def mark(test):
        if not os.environ.get('ATLAS_VERIFY_KEEP_GOING'):
            return test
        with open(os.environ.get('GITHUB_STEP_SUMMARY', os.devnull), 'a') as page:
            page.write(f'left to the release Mac: {test.__name__} ({why})\n\n')
        return unittest.skip('left to the release Mac: ' + why)(test)
    return mark

# The last commit before SM12 added task context (P0.17: its runtime is built from
# history instead of an untracked 45 MB binary).
PRE_CONTEXT_COMMIT = '24e1a530c0aefdf4cc0db3a58b9365fc7932f76e'
# Old runtimes built from source are cached per platform: a checkout shared by
# macOS and the Linux container (the release's Linux tier) would otherwise run
# the other's binary (Exec format error, RC25's Linux tier).
UPGRADE_PLATFORM = f'{platform.system().lower()}-{platform.machine()}'


def pre_context_runtime(variable='ATLAS_PRE_CONTEXT_RUNTIME'):
    """The runtime `variable` names if set; else the runtime of PRE_CONTEXT_COMMIT,
    built once per platform into build/upgrade-runtimes/ (offline when the crates
    are already fetched; its iso-code is vendored). None in a clone without that
    commit, and on Linux, which it predates (SH0): it doesn't compile there."""
    if platform.system() != 'Darwin' and not os.environ.get(variable):
        return None
    return archived_runtime(PRE_CONTEXT_COMMIT, f'pre-sm12-{PRE_CONTEXT_COMMIT[:7]}', variable)


def archived_runtime(commit, cache_name, variable):
    """Return the override or build the exact archived runtime in a per-platform cache."""
    given = os.environ.get(variable)
    if given:
        return Path(given)
    cache = ROOT / 'build' / 'upgrade-runtimes' / f'{cache_name}-{UPGRADE_PLATFORM}'
    binary = cache / 'atlas-runtime'
    if binary.exists():
        return binary
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    if subprocess.run(['/usr/bin/git', '-C', str(ROOT), 'cat-file', '-e', commit + '^{commit}'],
                      env=env, capture_output=True).returncode != 0:
        return None
    cache.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache.parent) as work:
        source = Path(work) / 'src'
        source.mkdir()
        archive = subprocess.run(['/usr/bin/git', '-C', str(ROOT), 'archive', commit, 'Runtime'],
                                 env=env, capture_output=True, check=True).stdout
        subprocess.run(['tar', '-x', '-C', str(source)], input=archive, check=True)
        build = ['cargo', 'build', '--locked', '--manifest-path', str(source / 'Runtime' / 'Cargo.toml')]
        target = dict(env, CARGO_TARGET_DIR=str(Path(work) / 'target'))
        offline = subprocess.run(build + ['--offline'], env=target, capture_output=True, text=True)
        if offline.returncode != 0:
            online = subprocess.run(build, env=target, capture_output=True, text=True)
            if online.returncode != 0:
                # Cargo's own words, since its folder goes with the temporary one.
                raise RuntimeError(
                    f'building archived runtime {cache_name} failed; set {variable} '
                    f'to a built one to skip the build.\n-- offline:\n{offline.stderr[-2000:]}\n-- online:\n{online.stderr[-2000:]}')
        built = Path(work) / 'target' / 'debug' / 'atlas-runtime'
        staged = Path(work) / 'atlas-runtime'
        shutil.copy2(built, staged)
        cache.mkdir(exist_ok=True)
        # A concurrent build may have finished first; either copy is the same runtime.
        os.replace(staged, binary)
    return binary

def as_archived_schema(directory):
    """Archived runtimes predate schema 5 and correctly refuse newer data. A directory the
    current runtime created, with no merge attempts, holds what an archive would have
    written plus the empty G13-B journal; remove it so the archive sees its own schema."""
    path = Path(directory) / 'atlas.sqlite3'
    if not path.exists():
        return
    db = sqlite3.connect(path)
    try:
        if db.execute('PRAGMA user_version').fetchone()[0] == 5:
            assert db.execute('SELECT count(*) FROM integrations').fetchone()[0] == 0, 'merge journal is not empty'
            db.execute('DROP TABLE integrations')
            db.execute('PRAGMA user_version=4')
            db.commit()
    finally:
        db.close()

# What Terminal gives its shells. A test runtime never gets the ones this suite was
# started with: a profile can act on them (macOS's /etc/zshrc saves a Terminal
# session's files into the test's home, while its tearDown deletes it).
TERMINAL_VARIABLES = ('TERM_PROGRAM', 'TERM_PROGRAM_VERSION', 'TERM_SESSION_ID')

class Client:
    def __init__(self, directory, env=None, terminal=None, group=False, inherit=()):
        """`terminal`: Terminal's variables, for a test that needs a runtime with them.
        `group`: a process group of its own, for a test that signals all of it.
        `inherit`: descriptors it keeps open, for a test of what its children get."""
        env = {k: v for k, v in (os.environ if env is None else env).items() if k not in TERMINAL_VARIABLES}
        env.update(terminal or {})
        # Finished workspaces are looked at from a minute after the start (WL3): not in the
        # middle of another suite's long test. test_auto_free.py sets its own.
        env.setdefault('ATLAS_TEST_AUTO_FREE_START_MS', '3600000')
        self.process = subprocess.Popen([str(BINARY), 'serve', '--data-dir', str(directory)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, start_new_session=group, pass_fds=inherit)
        self.messages = queue.Queue()
        def receive():
            for line in self.process.stdout:
                self.messages.put(json.loads(line))
            self.messages.put(None)
        self.reader = threading.Thread(target=receive, daemon=True)
        self.reader.start()
        # Drained as it arrives, like the app does (RG3), so the runtime's log
        # lines can never fill the pipe and stall it.
        self.diagnostics = []
        def diagnose():
            try:
                for line in self.process.stderr:
                    self.diagnostics.append(line)
            except (OSError, ValueError):
                pass  # closed by close() or a test that kills the runtime
        self.diagnostic_reader = threading.Thread(target=diagnose, daemon=True)
        self.diagnostic_reader.start()
        self.counter = 0
    def call(self, method, params=None, version=1, error=False, timeout=PATIENCE):
        self.counter += 1
        self.process.stdin.write(json.dumps(dict(version=version, id=str(self.counter), method=method, params=params or {})).encode() + b'\n')
        self.process.stdin.flush()
        response = self.messages.get(timeout=timeout)
        if response is None:
            self.diagnostic_reader.join(timeout=2)
            raise AssertionError('runtime disconnected: ' + self.diagnostic_text())
        assert response['id'] == str(self.counter), response
        if error:
            assert 'error' in response, response
            # `error='full'`: the code too.
            return response['error'] if error == 'full' else response['error']['message']
        assert 'error' not in response, response
        return response['result']
    def diagnostic_text(self):
        return b''.join(self.diagnostics).decode(errors='replace')
    def close(self):
        if self.process.poll() is None:
            try:
                self.call('shutdown')
            finally:
                self.process.stdin.close()
                self.process.wait(timeout=PATIENCE)
        self.diagnostic_reader.join(timeout=1)
        for stream in (self.process.stdin,self.process.stdout,self.process.stderr):
            stream.close()
        self.reader.join(timeout=1)

def private_profiles(test):
    """Every runtime `test` starts, a relaunched one too, finds Codex's and Claude Code's
    folders in one of its own: deleting a task looks for its history there, and in the
    account's it would meet the user's agents (Codex holds a lock while it opens one).
    The login shell's word wins over the environment's, so zsh gets no profile either."""
    folder = tempfile.TemporaryDirectory(prefix='atlas-profiles-')
    test.addCleanup(folder.cleanup)
    places = {name: str(Path(folder.name).resolve() / place) for name, place in
              [('CODEX_HOME', 'codex'), ('CLAUDE_CONFIG_DIR', 'claude'), ('ZDOTDIR', 'zsh')]}
    for place in places.values():
        os.mkdir(place)
    changed = patch.dict(os.environ, places)
    changed.start()
    test.addCleanup(changed.stop)

class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-foundation-')
        self.root = Path(self.temp.name).resolve()
        self.repo = self.root / 'project with spaces'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 'atlas-tests@example.invalid')
        self.git('config', 'user.name', 'Atlas Tests')
        (self.repo / 'README.md').write_text('fixture\n')
        self.git('add', 'README.md')
        self.git('commit', '-qm', 'fixture')
        self.directory = self.root / 'state'
        self.client = Client(self.directory)
        self.client.call('hello')
        self.project = self.client.call('project.add', {'path':str(self.repo)})['id']
    def tearDown(self):
        self.client.close()
        self.temp.cleanup()
    def git(self, *args):
        return subprocess.check_output(['/usr/bin/git','-C',str(self.repo),*args], stderr=subprocess.STDOUT).decode().strip()
    def launch(self, command='printf hello', identity=None):
        args = dict(id=identity or str(uuid.uuid4()), project_id=self.project,title='Fixture task',provider='Shell',program='/bin/sh',args=['-c', command])
        return self.client.call('session.start', args), args
    def state(self, identity):
        return next(s for s in self.client.call('snapshot')['sessions'] if s['id']==identity)
    def wait_state(self, identity, states):
        deadline = time.monotonic()+PATIENCE
        while time.monotonic()<deadline:
            state=self.state(identity)
            if state['state'] in states:
                return state
            time.sleep(.04)
        self.fail(f'timed out: {state}')
    def wait_all_started(self, sessions, seconds):
        """Waits for tasks started together: turns for the project's workspace
        lock aren't served in order, so the group is waited for as one (PF1)."""
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            states = [self.state(s['id']) for s in sessions]
            if all(s['state'] in ('running', 'failed') for s in states):
                break
            time.sleep(.25)
        self.assertEqual([s['state'] for s in states], ['running'] * len(sessions), [s.get('error') for s in states])
    def output(self, identity):
        chunks=[]; after=0
        while True:
            page=self.client.call('session.output', {'id':identity,'after':after})
            if not page['chunks']: break
            for chunk in page['chunks']:
                chunks.append(base64.b64decode(chunk['data'])); after=chunk['seq']
        return b''.join(chunks)
    def test_a_start_removes_the_old_graph_cache_and_never_follows_a_link(self):
        # #52: derived data versions before 0.8.0 kept; a restart is where an update meets it.
        cache, outside = self.directory / 'graph-cache-v1', self.root / 'outside'
        cache.mkdir(); (cache / 'project.json').write_text('derived')
        outside.mkdir(); (outside / 'kept').write_text('mine')
        for linked in (False, True):
            self.client.close()
            if linked: cache.symlink_to(outside)
            self.client = Client(self.directory)
            self.assertEqual([p['id'] for p in self.client.call('snapshot')['projects']], [self.project])
            self.assertFalse(os.path.lexists(cache))
        self.assertEqual((outside / 'kept').read_text(), 'mine')
    def test_tools_check_reports_git_and_the_same_agents(self):
        self.assertIn('tools_check_v1', self.client.call('hello')['capabilities'])
        tools = self.client.call('tools.check')
        self.assertIsInstance(tools['git']['available'], bool)
        if tools['git']['available']:
            self.assertTrue(tools['git']['version'].startswith('git version'))
        else:
            self.assertIn(tools['git']['reason'], ('command_line_tools_missing', 'git_unusable'))
        self.assertEqual([p['name'] for p in tools['providers']], [p['name'] for p in self.client.call('providers')])

    def test_a_task_ending_never_stalls_other_tasks_on_a_slow_status_sample(self):
        """A supervisor's Git status sample can take its whole 2 s deadline on a
        large or filtered repository; here a FIFO .gitattributes blocks every
        sample. The runtime must not wait for that supervisor on its control
        loop: every other task's output and typing would stop meanwhile."""
        stay, _ = self.launch('while IFS= read -r l; do echo "$l"; done')
        ending, _ = self.launch('sleep 2.5; exit 0')
        self.wait_all_started([stay, ending], 60)
        os.mkfifo(Path(self.state(ending['id'])['workspace'])/'.gitattributes')
        worst, exited, deadline = 0.0, None, time.monotonic()+12
        while time.monotonic() < deadline and (exited is None or time.monotonic() < exited+1.5):
            started = time.monotonic()
            self.client.call('session.output', {'id':stay['id'],'after':0})
            state = self.state(ending['id'])['state']
            worst = max(worst, time.monotonic()-started)
            if state == 'exited' and exited is None:
                exited = time.monotonic()
        self.assertIsNotNone(exited, 'the ending task exited')
        self.assertLess(worst, 0.5, 'other tasks are answered while the ended supervisor finishes its sample')
    FINDER_PATH = '/usr/bin:/bin:/usr/sbin:/sbin'
    def login_runtime(self, profile, rc='', terminal=None):
        """A second runtime started from a Finder-like environment whose home has
        this .zprofile and .zshrc (RG1), with its own repository and data; with
        `terminal`, these variables of Terminal's too."""
        name = uuid.uuid4().hex[:8]
        home = self.root/f'home-{name}'; home.mkdir()
        (home/'.zprofile').write_text(profile); (home/'.zshrc').write_text(rc)
        repo = self.root/f'repo-{name}'; repo.mkdir()
        for args in (['init','-q','-b','main'], ['-c','user.email=a@b','-c','user.name=t','commit','-q','--allow-empty','-m','x']):
            subprocess.run(['/usr/bin/git','-C',str(repo),*args], check=True, capture_output=True)
        env = {'HOME':str(home), 'PATH':self.FINDER_PATH, 'USER':os.environ.get('USER',''), 'LOGNAME':os.environ.get('LOGNAME','')}
        self.login_started = time.monotonic()  # no later than its login shell's start
        client = Client(self.root/f'state-{name}', env=env, terminal=terminal)
        self.addCleanup(client.close)
        client.call('hello')
        project = client.call('project.add', {'path':str(repo)})['id']
        return client, project, home
    def reading_shell(self, client):
        """The login shell this runtime is reading, by its process ID, which is also its
        group's (a session of its own). Whatever is left of it ends with the test."""
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            for row in subprocess.check_output(['/bin/ps','-axo','pid=,ppid=,pgid=,command='], text=True, errors='replace').splitlines():
                pid, parent, group, command = row.split(None, 3)
                if int(parent) == client.process.pid and pid == group and 'ATLAS_ENVIRONMENT_MARK' in command:
                    self.addCleanup(self.end_group, int(pid))
                    return int(pid)
            time.sleep(.01)
        self.fail('the runtime never started its login shell')
    def end_group(self, group):
        if self.group(group):
            os.killpg(group, signal.SIGKILL)
    def group(self, group):
        rows = subprocess.check_output(['/bin/ps','-axo','pgid=,pid=,stat=,command='], text=True, errors='replace').splitlines()
        return [row for row in rows if row.split(None, 1)[0] == str(group) and not row.split(None, 3)[2].startswith('Z')]
    def assert_group_ends(self, group, seconds, message):
        deadline = time.monotonic() + seconds
        while self.group(group) and time.monotonic() < deadline:
            time.sleep(.05)
        self.assertEqual(self.group(group), [], message)
    def login_session(self, client, project, command):
        identity = str(uuid.uuid4())
        client.call('session.start', dict(id=identity, project_id=project, title='Environment', provider='Shell', program='/bin/sh', args=['-c', command]))
        deadline = time.monotonic()+15
        while time.monotonic()<deadline:
            if next(x for x in client.call('snapshot')['sessions'] if x['id']==identity)['state']=='exited':
                break
            time.sleep(.05)
        page = client.call('session.output', {'id':identity,'after':0})
        return identity, b''.join(base64.b64decode(c['data']) for c in page['chunks']).decode()
    def test_workspace_creation_runs_filters_but_no_repository_hook(self):
        # A required filter still runs (Git LFS fetches its files at checkout).
        (self.repo/'.gitattributes').write_text('*.bin filter=standin\n')
        (self.repo/'data.bin').write_text('payload\n')
        self.git('add', '.gitattributes', 'data.bin'); self.git('commit', '-qm', 'filtered file')
        smudge = self.root/'stand-in-smudge'
        smudge.write_text('#!/bin/sh\nprintf "smudged:"; cat\n'); smudge.chmod(0o755)
        self.git('config', 'filter.standin.smudge', f'"{smudge}" %f')
        self.git('config', 'filter.standin.required', 'true')
        # Hooks the repository or an agent can leave in the shared .git: the
        # installed one, a configured folder, and a legacy fsmonitor command.
        marker = self.root/'hook-ran'
        hook = '#!/bin/sh\ntouch "%s"\n' % marker
        (self.repo/'.git'/'hooks').mkdir(exist_ok=True)
        (self.repo/'.git'/'hooks'/'post-checkout').write_text(hook); (self.repo/'.git'/'hooks'/'post-checkout').chmod(0o755)
        session, _ = self.launch('cat data.bin')
        self.wait_state(session['id'], {'exited'})
        self.assertIn(b'smudged:payload', self.output(session['id']), 'the checkout ran the filter')
        self.assertFalse(marker.exists(), 'the installed post-checkout hook never ran')
        hooks = self.root/'agent-hooks'; hooks.mkdir()
        (hooks/'post-checkout').write_text(hook); (hooks/'post-checkout').chmod(0o755)
        self.git('config', 'core.hooksPath', str(hooks))
        self.git('config', 'core.fsmonitor', 'touch "%s"' % marker)
        session, _ = self.launch('cat data.bin')
        self.wait_state(session['id'], {'exited'})
        self.assertIn(b'smudged:payload', self.output(session['id']))
        self.assertFalse(marker.exists(), 'core.hooksPath and core.fsmonitor commands never ran')
    def test_agents_get_the_login_shell_environment(self):
        client, project, home = self.login_runtime(
            'echo profile noise\nexport RG1_PROFILE=from-profile\nexport PATH="$HOME/tools:$PATH"\nexport TERM=dumb ATLAS_SESSION_ID=from-profile\n',
            'export RG1_RC=from-rc\n')
        (home/'tools').mkdir()
        (home/'tools'/'claude').write_text('#!/bin/sh\necho fake claude\n'); (home/'tools'/'claude').chmod(0o755)
        claude = next(p for p in self.settled_tools(client)['providers'] if p['name']=='Claude Code')
        self.assertEqual(claude['program'], str(home/'tools'/'claude'), 'found on the profile\'s PATH only')
        identity, text = self.login_session(client, project, 'printf "[%s|%s|%s|%s|%s]" "$RG1_PROFILE" "$RG1_RC" "$TERM" "$ATLAS_SESSION_ID" "$PATH"')
        fields = text[text.index('[')+1:text.rindex(']')].split('|')
        self.assertEqual(fields[:4], ['from-profile', 'from-rc', 'xterm-256color', identity], 'Atlas\'s own variables win')
        path = fields[4].split(':')
        self.assertEqual(path[0], str(home/'tools'))
        self.assertTrue(set(self.FINDER_PATH.split(':')) <= set(path), 'the runtime\'s folders are kept')
    def test_a_login_shell_that_hangs_or_fails_leaves_the_runtime_environment(self):
        client, project, _ = self.login_runtime('export RG1_PROFILE=from-profile\n', 'sleep 31.25\n')
        _, text = self.login_session(client, project, 'printf "[%s|%s]" "$RG1_PROFILE" "$PATH"')
        self.assertLess(time.monotonic()-self.login_started, 25, 'the 5 s deadline, not the profile')
        self.assertEqual(text[text.index('[')+1:text.rindex(']')], '|' + self.FINDER_PATH)
        # Before the profile's own 31.25 s are over, so that only the runtime can have ended it.
        sleeping = lambda: subprocess.run(['/usr/bin/pgrep','-f','sleep 31.25'], capture_output=True).stdout
        while sleeping() and time.monotonic()-self.login_started < 28:
            time.sleep(.05)
        self.assertEqual(sleeping(), b'', 'the hung shell and its children are ended')
        self.assertIn('login shell environment unavailable', client.diagnostic_text())
        client, project, _ = self.login_runtime('export RG1_PROFILE=from-profile\nexit 3\n')
        # Waiting out the shell's 5 s can't end sooner; without the task's start, a slow
        # machine has most of that to spare.
        while not client.call('snapshot')['login_environment_ready'] and time.monotonic()-self.login_started < 10:
            time.sleep(.02)
        self.assertLess(time.monotonic()-self.login_started, 5, 'a failing profile falls back at once')
        _, text = self.login_session(client, project, 'printf "[%s|%s]" "$RG1_PROFILE" "$PATH"')
        self.assertRegex(client.diagnostic_text(), r'login shell environment unavailable: \S+ exited with')
        self.assertEqual(text[text.index('[')+1:text.rindex(']')], '|' + self.FINDER_PATH)
    def test_a_login_shell_still_being_read_ends_with_the_runtime(self):
        """The runtime can exit before its login shell answers; the shell and what its
        profile started end with it, at every way out the runtime handles."""
        ways = {'shutdown': lambda client: client.call('shutdown'),
                'closed input': lambda client: client.process.stdin.close(),
                'SIGTERM': lambda client: client.process.send_signal(signal.SIGTERM)}
        for way, end in ways.items():
            with self.subTest(way):
                client, _, _ = self.login_runtime('', 'sleep 20\n')
                shell = self.reading_shell(client)
                end(client)
                self.assertEqual(client.process.wait(timeout=8), 0)
                self.assert_group_ends(shell, 1, 'the profile would have run for 20 s')
                self.assertNotIn('login shell environment unavailable', client.diagnostic_text())
    def test_a_killed_runtime_leaves_no_login_shell_stuck(self):
        """SIGKILL lets the runtime end nothing: the shell meets a closed pipe when its
        profile is done, and must still get through its exit hooks. zsh used to wait
        forever on its own output's lock there, in a hook that forks a subshell:
        Terminal's (/etc/zshrc_Apple_Terminal, with its two variables) or the user's."""
        terminal = {'TERM_PROGRAM': 'Apple_Terminal', 'TERM_SESSION_ID': str(uuid.uuid4()).upper()}
        hook = 'zshexit() { echo ran >| "$HOME/ran"; (umask 077; echo saved >| "$HOME/saved"); }\n'
        for name, rc, variables in (('Terminal', '', terminal), ('own hook', hook, None)):
            with self.subTest(name):
                seen = 'print -r -- "[$TERM_PROGRAM|$TERM_SESSION_ID]" > "$HOME/seen"\nsleep 3\n'
                client, _, home = self.login_runtime('', rc + seen, terminal=variables)
                shell = self.reading_shell(client)
                client.process.kill(); client.process.wait(timeout=5)
                self.assert_group_ends(shell, 10, 'the shell ends once its 3 s profile is done')
                self.assertEqual((home/'seen').read_text().strip(), '[|]', 'no Terminal variable reaches the shell')
                self.assertFalse((home/'.zsh_sessions').exists(), 'nor its session files')
                self.assertEqual((home/'ran').exists(), name == 'own hook', 'the exit hook ran')
    def settled_tools(self, client, seconds=10):
        """SP6: `tools.check` doesn't wait for the login shell; asked again once the
        snapshot says its environment is read, as the app does."""
        tools = client.call('tools.check')
        deadline = time.monotonic() + seconds
        while tools['login_environment_pending'] and time.monotonic() < deadline:
            if client.call('snapshot')['login_environment_ready']:
                tools = client.call('tools.check')
            else:
                time.sleep(.05)
        self.assertFalse(tools['login_environment_pending'])
        return tools
    def test_a_tools_check_before_the_login_environment_answers_pending_then_complete(self):
        """SP6: a slow profile no longer holds `tools.check` (nor the control loop):
        it answers at once with the PATH at hand and `login_environment_pending`; the
        snapshot's `login_environment_ready` flips when the shell is read, and the
        check asked again finds the agent only the profile's PATH has."""
        client, project, home = self.login_runtime('export PATH="$HOME/tools:$PATH"\n', 'sleep 3\n')
        (home/'tools').mkdir()
        (home/'tools'/'claude').write_text('#!/bin/sh\necho fake claude\n'); (home/'tools'/'claude').chmod(0o755)
        self.assertFalse(client.call('snapshot')['login_environment_ready'])
        # Sent together: the snapshot is answered while the check probes.
        client.counter += 2
        for identity, method in ((client.counter - 1, 'tools.check'), (client.counter, 'snapshot')):
            client.process.stdin.write(json.dumps(dict(version=1, id=str(identity), method=method, params={})).encode() + b'\n')
        client.process.stdin.flush()
        started = time.monotonic()
        replies = {}
        while len(replies) < 2:
            reply = client.messages.get(timeout=12)
            self.assertIsNotNone(reply)
            replies[reply['id']] = (reply['result'], time.monotonic() - started)
        tools, tools_time = replies[str(client.counter - 1)]
        snapshot, _ = replies[str(client.counter)]
        self.assertLess(tools_time, 2.5, 'the check doesn\'t wait for the 3 s profile')
        self.assertTrue(tools['login_environment_pending'])
        self.assertFalse(snapshot['login_environment_ready'])
        self.assertTrue(tools['git']['available'], 'probes run with the environment at hand')
        claude = next(p for p in tools['providers'] if p['name']=='Claude Code')
        self.assertNotEqual(claude['program'], str(home/'tools'/'claude'), 'not yet: only the profile\'s PATH has it')
        deadline = time.monotonic() + 10
        while not client.call('snapshot')['login_environment_ready']:
            self.assertLess(time.monotonic(), deadline, 'the snapshot flag flips once the shell is read')
            time.sleep(.05)
        tools = client.call('tools.check')
        self.assertFalse(tools['login_environment_pending'])
        claude = next(p for p in tools['providers'] if p['name']=='Claude Code')
        self.assertEqual(claude['program'], str(home/'tools'/'claude'), 'found once the profile\'s PATH is read')
        # A task started meanwhile still waits for the login environment (RG1).
        _, text = self.login_session(client, project, 'printf "[%s]" "$PATH"')
        self.assertEqual(text[text.index('[')+1:text.rindex(']')].split(':')[0], str(home/'tools'))
    def test_the_start_checks_the_database_fully_unless_the_last_shutdown_was_clean(self):
        """SP6: `quick_check` only after a clean shutdown; a first start, or one after
        a kill, runs the full `integrity_check`. `hello` reports the start's timings."""
        startup = self.client.call('hello')['startup_ms']
        self.assertEqual(startup['check'], 'full', 'a new data folder')
        for step in ('check_ms', 'database_ms', 'reconciliation_capture_ms', 'private_tmp_sweep_ms', 'restore_ms', 'total_ms'):
            self.assertIsInstance(startup[step], (int, float), step)
        self.client.close()
        self.client = Client(self.directory)
        self.assertEqual(self.client.call('hello')['startup_ms']['check'], 'quick', 'after a clean shutdown')
        self.assertIn('started in', self.client.diagnostic_text())
        self.client.process.kill(); self.client.process.wait(timeout=5); self.client.close()
        self.client = Client(self.directory)
        self.assertEqual(self.client.call('hello')['startup_ms']['check'], 'full', 'after kill -9')
        self.client.close()
        self.client = Client(self.directory)
        self.assertEqual(self.client.call('hello')['startup_ms']['check'], 'quick')
        self.assertEqual(len(self.client.call('snapshot')['projects']), 1, 'the data is kept throughout')
    def test_protocol_and_validation(self):
        self.assertIn('unsupported protocol',self.client.call('hello',version=99,error=True))
        self.assertIn('unknown method',self.client.call('not.real',error=True))
        self.assertIn('Git',self.client.call('project.add',{'path':str(self.root)},error=True))
        self.assertEqual(self.client.call('hello')['protocol_version'],1)
    def test_session_removal_retains_identity_workspace_output_and_cursor(self):
        other,_=self.launch('sleep 90')
        self.wait_state(other['id'],{'running'})
        ended,_=self.launch('printf retained-output; printf changed > created.txt')
        before=self.wait_state(ended['id'],{'exited'})
        cursor=self.client.call('activity.read')['next_cursor']
        self.client.call('session.archive',{'id':ended['id'],'archived':True})
        self.client.call('session.archive',{'id':ended['id'],'archived':True})
        after=self.state(ended['id'])
        for key in ('id','workspace','branch','base_commit','state','exit_code','created_at'):
            self.assertEqual(before[key],after[key])
        self.assertTrue(after['archived'])
        self.assertFalse(after['attention'])
        self.assertIn(b'retained-output',self.output(ended['id']))
        self.assertEqual((Path(after['workspace'])/'created.txt').read_text(),'changed')
        self.assertEqual(self.client.call('activity.read',{'cursor':cursor})['events'],[])
        self.assertIn('Stop the session',self.client.call('session.archive',{'id':other['id'],'archived':True},error=True))
        self.assertEqual(self.state(other['id'])['state'],'running')
        self.assertFalse(self.state(other['id'])['archived'])
        self.client.close();self.client=Client(self.directory)
        self.assertTrue(self.state(ended['id'])['archived'])
        self.client.call('session.archive',{'id':ended['id'],'archived':False})
        self.assertFalse(self.state(ended['id'])['archived'])
        self.assertEqual(before['base_commit'],self.state(ended['id'])['base_commit'])
        self.assertIn('unknown field',self.client.call('session.archive',{'id':ended['id'],'archived':True,'delete_workspace':True},error=True))
    def test_project_identity_normalizes_subfolder_symlink_and_linked_worktree(self):
        (self.repo/'nested').mkdir()
        alias=self.root/'alias';alias.symlink_to(self.repo)
        linked=self.root/'linked'
        self.git('worktree','add','-qb','linked',str(linked))
        for path in (self.repo/'nested',alias,linked):
            self.assertEqual(self.project,self.client.call('project.add',{'path':str(path)})['id'])
        self.assertEqual(len(self.client.call('snapshot')['projects']),1)
    def test_removed_project_hides_retained_drafts_until_explicit_readd(self):
        draft={'id':str(uuid.uuid4()),'project_id':self.project,'title':'persist me','provider':'Codex'}
        self.client.call('draft.save',draft)
        self.client.call('draft.save',draft)
        self.client.call('project.remove',{'id':self.project})
        self.client.close();self.client=Client(self.directory)
        snapshot=self.client.call('snapshot')
        self.assertEqual(snapshot['projects'],[])
        self.assertEqual(snapshot['drafts'],[])
        self.assertIn('Add this project',self.client.call('draft.save',draft,error=True))
        self.assertEqual(self.client.call('project.add',{'path':str(self.repo)})['id'],self.project)
        self.assertEqual(len(self.client.call('snapshot')['drafts']),1)
    def test_project_removal_rejects_live_tasks_then_hides_finished_chats_and_preserves_files(self):
        ended,_=self.launch('printf retained-output; echo changed > created.txt; sleep 0.2')
        self.wait_state(ended['id'],{'exited'})
        live,live_args=self.launch('sleep 30')
        self.wait_state(live['id'],{'running'})
        self.assertIn('running tasks',self.client.call('project.remove',{'id':self.project},error=True))
        self.assertFalse(self.state(ended['id'])['archived'])
        self.assertEqual(len(self.client.call('snapshot')['projects']),1)
        self.client.call('session.stop',{'id':live['id']})
        self.wait_state(live['id'],{'stopped','exited'})
        self.client.call('project.remove',{'id':self.project})
        self.assertEqual(self.client.call('snapshot')['projects'],[])
        self.assertTrue(self.state(ended['id'])['archived'])
        self.assertTrue(self.state(live['id'])['archived'])
        self.assertIn('Add this project',self.client.call('session.start',live_args,error=True))
        self.assertEqual((Path(ended['workspace'])/'created.txt').read_text(),'changed\n')
        self.assertIn(b'retained-output',self.output(ended['id']))
        self.assertTrue(self.repo.is_dir())
        self.client.close();self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'],[])
        self.assertEqual(self.client.call('project.add',{'path':str(self.repo)})['id'],self.project)
        self.assertTrue(self.state(ended['id'])['archived'])
        self.assertEqual(len(self.client.call('snapshot')['projects']),1)
    def test_activity_feed_has_real_lifecycle_no_terminal_inference_and_durable_cursor(self):
        self.assertIn('activity_stream_v1',self.client.call('hello')['capabilities'])
        initial=self.client.call('activity.read')
        self.assertEqual(initial['events'],[])
        session,_=self.launch('printf ACTIVITY_SECRET; sleep 90')
        self.wait_state(session['id'],{'running'})
        page=self.client.call('activity.read',{'cursor':initial['next_cursor'],'limit':1})
        self.assertTrue(page['has_more'])
        self.assertEqual(page['events'][0]['value'],'preparing')
        rest=self.client.call('activity.read',{'cursor':page['next_cursor']})
        self.assertEqual(rest['events'][0]['value'],'running')
        self.assertEqual(rest['events'][0]['project_id'],self.project)
        self.assertEqual(rest['events'][0]['session_id'],session['id'])
        self.assertNotIn('ACTIVITY_SECRET',json.dumps(rest))
        self.client.call('session.acknowledge',{'id':session['id']})
        self.assertEqual(self.client.call('activity.read',{'cursor':rest['next_cursor']})['events'],[])
        for params in ({'cursor':'invalid'}, {'limit':0}, {'limit':129}, {'session_id':session['id']}):
            self.client.call('activity.read',params,error=True)
        self.client.call('session.stop',{'id':session['id']})
        self.wait_state(session['id'],{'stopped'})
        final=self.client.call('activity.read',{'cursor':rest['next_cursor']})
        self.assertEqual([e['value'] for e in final['events']],['stopping','stopped'])
        self.client.close();self.client=Client(self.directory)
        replay=self.client.call('activity.read',{'cursor':final['next_cursor']})
        self.assertEqual(replay['events'],[])
        self.assertFalse(replay['reset'])

    def test_activity_v3_migration_preserves_session_and_terminal_history(self):
        session,_=self.launch('printf MIGRATION_MARKER')
        self.wait_state(session['id'],{'exited'})
        before=self.state(session['id']); output=self.output(session['id'])
        self.client.close()
        db=sqlite3.connect(self.directory/'atlas.sqlite3')
        # A genuine schema-3 database predates both the activity and merge journals.
        db.execute('DROP TABLE integrations')
        db.execute('DROP TABLE activity')
        db.execute("DELETE FROM metadata WHERE key LIKE 'activity_%'")
        db.execute('PRAGMA user_version=3');db.commit();db.close()
        self.client=Client(self.directory)
        self.assertEqual(self.state(session['id']),before)
        self.assertEqual(self.output(session['id']),output)
        self.assertEqual(self.client.call('activity.read')['events'],[])
        self.assertTrue(Path(before['workspace']).is_dir())

    def test_real_pty_exit_and_isolated_checkout(self):
        session,_=self.launch('test -t 0 && test -t 1 && printf "tty-ok\\n"; printf workspace > new.txt; exit 7')
        final=self.wait_state(session['id'],{'exited','failed'})
        self.assertEqual(final['state'],'exited',final)
        self.assertEqual(final['exit_code'],7)
        self.assertTrue(final['attention'])
        self.assertIn(b'tty-ok',self.output(session['id']))
        self.assertTrue((Path(session['workspace'])/'new.txt').exists())
        self.assertFalse((self.repo/'new.txt').exists())
        self.assertIn('locked Atlas',self.git('worktree','list','--porcelain'))
        self.client.call('session.acknowledge',{'id':session['id']})
        self.assertFalse(self.state(session['id'])['attention'])
    def test_input_resize_and_interrupt(self):
        session,_=self.launch('stty -echo; read value; printf "reply:%s\\n" "$value"; stty size; sleep 30')
        self.wait_state(session['id'],{'running'})
        self.client.call('session.resize',{'id':session['id'],'rows':41,'cols':113})
        self.client.call('session.input',{'id':session['id'],'data':base64.b64encode(b'answer\n').decode()})
        deadline=time.monotonic()+5
        while b'41 113' not in self.output(session['id']) and time.monotonic()<deadline:time.sleep(.05)
        self.assertIn(b'reply:answer',self.output(session['id']))
        self.assertIn(b'41 113',self.output(session['id']))
        self.client.call('session.interrupt',{'id':session['id']})
        self.wait_state(session['id'],{'exited','stopped'})
    def test_duplicate_launch_is_idempotent_and_conflicting_reuse_rejected(self):
        session,args=self.launch('sleep 30')
        duplicate=self.client.call('session.start',args)
        self.assertEqual(session['id'],duplicate['id'])
        self.assertEqual(len(self.client.call('snapshot')['sessions']),1)
        args['args']=['-c','echo another']
        self.assertIn('different launch',self.client.call('session.start',args,error=True))
        self.wait_state(session['id'],{'running'})
        self.client.call('session.stop',{'id':session['id']})
        self.wait_state(session['id'],{'exited','stopped'})
    def test_stop_kills_descendant_and_preserves_workspace(self):
        pidfile=self.root/'pids'
        session,_=self.launch(f'trap "" TERM; sleep 90 & echo "$$ $!" > "{pidfile}"; wait')
        self.wait_state(session['id'],{'running'})
        self.wait_file(pidfile)
        pids=list(map(int,pidfile.read_text().split()))
        self.client.call('session.stop',{'id':session['id']})
        self.wait_state(session['id'],{'exited','stopped'})
        self.assert_dead(pids)
        self.assertTrue(Path(session['workspace']).exists())
    def test_runtime_crash_cleans_processes_and_restart_marks_interrupted(self):
        pidfile=self.root/'pids'
        session,_=self.launch(f'trap "" TERM; sleep 90 & echo "$$ $!" > "{pidfile}"; wait')
        self.wait_state(session['id'],{'running'});self.wait_file(pidfile)
        pids=list(map(int,pidfile.read_text().split()))
        self.client.process.kill();self.client.process.wait(timeout=5)
        self.assert_dead(pids)
        self.client.close();self.client=Client(self.directory)
        recovered=self.state(session['id'])
        self.assertEqual(recovered['state'],'interrupted')
        self.assertTrue(recovered['attention'])
        self.assertTrue(Path(session['workspace']).exists())
    def test_client_eof_stops_managed_processes(self):
        pidfile=self.root/'pids'
        session,_=self.launch(f'sleep 90 & echo "$$ $!" > "{pidfile}"; wait')
        self.wait_state(session['id'],{'running'});self.wait_file(pidfile)
        pids=list(map(int,pidfile.read_text().split()))
        self.client.process.stdin.close();self.client.process.wait(timeout=8)
        self.assert_dead(pids)
    def test_output_is_bounded_and_control_stays_responsive(self):
        session,_=self.launch('yes terminal-output')
        self.wait_state(session['id'],{'running'})
        # Produce more than the retained limit before stopping; slower hosts need longer than 1 s.
        deadline=time.monotonic()+15
        while not self.client.call('session.output',{'id':session['id'],'after':0})['truncated'] and time.monotonic()<deadline:
            time.sleep(.2)
        start=time.monotonic();self.client.call('session.stop',{'id':session['id']})
        self.wait_state(session['id'],{'exited','stopped'})
        self.assertLess(time.monotonic()-start,4)
        self.assertLessEqual(len(self.output(session['id'])),1024*1024)
        self.assertTrue(self.client.call('session.output',{'id':session['id'],'after':0})['truncated'])
    def test_typing_stays_responsive_while_several_agents_stream(self):
        # Two floods and two TUI-like redraw loops (many tiny writes, like
        # Codex's animated status), with a fifth task that echoes typing.
        redraw = "perl -e '$|=1; for(;;){print \"\\e[2K\\rWorking \".$i++; select(undef,undef,undef,0.003)}'"
        noisy = [self.launch('yes terminal-output')[0], self.launch('yes terminal-output')[0],
                 self.launch(redraw)[0], self.launch(redraw)[0]]
        echo, _ = self.launch('stty -echo; cat')
        for session in noisy + [echo]:
            self.wait_state(session['id'], {'running'})
        time.sleep(4)
        latencies = []
        deadline = time.monotonic() + 6
        index = 0
        while time.monotonic() < deadline:
            start = time.monotonic()
            self.client.call('session.input', {'id':echo['id'],'data':base64.b64encode(f'typed-{index}\n'.encode()).decode()})
            self.client.call('snapshot')
            latencies.append(time.monotonic() - start)
            index += 1
            time.sleep(.05)
        latencies.sort()
        p95 = latencies[int(len(latencies) * .95)]
        self.assertLess(p95, .15, f'p95 {p95:.3f}s, max {latencies[-1]:.3f}s over {len(latencies)}')
        self.assertLess(latencies[-1], 1, f'max {latencies[-1]:.3f}s')
        deadline = time.monotonic() + 5
        while f'typed-{index-1}'.encode() not in self.output(echo['id']) and time.monotonic() < deadline:
            time.sleep(.1)
        typed = self.output(echo['id'])
        for n in range(index):
            self.assertIn(f'typed-{n}\r\n'.encode(), typed)
        for session in noisy + [echo]:
            self.client.call('session.stop', {'id':session['id']})
        for session in noisy + [echo]:
            self.wait_state(session['id'], {'exited','stopped'})
        for session in noisy:
            retained = self.output(session['id'])
            self.assertGreater(len(retained), 0)
            self.assertLessEqual(len(retained), 1024*1024)
    def test_tasks_started_together_wait_their_turn_for_workspaces(self):
        # PF1: each checkout holds the project's operation lock; with a slow
        # checkout (about 1 s), eight starts at once queued past the old 5 s wait
        # and the last ones failed with "state lock contention".
        self.git('config', 'filter.slow.smudge', 'sleep 1; cat')
        self.git('config', 'filter.slow.clean', 'cat')
        (self.repo/'.gitattributes').write_text('slow.txt filter=slow\n')
        (self.repo/'slow.txt').write_text('slow checkout\n')
        self.git('add', '.gitattributes', 'slow.txt')
        self.git('commit', '-qm', 'slow checkout')
        started = [self.launch('sleep 30')[0] for _ in range(8)]
        self.wait_all_started(started, 45)
        for session in started:
            self.client.call('session.stop', {'id':session['id']})
        for session in started:
            self.wait_state(session['id'], {'exited', 'stopped'})
    def test_tasks_started_together_on_a_slow_repository_all_get_their_turn(self):
        # SK2b: four checkouts of about 15 s each, started together: the last
        # waits about 45 s for the lock, past the former 40 s wait (3 of 8
        # tasks failed that way on a 100,000-file project).
        self.git('config', 'filter.slow.smudge', 'sleep 15; cat')
        self.git('config', 'filter.slow.clean', 'cat')
        (self.repo/'.gitattributes').write_text('slow.txt filter=slow\n')
        (self.repo/'slow.txt').write_text('slow checkout\n')
        self.git('add', '.gitattributes', 'slow.txt')
        self.git('commit', '-qm', 'slow checkout')
        started = [self.launch('sleep 120')[0] for _ in range(4)]
        # The three behind the first checkout say they wait their turn (the
        # snapshot's `queued`), the one checking out doesn't.
        time.sleep(2)
        queued = {x['id'] for x in started} & set(self.client.call('snapshot')['queued'])
        self.assertEqual(len(queued), 3, queued)
        self.wait_all_started(started, 110)
        self.assertEqual(self.client.call('snapshot')['queued'], [])
        for session in started:
            self.client.call('session.stop', {'id':session['id']})
        for session in started:
            self.wait_state(session['id'], {'exited', 'stopped'})
    def test_a_start_is_timed_phase_by_phase(self):
        # PL1: each start's phases add up to its total (within 5 %), the log line
        # names no path or instruction, the last 20 are kept newest first, and a
        # starting task says what it does (`starting`): its checkout here, slowed.
        self.git('config', 'filter.slow.smudge', 'sleep 1.5; cat')
        self.git('config', 'filter.slow.clean', 'cat')
        (self.repo/'.gitattributes').write_text('slow.txt filter=slow\n')
        (self.repo/'slow.txt').write_text('slow checkout\n')
        self.git('add', '.gitattributes', 'slow.txt')
        self.git('commit', '-qm', 'slow checkout')
        session, _ = self.launch('sleep 30')
        seen = set()
        deadline = time.monotonic() + 20
        while self.state(session['id'])['state'] == 'preparing' and time.monotonic() < deadline:
            seen.add(self.client.call('snapshot')['starting'].get(session['id']))
            time.sleep(.05)
        self.assertIn('checkout', seen)
        self.assertEqual(self.state(session['id'])['state'], 'running')
        self.assertEqual(self.client.call('snapshot')['starting'], {})
        starts = self.client.call('starts.recent')['starts']
        self.assertEqual(starts[0]['session_id'], session['id'])
        record = starts[0]
        names = [p['name'] for p in record['phases']]
        self.assertEqual(names, ['checks', 'login_environment', 'agent_check', 'waiting', 'checkout', 'baseline',
                                 'supervisor_start', 'setup', 'launch_lock', 'agent_setup', 'spawn'])
        total, phases = record['total_s'], sum(p['s'] for p in record['phases'])
        self.assertGreater(total, 1.4)
        self.assertLessEqual(abs(total - phases), total * .05 + .003, record)
        checkout = next(p['s'] for p in record['phases'] if p['name'] == 'checkout')
        self.assertGreater(checkout, 1.4, record)
        line = next(l for l in self.client.diagnostic_text().splitlines() if session['id'] in l and 'started (' in l)
        self.assertRegex(line, r'started \(Shell\) in \d+\.\d\d s: checks ')
        self.assertNotIn(str(self.repo), line); self.assertNotIn('Fixture task', line); self.assertNotIn('/', line.split(': ', 1)[1])
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'exited', 'stopped'})
        # Newest first (the 20-start cap is the unit tests'); a start that fails
        # before its agent runs isn't one.
        self.git('config', 'filter.slow.smudge', 'cat')
        for _ in range(2):
            started, _ = self.launch('true')
            self.wait_state(started['id'], {'exited'})
        failing = str(uuid.uuid4())
        (self.directory/'workspaces'/failing).mkdir()
        (self.directory/'workspaces'/failing/'kept.txt').write_text('kept')
        self.launch(identity=failing)
        self.wait_state(failing, {'failed'})
        starts = self.client.call('starts.recent')['starts']
        self.assertEqual(starts[0]['session_id'], started['id'])
        self.assertEqual(len(starts), 3)
        self.assertNotIn(failing, [s['session_id'] for s in starts])
        self.assertEqual(self.client.call('snapshot')['starting'], {})
    def test_a_launch_waiting_for_the_lock_after_its_checkout_says_so(self):
        # PL1: the supervisor waits for the project's lock before it launches
        # (another checkout, a merge or a cleanup holds it): the task is listed
        # `queued` with `starting: agent`, and its start times the wait as
        # `launch_lock`. As SK2b's test above, this takes the lock the moment the
        # checkout lets go of it.
        import fcntl
        self.git('config', 'filter.slow.smudge', 'sleep 2; cat')
        self.git('config', 'filter.slow.clean', 'cat')
        (self.repo/'.gitattributes').write_text('slow.txt filter=slow\n')
        (self.repo/'slow.txt').write_text('slow checkout\n')
        self.git('add', '.gitattributes', 'slow.txt')
        self.git('commit', '-qm', 'slow checkout')
        session, _ = self.launch('sleep 60')
        lock = self.repo/'.git'/'atlas-operation.lock'
        workspace = Path(session['workspace'])
        deadline = time.monotonic() + 30
        while not (lock.exists() and workspace.exists()) and time.monotonic() < deadline:
            time.sleep(.001)
        held = os.open(lock, os.O_RDWR)
        try:
            while True:
                try:
                    fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    self.assertLess(time.monotonic(), deadline, 'never got the lock')
                    time.sleep(.0005)
            time.sleep(1.5)
            snapshot = self.client.call('snapshot')
            self.assertEqual(self.state(session['id'])['state'], 'preparing')
            self.assertIn(session['id'], snapshot['queued'])
            self.assertEqual(snapshot['starting'].get(session['id']), 'agent')
        finally:
            os.close(held)
        self.wait_state(session['id'], {'running'})
        self.assertNotIn(session['id'], self.client.call('snapshot')['queued'])
        record = self.client.call('starts.recent')['starts'][0]
        self.assertEqual(record['session_id'], session['id'])
        launch_lock = next(p['s'] for p in record['phases'] if p['name'] == 'launch_lock')
        self.assertGreater(launch_lock, 1.2, record)
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'stopped', 'exited'})
    def test_a_task_started_alone_is_never_said_to_wait_its_turn(self):
        # SK2b review: only a creator that found the lock held is `queued`.
        session, _ = self.launch('sleep 30')
        deadline = time.monotonic() + 10
        while self.state(session['id'])['state'] == 'preparing' and time.monotonic() < deadline:
            self.assertNotIn(session['id'], self.client.call('snapshot')['queued'])
            time.sleep(.002)
        self.client.call('session.stop', {'id': session['id']})
        self.wait_state(session['id'], {'stopped', 'exited'})
    def test_a_task_stopped_while_its_launch_waits_its_turn_never_starts(self):
        # SK2b review: the supervisor waits for the project's lock before it
        # launches the agent; Stop then must end the task at once, with no
        # agent, even once the lock is free.
        import fcntl
        self.git('config', 'filter.slow.smudge', 'sleep 2; cat')
        self.git('config', 'filter.slow.clean', 'cat')
        (self.repo/'.gitattributes').write_text('slow.txt filter=slow\n')
        (self.repo/'slow.txt').write_text('slow checkout\n')
        self.git('add', '.gitattributes', 'slow.txt')
        self.git('commit', '-qm', 'slow checkout')
        marker = self.root/'agent-ran'
        session, _ = self.launch(f'touch "{marker}"; sleep 60')
        # The moment the creator lets go of the lock, this test holds it.
        lock = self.repo/'.git'/'atlas-operation.lock'
        workspace = Path(session['workspace'])
        deadline = time.monotonic() + 30
        while not (lock.exists() and workspace.exists()) and time.monotonic() < deadline:
            time.sleep(.001)
        held = os.open(lock, os.O_RDWR)
        try:
            while True:
                try:
                    fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    self.assertLess(time.monotonic(), deadline, 'never got the lock')
                    time.sleep(.0005)
            time.sleep(1)
            self.assertIn(self.state(session['id'])['state'], ('preparing', 'running'))
            # SK2b review: a burst of controls while it waits (more than the
            # supervisor's queue holds) neither ends the task nor the runtime.
            for n in range(60):
                self.client.call('session.resize', {'id': session['id'], 'rows': 20 + n % 5, 'cols': 80})
            time.sleep(1)
            self.assertIsNone(self.client.process.poll(), 'the runtime is still up')
            self.assertIn(self.state(session['id'])['state'], ('preparing', 'running'))
            asked = time.monotonic()
            self.client.call('session.stop', {'id': session['id']})
            stopped = self.wait_state(session['id'], {'stopped', 'exited'})
            self.assertEqual(stopped['state'], 'stopped', stopped)
            self.assertLess(time.monotonic() - asked, 5, 'stopped at once, not at the lock')
        finally:
            os.close(held)
        time.sleep(2)
        self.assertFalse(marker.exists(), "the agent started after Stop")
        self.assertEqual(self.state(session['id'])['state'], 'stopped')
    def test_a_queued_checkout_gets_its_full_preparation_time(self):
        # PF1 review: the 45 s preparation deadline counted the wait for the
        # lock too, so the second of two 24 s checkouts was killed partway
        # through (a half-made workspace). It now restarts once the lock is held.
        self.git('config', 'filter.slow.smudge', 'sleep 24; cat')
        self.git('config', 'filter.slow.clean', 'cat')
        (self.repo/'.gitattributes').write_text('slow.txt filter=slow\n')
        (self.repo/'slow.txt').write_text('slow checkout\n')
        self.git('add', '.gitattributes', 'slow.txt')
        self.git('commit', '-qm', 'slow checkout')
        started = [self.launch('sleep 60')[0] for _ in range(2)]
        self.wait_all_started(started, 80)
        for session in started:
            self.client.call('session.stop', {'id':session['id']})
        for session in started:
            self.wait_state(session['id'], {'exited', 'stopped'})
    def test_twenty_tasks_run_at_once_and_the_next_is_refused_plainly(self):
        started = [self.launch('sleep 300')[0] for _ in range(20)]
        self.wait_all_started(started, 110)
        message = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project, title='One too many', provider='Shell', program='/bin/sh', args=['-c', 'true']), error=True)
        self.assertEqual(message, 'Noon runs at most 20 tasks at once. Stop or finish a task, then start this one.')
        for session in started:
            self.client.call('session.stop', {'id':session['id']})
        for session in started:
            self.wait_state(session['id'], {'exited', 'stopped'})
    def test_the_projects_other_worktrees_never_refuse_a_task(self):
        # WL1: iso-code's limit of 20 counted every worktree of the repository, the
        # user's own included, and refused the task ("Too many task workspaces").
        for index in range(21):
            self.git('worktree', 'add', '-q', '-b', f'extra-{index}', str(self.root/f'extra-{index}'))
        session,_=self.launch('true')
        ended=self.wait_state(session['id'],{'exited','failed'})
        self.assertEqual((ended['state'], ended.get('error')), ('exited', None), ended)
        self.assertTrue(Path(session['workspace']).is_dir())
    def test_existing_workspace_path_is_never_removed(self):
        identity=str(uuid.uuid4())
        target=self.directory/'workspaces'/identity
        target.mkdir();(target/'valuable.txt').write_text('retain me')
        session,_=self.launch(identity=identity)
        final=self.wait_state(session['id'],{'failed','exited'})
        self.assertEqual(final['state'],'failed',final)
        self.assertEqual((target/'valuable.txt').read_text(),'retain me')
    def test_cancel_during_checkout_preserves_partial_workspace(self):
        (self.repo/'.gitattributes').write_text('README.md filter=slow\n')
        self.git('add','.gitattributes');self.git('commit','-qm','slow checkout fixture')
        self.git('config','filter.slow.smudge','sleep 90; cat')  # past PATIENCE: Stop doesn't wait for it
        marker=self.root/'must-not-launch'
        session,_=self.launch(f'touch "{marker}"')
        workspace=Path(session['workspace'])
        self.wait_file(workspace)
        sentinel=workspace/'valuable.txt';sentinel.write_text('retain partial work')
        self.client.call('session.stop',{'id':session['id']})
        final=self.wait_state(session['id'],{'interrupted','failed'})
        self.assertEqual(final['state'],'interrupted',final)
        time.sleep(.1)
        self.assertEqual(sentinel.read_text(),'retain partial work')
        self.assertFalse(marker.exists())
    def test_failed_iso_persistence_never_launches_agent(self):
        state=self.repo/'.git/atlas-iso';state.mkdir()
        (state/'state.json.tmp').mkdir()
        marker=self.root/'must-not-run'
        session,_=self.launch(f'touch "{marker}"')
        final=self.wait_state(session['id'],{'failed','exited'})
        self.assertEqual(final['state'],'failed',final)
        self.assertFalse(marker.exists())
        self.assertFalse(Path(session['workspace']).exists())
    def test_corrupt_iso_state_is_preserved(self):
        state=self.repo/'.git/atlas-iso';state.mkdir()
        corrupted=state/'state.json';corrupted.write_text('{broken')
        session,_=self.launch()
        final=self.wait_state(session['id'],{'failed','exited'})
        self.assertEqual(final['state'],'failed',final)
        self.assertEqual(corrupted.read_text(),'{broken')
    def test_data_directory_has_exclusive_runtime_owner(self):
        other=subprocess.run([str(BINARY),'serve','--data-dir',str(self.directory)],input=b'',capture_output=True,timeout=5)
        self.assertNotEqual(other.returncode,0)
        self.assertIn(b'another Noon runtime',other.stderr)
        self.assertEqual(self.client.call('hello')['protocol_version'],1)
    def test_future_schema_is_not_overwritten(self):
        self.client.close()
        db=sqlite3.connect(self.directory/'atlas.sqlite3');db.execute('PRAGMA user_version=99');db.close()
        other=subprocess.run([str(BINARY),'serve','--data-dir',str(self.directory)],input=b'',capture_output=True,timeout=5)
        self.assertIn(b'requires a newer version of Noon',other.stderr)
        db=sqlite3.connect(self.directory/'atlas.sqlite3');self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0],99);db.close()
    def test_corrupt_database_is_not_reset(self):
        self.client.close()
        path=self.directory/'atlas.sqlite3';path.write_bytes(b'corrupted database')
        other=subprocess.run([str(BINARY),'serve','--data-dir',str(self.directory)],input=b'',capture_output=True,timeout=5)
        self.assertNotEqual(other.returncode,0)
        self.assertEqual(path.read_bytes(),b'corrupted database')
    def test_invalid_main_with_retained_wal_preserves_entire_database_family(self):
        self.client.close()
        family={suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in ('','-wal','-shm')}
        self.assertTrue(family['-wal'])
        for index,invalid in enumerate((b'corrupted database',b'SQLite format 3\0',b'')):
            with self.subTest(main=invalid):
                directory=self.root/('corrupt-family-'+str(index));directory.mkdir()
                expected=dict(family);expected['']=invalid
                for suffix,value in expected.items():(directory/('atlas.sqlite3'+suffix)).write_bytes(value)
                result=subprocess.run([str(BINARY),'serve','--data-dir',str(directory)],input=b'',capture_output=True,timeout=5)
                self.assertNotEqual(result.returncode,0)
                self.assertIn(b'data preserved',result.stderr)
                self.assertEqual({suffix:(directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in expected},expected)
    def test_empty_main_without_wal_initializes_and_retains_project(self):
        directory=self.root/'empty-new-database';directory.mkdir();(directory/'atlas.sqlite3').touch()
        other=Client(directory)
        try:
            project=other.call('project.add',{'path':str(self.repo)})
            self.assertEqual(other.call('snapshot')['projects'][0]['id'],project['id'])
        finally:other.close()
        other=Client(directory)
        try:self.assertEqual(other.call('snapshot')['projects'][0]['id'],project['id'])
        finally:other.close()
    def test_missing_main_with_retained_sidecars_is_not_recreated(self):
        self.client.close()
        original=self.root/'retained-main.sqlite3';path=self.directory/'atlas.sqlite3';path.rename(original)
        before={p:p.read_bytes() for p in (original,self.directory/'atlas.sqlite3-wal',self.directory/'atlas.sqlite3-shm')}
        result=subprocess.run([str(BINARY),'serve','--data-dir',str(self.directory)],input=b'',capture_output=True,timeout=5)
        self.assertNotEqual(result.returncode,0)
        self.assertIn(b'data preserved',result.stderr)
        self.assertFalse(path.exists())
        self.assertEqual({p:p.read_bytes() for p in before},before)
    def test_invalid_retained_wal_header_preserves_entire_family(self):
        self.client.close()
        family={suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in ('','-wal','-shm')}
        bad_magic=bytearray(family['-wal']);bad_magic[0]^=1
        bad_checksum=bytearray(family['-wal']);bad_checksum[24]^=1
        for index,invalid in enumerate((b'corrupted WAL',bytes(bad_magic),bytes(bad_checksum))):
            with self.subTest(header=index):
                directory=self.root/('bad-wal-header-'+str(index));directory.mkdir();expected=dict(family);expected['-wal']=invalid
                for suffix,value in expected.items():(directory/('atlas.sqlite3'+suffix)).write_bytes(value)
                result=subprocess.run([str(BINARY),'serve','--data-dir',str(directory)],input=b'',capture_output=True,timeout=8)
                self.assertNotEqual(result.returncode,0);self.assertIn(b'data preserved',result.stderr)
                self.assertEqual({suffix:(directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in expected},expected)
    def test_corrupt_complete_committed_wal_frame_preserves_entire_family(self):
        self.client.close();wal=self.directory/'atlas.sqlite3-wal';value=bytearray(wal.read_bytes())
        size=int.from_bytes(value[8:12],'big')+24
        committed=[offset for offset in range(32,len(value)-size+1,size) if value[offset+8:offset+16]==value[16:24] and int.from_bytes(value[offset+4:offset+8],'big')]
        self.assertTrue(committed);value[committed[-1]+24+20]^=1;wal.write_bytes(value)
        before={suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in ('','-wal','-shm')}
        result=subprocess.run([str(BINARY),'serve','--data-dir',str(self.directory)],input=b'',capture_output=True,timeout=8)
        self.assertNotEqual(result.returncode,0);self.assertIn(b'data preserved',result.stderr)
        self.assertEqual({suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in before},before)
    def damaged_commit_field(self, field):
        self.client.close();wal=self.directory/'atlas.sqlite3-wal';value=bytearray(wal.read_bytes());size=int.from_bytes(value[8:12],'big')+24
        committed=[offset for offset in range(32,len(value)-size+1,size) if value[offset+8:offset+16]==value[16:24] and int.from_bytes(value[offset+4:offset+8],'big')]
        self.assertTrue(committed)
        if field=='marker':value[committed[-1]+4:committed[-1]+8]=bytes(4)
        else:value[committed[-1]+8]^=1
        wal.write_bytes(value);before={suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in ('','-wal','-shm')}
        result=subprocess.run([str(BINARY),'serve','--data-dir',str(self.directory)],input=b'',capture_output=True,timeout=8)
        self.assertNotEqual(result.returncode,0);self.assertIn(b'data preserved',result.stderr)
        self.assertEqual({suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in before},before)
    def test_zeroed_committed_wal_marker_refuses_with_original_index(self):
        self.damaged_commit_field('marker')
    def test_changed_committed_wal_salt_refuses_with_original_index(self):
        self.damaged_commit_field('salt')
    def test_valid_wal_with_missing_or_torn_index_retains_project(self):
        self.client.close();family={suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in ('','-wal','-shm')}
        for index,shm in enumerate((None,b'torn index')):
            with self.subTest(index=index):
                directory=self.root/('rebuild-index-'+str(index));directory.mkdir()
                for suffix in ('','-wal'):(directory/('atlas.sqlite3'+suffix)).write_bytes(family[suffix])
                if shm is not None:(directory/'atlas.sqlite3-shm').write_bytes(shm)
                other=Client(directory)
                try:self.assertEqual(other.call('snapshot')['projects'][0]['id'],self.project)
                finally:other.close()
    def assert_family(self, name, family, opens):
        # The database family as a power loss (or damage) left it, in a folder of its own.
        directory=self.root/name;directory.mkdir()
        for suffix,value in family.items():(directory/('atlas.sqlite3'+suffix)).write_bytes(value)
        if not opens:
            result=subprocess.run([str(BINARY),'serve','--data-dir',str(directory)],input=b'',capture_output=True,timeout=8)
            self.assertNotEqual(result.returncode,0);self.assertIn(b'data preserved',result.stderr)
            self.assertEqual({suffix:(directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in family},family)
            return None
        other=Client(directory)
        try:
            self.assertEqual(other.call('snapshot')['projects'][0]['id'],self.project)
            with closing(sqlite3.connect(directory/'atlas.sqlite3')) as db:
                return [value for (value,) in db.execute('SELECT value FROM power_loss ORDER BY id')]
        finally:other.close()
    def power_loss_family(self, restarted, copied=False):
        # The family after a kept commit and after a second one the log may lose; its
        # index is always the newer. `restarted`: over an older epoch's longer log;
        # `copied`: a checkpoint already put both into the main file.
        def family():return {suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in ('','-wal','-shm')}
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            db.execute('PRAGMA wal_autocheckpoint=0');db.execute('CREATE TABLE power_loss(id INTEGER PRIMARY KEY,value TEXT)')
            db.executemany('INSERT INTO power_loss VALUES(?,?)',[(i,'first'+'a'*2000) for i in range(100)]);db.commit()
            if restarted:self.assertEqual(db.execute('PRAGMA wal_checkpoint(RESTART)').fetchone()[0],0)
            db.execute("UPDATE power_loss SET value='kept' WHERE id=0");db.commit();kept=family()
            db.execute('UPDATE power_loss SET value=?',('lost'+'b'*2000,));db.commit()
            if copied:
                _,frames,done=db.execute('PRAGMA wal_checkpoint(PASSIVE)').fetchone();self.assertEqual(frames,done)
            newest=family()
        self.client.close()
        size=int.from_bytes(newest['-wal'][8:12],'big')+24
        frames=[offset for offset in range(32,len(newest['-wal'])-size+1,size) if newest['-wal'][offset+8:offset+16]==newest['-wal'][16:24]]
        start=next(offset for offset in frames if newest['-wal'][offset:offset+size]!=kept['-wal'][offset:offset+size])
        self.assertGreater(len(frames)-frames.index(start),4,'The lost commit needs several frames')
        self.assertEqual(restarted,len(kept['-wal'])>start,'Older frames where the lost ones were')
        return kept,newest,size,frames,start
    def test_log_shorter_than_its_newer_index_opens_with_what_it_holds(self):
        kept,newest,size,frames,start=self.power_loss_family(False);wal=newest['-wal']
        for index,end in enumerate((start,start+size,start+2*size+size//2,frames[-1]+size//2)):
            with self.subTest(end=end):
                values=self.assert_family('short-log-'+str(index),{**newest,'-wal':wal[:end]},True)
                self.assertEqual((values[0],values[1][:5],len(values)),('kept','first',100))
        self.assertEqual(self.assert_family('whole-log',newest,True)[0][:4],'lost')
        # Damage inside what the log holds is still refused, though its end is lost too.
        for name,offset in (('data',frames[1]+24+20),('salt',frames[1]+8),('marker',frames[1]+4)):
            with self.subTest(damaged=name):
                damaged=bytearray(wal[:start+2*size]);damaged[offset]^=1
                self.assert_family('short-damaged-'+name,{**newest,'-wal':bytes(damaged)},False)
    def test_reused_log_that_lost_its_newest_frames_opens_with_what_it_holds(self):
        kept,newest,size,frames,start=self.power_loss_family(True);wal=newest['-wal']
        # What the disk kept: the newest log up to some block, older frames from there on.
        self.assertEqual(len(kept['-wal']),len(wal))
        for index,end in enumerate((start,start+size,start+2*size+size//2,frames[-1])):
            with self.subTest(end=end):
                values=self.assert_family('reused-log-'+str(index),{**newest,'-wal':wal[:end]+kept['-wal'][end:]},True)
                self.assertEqual((values[0],values[1][:5],len(values)),('kept','first',100))
        # Never written at all: the file grew, its blocks are empty.
        values=self.assert_family('empty-blocks',{**newest,'-wal':wal[:start+size]+bytes(len(wal)-start-size)},True)
        self.assertEqual(values[0],'kept')
        # A gap with frames of this epoch after it is damage inside the log.
        gap=wal[:start+size]+kept['-wal'][start+size:start+2*size]+wal[start+2*size:]
        self.assert_family('gap-in-the-log',{**newest,'-wal':gap},False)
        # So is the last frame claimed, broken with nothing missing after it.
        damaged=bytearray(wal);damaged[frames[-1]+24+20]^=1
        self.assert_family('last-frame-damaged',{**newest,'-wal':bytes(damaged)},False)
    def test_log_that_lost_frames_the_main_file_already_has_is_refused(self):
        # Opening would lay the log's older pages over the main file's newer ones.
        kept,newest,size,frames,start=self.power_loss_family(False,copied=True);wal=newest['-wal']
        self.assert_family('copied-short',{**newest,'-wal':wal[:start+size]},False)
        self.assert_family('copied-torn',{**newest,'-wal':wal[:start+size+size//2]+bytes(len(wal)-start-size-size//2)},False)
        self.assertEqual(self.assert_family('copied-whole',newest,True)[0][:4],'lost')
    def test_commit_torn_after_the_last_one_the_index_knows_opens_without_it(self):
        # The power went during the commit: its last frame's header is there, its end isn't.
        kept,newest,size,frames,start=self.power_loss_family(True);wal=newest['-wal'];last=frames[-1]
        torn=wal[:last+size//2]+kept['-wal'][last+size//2:];self.assertNotEqual(torn,wal)
        family={**newest,'-shm':kept['-shm'],'-wal':torn}
        self.assertEqual(self.assert_family('torn-commit',family,True)[0],'kept')
        # A break before that commit's last frame, which is whole: a gap, not an end.
        damaged=bytearray(wal);damaged[frames[-2]+24+20]^=1
        self.assert_family('gap-before-commit',{**family,'-wal':bytes(damaged)},False)
    def test_valid_wal_with_partial_uncommitted_tail_retains_project(self):
        self.client.close();wal=self.directory/'atlas.sqlite3-wal';value=wal.read_bytes();size=int.from_bytes(value[8:12],'big')+24
        tail=bytearray(value[-size:]);tail[4:8]=bytes(4);wal.write_bytes(value+tail[:size//2])
        self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
    def test_valid_wal_with_stale_reset_tail_retains_project(self):
        self.client.close();wal=self.directory/'atlas.sqlite3-wal';value=wal.read_bytes();size=int.from_bytes(value[8:12],'big')+24
        tail=bytearray(value[-size:]);tail[8]^=1;tail[24+20]^=1;wal.write_bytes(value+tail)
        self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
    def test_checkpoint_truncate_then_restart_retains_project(self):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            result=db.execute('PRAGMA wal_checkpoint(TRUNCATE)').fetchone();self.assertEqual(result[0],0)
        self.assertEqual((self.directory/'atlas.sqlite3-wal').stat().st_size,0)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
        self.client.close();self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
    def test_committed_wal_after_runtime_kill_retains_project(self):
        self.client.process.kill();self.client.process.wait(timeout=5);self.client.close()
        self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
    def create_spilled_rollback_tail(self):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            db.execute('PRAGMA wal_autocheckpoint=0');db.execute('PRAGMA cache_size=5');db.execute('PRAGMA cache_spill=ON')
            db.execute('CREATE TABLE rollback_fixture(id INTEGER PRIMARY KEY,value TEXT)')
            db.executemany('INSERT INTO rollback_fixture VALUES(?,?)',[(i,'committed-'+('a'*2000)) for i in range(100)]);db.commit()
            wal=self.directory/'atlas.sqlite3-wal';committed_size=wal.stat().st_size
            db.execute('UPDATE rollback_fixture SET value=?',('uncommitted-'+('b'*2000),))
            self.assertGreater(wal.stat().st_size,committed_size,'Real rollback spill frames required')
            db.rollback();db.execute('UPDATE rollback_fixture SET value=? WHERE id=0',('small-commit-'+('c'*2000),));db.commit()
    def test_spilled_rollback_wal_tail_after_smaller_commit_retains_data(self):
        self.create_spilled_rollback_tail()
        original=self.client.call('snapshot');self.client.close();self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'],original['projects'])
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            self.assertEqual(db.execute('SELECT value FROM rollback_fixture WHERE id=0').fetchone()[0],'small-commit-'+('c'*2000))
            self.assertEqual(db.execute('SELECT value FROM rollback_fixture WHERE id=1').fetchone()[0],'committed-'+('a'*2000))
    def test_spilled_rollback_tail_opens_with_a_torn_index_as_sqlite_would(self):
        # Without a usable index the checksum break at the stale spill frames
        # ends the WAL, as SQLite's own recovery reads it; the smaller commit holds.
        self.create_spilled_rollback_tail();self.client.close();(self.directory/'atlas.sqlite3-shm').write_bytes(b'torn index')
        self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
        self.client.close()
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            self.assertEqual(db.execute('SELECT value FROM rollback_fixture WHERE id=0').fetchone()[0],'small-commit-'+('c'*2000))
            self.assertEqual(db.execute('SELECT value FROM rollback_fixture WHERE id=1').fetchone()[0],'committed-'+('a'*2000))
    def test_real_restart_checkpoint_tail_opens_without_its_index_as_sqlite_would(self):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            db.execute('PRAGMA wal_autocheckpoint=0');db.execute('CREATE TABLE reset_fixture(id INTEGER PRIMARY KEY,value TEXT)')
            db.executemany('INSERT INTO reset_fixture VALUES(?,?)',[(i,'initial-'+('a'*2000)) for i in range(100)]);db.commit()
            self.assertEqual(db.execute('PRAGMA wal_checkpoint(RESTART)').fetchone()[0],0)
            db.execute('UPDATE reset_fixture SET value=? WHERE id=0',('new-epoch',));db.commit()
        self.client.close();family={suffix:(self.directory/('atlas.sqlite3'+suffix)).read_bytes() for suffix in ('','-wal','-shm')}
        wal=family['-wal'];size=int.from_bytes(wal[8:12],'big')+24
        self.assertGreater(len(wal),32+size)
        self.assertNotEqual(wal[32+size+8:32+size+16],wal[16:24],'Actual older-salt frames required')
        directory=self.root/'valid-reset-copy';directory.mkdir()
        for suffix,value in family.items():(directory/('atlas.sqlite3'+suffix)).write_bytes(value)
        other=Client(directory)
        try:
            self.assertEqual(other.call('snapshot')['projects'][0]['id'],self.project)
            with closing(sqlite3.connect(directory/'atlas.sqlite3')) as db:
                self.assertEqual(db.execute('SELECT value FROM reset_fixture WHERE id=0').fetchone()[0],'new-epoch')
        finally:other.close()
        # The index isn't durable: after a power loss while tasks were writing it
        # is stale or gone. The older-salt tail then ends the WAL, as SQLite's own
        # recovery reads it; refusing would keep Atlas from opening intact data.
        (self.directory/'atlas.sqlite3-shm').unlink()
        self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
        self.client.close()
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            self.assertEqual(db.execute('SELECT value FROM reset_fixture WHERE id=0').fetchone()[0],'new-epoch')
            self.assertEqual(db.execute('SELECT count(*) FROM reset_fixture').fetchone()[0],100)
    def test_schema_upgrade_retains_projects(self):
        self.client.close()
        db=sqlite3.connect(self.directory/'atlas.sqlite3')
        db.execute('DROP TABLE integrations');db.execute('DROP TABLE output_status');db.execute('DROP TABLE graph_configuration');db.execute('DROP TABLE activity');db.execute("DELETE FROM metadata WHERE key LIKE 'activity_%'");db.execute('PRAGMA user_version=1');db.commit();db.close()
        self.client=Client(self.directory)
        self.assertEqual(self.client.call('snapshot')['projects'][0]['id'],self.project)
        db=sqlite3.connect(self.directory/'atlas.sqlite3')
        self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0],5);db.close()
    def test_graceful_shutdown_records_observed_stop(self):
        session,_=self.launch('sleep 90')
        self.wait_state(session['id'],{'running'})
        self.client.close();self.client=Client(self.directory)
        final=self.state(session['id'])
        self.assertEqual(final['state'],'stopped')
        self.assertFalse(final['attention'])
    def test_parallel_sessions_have_distinct_workspaces(self):
        first,_=self.launch('printf first > identity; printf ready; sleep 30')
        second,_=self.launch('printf second > identity; printf ready; sleep 30')
        self.wait_state(first['id'],{'running'});self.wait_state(second['id'],{'running'})
        # Process startup does not guarantee that the shell has written its file.
        for session in (first, second):
            deadline=time.monotonic()+5
            while b'ready' not in self.output(session['id']) and time.monotonic()<deadline:time.sleep(.02)
            self.assertIn(b'ready',self.output(session['id']))
        self.assertNotEqual(first['workspace'],second['workspace'])
        self.assertEqual((Path(first['workspace'])/'identity').read_text(),'first')
        self.assertEqual((Path(second['workspace'])/'identity').read_text(),'second')
        self.assertFalse((self.repo/'identity').exists())
    def test_oversized_frame_disconnects_without_allocating_unbounded_input(self):
        # The app's connection reads frames of up to 4 MiB (frames_v2, ED0).
        self.client.process.stdin.write(b'x'*(4*1024*1024+1)+b'\n');self.client.process.stdin.flush()
        self.client.process.wait(timeout=6)
        self.assertEqual(self.client.process.returncode,0)
    def test_a_one_mib_request_is_accepted_with_frames_v2(self):
        self.assertIn('frames_v2',self.client.call('hello')['capabilities'])
        content=b'line of text\n'*(800*1024//13)
        params=dict(root={'project':self.project},id=base64.b64encode(b'README.md').decode(),
                    base64=base64.b64encode(content).decode(),expected_digest=hashlib.sha256(b'fixture\n').hexdigest())
        self.assertGreater(len(json.dumps(params)),1024*1024)
        reply=self.client.call('files.write',params,timeout=30)
        self.assertEqual(reply['result'],'written',reply)
        self.assertEqual((self.repo/'README.md').read_bytes(),content)
        # A frame over 64 KiB that isn't JSON is answered, not a disconnect.
        self.client.process.stdin.write(b'x'*(70*1024)+b'\n');self.client.process.stdin.flush()
        self.assertIn('invalid request',self.client.messages.get(timeout=12)['error']['message'])
        self.assertIn('frames_v2',self.client.call('hello')['capabilities'])
    def test_a_five_mib_request_ends_the_connection_with_no_effect(self):
        before=(self.repo/'README.md').stat()
        content=b'y'*(3*1024*1024+800*1024)
        params=dict(root={'project':self.project},id=base64.b64encode(b'README.md').decode(),
                    base64=base64.b64encode(content).decode(),expected_digest=hashlib.sha256(b'fixture\n').hexdigest())
        frame=json.dumps(dict(version=1,id='big',method='files.write',params=params)).encode()+b'\n'
        self.assertGreater(len(frame),5*1024*1024)
        try:
            self.client.process.stdin.write(frame);self.client.process.stdin.flush()
        except BrokenPipeError:
            pass
        self.client.process.wait(timeout=6)
        self.assertEqual(self.client.process.returncode,0)
        self.assertIsNone(self.client.messages.get(timeout=6),'no reply to the oversized request')
        after=(self.repo/'README.md').stat()
        self.assertEqual((self.repo/'README.md').read_bytes(),b'fixture\n')
        self.assertEqual((before.st_ino,before.st_mtime_ns,before.st_ctime_ns),(after.st_ino,after.st_mtime_ns,after.st_ctime_ns))
        self.assertEqual(list(self.repo.glob('.noon-write-*')),[])
        # The data is intact for the next connection.
        self.client.close()
        self.client=Client(self.directory)
        self.assertEqual(len(self.client.call('snapshot')['projects']),1)
    def test_legacy_import_is_atomic(self):
        legacy={'projects':[{'id':str(uuid.uuid4()),'name':'bad','path':str(self.root/'missing')}],'drafts':[]}
        self.client.call('legacy.import',legacy,error=True)
        self.assertEqual(len(self.client.call('snapshot')['projects']),1)
        self.assertTrue(self.client.call('legacy.import',{'projects':[],'drafts':[]})['imported'])
        self.assertFalse(self.client.call('legacy.import',{'projects':[],'drafts':[]})['imported'])
    def test_shell_metacharacters_are_literal_arguments(self):
        marker=self.root/'injection'
        args=dict(id=str(uuid.uuid4()),project_id=self.project,title='literal',provider='generic',program='/bin/echo',args=[f'$(touch {marker})'])
        session=self.client.call('session.start',args)
        self.wait_state(session['id'],{'exited','stopped'})
        self.assertIn(b'$(touch',self.output(session['id']))
        self.assertFalse(marker.exists())
    def test_fast_literal_output_is_durable_across_sessions_and_restart(self):
        retained=[]
        marker=self.root/'fast-command-injection'
        for index in range(12):
            literal=f'FAST_LITERAL_{index}_$(touch {marker})'
            session=self.client.call('session.start',dict(id=str(uuid.uuid4()),project_id=self.project,title='Fast literal',provider='generic',program='/bin/echo',args=[literal]))
            ended=self.wait_state(session['id'],{'exited'})
            expected=(literal+'\r\n').encode()
            self.assertEqual(ended['exit_code'],0)
            self.assertEqual(self.output(session['id']),expected)
            self.assertFalse(marker.exists())
            retained.append((ended,expected))
        self.client.close();self.client=Client(self.directory);self.client.call('hello')
        for ended,expected in retained:
            self.assertEqual(self.state(ended['id']),ended)
            self.assertEqual(self.output(ended['id']),expected)
        self.assertEqual(self.git('status','--porcelain'),'')
    def test_queued_terminal_output_and_final_tail_are_durable(self):
        tail=b'ATLAS_FINAL_TERMINAL_TAIL'
        session,_=self.launch('/usr/bin/head -c 262144 /dev/zero; printf ATLAS_FINAL_TERMINAL_TAIL')
        ended=self.wait_state(session['id'],{'exited'})
        expected=b'\0'*262144+tail
        self.assertEqual(ended['exit_code'],0)
        self.assertEqual(self.output(session['id']),expected)
        self.client.close();self.client=Client(self.directory);self.client.call('hello')
        self.assertEqual(self.state(session['id']),ended)
        self.assertEqual(self.output(session['id']),expected)
    def review_fixture(self):
        session, _ = self.launch('true')
        self.wait_state(session['id'], {'exited'})
        return session, Path(session['workspace'])
    def workgit(self, workspace, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(workspace), *args], stderr=subprocess.STDOUT).decode().strip()
    def changes(self, session):
        return self.client.call('session.changes', {'id':session['id']})
    def diff(self, session, file):
        return self.client.call('session.diff', {'id':session['id'], 'file_id':file['id']})
    def test_diff_carries_syntax_spans_on_the_patch_only_when_asked(self):
        # PL8: `highlight` adds spans whose offsets are into the patch (a Rust file's
        # keyword lands on "fn"); without it, or for a language Noon doesn't colour,
        # there are none; an untracked file's runtime-made patch is coloured too.
        self.assertIn('diff_highlights_v1', self.client.call('hello')['capabilities'])
        session, workspace = self.review_fixture()
        (workspace/'lib.rs').write_text('fn main() {\n    let x = "two";\n}\n')
        (workspace/'README.md').write_text('# changed\n')
        (workspace/'notes.txt').write_text('changed\n')
        files = {f['path']: f for f in self.changes(session)['files']}
        plain = self.diff(session, files['lib.rs'])
        self.assertNotIn('highlights', plain)
        coloured = self.client.call('session.diff', {'id': session['id'], 'file_id': files['lib.rs']['id'], 'highlight': True})
        self.assertEqual((coloured['patch'], coloured['language'], coloured['highlights_truncated']), (plain['patch'], 'rust', False))
        packed = base64.b64decode(coloured['highlights'])
        spans = [struct.unpack('<IIB', packed[i:i + 9]) for i in range(0, len(packed), 9)]
        patch = coloured['patch'].encode()
        texts = {(patch[a:b].decode(), kind) for a, b, kind in spans}
        self.assertIn(('fn', 0), texts)        # keyword
        self.assertIn(('"two"', 1), texts)     # string
        markdown = self.client.call('session.diff', {'id': session['id'], 'file_id': files['README.md']['id'], 'highlight': True})
        self.assertEqual(markdown['language'], 'markdown')
        self.assertTrue(markdown['highlights'])  # ED6: the new line is a heading
        text = self.client.call('session.diff', {'id': session['id'], 'file_id': files['notes.txt']['id'], 'highlight': True})
        self.assertNotIn('highlights', text)

    def test_review_includes_committed_staged_unstaged_and_untracked_edits(self):
        session, workspace = self.review_fixture()
        base = self.git('rev-parse', 'HEAD')
        (workspace/'README.md').write_text('committed edit\n')
        self.workgit(workspace, 'commit', '-qam', 'agent edit')
        (workspace/'staged.txt').write_text('staged\n')
        self.workgit(workspace, 'add', 'staged.txt')
        (workspace/'README.md').write_text('committed edit\nunstaged edit\n')
        (workspace/'new.txt').write_text('untracked edit\n')
        before = self.workgit(workspace, 'status', '--porcelain=v1')
        index = Path(self.workgit(workspace, 'rev-parse', '--git-path', 'index'))
        index_bytes = index.read_bytes()
        review = self.changes(session)
        self.assertEqual(review['base_commit'], base)
        self.assertNotEqual(review['head_commit'], base)
        files = {f['path']:f for f in review['files']}
        self.assertEqual(set(files), {'README.md','staged.txt','new.txt'})
        self.assertFalse(review['content_filter'], 'no listed file uses a Git filter (RG5)')
        self.assertIn('+committed edit', self.diff(session, files['README.md'])['patch'])
        self.assertIn('+unstaged edit', self.diff(session, files['README.md'])['patch'])
        self.assertIn('+untracked edit', self.diff(session, files['new.txt'])['patch'])
        self.assertEqual(files['README.md']['additions'], 2)
        self.assertEqual(files['README.md']['deletions'], 1)
        # Where each change stands, as `git status` reports it, and the branch against
        # the project's checked-out branch.
        self.assertEqual((files['README.md']['head_status'], files['README.md']['index_status'], files['README.md']['worktree_status']), ('M', None, 'M'))
        self.assertEqual((files['staged.txt']['head_status'], files['staged.txt']['index_status'], files['staged.txt']['worktree_status']), (None, 'A', None))
        self.assertEqual((files['new.txt']['status'], files['new.txt']['head_status'], files['new.txt']['index_status'], files['new.txt']['worktree_status']), ('?', None, None, None))
        self.assertEqual(review['target_ref'], self.git('symbolic-ref', 'HEAD'))
        self.assertEqual(review['target_commit'], base)
        self.assertEqual((review['ahead'], review['behind']), (1, 0))
        self.assertEqual(review['compare_commit'], base)
        self.assertEqual(index.read_bytes(), index_bytes)
        self.assertEqual(self.workgit(workspace, 'status', '--porcelain=v1'), before)
        self.assertEqual(self.git('status','--porcelain'), '')
        self.client.close(); self.client = Client(self.directory)
        self.assertEqual(self.changes(session)['base_commit'], base)
        # The project moves on: behind. Merged into it: up to date, with nothing uncommitted lost.
        self.git('commit', '--allow-empty', '-qm', 'project moves')
        self.assertEqual((self.changes(session)['ahead'], self.changes(session)['behind']), (1, 1))
        self.git('merge', '-q', '--no-edit', 'refs/heads/' + session['branch'])
        review = self.changes(session)
        self.assertEqual((review['ahead'], review['behind']), (0, 2))
        # Merged work isn't listed again: only what git status still shows.
        self.assertEqual(review['compare_commit'], review['head_commit'])
        files = {f['path']:f for f in review['files']}
        self.assertEqual(set(files), {'README.md', 'staged.txt', 'new.txt'})
        self.assertEqual((files['README.md']['head_status'], files['README.md']['worktree_status']), (None, 'M'))
        self.assertNotIn('+committed edit', self.diff(session, files['README.md'])['patch'])
        self.assertIn('+unstaged edit', self.diff(session, files['README.md'])['patch'])
        # One more commit after the merge: only that commit's files are ahead.
        self.workgit(workspace, 'commit', '-qm', 'after merge', '--', 'README.md')
        review = self.changes(session)
        self.assertEqual((review['ahead'], review['behind']), (1, 2))
        files = {f['path']:f for f in review['files']}
        self.assertEqual(files['README.md']['head_status'], 'M')
        self.assertEqual(review['base_commit'], base)
        # Detached, or on the task's own branch: nothing to compare with.
        self.git('checkout', '-q', '--detach')
        review = self.changes(session)
        self.assertEqual((review['target_ref'], review['target_commit'], review['ahead'], review['behind']), (None, None, None, None))
        self.git('checkout', '-q', '-')
    def test_review_path_tokens_are_literal_and_handle_non_utf8_names(self):
        session, workspace = self.review_fixture()
        for name in ['space name\tline\n.txt', ':(glob)*', '-leading.txt', '日本語.txt']:
            (workspace/name).write_text('only this file\n')
        raw_name = b'bad-\xff.txt'
        expected = 4
        try:
            fd = os.open(os.fsencode(workspace) + b'/' + raw_name, os.O_CREAT|os.O_WRONLY, 0o600)
        except OSError as error:
            if error.errno != errno.EILSEQ: raise  # APFS requires valid UTF-8.
        else:
            os.write(fd,b'non utf8 path\n'); os.close(fd); expected += 1
        files = self.changes(session)['files']
        self.assertEqual(len(files), expected)
        for file in files:
            patch = self.diff(session, file)
            self.assertEqual(patch['file_id'], file['id'])
            self.assertTrue(patch['patch'])
        for name in [b'../../README.md', b'/etc/passwd']:
            self.assertIn('no longer changed', self.client.call('session.diff', {'id':session['id'], 'file_id':base64.b64encode(name).decode()}, error=True))
    def test_review_binary_large_symlink_and_ignored_files(self):
        session, workspace = self.review_fixture()
        (workspace/'binary').write_bytes(b'\x00\xffbinary')
        (workspace/'huge').write_text('long line\n'*50000)
        (workspace/'.gitignore').write_text('secret\n')
        (workspace/'secret').write_text('must not list')
        secret = self.root/'outside'; secret.write_text('must not read external contents')
        (workspace/'link').symlink_to(secret)
        files = {f['path']:f for f in self.changes(session)['files']}
        self.assertNotIn('secret', files)
        self.assertTrue(self.diff(session, files['binary'])['binary'])
        large = self.diff(session, files['huge'])
        self.assertTrue(large['truncated'])
        self.assertLessEqual(len(large['patch'].encode()), 256*1024)
        link = self.diff(session, files['link'])['patch']
        self.assertIn(str(secret), link)
        self.assertNotIn('must not read', link)
    def test_review_never_runs_repository_filters_or_diff_drivers(self):
        session, workspace = self.review_fixture()
        marker = self.root/'should-not-run'
        command = f'touch "{marker}"'
        for key in ['filter.hostile.clean','filter.hostile.process','diff.hostile.command','diff.hostile.textconv','core.fsmonitor']:
            self.git('config', key, command)
        self.git('config', 'filter.hostile.required', 'true')
        (workspace/'.gitattributes').write_text('README.md filter=hostile diff=hostile\n')
        self.assertFalse(self.changes(session)['content_filter'], 'configured, but no listed tracked file uses it (RG5)')
        (workspace/'README.md').write_text('safe review\n')
        summary = self.changes(session)
        files = {f['path']:f for f in summary['files']}
        self.assertIn('+safe review',self.diff(session,files['README.md'])['patch'])
        self.assertTrue(summary['content_filter'], 'a listed file uses a configured filter (RG5)')
        self.assertFalse(marker.exists())
    def test_review_checks_git_lfs_files_against_their_pointers(self):
        pointer = lambda data: (f'version https://git-lfs.github.com/spec/v1\noid sha256:{hashlib.sha256(data).hexdigest()}\nsize {len(data)}\n').encode()
        # The fixture itself never runs Git LFS, whatever the Mac's global setup.
        for key in ['clean','smudge','process']:
            self.git('config', f'filter.lfs.{key}', '')
        self.git('config', 'filter.lfs.required', 'false')
        model, weights = b'model\0weights' * 4096, b'new\0weights' * 3000
        (self.repo/'.gitattributes').write_text('*.bin filter=lfs diff=lfs merge=lfs -text\n')
        (self.repo/'model.bin').write_bytes(pointer(model))
        (self.repo/'weights.bin').write_bytes(pointer(b'old weights'))
        (self.repo/'plain.bin').write_text('stored without Git LFS\n')
        self.git('add', '.gitattributes', 'model.bin', 'weights.bin', 'plain.bin')
        self.git('commit', '-qm', 'lfs pointers')
        session, workspace = self.review_fixture()
        # The agent commits a new pointer (plumbing: no filter runs).
        oid = subprocess.run(['/usr/bin/git','-C',str(workspace),'hash-object','-w','--no-filters','--stdin'], input=pointer(weights), capture_output=True, check=True).stdout.decode().strip()
        self.workgit(workspace, 'update-index', '--cacheinfo', f'100644,{oid},weights.bin')
        self.workgit(workspace, 'commit', '-qm', 'new weights')
        # From here Atlas runs with Git LFS set up; its commands must never run.
        marker = self.root/'lfs-ran'
        for key in ['clean','process']:
            self.git('config', f'filter.lfs.{key}', f'touch "{marker}"')
        self.git('config', 'filter.lfs.required', 'true')
        # The real content in place of each pointer, as `git lfs pull` leaves it.
        (workspace/'model.bin').write_bytes(model)
        (workspace/'weights.bin').write_bytes(weights)
        (workspace/'plain.bin').write_text('edited, not a pointer\n')
        summary = self.changes(session)
        files = {f['path']:f for f in summary['files']}
        self.assertNotIn('model.bin', files, 'content matching its pointer is unchanged')
        self.assertEqual((files['weights.bin']['status'], files['weights.bin']['head_status'], files['weights.bin']['worktree_status']), ('M','M',None))
        patch = self.diff(session, files['weights.bin'])
        self.assertIn(f'+oid sha256:{hashlib.sha256(weights).hexdigest()}', patch['patch'], 'the committed pointer change')
        self.assertFalse(patch['binary'])
        self.assertEqual(files['plain.bin']['worktree_status'], 'M')
        self.assertTrue(summary['content_filter'], 'plain.bin uses the filter and has no pointer to check')
        (workspace/'plain.bin').write_text('stored without Git LFS\n')
        (workspace/'model.bin').write_bytes(model + b'!')
        summary = self.changes(session)
        files = {f['path']:f for f in summary['files']}
        self.assertEqual(files['model.bin']['worktree_status'], 'M', 'a real change stays listed')
        self.assertNotIn('plain.bin', files)
        self.assertFalse(summary['content_filter'], 'every listed LFS file was checked')
        (workspace/'model.bin').write_bytes(model)
        files = {f['path'] for f in self.changes(session)['files']}
        self.assertEqual(files, {'weights.bin'})
        self.assertFalse(marker.exists())
    def test_review_deleted_and_untracked_replacement_are_both_visible(self):
        session, workspace = self.review_fixture()
        self.workgit(workspace,'rm','--cached','README.md')
        (workspace/'README.md').write_text('replacement\n')
        files = self.changes(session)['files']
        self.assertEqual({f['status'] for f in files}, {'D','?'})
        patches = [self.diff(session, file)['patch'] for file in files]
        self.assertTrue(any('-fixture' in p for p in patches))
        self.assertTrue(any('+replacement' in p for p in patches))
    def test_review_conflicts_and_missing_workspace_surface_explicitly(self):
        session, workspace = self.review_fixture()
        (workspace/'README.md').write_text('agent side\n')
        self.workgit(workspace,'commit','-qam','agent change')
        (self.repo/'README.md').write_text('main side\n')
        self.git('commit','-qam','main change')
        merge = subprocess.run(['/usr/bin/git','-C',str(workspace),'merge','main'],capture_output=True)
        self.assertNotEqual(merge.returncode, 0)
        self.assertEqual(self.changes(session)['files'][0]['status'], 'U')
        workspace.rename(workspace.with_name('moved'))
        self.assertIn('unavailable',self.client.call('session.changes',{'id':session['id']},error=True))
    def test_review_old_session_uses_iso_base_and_never_guesses_head(self):
        session, workspace = self.review_fixture()
        base = self.git('rev-parse','HEAD')
        (workspace/'README.md').write_text('committed\n')
        self.workgit(workspace,'commit','-qam','agent work')
        self.client.close()
        db = sqlite3.connect(self.directory/'atlas.sqlite3')
        data = json.loads(db.execute('SELECT data FROM sessions WHERE id=?',(session['id'],)).fetchone()[0])
        data.pop('base_commit'); data.pop('draft_id')
        db.execute('UPDATE sessions SET data=? WHERE id=?',(json.dumps(data),session['id']));db.commit();db.close()
        self.client = Client(self.directory)
        self.assertEqual(self.changes(session)['base_commit'],base)
        state_path = self.repo/'.git/atlas-iso/state.json'
        state = json.loads(state_path.read_text()); state['active_worktrees'] = {}
        state_path.write_text(json.dumps(state))
        self.assertIn('starting commit is unavailable',self.client.call('session.changes',{'id':session['id']},error=True))
    def test_slow_git_inspection_does_not_block_stop_and_has_a_deadline(self):
        session, _ = self.launch('sleep 30')
        self.wait_state(session['id'], {'running'})
        fifo = self.root/'blocked-config'; os.mkfifo(fifo)
        config = self.repo/'.git/config'; original = config.read_text()
        config.write_text(original + '\n[include]\n\tpath = ' + str(fifo) + '\n')
        try:
            self.client.counter += 1; review_id = str(self.client.counter)
            self.client.counter += 1; stop_id = str(self.client.counter)
            for identity, method in [(review_id,'session.changes'),(stop_id,'session.stop')]:
                self.client.process.stdin.write(json.dumps(dict(version=1,id=identity,method=method,params={'id':session['id']})).encode()+b'\n')
            start = time.monotonic(); self.client.process.stdin.flush()
            response = self.client.messages.get(timeout=2)
            self.assertEqual(response['id'],stop_id,response)
            self.assertIn('result',response)
            self.assertLess(time.monotonic()-start,2)
            response = self.client.messages.get(timeout=8)
            self.assertEqual(response['id'],review_id,response)
            self.assertIn('timed out',response['error']['message'])
        finally: config.write_text(original)
        self.wait_state(session['id'],{'stopped','exited'})
    def test_draft_launch_has_durable_link_and_rejects_second_run(self):
        draft = dict(id=str(uuid.uuid4()),project_id=self.project,title='linked task',provider='Shell')
        self.client.call('draft.save',draft)
        launch = dict(id=str(uuid.uuid4()),draft_id=draft['id'],project_id=self.project,title=draft['title'],provider='Shell',program='/bin/sh',args=['-c','true'])
        session = self.client.call('session.start',launch)
        self.assertEqual(session['draft_id'],draft['id'])
        self.wait_state(session['id'],{'exited'})
        self.assertEqual(self.client.call('session.start',launch)['id'],session['id'])
        launch['id']=str(uuid.uuid4())
        self.assertIn('already has a task',self.client.call('session.start',launch,error=True))
    def test_resume_right_after_stop_ignores_the_ended_supervisor(self):
        """An ended supervisor can still be exiting when its task is resumed (it
        is reaped off the control loop; a blocked Git status sample holds it up
        to 2 s). Its late messages must never reach the new supervisor: its
        disconnect used to fail the resumed task for good."""
        fake = self.root/'fake-claude-quick-resume'
        fake.write_text('''#!/usr/bin/env python3
import json, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
print('ARGS:'+json.dumps(sys.argv[1:]), flush=True)
command=hooks['SessionStart'][0]['hooks'][0]['command']
subprocess.run(command,shell=True,input=json.dumps({'hook_event_name':'SessionStart','session_id':identity,'source':'resume' if resumed else 'startup'}).encode(),check=True)
for line in sys.stdin:
    print('GOT:'+line.strip(), flush=True)
''')
        fake.chmod(0o700)
        start = dict(id=str(uuid.uuid4()),project_id=self.project,title='resume me',provider='Claude Code',program=str(fake),args=[],integration='claude_hooks')
        session = self.client.call('session.start',start)
        identity = session['id']
        self.wait_state(identity,{'running'})
        self.wait_output(identity,b'ARGS:')
        # Every status sample now blocks until its 2 s deadline.
        os.mkfifo(Path(session['workspace'])/'.gitattributes')
        for attempt in range(3):
            time.sleep(.6)
            self.client.call('session.stop',{'id':identity})
            self.wait_state(identity,{'stopped','exited'})
            self.assertEqual(self.client.call('session.resume',{'id':identity})['state'],'running')
            time.sleep(3)
            state = self.state(identity)
            self.assertEqual((state['state'],state['error']),('running',None),f'attempt {attempt}')
    def test_resume_continues_an_interrupted_claude_task_in_its_workspace(self):
        fake = self.root/'fake-claude-resume'
        fake.write_text('''#!/usr/bin/env python3
import json, pathlib, subprocess, sys, fcntl, struct, termios
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
print('ARGS:'+json.dumps(sys.argv[1:]), flush=True)
command=hooks['SessionStart'][0]['hooks'][0]['command']
subprocess.run(command,shell=True,input=json.dumps({'hook_event_name':'SessionStart','session_id':identity,'source':'resume' if resumed else 'startup'}).encode(),check=True)
for line in sys.stdin:
    if line.strip()=='size':
        rows,cols=struct.unpack('hhhh',fcntl.ioctl(0,termios.TIOCGWINSZ,bytes(8)))[:2]
        print(f'SIZE:{rows}x{cols}', flush=True)
    else:
        print('GOT:'+line.strip(), flush=True)
''')
        fake.chmod(0o700)
        start = dict(id=str(uuid.uuid4()),project_id=self.project,title='resume me',provider='Claude Code',program=str(fake),args=[],integration='claude_hooks')
        session = self.client.call('session.start',start)
        identity = session['id']
        self.wait_state(identity,{'running'})
        self.wait_output(identity,b'ARGS:')
        (Path(session['workspace'])/'work.txt').write_text('kept\n')
        shell,_ = self.launch('printf done')
        self.wait_state(shell['id'],{'exited'})
        # Atlas killed (as when Xcode stops it): the agent ends, the task is interrupted.
        self.client.process.kill();self.client.process.wait(timeout=5)
        self.client.close();self.client=Client(self.directory)
        self.assertEqual(self.state(identity)['state'],'interrupted')
        self.assertIn('Only Claude Code and Codex', self.client.call('session.resume',{'id':shell['id']},error=True))
        resumed = self.client.call('session.resume',{'id':identity})
        self.assertEqual((resumed['state'],resumed['resumes'],resumed['exit_code'],resumed['error']),('running',1,None,None))
        self.assertEqual(self.client.call('session.resume',{'id':identity})['resumes'],1)
        output = self.wait_output(identity,b'"--resume"')
        args = json.loads(output.rsplit(b'ARGS:',1)[1].split(b'\n',1)[0])
        self.assertEqual(args[-2:],['--resume',identity])
        self.assertNotIn('resume me',args)
        self.assertIn(b'Resumed',output)
        deadline=time.monotonic()+5
        while self.state(identity).get('agent_state')!='ready' and time.monotonic()<deadline: time.sleep(.03)
        self.assertEqual(self.state(identity)['agent_state'],'ready')
        self.client.call('session.resize',{'id':identity,'rows':41,'cols':123})
        time.sleep(.2)
        for line in (b'hello\r',b'size\r'):
            self.client.call('session.input',{'id':identity,'data':base64.b64encode(line).decode()})
        self.wait_output(identity,b'GOT:hello');self.wait_output(identity,b'SIZE:41x123')
        self.assertEqual((Path(session['workspace'])/'work.txt').read_text(),'kept\n')
        self.client.call('session.stop',{'id':identity})
        self.wait_state(identity,{'stopped','exited'})
        self.assertEqual(self.client.call('session.resume',{'id':identity})['resumes'],2)
        self.wait_state(identity,{'running'})
    def resumable_claude(self):
        """A running Claude Code stand-in that says how it was started: its task."""
        fake = self.root/'fake-claude-lost'
        fake.write_text('''#!/usr/bin/env python3
import json, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
command = hooks['SessionStart'][0]['hooks'][0]['command']
subprocess.run(command,shell=True,input=json.dumps({'hook_event_name':'SessionStart','session_id':identity,'source':'resume' if resumed else 'startup'}).encode(),check=True)
print(('RESUMED:' if resumed else 'STARTED:')+identity, flush=True)
for line in sys.stdin: pass
''')
        fake.chmod(0o700)
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()),project_id=self.project,title='resume me',provider='Claude Code',program=str(fake),args=[],integration='claude_hooks'))
        self.wait_state(session['id'],{'running'})
        self.wait_output(session['id'],b'STARTED:')
        (Path(session['workspace'])/'work.txt').write_text('kept\n')
        return session
    def supervisors(self):
        rows = subprocess.check_output(['/bin/ps','-axo','pid=,ppid=,command='], text=True, errors='replace').splitlines()
        return [int(pid) for pid, parent, command in (row.split(None, 2) for row in rows)
                if int(parent)==self.client.process.pid and command.endswith(' supervise')]
    def assert_resumes(self, session):
        identity = session['id']
        resumed = self.client.call('session.resume',{'id':identity})
        self.assertEqual((resumed['state'],resumed['resumes'],resumed['error']),('running',1,None))
        self.wait_output(identity,b'RESUMED:'+identity.encode())
        self.assertEqual((Path(session['workspace'])/'work.txt').read_text(),'kept\n')
    def test_tasks_whose_terminals_end_with_noon_can_be_resumed(self):
        """December 23: every process of Noon's group got SIGTERM. The runtime shut down in
        order, but the supervisors were gone before they could say how their agents ended,
        and each task was left as a failed launch that Resume refuses."""
        self.client.close();self.client=Client(self.directory,group=True)
        sessions = [self.resumable_claude() for _ in range(3)]
        self.assertEqual(len(self.supervisors()),3)
        os.killpg(self.client.process.pid,signal.SIGTERM);self.client.process.wait(timeout=12)
        self.client.close();self.client=Client(self.directory)
        for session in sessions:
            ended = self.state(session['id'])
            self.assertEqual((ended['state'],ended['agent_state']),('interrupted',None),ended)
            self.assertTrue(ended['attention'])
            self.assertRegex(ended['error'],'^Noon ')
            self.assert_resumes(session)
    def test_a_task_whose_supervisor_dies_can_be_resumed(self):
        session = self.resumable_claude()
        [supervisor] = self.supervisors()
        os.kill(supervisor,signal.SIGKILL)
        ended = self.wait_state(session['id'],{'interrupted','failed'})
        self.assertEqual((ended['state'],ended['agent_state']),('interrupted',None),ended)
        self.assertTrue(ended['attention'])
        self.assert_resumes(session)
    def test_a_task_an_earlier_version_left_failed_after_it_ran_can_be_resumed(self):
        """What 0.6.0 and older left (`failed`) comes back at the next start; a launch that
        really failed, whose agent never ran, stays failed."""
        session = self.resumable_claude()
        never,_ = self.launch('exit 0')
        self.wait_state(never['id'],{'exited'})
        self.client.close()
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            for identity, ran in ((session['id'],True),(never['id'],False)):
                record = json.loads(db.execute('SELECT data FROM sessions WHERE id=?',(identity,)).fetchone()[0])
                record.update(state='failed',exit_code=None,agent_state='review',attention=False,ended_at=1234,
                              error='Terminal disconnected during shutdown; workspace retained.')
                db.execute('UPDATE sessions SET data=? WHERE id=?',(json.dumps(record),identity))
                if not ran: db.execute("DELETE FROM events WHERE session_id=? AND state='running'",(identity,))
        self.client=Client(self.directory)
        ended = self.state(session['id'])
        self.assertEqual((ended['state'],ended['agent_state'],ended['ended_at'],ended['attention']),('interrupted',None,1234,False),ended)
        kept = self.state(never['id'])
        self.assertEqual((kept['state'],kept['error']),('failed','Terminal disconnected during shutdown; workspace retained.'))
        self.assert_resumes(session)
    def test_claude_task_follows_its_agent_through_clear_and_resumes_there(self):
        # N11: `/clear` gives Claude Code a new session id in the same terminal.
        fake = self.root/'fake-claude-clear'
        fake.write_text('''#!/usr/bin/env python3
import json, pathlib, subprocess, sys, tty
tty.setcbreak(sys.stdin.fileno())
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
print('ARGS:'+json.dumps(sys.argv[1:]), flush=True)
def emit(event):
    event.setdefault('session_id', identity)
    command = hooks[event['hook_event_name']][0]['hooks'][0]['command']
    subprocess.run(command, shell=True, input=json.dumps(event).encode(), capture_output=True, check=True)
emit({'hook_event_name':'SessionStart','source':'resume' if resumed else 'startup'})
for count, line in enumerate(sys.stdin, 1):
    emit(json.loads(line))
    print(f'ACK:{count}', flush=True)
''')
        fake.chmod(0o700)
        session = self.client.call('session.start',dict(id=str(uuid.uuid4()),project_id=self.project,title='clear me',
            provider='Claude Code',program=str(fake),args=[],integration='claude_hooks'))
        identity = session['id']; workspace = Path(session['workspace'])
        self.wait_state(identity,{'running'})
        self.wait_output(identity,b'ARGS:')
        count = 0
        def emit(**event):
            nonlocal count
            count += 1
            packet = json.dumps(event).encode()+b'\n'
            self.client.call('session.input',{'id':identity,'data':base64.b64encode(packet).decode()})
            self.wait_output(identity,f'ACK:{count}'.encode())
        def events(kind):
            return [e for e in self.client.call('activity.read')['events'] if e['session_id']==identity and e['kind']==kind]
        def wait_for(check, label):
            deadline = time.monotonic()+5
            while time.monotonic()<deadline:
                if check(): return
                time.sleep(.03)
            self.fail(label)
        read = dict(hook_event_name='PostToolUse',tool_name='Read',tool_input={'file_path':str(workspace/'README.md')},tool_response={})
        emit(session_id=identity,tool_use_id='before',**read)
        wait_for(lambda: any(e.get('call_id')=='before' for e in events('read')), 'the launched conversation reads')
        # A nested agent's start in another conversation changes nothing.
        emit(hook_event_name='SessionStart',session_id='nested-conversation',source='startup')
        emit(session_id='nested-conversation',tool_use_id='nested',**read)
        emit(hook_event_name='UserPromptSubmit',session_id=identity)
        wait_for(lambda: self.state(identity).get('agent_state')=='working', 'the prompt is seen')
        # `/clear`: the hooks follow the new conversation, and only it.
        emit(hook_event_name='SessionStart',session_id='cleared-conversation',source='clear')
        wait_for(lambda: [e['value'] for e in events('conversation')]==['clear'], 'the new conversation is recorded')
        wait_for(lambda: self.state(identity).get('agent_state')=='ready', 'Claude waits at its prompt')
        emit(session_id='cleared-conversation',tool_use_id='after',**read)
        emit(session_id=identity,tool_use_id='stale',**read)
        wait_for(lambda: any(e.get('call_id')=='after' for e in events('read')), 'the new conversation reads')
        time.sleep(.2)
        self.assertEqual(sorted(e['call_id'] for e in events('read')), ['after','before'])
        # Kept for Resume only once its first prompt is sent (Claude saves it then).
        saved = self.directory/'conversations'/identity
        self.assertFalse(saved.exists())
        emit(hook_event_name='UserPromptSubmit',session_id='cleared-conversation')
        wait_for(lambda: saved.exists(), 'the conversation is saved')
        self.assertEqual(saved.read_text(),'cleared-conversation')
        # A command the reply leaves running outlives `/clear`: it holds no reply after it.
        shell = [dict(id='dev',type='shell',status='running')]
        emit(hook_event_name='Stop',session_id='cleared-conversation',background_tasks=shell)
        wait_for(lambda: self.state(identity).get('agent_state')=='background', 'the reply left a command running')
        # This move's packet was lost (a full socket): only the hooks' own files have it. The
        # next hook tells it, then its own event.
        plugin = Path(json.loads(self.output(identity).split(b'ARGS:',1)[1].split(b'\n',1)[0])[1])
        self.assertFalse((plugin/'conversation.untold').exists())
        (plugin/'conversation.untold').write_text('clear'); (plugin/'conversation').write_text('second-conversation')
        emit(hook_event_name='UserPromptSubmit',session_id='second-conversation')
        wait_for(lambda: [e['value'] for e in events('conversation')]==['clear','clear'], 'the lost move is told')
        wait_for(lambda: self.state(identity).get('agent_state')=='working', 'then the prompt')
        wait_for(lambda: saved.read_text()=='second-conversation', 'and it is kept for Resume')
        self.assertFalse((plugin/'conversation.untold').exists())
        emit(hook_event_name='Stop',session_id='second-conversation',background_tasks=shell)
        wait_for(lambda: self.state(identity).get('agent_state')=='review', 'the reply is finished')
        # Saved just after its task was deleted: gone at the next start.
        orphans = [saved.with_name(str(uuid.uuid4())), saved.with_name(f'.{uuid.uuid4()}.tmp')]
        for orphan in orphans: orphan.write_text('left-behind')
        # Noon restarted: Resume continues the conversation the user was in.
        self.client.process.kill();self.client.process.wait(timeout=5)
        self.client.close();self.client=Client(self.directory)
        self.client.call('snapshot');self.assertEqual([o.exists() for o in orphans],[False,False])
        self.assertEqual(self.client.call('session.resume',{'id':identity})['state'],'running')
        output = self.wait_output(identity,b'"--resume"')
        args = json.loads(output.rsplit(b'ARGS:',1)[1].split(b'\n',1)[0])
        self.assertEqual(args[-2:],['--resume','second-conversation'])
        wait_for(lambda: self.state(identity).get('agent_state')=='ready', 'the resumed conversation is followed')
        count = 0
        emit(session_id='second-conversation',tool_use_id='resumed',**read)
        wait_for(lambda: any(e.get('call_id')=='resumed' for e in events('read')), 'the resumed conversation reads')
        self.client.call('session.stop',{'id':identity})
        self.wait_state(identity,{'stopped','exited'})
    def wait_output(self, identity, needle):
        deadline=time.monotonic()+10
        while time.monotonic()<deadline:
            output=self.output(identity)
            if needle in output: return output
            time.sleep(.05)
        self.fail(f'{needle!r} not in output: {self.output(identity)[-2000:]!r}')
    def test_claude_observer_submits_literal_prompt_and_reports_attention_events(self):
        fake = self.root/'fake-claude'
        fake.write_text('''#!/usr/bin/env python3
import json, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
identity = sys.argv[sys.argv.index('--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
print('PROMPT:'+sys.argv[-1], flush=True)
def emit(event):
    event.setdefault('session_id',identity)
    name=event.get('hook_event_name','SessionStart')
    command=hooks[name][0]['hooks'][0]['command']
    result=subprocess.run(command,shell=True,input=json.dumps(event).encode(),capture_output=True)
    assert result.returncode==0 and result.stdout==b'',result
emit({'hook_event_name':'SessionStart'})
emit({'hook_event_name':'UserPromptSubmit'})
for line in sys.stdin:
    emit(json.loads(line))
''')
        fake.chmod(0o700)
        prompt = '-literal $(touch should-not-exist)\nsecond line'
        session = self.client.call('session.start',dict(id=str(uuid.uuid4()),project_id=self.project,title=prompt,provider='Claude Code',program=str(fake),args=[],integration='claude_hooks'))
        self.wait_state(session['id'],{'running'})
        def wait_agent(expected):
            deadline = time.monotonic()+5
            while time.monotonic()<deadline:
                state = self.state(session['id'])
                if state.get('agent_state') == expected:return state
                time.sleep(.03)
            self.fail(f'agent did not reach {expected}: {state}')
        def emit(name, **fields):
            packet = json.dumps(dict(hook_event_name=name,**fields)).encode()+b'\n'
            self.client.call('session.input',{'id':session['id'],'data':base64.b64encode(packet).decode()})
        self.assertFalse(wait_agent('working')['attention'])
        self.assertIn(b'PROMPT:-literal $(touch should-not-exist)',self.output(session['id']))
        self.assertFalse((Path(session['workspace'])/'should-not-exist').exists())
        emit('PermissionRequest',tool_name='Bash',tool_use_id='one')
        self.assertTrue(wait_agent('approval')['attention'])
        emit('PostToolUse',tool_name='Bash',tool_use_id='two')
        time.sleep(.1); self.assertEqual(self.state(session['id'])['agent_state'],'approval')
        emit('PostToolUse',tool_name='Bash',tool_use_id='one')
        self.assertFalse(wait_agent('working')['attention'])
        emit('PreToolUse',tool_name='AskUserQuestion',tool_use_id='question')
        self.assertTrue(wait_agent('input')['attention'])
        # Real PermissionRequest payloads omit tool_use_id; delayed generic
        # notifications must not reclassify a visible question as an approval.
        emit('PermissionRequest',tool_name='AskUserQuestion')
        emit('Notification',notification_type='permission_prompt')
        time.sleep(.1); self.assertEqual(self.state(session['id'])['agent_state'],'input')
        emit('PostToolUse',tool_name='AskUserQuestion',tool_use_id='question')
        wait_agent('working')
        emit('PreToolUse',tool_name='Bash',tool_use_id='parallel-one')
        emit('PreToolUse',tool_name='Bash',tool_use_id='parallel-two')
        emit('PermissionRequest',tool_name='Bash')
        wait_agent('approval')
        emit('PostToolUse',tool_name='Bash',tool_use_id='parallel-one',agent_id='child')
        emit('PostToolUse',tool_name='Bash',tool_use_id='parallel-two')
        time.sleep(.1); self.assertEqual(self.state(session['id'])['agent_state'],'approval')
        emit('PostToolUseFailure',tool_name='Bash',tool_use_id='parallel-one')
        wait_agent('working')
        emit('Stop')
        self.assertTrue(wait_agent('review')['attention'])
        self.client.call('session.acknowledge',{'id':session['id']})
        self.assertFalse(self.state(session['id'])['attention'])
        observations=self.client.call('activity.read')['events']
        self.assertTrue({'working','approval','input','review'}.issubset({e['value'] for e in observations if e['kind']=='provider_state'}))
        self.assertTrue(all(e['source']=='claude_hooks' for e in observations if e['kind']=='provider_state'))
        self.assertFalse(any(e['kind'] in {'read','edit','search'} or 'file_id' in e for e in observations))
        self.assertNotIn('literal',json.dumps(observations))
        emit('UserPromptSubmit');wait_agent('working')
        # A reply that ends while a subagent it started still runs in the
        # background is not finished: Working, no attention. Claude wakes the
        # main agent when the subagent ends; a reply that then leaves only a
        # command running (tests, a dev server) is Running in background, still
        # without attention, until Claude wakes it again and its reply leaves
        # nothing running.
        emit('Stop',background_tasks=[
            {'id':'bg','type':'subagent','status':'running','agent_type':'general-purpose','description':'SECRET_TASK'},
            {'id':'sh','type':'shell','status':'running','command':'SECRET_COMMAND'}])
        time.sleep(.2);busy=self.state(session['id'])
        self.assertEqual(busy['agent_state'],'working');self.assertFalse(busy['attention'])
        emit('PreToolUse',tool_name='Read',tool_use_id='bg-read',agent_id='bg')
        emit('PostToolUse',tool_name='Read',tool_use_id='bg-read',agent_id='bg')
        emit('Stop',agent_id='bg')
        time.sleep(.1);self.assertEqual(self.state(session['id'])['agent_state'],'working')
        emit('UserPromptSubmit')
        emit('Stop',background_tasks=[{'id':'sh','type':'shell','status':'running','command':'SECRET_COMMAND'}])
        self.assertFalse(wait_agent('background')['attention'])
        # A command still running when the next turn starts (a dev server) holds
        # no later reply; a new one does, and Claude's wake when it ends finishes.
        emit('UserPromptSubmit');wait_agent('working')
        emit('Stop',background_tasks=[{'id':'sh','type':'shell','status':'running','command':'SECRET_COMMAND'}])
        self.assertTrue(wait_agent('review')['attention'])
        self.client.call('session.acknowledge',{'id':session['id']})
        emit('UserPromptSubmit');wait_agent('working')
        emit('Stop',background_tasks=[{'id':'sh','type':'shell','status':'running','command':'SECRET_COMMAND'},
                                      {'id':'t','type':'shell','status':'running','command':'SECRET_TESTS'}])
        self.assertFalse(wait_agent('background')['attention'])
        emit('UserPromptSubmit');wait_agent('working')
        emit('Stop',background_tasks=[{'id':'sh','type':'shell','status':'running','command':'SECRET_COMMAND'},
                                      {'id':'t','type':'shell','status':'completed','command':'SECRET_TESTS'}])
        self.assertTrue(wait_agent('review')['attention'])
        self.assertIn('background',[e['value'] for e in self.client.call('activity.read')['events'] if e['kind']=='provider_state'])
        self.assertFalse(any('SECRET_' in json.dumps(e) for e in self.client.call('activity.read')['events']))
        self.client.call('session.acknowledge',{'id':session['id']})
        emit('UserPromptSubmit');wait_agent('working')
        emit('Stop',session_id=str(uuid.uuid4()))
        time.sleep(.1);self.assertEqual(self.state(session['id'])['agent_state'],'working')
        emit('StopFailure',error='oauth_org_not_allowed',agent_id=123)
        emit('Stop',agent_id=False)
        emit('PermissionRequest',tool_name='Read',tool_use_id=123)
        time.sleep(.1);self.assertEqual(self.state(session['id'])['agent_state'],'working')
        self.assertFalse(any(e['kind']=='turn_failed' for e in self.client.call('activity.read')['events']))
        emit('StopFailure',error='oauth_org_not_allowed',error_details='SECRET_AUTH_DETAIL',
             last_assistant_message='SECRET_AUTH_RESPONSE',tool_input={'file_path':'/SECRET_PATH'})
        failed = wait_agent('error')
        self.assertTrue(failed['attention'])
        self.assertEqual(failed['state'],'running')
        self.assertEqual(failed['id'],session['id'])
        emit('PostToolUse',tool_name='Read',tool_use_id='late')
        emit('Notification',notification_type='idle_prompt')
        time.sleep(.1);self.assertEqual(self.state(session['id'])['agent_state'],'error')
        observations=self.client.call('activity.read')['events']
        failures=[e for e in observations if e['kind']=='turn_failed']
        self.assertEqual([e['value'] for e in failures],['oauth_org_not_allowed'])
        self.assertFalse(any('SECRET_' in json.dumps(e) for e in observations))
        self.assertTrue(all('file_id' not in e for e in failures))
        emit('UserPromptSubmit');self.assertFalse(wait_agent('working')['attention'])
        emit('StopFailure',error='SECRET_FUTURE_ERROR')
        wait_agent('error')
        self.assertEqual([e['value'] for e in self.client.call('activity.read')['events'] if e['kind']=='turn_failed'],
                         ['oauth_org_not_allowed','unknown'])
        emit('UserPromptSubmit');wait_agent('working')
        self.client.call('session.stop',{'id':session['id']})
        self.wait_state(session['id'],{'stopped','exited'})
    def test_claude_activity_paths_privacy_concurrency_and_live_terminal_continuity(self):
        fake = self.root/'activity-provider'
        fake.write_text('''#!/usr/bin/env python3
import json, os, pathlib, subprocess, sys, tty
if sys.argv[1:]==['--version']:
    print('2.1.289 (Claude Code)');sys.exit(0)
tty.setcbreak(sys.stdin.fileno())
plugin=pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
identity=sys.argv[sys.argv.index('--session-id')+1]
hooks=json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
pathlib.Path(__file__).with_suffix('.hook').write_text(hooks['PostToolUse'][0]['hooks'][0]['command'])
marker='retained-in-memory'
def emit(event):
    event.setdefault('session_id',identity)
    name=event['hook_event_name']
    result=subprocess.run(hooks[name][0]['hooks'][0]['command'],shell=True,input=json.dumps(event).encode(),capture_output=True)
    assert result.returncode==0 and result.stderr==b'',result
    if result.stdout:
        reply=json.loads(result.stdout)
        assert set(reply)=={'hookSpecificOutput'},result
        context=reply['hookSpecificOutput']
        assert set(context)=={'hookEventName','additionalContext'},result
        assert context['hookEventName']==name,result
        assert isinstance(context['additionalContext'],str) and context['additionalContext'],result
for count,line in enumerate(sys.stdin,1):
    event=json.loads(line)
    action=event.pop('fixture_action',None)
    if action=='read':pathlib.Path(event['tool_input']['file_path']).read_text()
    if action=='write':pathlib.Path(event['tool_input']['file_path']).write_text(event['tool_input']['content'])
    emit(event)
    print(f'ACK:{count}:{os.getpid()}:{marker}',flush=True)
''')
        fake.chmod(0o700)
        session = self.client.call('session.start',dict(id=str(uuid.uuid4()),project_id=self.project,
            title='Activity fixture',provider='Claude Code',program=str(fake),args=[],integration='claude_hooks'))
        self.wait_state(session['id'],{'running'})
        other,_ = self.launch('marker=second-live-shell; printf "SECOND_PID:%s\\n" "$$"; while IFS= read -r line; do printf "SECOND:%s:%s:%s\\n" "$$" "$marker" "$line"; done')
        self.wait_state(other['id'],{'running'})
        workspace=Path(session['workspace']); owned=workspace/'README.md'
        outside=self.root/'outside.txt';outside.write_text('external fixture')
        (workspace/'alias').symlink_to(owned)
        count=0; original_pid=None
        def emit(name, **fields):
            nonlocal count, original_pid
            count+=1
            packet=json.dumps(dict(hook_event_name=name,**fields)).encode()+b'\n'
            try:
                self.client.call('session.input',{'id':session['id'],'data':base64.b64encode(packet).decode()})
            except AssertionError as error:
                self.fail(f'fixture input rejected: {error}\n'+self.output(session['id']).decode(errors='replace'))
            deadline=time.monotonic()+5
            while time.monotonic()<deadline:
                text=self.output(session['id']).decode(errors='replace')
                prefix=f'ACK:{count}:'
                if prefix in text:
                    pid=int(text.split(prefix)[-1].split(':')[0])
                    if original_pid is None:original_pid=pid
                    self.assertEqual(pid,original_pid)
                    self.assertIn(prefix+str(pid)+':retained-in-memory',text)
                    return
                time.sleep(.02)
            self.fail('fixture did not acknowledge hook\n'+self.output(session['id']).decode(errors='replace'))
        def events():
            return self.client.call('activity.read')['events']
        def completed(call):
            deadline=time.monotonic()+5
            while time.monotonic()<deadline:
                found=[e for e in events() if e.get('call_id')==call and e['kind'] not in {'tool_started','approval_requested','input_requested'}]
                if found:return found
                time.sleep(.02)
            self.fail('observation not received: '+call)
        # The other live task is already registered: the prompt hook can
        # return a coordination delta, which the fixture must accept just
        # as Claude does. Starting the prompt here exercises that ordering
        # instead of racing it against the second task's launch.
        emit('UserPromptSubmit')
        emit('PreToolUse',tool_name='Read',tool_use_id='read',tool_input={'file_path':str(owned)})
        self.assertFalse(any(e['kind']=='read' for e in events()))
        emit('PostToolUse',tool_name='Read',tool_use_id='read',tool_input={'file_path':str(owned)},fixture_action='read',tool_response={'content':'SECRET_RESPONSE'})
        self.assertEqual(completed('read')[0]['file_id'],base64.b64encode(b'README.md').decode())
        emit('PostToolUse',tool_name='Read',tool_use_id='read',tool_input={'file_path':str(owned)})
        time.sleep(.05);self.assertEqual(len(completed('read')),1)
        emit('PostToolUse',tool_name='Read',tool_use_id='read',agent_id='child',tool_input={'file_path':str(owned)},fixture_action='read')
        deadline=time.monotonic()+5
        while len(completed('read'))<2 and time.monotonic()<deadline:time.sleep(.02)
        self.assertEqual({e.get('actor_id') for e in completed('read')},{None,'child'})
        emit('PostToolUse',tool_name='Write',tool_use_id='write',tool_input={'file_path':str(workspace/'new.txt'),'content':'SECRET_WRITE'},fixture_action='write')
        self.assertEqual(completed('write')[0]['kind'],'edit')
        self.assertEqual((workspace/'new.txt').read_text(),'SECRET_WRITE')
        deep=workspace
        for index in range(4):
            deep=deep/(str(index)+'x'*209);deep.mkdir()
        deep=deep/'file-long.txt';deep.write_text('fixture')
        long_call='long-path'+'x'*503
        emit('PostToolUse',tool_name='Read',tool_use_id=long_call,agent_id='child'+'x'*251,tool_input={'file_path':str(deep)},fixture_action='read')
        self.assertEqual(completed(long_call)[0]['kind'],'read')
        self.assertNotIn('file_id',completed(long_call)[0])
        emit('PostToolUse',tool_name='Edit',tool_use_id='edit',tool_input={'file_path':str(owned),'old_string':'SECRET_OLD','new_string':'SECRET_NEW'})
        self.assertEqual(completed('edit')[0]['kind'],'edit')
        for call,path in [('outside',outside),('alias',workspace/'alias'),('missing',workspace/'missing'),('directory',workspace),('traversal',workspace/'x/../README.md'),('relative',Path('README.md'))]:
            emit('PostToolUse',tool_name='Read',tool_use_id=call,tool_input={'file_path':str(path)})
            self.assertNotIn('file_id',completed(call)[0])
        emit('PostToolUseFailure',tool_name='Edit',tool_use_id='failed',tool_input={'file_path':str(owned)},error='SECRET_ERROR')
        self.assertEqual(completed('failed')[0]['kind'],'tool_failed')
        self.assertNotIn('file_id',completed('failed')[0])
        emit('PostToolUse',tool_name='Read',tool_use_id='response-error',tool_input={'file_path':str(owned)},tool_response={'is_error':True,'content':'SECRET_FAILURE'})
        self.assertEqual(completed('response-error')[0]['kind'],'tool_failed')
        for call,tool,scope in [('directory-search','Grep',workspace),('file-search','Grep',owned),('glob','Glob',workspace)]:
            emit('PostToolUse',tool_name=tool,tool_use_id=call,cwd=str(workspace),tool_input={'path':str(scope),'pattern':'SECRET_PATTERN'},tool_response={'matches':['README.md']})
            result=completed(call)[0];self.assertEqual(result['kind'],'search')
            self.assertEqual('file_id' in result,call=='file-search')
        emit('PostToolUse',tool_name='Bash',tool_use_id='bash',tool_input={'command':'cat README.md; git status; SECRET_COMMAND'})
        self.assertEqual(completed('bash')[0]['kind'],'tool_finished')
        self.assertNotIn('file_id',completed('bash')[0])
        # With its directory known, a finished command's plain reads and searches
        # name workspace files (never a symlink or an outside file, or the command).
        emit('PostToolUse',tool_name='Bash',tool_use_id='bash-reads',cwd=str(workspace),
             tool_input={'command':'sed -n 1,5p README.md alias new.txt; rg -n SECRET_PATTERN README.md; cat '+str(outside)+'; echo SECRET_COMMAND'})
        deadline=time.monotonic()+5
        while len(completed('bash-reads'))<4 and time.monotonic()<deadline:time.sleep(.02)
        self.assertEqual([(e['kind'],base64.b64decode(e['file_id']).decode() if 'file_id' in e else None) for e in completed('bash-reads')],
                         [('tool_finished',None),('read','README.md'),('read','new.txt'),('search','README.md')])
        emit('PostToolUse',tool_name='Bash',tool_use_id='bash-failed',cwd=str(workspace),
             tool_input={'command':'cat README.md'},tool_response={'is_error':True})
        time.sleep(.1)
        self.assertEqual([e['kind'] for e in completed('bash-failed')],['tool_failed'])
        emit('PreToolUse',tool_name='Read',tool_use_id='approve')
        emit('PermissionRequest',tool_name='Read',tool_input={'file_path':str(owned)})
        deadline=time.monotonic()+5
        while self.state(session['id'])['agent_state']!='approval' and time.monotonic()<deadline:time.sleep(.02)
        self.assertEqual(self.state(session['id'])['agent_state'],'approval')
        self.assertTrue(any(e['kind']=='approval_requested' and e['value']=='Read' and 'call_id' not in e for e in events()))
        emit('PostToolUse',tool_name='Read',tool_use_id='unrelated-child',agent_id='child',tool_input={'file_path':str(owned)})
        self.assertEqual(self.state(session['id'])['agent_state'],'approval')
        emit('PostToolUse',tool_name='Read',tool_use_id='approve',tool_input={'file_path':str(owned)})
        completed('approve')
        def wait_agent(expected):
            deadline=time.monotonic()+5
            while self.state(session['id'])['agent_state']!=expected and time.monotonic()<deadline:time.sleep(.02)
            self.assertEqual(self.state(session['id'])['agent_state'],expected)
        # Captured manual-denial sequence, with a synthetic documented batch
        # boundary. Exercise the real forwarder/socket and retain both live PTYs.
        emit('PreToolUse',tool_name='Read',tool_use_id='denied')
        emit('PermissionRequest',tool_name='Read',tool_input={'file_path':'/SECRET_OUTSIDE'})
        emit('Notification',notification_type='permission_prompt')
        wait_agent('approval')
        denied_batch=[dict(tool_name='Read',tool_use_id='denied',tool_input={'file_path':'/SECRET_OUTSIDE'},tool_response='SECRET_DENIAL')]
        emit('PostToolBatch',tool_calls=denied_batch,session_id=str(uuid.uuid4()))
        emit('PostToolBatch',tool_calls=denied_batch,agent_id=123)
        emit('PostToolBatch',tool_calls=denied_batch,agent_id='child')
        emit('PostToolBatch',tool_calls=[dict(tool_name='Edit',tool_use_id='denied')])
        wait_agent('approval')
        emit('PostToolBatch',tool_calls=denied_batch)
        wait_agent('working')
        emit('PreToolUse',tool_name='AskUserQuestion',tool_use_id='question')
        emit('PermissionRequest',tool_name='AskUserQuestion')
        emit('Notification',notification_type='permission_prompt')
        wait_agent('input')
        emit('PostToolBatch',tool_calls=denied_batch)
        wait_agent('input')
        emit('PostToolUse',tool_name='AskUserQuestion',tool_use_id='question')
        wait_agent('working')
        self.assertFalse(any(e.get('call_id')=='denied' and e['kind'] in {'read','edit','tool_finished','tool_failed'} for e in events()))
        for _ in range(3):
            self.client.call('project.repository.status',{'id':self.project})
            self.client.call('session.changes',{'id':session['id']})
            self.client.call('activity.read')
        emit('PostToolUse',tool_name='Read',tool_use_id='after-inspection',tool_input={'file_path':str(owned)},fixture_action='read')
        completed('after-inspection')
        self.client.call('session.input',{'id':other['id'],'data':base64.b64encode(b'continuity\n').decode()})
        deadline=time.monotonic()+5
        while b':second-live-shell:continuity' not in self.output(other['id']) and time.monotonic()<deadline:time.sleep(.02)
        second=self.output(other['id']).decode();pid=second.split('SECOND_PID:')[1].split()[0]
        self.assertIn('SECOND:'+pid+':second-live-shell:continuity',second)
        observed=events()
        self.assertTrue(all(e['session_id']==session['id'] and e['project_id']==self.project for e in observed if e['source']=='claude_hooks'))
        serialized=json.dumps(observed)
        for secret in ['SECRET_',str(workspace),str(outside),'retained-in-memory']:
            self.assertNotIn(secret,serialized)
        before=max(e['seq'] for e in observed)
        emit('PostToolUse',tool_name='Read',tool_use_id='foreign',session_id=str(uuid.uuid4()),tool_input={'file_path':str(owned)})
        # Git observations from either live session can arrive concurrently.
        # Reject the foreign provider callback without requiring a quiet journal.
        time.sleep(.05)
        self.assertFalse(any(e['seq']>before and e['source']=='claude_hooks' for e in events()))
        self.client.call('session.stop',{'id':session['id']});self.wait_state(session['id'],{'stopped','exited'})
        self.assertEqual(self.state(other['id'])['state'],'running')
        cursor=self.client.call('activity.read')['next_cursor']
        late=subprocess.run(fake.with_suffix('.hook').read_text(),shell=True,input=json.dumps(dict(
            session_id=session['id'],hook_event_name='PostToolUse',tool_name='Read',tool_use_id='late',
            tool_input={'file_path':str(owned)})).encode(),capture_output=True)
        self.assertEqual((late.returncode,late.stdout,late.stderr),(0,b'',b''))
        self.assertEqual(self.client.call('activity.read',{'cursor':cursor})['events'],[])

    def wait_file(self,path):
        deadline=time.monotonic()+5
        while not path.exists() and time.monotonic()<deadline:time.sleep(.02)
        self.assertTrue(path.exists())
    def assert_dead(self,pids):
        deadline=time.monotonic()+6
        while time.monotonic()<deadline:
            alive=[]
            for pid in pids:
                status=subprocess.run(['/bin/ps','-o','stat=','-p',str(pid)],capture_output=True,text=True).stdout.strip()
                if status and not status.startswith('Z'):alive.append(pid)
            if not alive:return
            time.sleep(.05)
        self.fail(f'processes survived cleanup: {alive}')

    def test_hook_records_and_state_changes_keep_their_order(self):
        """TP3's review: hook records wait for their batch (200 ms), and an
        agent's state change written meanwhile must still follow the tool
        calls that came before it in the journal, as the app's timeline
        reads it (by `seq`)."""
        fake = self.root/'fake-claude-order'
        fake.write_text("""#!/usr/bin/env python3
import json, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
identity = sys.argv[sys.argv.index('--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
def emit(event):
    event.setdefault('session_id', identity)
    command = hooks[event['hook_event_name']][0]['hooks'][0]['command']
    subprocess.run(command, shell=True, input=json.dumps(event).encode(), capture_output=True)
emit({'hook_event_name': 'SessionStart'})
emit({'hook_event_name': 'UserPromptSubmit'})
for line in sys.stdin:
    emit(json.loads(line))
""")
        fake.chmod(0o700)
        session = self.client.call('session.start', dict(id=str(uuid.uuid4()), project_id=self.project, title='Order',
                                                         provider='Claude Code', program=str(fake), args=[], integration='claude_hooks'))
        self.wait_state(session['id'], {'running'})
        time.sleep(1)
        for name in ('PreToolUse', 'PermissionRequest', 'PostToolUse', 'Stop'):
            packet = json.dumps(dict(hook_event_name=name, tool_name='Bash', tool_use_id='one')).encode() + b'\n'
            self.client.call('session.input', {'id': session['id'], 'data': base64.b64encode(packet).decode()})
        time.sleep(1.5)  # no read meanwhile: a read writes the batch first
        events = [e for e in self.client.call('activity.read')['events'] if e['session_id'] == session['id']]
        ats = [e['at'] for e in events]
        self.assertEqual(ats, sorted(ats), [(e['seq'], e['at'], e['kind'], e['value']) for e in events])
        self.assertIn('tool_started', [e['kind'] for e in events])
        self.client.call('session.stop', {'id': session['id']})

if __name__=='__main__':unittest.main(verbosity=2)
