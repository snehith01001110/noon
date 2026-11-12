#!/usr/bin/env python3
"""Extracted Linux payload through real OpenSSH on any fixture-capable Mac."""
import base64
import json
import os
from pathlib import Path
import time
import uuid
from ssh_container_fixture import ContainerSSHFixture
from test_remote_host import Host,RemoteHostTests


def main():
    remote=Path(os.environ['ATLAS_REMOTE_DIR']).resolve()
    manifest=json.loads((remote/'manifest.json').read_text())
    with ContainerSSHFixture() as fixture:
        (fixture.dir/'known_hosts').write_text(f'[127.0.0.1]:{fixture.port} '+(fixture.dir/'host_ed25519.pub').read_text())
        fixture.exec('su','-','noon','-c','git init -q -b main repo && cd repo && git config user.name fixture && git config user.email fixture@example.invalid && echo fixture > file.txt && git add . && git commit -qm fixture')
        host=Host(fixture);host.open();client=None
        try:
            # Exercise the existing unsupported-host oracle before installation;
            # adapt only its filesystem inventory to this remote container.
            unsupported=RemoteHostTests('test_an_unsupported_computer_is_refused')
            unsupported.host=host;unsupported.build=manifest['build']
            native_machine=host.run('uname -m').stdout.decode().strip()
            unsupported.packed=(remote/f'atlas-runtime-linux-{native_machine}.gz').read_bytes()
            unsupported.installed=lambda: sorted(host.run('if test -d .noon/runtime; then ls -1 .noon/runtime; fi').stdout.decode().splitlines())
            unsupported.test_an_unsupported_computer_is_refused()
            machine=host.run('uname -m').stdout.decode().strip()
            name=f'atlas-runtime-linux-{machine}.gz'
            result=host.install(manifest['build'],(remote/name).read_bytes(),manifest['files'][name]['sha256'],installer=remote/'install.sh')
            assert result.returncode==0,result.stderr
            client=host.attach(manifest['build'])
            hello=client.call('hello')
            assert hello['build']==manifest['build'] and hello['host']['os']=='linux'
            project=client.call('project.add',{'path':'/home/noon/repo'})['id']
            identity=str(uuid.uuid4())
            client.call('session.start',{'id':identity,'project_id':project,'title':'embedded payload demo','provider':'Shell','program':'/bin/sh','args':['-c','echo ready; while IFS= read -r line; do echo "fixture:$line"; done']})
            deadline=time.monotonic()+30
            while True:
                snapshot=client.call('snapshot')
                baseline=next(s for s in snapshot['sessions'] if s['id']==identity)
                if baseline['state']=='running':break
                assert baseline['state'] not in ('failed','exited','interrupted'),baseline
                assert time.monotonic()<deadline,'Fixture task stayed in preparation'
                time.sleep(.05)
            client.close();client=host.attach(manifest['build'])
            snapshot=client.call('snapshot')
            retained=next(s for s in snapshot['sessions'] if s['id']==identity)
            assert retained['state']=='running',retained
            assert all(retained.get(key)==baseline.get(key) for key in ['workspace','branch','base_commit','created_at'])
            client.call('session.input',{'id':identity,'data':base64.b64encode(b'preserved\n').decode()})
            deadline=time.monotonic()+10
            while True:
                page=client.call('session.output',{'id':identity,'after':0})
                text=b''.join(base64.b64decode(c['data']) for c in page['chunks'])
                if b'fixture:preserved' in text:break
                assert time.monotonic()<deadline,'Extracted payload lost terminal input/output'
                time.sleep(.05)
            client.call('shutdown')
            print('PASS extracted Linux payload: install/checksum/exact hello build, task survival and input/output over real OpenSSH',flush=True)
        finally:
            if client:client.close()
            host.close()
        print('Extracted helper fixture evidence:',fixture.dir,flush=True)


if __name__=='__main__':main()
