#!/usr/bin/env python3
"""SH2: a disposable SSH host for Noon's host tests. Never a real host of the
user's, never a real key.

On Linux as root with OpenSSH's server installed, it runs `sshd` on a private
port with its own host key and config, logging in as a throwaway user `noon`
(created once). On a Mac the host tests run inside the Linux tier's container
(`scripts/verify.sh linux`, scripts/linux/Dockerfile has the server), where
both are true. Otherwise it says so and exits 2.

    python3 scripts/ssh_fixture.py start [--dir D] [--port 2222]
    python3 scripts/ssh_fixture.py stop  [--dir D]

`start` prints the fixture as JSON: {"dir", "config", "host": "noon-fixture",
"port", "user"}; connect with `ssh -F <config> noon-fixture`. The client key
and known_hosts live in the fixture folder; the first connection's host key
question is ssh's own (StrictHostKeyChecking ask unless --accept-new).

Tests import `Fixture` and use it as a context manager."""
import argparse
import json
import os
import pwd
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
USER = 'noon'


class Unavailable(Exception):
    pass


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


class Fixture:
    def __init__(self, folder=None, port=None, accept_new=True, user=USER):
        self.dir = Path(folder or tempfile.mkdtemp(prefix='noon-ssh-', dir=os.environ.get('ATLAS_TEST_TMPDIR')))
        self.dir.mkdir(parents=True, exist_ok=True)
        os.chmod(self.dir, 0o700)
        self.port = port or free_port()
        self.accept_new = accept_new
        self.user = user
        self.process = None
        self.config = self.dir / 'ssh_config'
        self.host = 'noon-fixture'

    # -- the host's side -------------------------------------------------
    def _local_possible(self):
        return sys.platform.startswith('linux') and os.geteuid() == 0 and shutil.which('sshd') \
            or (Path('/usr/sbin/sshd').exists() and os.geteuid() == 0)

    def _ensure_user(self):
        try:
            entry = pwd.getpwnam(self.user)
        except KeyError:
            subprocess.run(['useradd', '-m', '-s', '/bin/bash', self.user], check=True)
            entry = pwd.getpwnam(self.user)
        # A login needs an unlocked account (no password: keys only).
        subprocess.run(['usermod', '-p', '*', self.user], check=True)
        return entry

    def home(self):
        return Path(pwd.getpwnam(self.user).pw_dir)

    def start(self):
        if not self._local_possible():
            raise Unavailable('The SSH fixture needs Linux as root with OpenSSH\'s server '
                              '(apt-get install openssh-server), or a container runtime.')
        entry = self._ensure_user()
        key = self.dir / 'id_ed25519'
        if not key.exists():
            subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-C', 'noon-fixture', '-f', str(key)], check=True)
        host_key = self.dir / 'host_ed25519'
        if not host_key.exists():
            self.regenerate_host_key()
        authorized = self.dir / 'authorized_keys'
        authorized.write_text((self.dir / 'id_ed25519.pub').read_text())
        os.chmod(authorized, 0o644)
        os.chmod(self.dir, 0o755)  # sshd reads authorized_keys as the user
        (self.dir / 'sshd_config').write_text('\n'.join([
            f'Port {self.port}', 'ListenAddress 127.0.0.1', f'HostKey {host_key}',
            f'AuthorizedKeysFile {authorized}', 'StrictModes no', 'PasswordAuthentication no',
            'KbdInteractiveAuthentication no', 'UsePAM no', f'AllowUsers {self.user}',
            f'PidFile {self.dir / "sshd.pid"}', 'Subsystem sftp internal-sftp',
            'AllowAgentForwarding yes', 'LogLevel VERBOSE', '']))
        Path('/run/sshd').mkdir(exist_ok=True)
        log = open(self.dir / 'sshd.log', 'ab')
        self.process = subprocess.Popen(['/usr/sbin/sshd', '-D', '-e', '-f', str(self.dir / 'sshd_config')],
                                        stdout=log, stderr=log, start_new_session=True)
        (self.dir / 'sshd.pid.fixture').write_text(str(self.process.pid))
        self.write_client_config()
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            try:
                socket.create_connection(('127.0.0.1', self.port), timeout=.5).close()
                break
            except OSError:
                if self.process.poll() is not None:
                    raise Unavailable((self.dir / 'sshd.log').read_text())
                time.sleep(.05)
        return self

    def regenerate_host_key(self):
        host_key = self.dir / 'host_ed25519'
        for path in (host_key, host_key.with_suffix('.pub')):
            path.unlink(missing_ok=True)
        subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(host_key)], check=True)

    def restart(self):
        """sshd again on the same port (a rebooted host)."""
        self.stop_sshd()
        self.start()

    def write_client_config(self):
        self.config.write_text('\n'.join([
            f'Host {self.host}', '  HostName 127.0.0.1', f'  Port {self.port}', f'  User {self.user}',
            f'  IdentityFile {self.dir / "id_ed25519"}', '  IdentitiesOnly yes',
            f'  UserKnownHostsFile {self.dir / "known_hosts"}',
            f'  StrictHostKeyChecking {"accept-new" if self.accept_new else "ask"}', '']))

    def stop_sshd(self):
        if self.process and self.process.poll() is None:
            os.killpg(self.process.pid, signal.SIGTERM)
            self.process.wait(5)
        self.process = None

    def kill_user_processes(self):
        subprocess.run(['pkill', '-KILL', '-u', self.user], check=False)

    def stop(self, remove_home=False):
        self.stop_sshd()
        self.kill_user_processes()
        if remove_home:
            shutil.rmtree(self.home() / '.noon', ignore_errors=True)

    # -- the client's side -----------------------------------------------
    def ssh(self, *command, input=None, timeout=60, extra=()):
        return subprocess.run(['/usr/bin/ssh', '-F', str(self.config), *extra, self.host, *command],
                              input=input, capture_output=True, timeout=timeout)

    def describe(self):
        return {'dir': str(self.dir), 'config': str(self.config), 'host': self.host,
                'port': self.port, 'user': self.user}

    def __enter__(self):
        return self.start()

    def __exit__(self, *exc):
        self.stop(remove_home=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['start', 'stop'])
    parser.add_argument('--dir')
    parser.add_argument('--port', type=int)
    parser.add_argument('--ask', action='store_true', help='ask before trusting the host key')
    args = parser.parse_args()
    folder = Path(args.dir or ROOT / 'build/ssh-fixture')
    fixture = Fixture(folder, args.port, accept_new=not args.ask)
    if args.action == 'start':
        try:
            fixture.start()
        except Unavailable as error:
            print(error, file=sys.stderr)
            sys.exit(2)
        fixture.process = None  # keep it running after this script exits
        print(json.dumps(fixture.describe()))
    else:
        pidfile = folder / 'sshd.pid.fixture'
        if pidfile.exists():
            try:
                os.killpg(int(pidfile.read_text()), signal.SIGTERM)
            except ProcessLookupError:
                pass
        fixture.kill_user_processes()


if __name__ == '__main__':
    main()
