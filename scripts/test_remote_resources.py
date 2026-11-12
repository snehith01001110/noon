#!/usr/bin/env python3
"""Extracted Linux payload through real OpenSSH on any fixture-capable Mac."""
import base64
import json
import os
from pathlib import Path
import time
import uuid
from ssh_container_fixture import ContainerSSHFixture
from test_remote_host import Host


def main():
    remote=Path(os.environ['ATLAS_REMOTE_DIR']).resolve()
    manifest=json.loads((remote/'manifest.json').read_text())
    with ContainerSSHFixture() as fixture:
        (fixture.dir/'known_hosts').write_text(f'[127.0.0.1]:{fixture.port} '+(fixture.dir/'host_ed25519.pub').read_text())
        fixture.exec('su','-','noon','-c','git init -q -b main repo && cd repo && git config user.name fixture && git config user.email fixture@example.invalid && echo fixture > file.txt && git add . && git commit -qm fixture')
        host=Host(fixture);host.open();client=None
        try:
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
            client.close();client=host.attach(manifest['build'])
            snapshot=client.call('snapshot')
            assert any(s['id']==identity and s['state']=='running' for s in snapshot['sessions'])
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
