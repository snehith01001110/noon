#!/usr/bin/env python3
"""SH3 disposable SSH stand-in. All state is under ATLAS_FAKE_SSH_DIR."""
import json, os, select, signal, sys, time
from pathlib import Path
root = Path(os.environ['ATLAS_FAKE_SSH_DIR'])
args = sys.argv[1:]
with (root / 'arguments.jsonl').open('a') as log:
    log.write(json.dumps(args) + '\n')
ready = root / 'master-ready'
if '-G' in args:
    print('controlpath ' + str(root / 'borrowed') if (root / 'borrowed-ready').exists() else 'controlpath none')
    sys.exit(0)
if '-O' in args:
    action = args[args.index('-O') + 1]
    borrowed = str(root / 'borrowed') in args
    if action == 'check' and ((root / 'network-down').exists() or (root / 'transient-exit').exists()): sys.exit(255)
    if action == 'check': sys.exit(0 if (root / 'borrowed-ready' if borrowed else ready).exists() else 255)
    if action == 'exit':
        ready.unlink(missing_ok=True)
        (root / 'master-exited').touch()
        sys.exit(0)
if '-N' in args:
    (root / 'master-pid').write_text(str(os.getpid()))
    if (root / 'reject').exists():
        print('Connection refused', flush=True); sys.exit(255)
    print('Are you sure you want to continue connecting (yes/no/[fingerprint])? ', end='', flush=True)
    if sys.stdin.readline().strip() != 'yes': sys.exit(255)
    ready.touch()
    while ready.exists(): time.sleep(.05)
    sys.exit(0)
command = args[-1]
if 'uname -s' in command:
    print('Darwin\narm64' if (root / 'unsupported').exists() else 'Linux\nx86_64')
    if (root / 'installed').exists(): print((root / 'bundle-build').read_text() if (root / 'bundle-build').exists() else 'test-build')
elif 'cat >' in command:
    (root / 'installer-upload').write_bytes(sys.stdin.buffer.read())
elif 'sh "$HOME/.noon/install.sh"' in command:
    (root / 'payload-upload').write_bytes(sys.stdin.buffer.read())
    (root / 'installed').touch()
elif ' attach ' in command:
    with (root / 'attachments').open('a') as log: log.write('attach\n')
    while True:
        if (root / 'replace').exists():
            print(json.dumps({'id':'','version':1,'error':{'code':'replaced','message':'Another Noon connected.'}}), flush=True)
            break
        if (root / 'drop-once').exists():
            (root / 'drop-once').unlink(); break
        if not select.select([sys.stdin], [], [], .05)[0]: continue
        line = sys.stdin.readline()
        if not line: break
        req = json.loads(line)
        if req['method'] == 'hello':
            while (root / 'heartbeat-hang').exists(): time.sleep(.01)
        build = (root / 'hello-build').read_text() if (root / 'hello-build').exists() else 'test-build'
        result = {'protocol_version':1,'runtime_version':'0.1.0','build':build,'capabilities':[] if (root / 'no-idle-capability').exists() else ['shutdown_if_idle_v1'],'max_sessions':32}
        if req['method'] == 'snapshot':
            active = int((root / 'active-tasks').read_text()) if (root / 'active-tasks').exists() else 0
            sessions = [{'id':'fixture-task','project_id':'fixture-project','title':'demo','provider':'Shell','program':'/bin/sh','args':[],'workspace':'/fixture','branch':'demo','state':'running','created_at':1,'attention':False}] if active else []
            result = {'projects':[],'drafts':[],'sessions':sessions}
        if req['method'] == 'shutdown' and req.get('params',{}).get('if_idle'):
            if (root / 'replace-after-idle-ack').exists():
                print(json.dumps({'version':1,'id':req['id'],'result':{'stopped':True}}), flush=True)
                print(json.dumps({'version':1,'id':'','error':{'code':'replaced','message':'Another Noon connected.'}}), flush=True); break
            if (root / 'refuse-idle').exists():
                (root / 'idle-refused').touch(); result = {'stopped':False,'reason':'tasks_running','count':1}
            else:
                (root / 'helper-stopped').touch()
                (root / 'hello-build').write_text((root / 'bundle-build').read_text())
                print(json.dumps({'version':1,'id':req['id'],'result':{'stopped':True}}), flush=True); break
        if req['method'] == 'shutdown' and not req.get('params',{}).get('if_idle'): (root / 'helper-stopped').touch()
        print(json.dumps({'version':1,'id':req['id'],'result':result}), flush=True)
else:
    print('Unexpected fake SSH command', file=sys.stderr); sys.exit(2)
