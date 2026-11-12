#!/usr/bin/env python3
"""SH7: private OpenSSH/Linux latency, compression and multi-host app load.

No application launch, real account/key/repository/agent or system alerts.
--netem specifies the target one-way milliseconds. A bounded timestamped
localhost forwarding pipeline is calibrated against independent hello round trips
to account for macOS timer overshoot; timing bars remain at 80/200 ms RTT.
"""
import argparse
import base64
import concurrent.futures
import hashlib
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import threading
import time
import uuid
from contextlib import ExitStack
from ssh_container_fixture import ContainerSSHFixture
from test_remote_host import Host

ROOT = Path(__file__).resolve().parents[1]


class RemoteRPC:
    def __init__(self, process):
        self.process = process
        self.lock = threading.Lock()
        self.pending = {}
        self.counter = 0
        self.bytes = 0
        self.reader = threading.Thread(target=self.receive, daemon=True)
        self.reader.start()

    def receive(self):
        try:
            for line in self.process.stdout:
                reply = json.loads(line)
                self.bytes += len(line)
                with self.lock: future = self.pending.pop(reply.get('id'), None)
                if future:
                    if 'error' in reply: future.set_exception(RuntimeError(str(reply['error'])))
                    else: future.set_result(reply['result'])
        finally:
            with self.lock:
                waiting = list(self.pending.values())
                self.pending.clear()
            for future in waiting: future.set_exception(EOFError('Fixture relay closed'))

    def submit(self, method, params=None):
        with self.lock:
            if len(self.pending) >= 64: raise RuntimeError('Fixture request bound exceeded')
            self.counter += 1
            identity = str(self.counter)
            future = concurrent.futures.Future()
            self.pending[identity] = future
            self.process.stdin.write((json.dumps({'version': 1, 'id': identity, 'method': method, 'params': params or {}})+'\n').encode())
            self.process.stdin.flush()
            return future

    def call(self, method, params=None, timeout=25):
        return self.submit(method, params).result(timeout)

    def close(self):
        if self.process.poll() is None:
            self.process.stdin.close()
            try: self.process.wait(10)
            except subprocess.TimeoutExpired: self.process.terminate(); self.process.wait(5)
        self.reader.join(2)
        self.process.stdout.close()
        self.process.stderr.close()


def relay(host, build):
    return RemoteRPC(subprocess.Popen([*host.base(), '--', host.fixture.host,
        f'.noon/runtime/{build}/atlas-runtime attach --data-dir "$HOME/.noon/data" --start'],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE))


def timed(operation):
    start = time.monotonic()
    value = operation()
    return (time.monotonic()-start)*1000, value


def stats(values):
    ordered = sorted(values)
    return {'p50': round(statistics.median(values), 3), 'p95': round(ordered[math.ceil(.95*len(ordered))-1], 3), 'max': round(max(values), 3), 'samples': len(values)}


def known_key(fixture):
    (fixture.dir/'known_hosts').write_text(f'[127.0.0.1]:{fixture.port} '+(fixture.dir/'host_ed25519.pub').read_text())


def prepare(fixture, files=0, map_files=0):
    script = '''from pathlib import Path
import subprocess
home=Path('/home/noon')
for name,count in [('repo',FILES),('map-repo',MAP_FILES)]:
 if not count and name!='repo': continue
 root=home/name; root.mkdir(exist_ok=True)
 for i in range(count):
  parent=root/f'area-{i//1000:03}' if name=='map-repo' else root
  parent.mkdir(exist_ok=True)
  (parent/f'fixture-{i:06}.txt').write_text('private fixture\\n')
 if not count: (root/'fixture.txt').write_text('private fixture\\n')
 for args in [['init','-q','-b','main'],['config','user.name','fixture'],['config','user.email','fixture@example.invalid'],['add','.'],['commit','-qm','fixture']]:
  subprocess.run(['git','-C',str(root),*args],check=True)
'''.replace('MAP_FILES', str(map_files)).replace('FILES', str(files))
    fixture.exec('su', '-', 'noon', '-c', 'python3 -c '+__import__('shlex').quote(script))


def install(host, remote, manifest):
    machine = host.run('uname -m').stdout.decode().strip()
    name = f'atlas-runtime-linux-{machine}.gz'
    result = host.install(manifest['build'], (remote/name).read_bytes(), manifest['files'][name]['sha256'])
    if result.returncode: raise RuntimeError(result.stderr.decode())


def wait_map(client, project):
    client.call('project.architecture.refresh', {'id': project})
    deadline = time.monotonic()+180
    while time.monotonic() < deadline:
        state = client.call('project.architecture.read', {'id': project})
        if state['job']['state'] == 'failed': raise RuntimeError(str(state))
        if state.get('full') and state['job']['state'] == 'idle': return state['full']
        time.sleep(.2)
    raise TimeoutError('100,000-file fixture did not map')


def read_map(client, project, header, expected_files):
    digest = hashlib.sha256()
    count = 0
    for collection in ['entities','relations','evidence','contexts','coverage','occurrences']:
        cursor = None
        for _ in range(10000):
            params = {'id': project, 'publication_id': header['publication_id'], 'collection': collection}
            if cursor: params['cursor'] = cursor
            page = client.call('project.architecture.records', params)
            records = page['records']; count += len(records)
            digest.update(json.dumps(records, sort_keys=True).encode())
            cursor = page.get('next_cursor')
            if not cursor: break
        else: raise RuntimeError('Unbounded map pagination')
    # This is the large payload the whole-map app actually asks for (LM6).
    cursor = None; files = 0; revision = None; pages = 0
    start = time.monotonic()
    for _ in range(10000):
        params = {'id':project}
        if cursor: params['cursor'] = cursor
        page = client.call('project.map.files', params)
        assert page['status']=='complete', page.get('status')
        assert page['publication_id']==header['publication_id']
        if revision is None: revision = page['revision']
        assert page['revision']==revision and page['first']==files
        assert page['files_total']==expected_files
        assert page['files'], 'Empty whole-map file page'
        files += len(page['files']); pages += 1
        digest.update(json.dumps(page,sort_keys=True).encode())
        cursor = page.get('next_cursor')
        if not cursor: break
    else: raise RuntimeError('Unbounded whole-map pagination')
    assert files==expected_files
    return {'records':count,'files':files,'file_pages':pages,'whole_map_ms':round((time.monotonic()-start)*1000,3),'hash':digest.hexdigest()}


def echo(client, project, characters):
    identity = str(uuid.uuid4())
    client.call('session.start', {'id': identity,'project_id':project,'title':'latency fixture demo','provider':'Shell','program':'/bin/sh','args':['-c','stty -echo -icanon; printf fixture-ready; cat']}, timeout=60)
    after = 0
    try:
        ready = ''
        while 'fixture-ready' not in ready:
            page = client.call('session.output', {'id':identity,'after':after,'wait_ms':2000})
            for chunk in page['chunks']:
                ready += base64.b64decode(chunk['data']).decode(errors='replace'); after = chunk['seq']
        samples = []
        for i in range(characters):
            char = bytes([97+i%26])
            output = client.submit('session.output', {'id':identity,'after':after,'wait_ms':2000})
            start = time.monotonic()
            sent = client.submit('session.input', {'id':identity,'data':base64.b64encode(char).decode()})
            page = output.result(10)
            text = b''.join(base64.b64decode(c['data']) for c in page['chunks'])
            if text != char: raise RuntimeError(f'Echo lost/reordered bytes: {text!r} != {char!r}')
            after = page['chunks'][-1]['seq']
            samples.append((time.monotonic()-start)*1000)
            sent.result(10)
        return stats(samples)
    finally: client.call('session.stop', {'id':identity})


def measure_one(delay, args, remote, manifest):
    with ContainerSSHFixture(network_proxy=True) as fixture:
        known_key(fixture)
        prepare(fixture, files=args.files, map_files=args.map_files)
        original = fixture.config.read_text()
        measurements = []
        # Calibrate away the fixture's VM/SSH baseline so 40 means a measured
        # ~80 ms round trip, rather than 80 ms plus VM scheduling/transport.
        pilot = Host(fixture); pilot.open()
        pilot_client = None
        try:
            install(pilot, remote, manifest)
            pilot_client = relay(pilot, manifest['build']); pilot_client.call('hello', timeout=60)
            project = pilot_client.call('project.add', {'path':'/home/noon/repo'})['id']
            map_project = pilot_client.call('project.add', {'path':'/home/noon/map-repo'})['id']
            header = wait_map(pilot_client, map_project)
            deadline = time.monotonic()+180
            while True:
                page = pilot_client.call('project.map.files', {'id':map_project})
                if page['status']=='complete':
                    assert page['files_total']==args.map_files
                    break
                if time.monotonic() >= deadline: raise TimeoutError('Whole-map code graph did not complete')
                time.sleep(.2)
            baseline_rtt = stats([timed(lambda: pilot_client.call('hello'))[0] for _ in range(30)])
        finally:
            if pilot_client: pilot_client.close()
            pilot.close()
        fixture.proxy.delay = max(.001, (2*delay-baseline_rtt['p50'])/2000)
        calibration = []
        probe = Host(fixture); probe.open(); probe_client = None
        try:
            probe_client = relay(probe, manifest['build']); probe_client.call('hello')
            for _ in range(4):
                sample = stats([timed(lambda: probe_client.call('hello'))[0] for _ in range(12)])
                calibration.append({'delay_ms':1000*fixture.proxy.delay,'roundtrip_ms':sample})
                difference = 2*delay-sample['p50']
                if abs(difference) <= 2: break
                fixture.proxy.delay = max(.001, fixture.proxy.delay+difference/2000)
        finally:
            if probe_client: probe_client.close()
            probe.close()
        for compression in [False, True]:
            fixture.config.write_text(original+'  Compression '+('yes' if compression else 'no')+'\n')
            host = Host(fixture); host.open()
            client = None
            try:
                client = relay(host, manifest['build']); hello = client.call('hello', timeout=60)
                assert 'output_wait_v1' in hello['capabilities']
                actual_rtt = stats([timed(lambda: client.call('hello'))[0] for _ in range(20)])
                samples = [timed(lambda: client.call('snapshot'))[0] for _ in range(10)]
                file_times = [timed(lambda: client.call('files.list', {'root':{'project':project},'dir':''}))[0] for _ in range(5)]
                pages = []
                for _ in range(3):
                    size = client.bytes
                    ms, value = timed(lambda: read_map(client, map_project, header, args.map_files))
                    pages.append({'ms':round(ms,3),'bytes':client.bytes-size, **value})
                entry = {'compression':compression,'rtt_ms':2*delay,'fixture_baseline_rtt_ms':baseline_rtt,'calibration':calibration,'one_way_delay_ms':round(1000*fixture.proxy.delay,3),'actual_roundtrip_ms':actual_rtt,'snapshot_ms':stats(samples),'files_list_ms':stats(file_times),'map_reads':pages,'echo_ms':echo(client,project,args.characters)}
                measurements.append(entry)
                print(json.dumps(entry), flush=True)
            finally:
                if client: client.close()
                host.close()
        # Local helper baseline via container API, same data/publication and methods.
        binary = f'/home/noon/.noon/runtime/{manifest["build"]}/atlas-runtime'
        process = subprocess.Popen([fixture.engine,'exec','-i',fixture.name,'su','-','noon','-c',f'{binary} attach --data-dir /home/noon/.noon/data --start'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        local = RemoteRPC(process)
        try:
            local.call('hello')
            baseline = stats([timed(lambda: local.call('files.list', {'root':{'project':project},'dir':''}))[0] for _ in range(5)])
        finally: local.close()
        for entry in measurements:
            entry['local_files_baseline_ms'] = baseline
            entry['pass'] = abs(entry['actual_roundtrip_ms']['p50']-2*delay) <= 5 and entry['echo_ms']['p95'] <= 2*delay+40 and entry['files_list_ms']['p95'] <= 4*delay+baseline['p95']
            entry['fixture_evidence'] = str(fixture.dir)
        return measurements


def measure_hosts(args, remote, manifest):
    with ExitStack() as stack:
        hosts = []
        data = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix='noon-sh7-load-')))
        entries = []
        identities = []
        for number in range(args.count):
            fixture = stack.enter_context(ContainerSSHFixture(network_delay_ms=100))
            known_key(fixture); prepare(fixture)
            host = Host(fixture); host.open(); stack.callback(host.close)
            install(host, remote, manifest)
            client = relay(host, manifest['build'])
            try:
                client.call('hello', timeout=60)
                project = client.call('project.add', {'path':'/home/noon/repo'})['id']
                ids = []
                for _ in range(7):
                    identity = str(uuid.uuid4()); ids.append(identity)
                    client.call('session.start', {'id':identity,'project_id':project,'title':'multi-host fixture demo','provider':'Shell','program':'/bin/sh','args':['-c', 'i=0; while :; do i=$((i+1)); echo "$i" >> fixture.txt; printf "fixture:%s\\n" "$i"; sleep 1; done']}, timeout=60)
                deadline = time.monotonic()+30
                while not all(next(s for s in client.call('snapshot')['sessions'] if s['id']==identity)['state']=='running' for identity in ids):
                    if time.monotonic() >= deadline: raise RuntimeError('Multi-host tasks did not start')
                    time.sleep(.1)
            finally: client.close()
            command = [*host.base(), '--', fixture.host, f'.noon/runtime/{manifest["build"]}/atlas-runtime attach --data-dir "$HOME/.noon/data" --start']
            entries.append({'alias':f'fixture-{number}','arguments':command[1:]})
            hosts.append(host); identities.append(ids)
        configuration = data/'load.json'
        configuration.write_text(json.dumps({'dataDirectory':str(data),'hosts':entries,'seconds':args.seconds,'tasks':7*args.count,'disableInspections':os.environ.get('ATLAS_SH7_DISABLE_INSPECTIONS')=='1'}))
        output = args.json.with_name('app-load.json')
        subprocess.run(['bash',str(ROOT/'scripts/measure_remote_store.sh'),str(configuration),str(output)],check=True)
        for host,ids in zip(hosts,identities):
            client = relay(host, manifest['build'])
            try:
                snapshot = client.call('snapshot')
                assert all(next(s for s in snapshot['sessions'] if s['id']==identity)['state']=='running' for identity in ids), 'App shutdown ended host tasks'
                client.call('shutdown')
            finally: client.close()
        result = json.loads(output.read_text())
        result['ssh_masters'] = len(hosts)
        result['ssh_relays_while_measuring'] = len(entries)
        result['shutdown_preserves_tasks'] = True
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--netem', type=int, action='append', help='target one-way ms, repeat for 40/100; calibrated forwarding pipeline')
    parser.add_argument('--count', type=int, default=3)
    parser.add_argument('--seconds', type=float, default=30)
    parser.add_argument('--load-only', action='store_true')
    parser.add_argument('--skip-load', action='store_true')
    parser.add_argument('--characters', type=int, default=200)
    parser.add_argument('--files', type=int, default=20000)
    parser.add_argument('--map-files', type=int, default=100000)
    parser.add_argument('--json', type=Path, required=True)
    args = parser.parse_args()
    if not 1 <= args.count <= 5 or not 0 < args.seconds <= 3600 or not 1 <= args.characters <= 10000:
        parser.error('count must be 1–5, seconds 0–3600, and characters 1–10000')
    if not 1 <= args.files <= 250000 or not 1 <= args.map_files <= 250000:
        parser.error('file fixtures must contain 1–250000 files')
    if not args.skip_load and 'ATLAS_PRIVATE_BUILD' not in os.environ:
        parser.error('Set ATLAS_PRIVATE_BUILD to isolated Debug derived data, or use --skip-load')
    args.json.parent.mkdir(parents=True,exist_ok=True)
    remote = Path(os.environ['ATLAS_REMOTE_DIR']).resolve()
    manifest = json.loads((remote/'manifest.json').read_text())
    result = {'fixture':'private Linux sshd; timestamped bounded TCP delay pipeline (not kernel netem)','files':args.files,'map_files':args.map_files,'characters':args.characters,'measurements':[]}
    if args.load_only:
        result['app_load'] = measure_hosts(args, remote, manifest)
        result['pass'] = result['app_load']['pass']
        args.json.write_text(json.dumps(result,indent=2)+'\n')
        return
    for delay in args.netem or [40,100]:
        result['measurements'] += measure_one(delay,args,remote,manifest)
        args.json.parent.mkdir(parents=True,exist_ok=True);args.json.write_text(json.dumps(result,indent=2)+'\n')
    pairs = [result['measurements'][i:i+2] for i in range(0,len(result['measurements']),2)]
    # Require the benefit at every measured RTT; compare like-for-like publication hashes.
    comparisons = []
    for off,on in pairs:
        assert off['map_reads'][0]['hash'] == on['map_reads'][0]['hash']
        gain = 1-statistics.median(p['whole_map_ms'] for p in on['map_reads'])/statistics.median(p['whole_map_ms'] for p in off['map_reads'])
        comparisons.append({'rtt_ms':off['rtt_ms'],'map_gain_percent':round(100*gain,2),'echo_change_ms':round(on['echo_ms']['p95']-off['echo_ms']['p95'],3),'qualifies':gain >= .30 and on['echo_ms']['p95'] <= off['echo_ms']['p95']+5})
    result['compression_comparisons'] = comparisons
    result['compression_default'] = all(c['qualifies'] for c in comparisons)
    result['pass'] = all(m['pass'] for m in result['measurements'])
    if not args.skip_load:
        result['app_load'] = measure_hosts(args, remote, manifest)
        result['pass'] = result['pass'] and result['app_load']['pass']
    args.json.write_text(json.dumps(result,indent=2)+'\n')
    if not result['pass']: raise SystemExit(1)


if __name__ == '__main__': main()
