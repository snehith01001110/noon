#!/usr/bin/env python3
"""One throwaway Linux host: previous/current/synthetic-newer bundle lifecycle."""
import json
import os
from pathlib import Path
import subprocess
import sys
from ssh_container_fixture import ContainerSSHFixture


def main():
    old=Path(os.environ['ATLAS_PREVIOUS_REMOTE_DIR']).resolve()
    current=Path(os.environ['ATLAS_REMOTE_DIR']).resolve()
    newer=Path(os.environ['ATLAS_NEWER_REMOTE_DIR']).resolve()
    old_build=json.loads((old/'manifest.json').read_text())['build']
    with ContainerSSHFixture() as fixture:
        (fixture.dir/'known_hosts').write_text(f'[127.0.0.1]:{fixture.port} '+(fixture.dir/'host_ed25519.pub').read_text())
        fixture.exec('su','-','noon','-c','git init -q -b main repo && cd repo && git config user.name fixture && git config user.email fixture@example.invalid && echo fixture > file.txt && git add . && git commit -qm fixture')
        fixture.install_claude_fixture()
        process=subprocess.Popen([sys.argv[1],str(fixture.config),str(old),str(current),str(newer),str(fixture.dir/'data')],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        try:
            for line in process.stdout:
                if line.startswith('FIXTURE_ACTION '):
                    action=line.strip().split()[1]
                    if action=='verify-old-binary':fixture.exec('test','-x',f'/home/noon/.noon/runtime/{old_build}/atlas-runtime')
                    elif action=='verify-terminal-ready':
                        fixture.exec('sh', '-c', 'for i in $(seq 50); do if test -s /home/noon/update-fixture-terminal.pid; then kill -0 "$(cat /home/noon/update-fixture-terminal.pid)" && exit 0; fi; sleep 0.1; done; exit 1')
                    elif action=='verify-terminal-closed':
                        fixture.exec('sh', '-c', 'pid="$(cat /home/noon/update-fixture-terminal.pid)"; test ! -e "/proc/$pid/stat" || test "$(awk \'{print $3}\' "/proc/$pid/stat")" = Z')
                    else:raise RuntimeError(action)
                    process.stdin.write('done\n');process.stdin.flush()
                else:print(line.rstrip(),flush=True)
            code=process.wait()
            if code:raise SystemExit(code)
        finally:
            if process.poll() is None:process.terminate();process.wait(10)
            process.stdin.close();process.stdout.close()
        print('Upgrade fixture evidence:',fixture.dir,flush=True)


if __name__=='__main__':main()
