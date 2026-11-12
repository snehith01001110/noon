#!/usr/bin/env python3
"""Real Linux helper idle/restart probe, using a private Debug helper/sshd."""
import os
from pathlib import Path
import subprocess
import time
import uuid
from ssh_container_fixture import ContainerSSHFixture
from test_remote_host import Client


def check_idle():
    with ContainerSSHFixture() as fixture:
        arch = fixture.exec('uname', '-m').stdout.decode().strip()
        target = {'aarch64': 'aarch64', 'x86_64': 'x86_64'}[arch] + '-unknown-linux-musl'
        binary = Path(os.environ.get('ATLAS_IDLE_FIXTURE_BINARY', Path(__file__).resolve().parents[1] / 'Runtime/target' / target / 'debug/atlas-runtime'))
        if not binary.is_file(): raise RuntimeError(f'Build the private Linux Debug helper for the idle probe: {binary}')
        key = (fixture.dir / 'host_ed25519.pub').read_text().strip()
        (fixture.dir / 'known_hosts').write_text(f'[127.0.0.1]:{fixture.port} {key}\n')
        fixture.run('exec', '-i', fixture.name, 'python3', '-c',
                    "import os,sys,pwd; p='/home/noon/fixture-debug-runtime'; open(p,'wb').write(sys.stdin.buffer.read()); os.chmod(p,0o700); u=pwd.getpwnam('noon'); os.chown(p,u.pw_uid,u.pw_gid)", input=binary.read_bytes(), capture_output=True)
        fixture.exec('su', '-', 'noon', '-c', 'git init -q -b main repo && cd repo && git config user.name fixture && git config user.email fixture@example.com && echo fixture > file.txt && git add file.txt && git commit -qm fixture')
        def attach():
            return Client(subprocess.Popen(['/usr/bin/ssh', '-F', str(fixture.config), '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', 'ForwardAgent=no', '-o', 'ClearAllForwardings=yes', '-T', '--', fixture.host,
                'ATLAS_IDLE_EXIT_SECS=2 /home/noon/fixture-debug-runtime attach --data-dir /home/noon/idle-fixture --start'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE))
        def pids():
            return fixture.exec('sh', '-c', "pgrep -f '^/home/noon/fixture-debug-runtime serve ' || true").stdout.strip()
        client = attach()
        try:
            project = client.call('project.add', {'path': '/home/noon/repo'})['id']
            identity = str(uuid.uuid4())
            client.call('session.start', {'id': identity, 'project_id': project, 'title': 'idle fixture demo', 'provider': 'Shell', 'program': '/bin/sh', 'args': ['-c', 'while :; do sleep 1; done']})
            refusal = client.call('shutdown', {'if_idle': True})
            assert refusal == {'stopped': False, 'reason': 'tasks_running', 'count': 1}, refusal
        finally: client.close()
        time.sleep(3)
        assert pids(), 'Disconnected helper exited with an active task'
        client = attach()
        try:
            snapshot = client.call('snapshot')
            assert any(s['id'] == identity and s['state'] == 'running' for s in snapshot['sessions'])
            client.call('session.stop', {'id': identity})
            deadline = time.monotonic() + 10
            while next(s for s in client.call('snapshot')['sessions'] if s['id'] == identity)['state'] not in ('stopped', 'exited'):
                assert time.monotonic() < deadline
                time.sleep(.05)
        finally: client.close()
        deadline = time.monotonic() + 10
        while pids():
            assert time.monotonic() < deadline, 'Idle helper did not exit'
            time.sleep(.1)
        log = fixture.exec('cat', '/home/noon/idle-fixture/Logs/runtime.log').stdout
        assert b'no client and nothing running; exiting' in log
        client = attach()
        try:
            snapshot = client.call('snapshot')
            assert any(p['id'] == project for p in snapshot['projects'])
            assert any(s['id'] == identity and s['state'] in ('stopped', 'exited') for s in snapshot['sessions'])
            client.call('shutdown')
        finally: client.close()
        print('PASS Linux idle/restart: active task refuses idle shutdown and survives disconnect; idle helper exits; next attach restores project/history', flush=True)
        print('Idle fixture evidence:', fixture.dir, flush=True)


if __name__ == '__main__': check_idle()
