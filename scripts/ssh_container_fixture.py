#!/usr/bin/env python3
"""A disposable Linux SSH server reachable from a native Mac harness.

No host account, real key or user repository is used. Only containers with
this object's randomly generated id are ever stopped or removed.
"""
import hashlib
import json
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]

class Unavailable(Exception):
    pass

class ContainerSSHFixture:
    def __init__(self, identity_passphrase="", network_proxy=False, network_delay_ms=0):
        self.identity_passphrase = identity_passphrase
        self.network_proxy = network_proxy or network_delay_ms > 0
        self.network_delay_ms = network_delay_ms
        self.proxy = None
        self.engine = next((shutil.which(e) for e in ('docker', 'podman', 'container') if shutil.which(e)), None)
        self.dir = Path(tempfile.mkdtemp(prefix='noon-ssh-mac-', dir='/tmp'))
        self.name = 'noon-ssh-test-' + uuid.uuid4().hex[:12]
        self.host = 'noon-fixture'
        self.config = self.dir / 'ssh_config'
        self.started = False
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0)); self.port = sock.getsockname()[1]
    def run(self, *args, **kwargs):
        return subprocess.run([self.engine, *args], check=True, **kwargs)
    def start(self):
        if not self.engine: raise Unavailable('The native SSH harness needs Docker, Podman or Apple container. Not run.')
        for key in ['id_ed25519', 'host_ed25519']:
            subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', self.identity_passphrase if key == 'id_ed25519' else '', '-C', 'noon-disposable-fixture', '-f', str(self.dir / key)], check=True)
        digest = hashlib.sha256(b''.join((ROOT / 'scripts/linux' / name).read_bytes() for name in ['SSH.Dockerfile','ssh-host-entrypoint.sh'])).hexdigest()[:12]
        image = 'noon-ssh-fixture:sh3-' + digest
        if subprocess.run([self.engine, 'image', 'inspect', image], capture_output=True).returncode:
            self.run('build', '-t', image, '-f', str(ROOT / 'scripts/linux/SSH.Dockerfile'), str(ROOT / 'scripts/linux'))
        self.started = True
        self.run('run', '-d', '--name', self.name, '--cap-add', 'NET_ADMIN', '-p', f'127.0.0.1:{self.port}:2222', '-v', f'{self.dir}:/fixture:ro', image)
        self.started = True
        self.wait_ready()
        if self.network_proxy:
            from ssh_network_proxy import SSHNetworkProxy
            self.proxy = SSHNetworkProxy(self.port, self.network_delay_ms)
            self.port = self.proxy.port
        self.config.write_text('\n'.join([
            f'Host {self.host}', '  HostName 127.0.0.1', f'  Port {self.port}', '  User noon',
            f'  IdentityFile "{self.dir}/id_ed25519"', '  IdentitiesOnly yes', '  IdentityAgent none',
            f'  UserKnownHostsFile "{self.dir}/known_hosts"', '  StrictHostKeyChecking ask', '']))
        return self.wait_ready()
    def wait_ready(self):
        for _ in range(200):
            try:
                with socket.create_connection(('127.0.0.1', self.port), .2) as sock:
                    sock.settimeout(.2)
                    if sock.recv(128).startswith(b'SSH-'): return self
            except OSError: pass
            time.sleep(.1)
        raise Unavailable('The disposable SSH server did not become ready.')
    def exec(self, *args):
        return self.run('exec', self.name, *args, capture_output=True)
    def install_claude_fixture(self):
        fake_claude = """#!/usr/bin/env python3
import json, pathlib, subprocess, sys
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
resumed = '--resume' in sys.argv
identity = sys.argv[sys.argv.index('--resume' if resumed else '--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
print('ARGS:'+json.dumps(sys.argv[1:]), flush=True)
subprocess.run(hooks['SessionStart'][0]['hooks'][0]['command'], shell=True, input=json.dumps({'hook_event_name':'SessionStart', 'session_id':identity, 'source':'resume' if resumed else 'startup'}).encode(), check=True)
for line in sys.stdin: print('GOT:'+line.strip(), flush=True)
"""
        self.exec('python3', '-c', "from pathlib import Path; import os,pwd; p=Path('/home/noon/fixture-claude'); p.write_text(" + repr(fake_claude) + "); p.chmod(0o700); u=pwd.getpwnam('noon'); os.chown(p,u.pw_uid,u.pw_gid)")
    def kill_helper(self):
        self.exec('sh', '-c', "pkill -KILL -f '^/home/noon/.noon/runtime/.*/atlas-runtime serve ' || true")
    def reboot(self):
        self.run('stop', self.name)
        self.run('start', self.name)
        self.wait_ready()
    def drop_network(self, seconds=40):
        if not self.proxy: raise Unavailable('The packet-loss probe needs its private forwarding proxy.')
        self.proxy.pause(seconds)
    def change_key(self):
        for p in [self.dir/'host_ed25519', self.dir/'host_ed25519.pub']: p.unlink()
        subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(self.dir/'host_ed25519')], check=True)
        self.run('stop', self.name)
        self.run('start', self.name)
        self.wait_ready()
    def stop(self):
        if self.proxy: self.proxy.close(); self.proxy = None
        if self.started:
            try:
                helper_log = self.exec('cat', '/home/noon/.noon/data/Logs/runtime.log')
                (self.dir/'helper.log').write_bytes(helper_log.stdout)
            except subprocess.CalledProcessError:
                pass
            subprocess.run([self.engine, 'logs', self.name], stdout=(self.dir/'sshd.log').open('wb'), stderr=subprocess.STDOUT)
            subprocess.run([self.engine, 'stop', self.name], capture_output=True)
            subprocess.run([self.engine, 'rm', self.name], capture_output=True)
            self.started = False
    def __enter__(self):
        try: return self.start()
        except BaseException:
            self.stop(); raise
    def __exit__(self, *args): self.stop()
