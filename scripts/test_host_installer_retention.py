#!/usr/bin/env python3
"""A running old helper's folder survives pruning, including a spaced HOME."""
import json
import os
from pathlib import Path
import shlex
import subprocess
from ssh_container_fixture import ContainerSSHFixture
from test_remote_host import Host,Client


def main():
    previous=Path(os.environ['ATLAS_PREVIOUS_REMOTE_DIR']).resolve()
    current=Path(os.environ['ATLAS_REMOTE_DIR']).resolve()
    with ContainerSSHFixture() as fixture:
        (fixture.dir/'known_hosts').write_text(f'[127.0.0.1]:{fixture.port} '+(fixture.dir/'host_ed25519.pub').read_text())
        host=Host(fixture);host.open();client=None
        home='/home/noon/space home';base=home+'/.noon/runtime'
        def install(bundle):
            manifest=json.loads((bundle/'manifest.json').read_text())
            machine=host.run('uname -m').stdout.decode().strip()
            name=f'atlas-runtime-linux-{machine}.gz';payload=(bundle/name).read_bytes()
            script=home+'/.noon/install.sh'
            put=host.run('umask 077; mkdir -p '+shlex.quote(home+'/.noon')+' && cat > '+shlex.quote(script),input=(bundle/'install.sh').read_bytes())
            assert put.returncode==0,put.stderr
            command='HOME='+shlex.quote(home)+' sh '+shlex.quote(script)+' '+shlex.quote(manifest['build'])+' '+manifest['files'][name]['sha256']+' '+str(len(payload))
            result=host.run(command,input=payload)
            assert result.returncode==0,result.stderr
            return manifest['build']
        try:
            old=install(previous);binary=base+'/'+old+'/atlas-runtime'
            command='HOME='+shlex.quote(home)+' '+shlex.quote(binary)+' attach --data-dir '+shlex.quote(home+'/.noon/data')+' --start'
            client=Client(subprocess.Popen([*host.base(),'--',fixture.host,command],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE))
            assert client.call('hello')['build']==old
            keeper=base+'/0.2.0-2+fixture';unused=base+'/0.1.0-1+unused'
            made=host.run('mkdir -p '+shlex.quote(keeper)+' '+shlex.quote(unused)+'; touch -t 203001010000 '+shlex.quote(keeper)+'; touch -t 200001010000 '+shlex.quote(unused))
            assert made.returncode==0,made.stderr
            new=install(current)
            fixture.exec('test','-x',binary)
            fixture.exec('test','-x',base+'/'+new+'/atlas-runtime')
            fixture.exec('test','-d',keeper)
            fixture.exec('test','!','-e',unused)
            assert client.call('hello')['build']==old
            client.call('shutdown',{'if_idle':True})
            print('PASS installer retention: spaced HOME, running previous helper/binary kept, newest alternate kept, unused older folder removed',flush=True)
        finally:
            if client:client.close()
            host.close()
        print('Installer fixture evidence:',fixture.dir,flush=True)


if __name__=='__main__':main()
