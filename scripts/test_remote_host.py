#!/usr/bin/env python3
"""SH2: Noon's helper on a host, through real OpenSSH and a disposable sshd
(scripts/ssh_fixture.py). One master connection (ControlMaster), every later
command over it; the installer puts the bundled static runtime in ~/.noon
after checking its checksum and that it runs; `attach --start` over ssh
serves the protocol; a task outlives the ssh connection; a tampered upload,
an unsupported computer and an interrupted upload leave nothing installed.

Needs build/remote (scripts/build-remote-runtime.sh) or ATLAS_REMOTE_DIR, and
the fixture's conditions (Linux as root with sshd, or the Linux tier's
container); otherwise every test is skipped with the reason."""
import base64
import gzip
import hashlib
import json
import os
import platform
import select
import subprocess
import sys
import time
import unittest
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
from ssh_fixture import Fixture, Unavailable  # noqa: E402

REMOTE = Path(os.environ.get('ATLAS_REMOTE_DIR', ROOT / 'build/remote'))
INSTALLER = ROOT / 'scripts/remote/install.sh'
ARCH = {'x86_64': 'x86_64', 'aarch64': 'aarch64', 'arm64': 'aarch64'}[platform.machine()]


def manifest():
    try:
        found = json.loads((REMOTE / 'manifest.json').read_text())
    except (OSError, ValueError):
        return None
    return found if found.get('build') else None


class Host:
    """The client side of one host: a master, then channels over it."""

    def __init__(self, fixture):
        self.fixture = fixture
        self.socket = fixture.dir / 'cm'
        assert len(str(self.socket)) < 100, self.socket
        self.master = None

    def base(self):
        return ['/usr/bin/ssh', '-F', str(self.fixture.config), '-S', str(self.socket),
                '-o', 'ControlMaster=no', '-o', 'LogLevel=ERROR', '-o', 'ForwardAgent=no', '-T']

    def open(self):
        self.master = subprocess.Popen(
            ['/usr/bin/ssh', '-F', str(self.fixture.config), '-N', '-M', '-S', str(self.socket),
             '-o', 'ControlMaster=yes', '-o', 'ControlPersist=no', '-o', 'ServerAliveInterval=15',
             '-o', 'ServerAliveCountMax=3', '-o', 'ForwardAgent=no', '-o', 'ConnectTimeout=20',
             '-o', 'LogLevel=ERROR', '--', self.fixture.host],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if self.check():
                return
            if self.master.poll() is not None:
                raise AssertionError(self.master.stderr.read().decode())
            time.sleep(.1)
        raise AssertionError('the master never came up')

    def check(self):
        return subprocess.run(['/usr/bin/ssh', '-F', str(self.fixture.config), '-S', str(self.socket),
                               '-O', 'check', '--', self.fixture.host],
                              capture_output=True).returncode == 0

    def run(self, command, input=None, timeout=120):
        return subprocess.run([*self.base(), '--', self.fixture.host, command], input=input,
                              capture_output=True, timeout=timeout)

    def install(self, build, packed, sha=None, size=None, installer=None):
        put = self.run('mkdir -p .noon && cat > .noon/install.sh', input=(installer or INSTALLER).read_bytes())
        assert put.returncode == 0, put.stderr
        return self.run(f'sh .noon/install.sh {build} {sha or hashlib.sha256(packed).hexdigest()} '
                        f'{size if size is not None else len(packed)}', input=packed)

    def attach(self, build, start=True):
        return Client(subprocess.Popen(
            [*self.base(), '--', self.fixture.host,
             f'.noon/runtime/{build}/atlas-runtime attach --data-dir "$HOME/.noon/data" '
             + ('--start' if start else '--no-start')],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE))

    def close(self):
        subprocess.run(['/usr/bin/ssh', '-F', str(self.fixture.config), '-S', str(self.socket),
                        '-O', 'exit', '--', self.fixture.host], capture_output=True)
        if self.master:
            if self.master.poll() is None:
                self.master.terminate()
                self.master.wait(5)
            self.master.stderr.close()


class Client:
    def __init__(self, process):
        self.process = process

    def call(self, method, params=None):
        identity = str(uuid.uuid4())
        self.process.stdin.write((json.dumps({'version': 1, 'id': identity, 'method': method,
                                              'params': params or {}}) + '\n').encode())
        self.process.stdin.flush()
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            ready, _, _ = select.select([self.process.stdout], [], [], .2)
            if not ready:
                continue
            line = self.process.stdout.readline()
            if not line:
                raise EOFError(self.process.stderr.read().decode(errors='replace'))
            reply = json.loads(line)
            if reply.get('id') == identity:
                if 'error' in reply:
                    raise AssertionError(reply['error'])
                return reply['result']
        raise TimeoutError(method)

    def close(self):
        if self.process.poll() is None:
            self.process.stdin.close()
            try:
                self.process.wait(10)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        for stream in (self.process.stdout, self.process.stderr):
            stream.close()


class RemoteHostTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = manifest()
        if not cls.manifest:
            raise unittest.SkipTest(f'no host runtimes in {REMOTE} (scripts/build-remote-runtime.sh)')
        cls.fixture = Fixture()
        try:
            cls.fixture.start()
        except Unavailable as error:
            raise unittest.SkipTest(str(error))
        cls.build = cls.manifest['build']
        cls.packed = (REMOTE / f'atlas-runtime-linux-{ARCH}.gz').read_bytes()
        assert hashlib.sha256(cls.packed).hexdigest() == \
            cls.manifest['files'][f'atlas-runtime-linux-{ARCH}.gz']['sha256']

    @classmethod
    def tearDownClass(cls):
        if hasattr(cls, 'fixture'):
            cls.fixture.stop(remove_home=True)

    def setUp(self):
        self.fixture.kill_user_processes()
        subprocess.run(['rm', '-rf', str(self.fixture.home() / '.noon'),
                        str(self.fixture.home() / 'repo')], check=True)
        self.host = Host(self.fixture)
        self.host.open()
        self.clients = []

    def tearDown(self):
        for client in self.clients:
            client.close()
        self.host.close()

    def attach(self, **options):
        client = self.host.attach(self.build, **options)
        self.clients.append(client)
        return client

    def make_repository(self):
        script = ('set -e; rm -rf repo; mkdir repo; cd repo; git init -q -b main; '
                  'git config user.email t@example.invalid; git config user.name T; '
                  'echo fixture > README.md; git add README.md; git commit -qm fixture; pwd')
        made = self.host.run(f"sh -c '{script}'")
        self.assertEqual(made.returncode, 0, made.stderr)
        return made.stdout.decode().strip()

    def installed(self):
        return sorted(p.name for p in (self.fixture.home() / '.noon/runtime').glob('*')) \
            if (self.fixture.home() / '.noon/runtime').exists() else []

    def test_install_attach_and_a_task_that_outlives_its_connection(self):
        probe = self.host.run(f'test -x .noon/runtime/{self.build}/atlas-runtime && echo present || echo absent')
        self.assertEqual(probe.stdout.decode().strip(), 'absent')
        done = self.host.install(self.build, self.packed)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.decode().strip().splitlines()[-1], f'installed {self.build}')
        self.assertEqual(self.installed(), [self.build])
        version = self.host.run(f'.noon/runtime/{self.build}/atlas-runtime version')
        self.assertEqual(version.stdout.decode().strip(), self.build)
        mode = (self.fixture.home() / '.noon/data').stat().st_mode & 0o777
        self.assertEqual(mode, 0o700)

        repo = self.make_repository()
        client = self.attach()
        hello = client.call('hello')
        self.assertEqual(hello['build'], self.build)
        self.assertEqual(hello['host']['os'], 'linux')
        self.assertEqual(hello['host']['user'], self.fixture.user)
        folders = client.call('host.folders', {'path': str(Path(repo).parent)})
        self.assertTrue(any(folder['path'] == repo and folder['git_repository'] for folder in folders['folders']))
        self.assertNotIn('.git', [folder['name'] for folder in client.call('host.folders', {'path': repo, 'hidden': True})['folders']])
        project = client.call('project.add', {'path': repo})['id']
        identity = str(uuid.uuid4())
        client.call('session.start', dict(id=identity, project_id=project, title='Counter',
                                          provider='Shell', program='/bin/sh',
                                          args=['-c', 'i=0; while true; do i=$((i+1)); echo tick-$i; sleep 1; done']))
        self.wait(client, identity, 'running')
        # The whole connection goes: master and channel.
        client.close()
        self.host.close()
        time.sleep(3)
        self.host = Host(self.fixture)
        self.host.open()
        again = self.attach()
        self.assertEqual(self.wait(again, identity, 'running')['state'], 'running')
        text = b''
        deadline = time.monotonic() + 10
        while b'tick-4' not in text and time.monotonic() < deadline:
            page = again.call('session.output', {'id': identity, 'after': 0})
            text = b''.join(base64.b64decode(c['data']) for c in page['chunks'])
            time.sleep(.3)
        self.assertIn(b'tick-4', text)
        self.attached_task(again, project)
        self.assertTrue(again.call('shutdown')['stopped'])

    def attached_task(self, client, project):
        """AT1: files sent over the connection are in the task's folder on the host."""
        self.assertIn('task_attachments_v1', client.call('hello')['capabilities'])
        made = self.host.run('cat > claude && chmod 700 claude && pwd', input=b'#!/bin/sh\nsleep 600\n')
        identity, content = str(uuid.uuid4()), os.urandom(3 * 256 * 1024 + 5)
        listed = dict(file='1-log.txt', name='a log.txt', kind='file', size=len(content),
                      sha256=hashlib.sha256(content).hexdigest())
        received = 0
        while received < len(content):
            piece = base64.b64encode(content[received:received + 256 * 1024]).decode()
            received = client.call('attachment.put', dict(listed, task=identity, offset=received, data=piece))['received']
        client.call('session.start', dict(id=identity, project_id=project, title='Read it', provider='Claude Code',
                                          program=made.stdout.decode().strip() + '/claude', args=[],
                                          integration='claude_hooks', attachments=[listed]))
        self.wait(client, identity, 'running')
        kept = self.host.run(f'cat .noon/data/task-temp/{identity}/attachments/1-log.txt')
        self.assertEqual(kept.stdout, content)

    def wait(self, client, identity, state, timeout=20):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            session = next(s for s in client.call('snapshot')['sessions'] if s['id'] == identity)
            if session['state'] == state:
                return session
            time.sleep(.2)
        self.fail(f'{identity} never reached {state}: {session}')

    def test_a_tampered_upload_is_refused_and_leaves_nothing(self):
        bad = bytearray(self.packed)
        bad[len(bad) // 2] ^= 0xFF
        done = self.host.install(self.build, bytes(bad), sha=hashlib.sha256(self.packed).hexdigest())
        self.assertEqual(done.returncode, 5, done.stderr)
        self.assertEqual(self.installed(), [])

    def test_a_binary_that_isnt_this_build_is_refused(self):
        done = self.host.install('0.0.0-other', self.packed)
        self.assertEqual(done.returncode, 6, done.stderr)
        self.assertEqual(self.installed(), [])

    def test_an_unsupported_computer_is_refused(self):
        shadow = self.host.run("mkdir -p fakebin && printf '#!/bin/sh\\n[ \"$1\" = -m ] && echo armv7l || echo Linux\\n' > fakebin/uname && chmod +x fakebin/uname")
        self.assertEqual(shadow.returncode, 0, shadow.stderr)
        put = self.host.run('mkdir -p .noon && cat > .noon/install.sh', input=INSTALLER.read_bytes())
        self.assertEqual(put.returncode, 0)
        done = self.host.run(f'PATH="$HOME/fakebin:$PATH" sh .noon/install.sh {self.build} '
                             f'{hashlib.sha256(self.packed).hexdigest()} {len(self.packed)}', input=self.packed)
        self.host.run('rm -rf fakebin')
        self.assertEqual(done.returncode, 3, done.stderr)
        self.assertIn(b'armv7l', done.stderr)
        self.assertEqual(self.installed(), [])

    def test_an_interrupted_upload_is_retried(self):
        half = self.packed[: len(self.packed) // 2]
        done = self.host.install(self.build, half, sha=hashlib.sha256(self.packed).hexdigest(),
                                 size=len(self.packed))
        self.assertEqual(done.returncode, 5)
        self.assertEqual(self.installed(), [])
        done = self.host.install(self.build, self.packed)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.installed(), [self.build])

    def test_attach_without_start_reports_no_runtime(self):
        self.assertEqual(self.host.install(self.build, self.packed).returncode, 0)
        client = self.attach(start=False)
        self.assertEqual(client.process.wait(20), 90)

    def test_older_builds_are_kept_to_two(self):
        runtime = self.fixture.home() / '.noon/runtime'
        for index, name in enumerate(['0.0.1-1+old', '0.0.2-1+older']):
            (runtime / name).mkdir(parents=True)
            os.utime(runtime / name, (time.time() - 100 * (index + 1),) * 2)
        subprocess.run(['chown', '-R', f'{self.fixture.user}:', str(runtime.parent)], check=True)
        self.assertEqual(self.host.install(self.build, self.packed).returncode, 0)
        self.assertEqual(self.installed(), sorted([self.build, '0.0.1-1+old']))


if __name__ == '__main__' and '--container-smoke' in sys.argv:
    from test_remote_resources import main
    main()
    raise SystemExit(0)

if __name__ == '__main__':
    unittest.main(verbosity=2)
