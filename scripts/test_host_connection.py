#!/usr/bin/env python3
"""Runs the native Swift host connection against one disposable Linux sshd."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
from ssh_container_fixture import ContainerSSHFixture, Unavailable

parser = argparse.ArgumentParser()
parser.add_argument('binary')
parser.add_argument('--removal-only', action='store_true')
args = parser.parse_args()
remote = Path(os.environ.get('ATLAS_REMOTE_DIR', 'build/remote')).resolve()
manifest = json.loads((remote/'manifest.json').read_text())
def run_fixture(fixture, mode=None):
    fingerprint = subprocess.check_output(['ssh-keygen','-lf',str(fixture.dir/'host_ed25519')],text=True).split()[1]
    command = [args.binary,str(fixture.config),str(remote),str(fixture.dir/'data'),fingerprint,manifest['build']]
    if mode: command.append(mode)
    process = subprocess.Popen(command,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    try:
        for line in process.stdout:
            if line.startswith('FIXTURE_ACTION '):
                action = line.strip().split()[1]
                if action == 'kill-helper': fixture.kill_helper()
                elif action == 'change-host-key': fixture.change_key()
                elif action == 'drop-network': fixture.drop_network()
                elif action == 'reboot': fixture.reboot()
                else: raise RuntimeError('Unknown fixture action')
                process.stdin.write('done\n'); process.stdin.flush()
            else: print(line.rstrip(),flush=True)
        code = process.wait()
        print('Fixture evidence:',fixture.dir,flush=True)
        if code: raise SystemExit(code)
    finally:
        if process.poll() is None: process.terminate(); process.wait(10)
        process.stdin.close(); process.stdout.close()

if not args.removal_only:
    with ContainerSSHFixture(network_proxy=True) as fixture:
        # The server's entire home and repository are private to this container.
        fixture.exec('su', '-', 'noon', '-c', "git init -q -b main repo && cd repo && git config user.name fixture && git config user.email fixture@example.com && echo fixture > file.txt && git add file.txt && git commit -qm fixture")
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
        fixture.exec('python3', '-c', "from pathlib import Path; import os,pwd; p=Path('/home/noon/fixture-claude'); p.write_text(" + repr(fake_claude) + "); p.chmod(0o700); u=pwd.getpwnam('noon'); os.chown(p,u.pw_uid,u.pw_gid)")
        run_fixture(fixture)
with ContainerSSHFixture(identity_passphrase="noon-fixture-passphrase") as removal:
    run_fixture(removal, 'remove-only')
    removal.exec('test', '!', '-e', '/home/noon/.noon')
    removal.exec('sh','-c', "! pgrep -f '^/home/noon/.noon/runtime/.*/atlas-runtime serve '")
    print('PASS Linux host removal: no installation or helper process remains', flush=True)

if not args.removal_only:
    from test_host_idle import check_idle
    check_idle()
