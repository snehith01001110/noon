#!/usr/bin/env python3
"""PF1: the task service under many agents, as the app drives it.

Starts N stand-in agents in one project (output floods, TUI-like redraw loops,
workspace writers and typing echoes) and, while they run, sends what the app
sends: a snapshot every second, the open task's output every 100 ms, every
task's Changes every 3 s, the activity feed, and typing into the echo tasks.
Reports latencies (p50/p95/max), the runtime's and supervisors' CPU and
memory, and checks the targets. No installed agent runs; a private repository
and data folder are used.

    python3 scripts/measure_load.py [--agents 10] [--seconds 20] [--json out.json]
"""
import argparse
import base64
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BINARY = Path(os.environ.get('ATLAS_RUNTIME', ROOT / 'Runtime/target/debug/atlas-runtime'))


class Client:
    """One connection with requests in flight together, as the app's RuntimeClient
    sends them: replies are matched by ID, so a slow inspection doesn't hold
    the others up."""
    def __init__(self, directory, stderr=subprocess.DEVNULL):
        self.process = subprocess.Popen([str(BINARY), 'serve', '--data-dir', str(directory)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=stderr)
        self.lock = threading.Lock()
        self.counter = 0
        self.waiting = {}
        threading.Thread(target=self.receive, daemon=True).start()

    def receive(self):
        for line in self.process.stdout:
            message = json.loads(line)
            slot = self.waiting.pop(message.get('id'), None)
            if slot:
                slot[1].append(message)
                slot[0].set()
        for event, box in list(self.waiting.values()):
            event.set()

    def call(self, method, params=None, timeout=30):
        with self.lock:
            self.counter += 1
            identity = str(self.counter)
            slot = (threading.Event(), [])
            self.waiting[identity] = slot
            self.process.stdin.write(json.dumps(dict(version=1, id=identity, method=method, params=params or {})).encode() + b'\n')
            self.process.stdin.flush()
        if not slot[0].wait(timeout) or not slot[1]:
            raise TimeoutError(f'{method}: no reply in {timeout} s')
        response = slot[1][0]
        if 'error' in response:
            raise RuntimeError(f"{method}: {response['error']['message']}")
        return response['result']

    def close(self):
        try:
            self.call('shutdown', timeout=10)
        except Exception:  # noqa: BLE001 - already gone
            pass
        self.process.stdin.close()
        self.process.wait(timeout=10)

REDRAW = "perl -e '$|=1; for(;;){print \"\\e[2K\\rWorking \".$i++; select(undef,undef,undef,0.003)}'"
WRITER = "i=0; while :; do echo $i > \"file-$((i % 50)).txt\"; i=$((i+1)); sleep 0.02; done"
KINDS = [('flood', 'yes agent-output'), ('redraw', REDRAW), ('writer', WRITER), ('echo', 'stty -echo; cat')]
# Out of every 10 agents: 2 echoes, 2 floods, 3 redraws, 3 writers; any count
# from 2 has an echo to type into.
MIX = ['echo', 'flood', 'redraw', 'writer', 'echo', 'flood', 'redraw', 'writer', 'redraw', 'writer']
TARGETS = {'input_p95': .15, 'input_max': 1.0, 'snapshot_p95': .15, 'output_p95': .15, 'changes_p95': 1.5}


def percentiles(values):
    values = sorted(values)
    if not values:
        return {'n': 0}
    pick = lambda q: values[min(len(values) - 1, int(len(values) * q))]
    return {'n': len(values), 'p50': round(pick(.5), 4), 'p95': round(pick(.95), 4), 'max': round(values[-1], 4)}


def tree_usage(root_pid):
    """CPU % and RSS (MiB) of the runtime and of its supervisors (agents excluded)."""
    rows = subprocess.run(['ps', '-axo', 'pid=,ppid=,%cpu=,rss=,command='], capture_output=True, text=True).stdout
    procs = {}
    for line in rows.splitlines():
        parts = line.split(None, 4)
        if len(parts) == 5:
            procs[int(parts[0])] = (int(parts[1]), float(parts[2]), int(parts[3]), parts[4])
    runtime = procs.get(root_pid)
    supervisors = [p for pid, p in procs.items() if p[0] == root_pid and 'supervise' in p[3]]
    return {
        'runtime_cpu': runtime[1] if runtime else None,
        'runtime_rss_mib': round(runtime[2] / 1024, 1) if runtime else None,
        'supervisors': len(supervisors),
        'supervisors_cpu': round(sum(p[1] for p in supervisors), 1),
        'supervisors_rss_mib': round(sum(p[2] for p in supervisors) / 1024, 1),
    }


def run(agents, seconds):
    temp = tempfile.TemporaryDirectory(prefix='atlas-load-')
    root = Path(temp.name).resolve()
    repo = root / 'project'
    repo.mkdir()
    for args in (['init', '-q', '-b', 'main'], ['config', 'user.email', 'a@b'], ['config', 'user.name', 't']):
        subprocess.run(['/usr/bin/git', '-C', str(repo), *args], check=True)
    (repo / 'README.md').write_text('load\n')
    subprocess.run(['/usr/bin/git', '-C', str(repo), 'add', '.'], check=True)
    subprocess.run(['/usr/bin/git', '-C', str(repo), 'commit', '-qm', 'load'], check=True)
    client = Client(root / 'state')

    def call(method, params=None, timeout=30):
        start = time.monotonic()
        result = client.call(method, params, timeout=timeout)
        return result, time.monotonic() - start

    call('hello')
    project = call('project.add', {'path': str(repo)})[0]['id']
    sessions = []
    for index in range(agents):
        kind = MIX[index % len(MIX)]
        command = dict(KINDS)[kind]
        identity = str(uuid.uuid4())
        call('session.start', dict(id=identity, project_id=project, title=f'{kind} {index}', provider='Shell',
                                   program='/bin/sh', args=['-c', command]))
        sessions.append((identity, kind))
    started_at = time.monotonic()
    deadline = started_at + 45  # the runtime's preparation deadline
    while time.monotonic() < deadline:
        listed = {s['id']: s for s in call('snapshot')[0]['sessions']}
        if all(listed.get(i, {}).get('state') == 'running' for i, _ in sessions):
            break
        if any(listed.get(i, {}).get('state') == 'failed' for i, _ in sessions):
            break
        time.sleep(.2)
    failed = {i: listed.get(i, {}).get('error') for i, _ in sessions if listed.get(i, {}).get('state') != 'running'}
    if failed:
        for identity, _ in sessions:
            try:
                call('session.stop', {'id': identity})
            except Exception:  # noqa: BLE001 - a failed one has nothing to stop
                pass
        client.close()
        raise SystemExit(f'{len(failed)} of {agents} agents did not start: {json.dumps(failed, indent=2)}')
    start_seconds = round(time.monotonic() - started_at, 1)
    time.sleep(5)  # warm up: floods fill their retention, writers fill Changes
    # `input`: from sending a keystroke until the echo task's output shows it
    # (polled every 10 ms); `input_request`: the session.input reply alone.
    latency = {name: [] for name in ('input', 'input_request', 'snapshot', 'output', 'changes', 'activity')}
    errors = []
    stop = time.monotonic() + seconds
    echoes = [i for i, kind in sessions if kind == 'echo']
    visible = next(i for i, kind in sessions if kind == 'flood')
    cursor = {'after': 0, 'activity': None}
    usage = []

    def loop(period, action):
        def body():
            while time.monotonic() < stop:
                began = time.monotonic()
                try:
                    action()
                except Exception as error:  # noqa: BLE001 - reported, not hidden
                    errors.append(f'{action.__name__}: {error}')
                time.sleep(max(0, period - (time.monotonic() - began)))
        thread = threading.Thread(target=body, daemon=True)
        thread.start()
        return thread

    def snapshot():
        latency['snapshot'].append(call('snapshot')[1])

    def output():
        page, took = call('session.output', {'id': visible, 'after': cursor['after']})
        latency['output'].append(took)
        if page['chunks']:
            cursor['after'] = page['chunks'][-1]['seq']

    def changes():
        for identity, _ in sessions:
            latency['changes'].append(call('session.changes', {'id': identity})[1])

    def activity():
        params = {} if cursor['activity'] is None else {'cursor': cursor['activity']}
        result, took = call('activity.read', params)
        latency['activity'].append(took)
        cursor['activity'] = result.get('next_cursor', cursor['activity'])

    echo_cursor = {identity: 0 for identity in echoes}

    def typing():
        for identity in echoes:
            token = f'typed-{uuid.uuid4().hex[:12]}'.encode()
            started = time.monotonic()
            latency['input_request'].append(
                call('session.input', {'id': identity, 'data': base64.b64encode(token + b'\n').decode()})[1])
            seen = b''
            while token not in seen and time.monotonic() - started < 2:
                page = call('session.output', {'id': identity, 'after': echo_cursor[identity]})[0]
                for chunk in page['chunks']:
                    seen += base64.b64decode(chunk['data'])
                    echo_cursor[identity] = chunk['seq']
                if token not in seen:
                    time.sleep(.01)
            latency['input'].append(time.monotonic() - started)  # 2 s when it never came back

    def sample():
        usage.append(tree_usage(client.process.pid))

    threads = [loop(1, snapshot), loop(.1, output), loop(3, changes), loop(1, activity), loop(.05, typing), loop(2, sample)]
    for thread in threads:
        thread.join()
    report = {
        'agents': agents,
        'seconds': seconds,
        'all_started_after_s': start_seconds,
        'latency_s': {name: percentiles(values) for name, values in latency.items()},
        'usage': {
            'runtime_cpu_avg': round(sum(u['runtime_cpu'] or 0 for u in usage) / max(1, len(usage)), 1),
            'runtime_cpu_max': max((u['runtime_cpu'] or 0 for u in usage), default=None),
            'runtime_rss_mib_max': max((u['runtime_rss_mib'] or 0 for u in usage), default=None),
            'supervisors': max((u['supervisors'] for u in usage), default=0),
            'supervisors_cpu_avg': round(sum(u['supervisors_cpu'] for u in usage) / max(1, len(usage)), 1),
            'supervisors_rss_mib_max': max((u['supervisors_rss_mib'] for u in usage), default=None),
        },
        'errors': errors[:20],
    }
    for identity, _ in sessions:
        call('session.stop', {'id': identity})
    client.close()
    temp.cleanup()
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--agents', type=int, default=10)
    parser.add_argument('--seconds', type=int, default=20)
    parser.add_argument('--json')
    parser.add_argument('--no-targets', action='store_true', help='report only (for runs past the target load)')
    args = parser.parse_args()
    report = run(args.agents, args.seconds)
    failures = []
    lat = report['latency_s']
    for key, limit in TARGETS.items():
        name, stat = key.rsplit('_', 1)
        value = lat[name].get(stat)
        if value is None or value > limit:
            failures.append(f'{key} {value} > {limit}')
    if report['errors']:
        failures.append(f"{len(report['errors'])} request errors")
    report['failures'] = failures
    text = json.dumps(report, indent=2)
    print(text)
    if args.json:
        Path(args.json).write_text(text + '\n')
    sys.exit(0 if args.no_targets or not failures else 1)


if __name__ == '__main__':
    main()
