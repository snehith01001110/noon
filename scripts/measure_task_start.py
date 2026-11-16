#!/usr/bin/env python3
"""PL1: how long a task's start takes, phase by phase, with stand-in agents.

    measure_task_start.py [--out DIR] [--alone N] [--together M] [REPO ...]

For each repository (default: this repository, then excalidraw and cal.com from
build/SM17/repos), a disposable local clone gets a private runtime (its own data
folder, removed after), and a stand-in Claude Code (a script that answers the hooks'
SessionStart and waits) starts N tasks one at a time and then M at once. Each start's
phases come from the runtime's own record (`starts.recent`); the medians go to
DIR/starts.json and DIR/table.md (default build/PL1). Nothing touches the original
repositories (only their clones) or the user's Noon data.

Run it with the test environment AGENTS.md's memory names (GIT_TRACE2_* unset)."""
import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'scripts'))
import test_runtime as runtime  # noqa: E402

CORPUS = Path(os.environ.get('ATLAS_CORPUS_REPOS', Path.home() / 'Documents/atlas/build/SM17/repos'))
FAKE_CLAUDE = '''#!/usr/bin/env python3
import json, pathlib, subprocess, sys, time
plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir')+1])
identity = sys.argv[sys.argv.index('--session-id')+1]
hooks = json.loads((plugin/'hooks/hooks.json').read_text())['hooks']
command = hooks['SessionStart'][0]['hooks'][0]['command']
subprocess.run(command, shell=True, input=json.dumps({'hook_event_name':'SessionStart','session_id':identity,'source':'startup'}).encode())
print('stand-in agent ready', flush=True)
time.sleep(600)
'''
PHASES = ['checks', 'login_environment', 'agent_check', 'waiting', 'checkout', 'baseline', 'copies',
          'supervisor_start', 'launch_lock', 'agent_setup', 'spawn']


def wait(client, ids, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        states = {s['id']: s['state'] for s in client.call('snapshot')['sessions'] if s['id'] in ids}
        if all(states.get(i) not in (None, 'preparing') for i in ids):
            bad = {i: s for i, s in states.items() if s != 'running'}
            if bad:
                raise SystemExit(f'starts failed: {bad}')
            return
        time.sleep(.02)
    raise SystemExit('timed out waiting for the starts')


def measure(repo, alone, together, scratch):
    clone = scratch / repo.name
    subprocess.run(['git', 'clone', '-q', '--local', str(repo), str(clone)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    files = int(subprocess.check_output(['git', '-C', str(clone), 'ls-files', '-z']).count(b'\0'))
    fake = scratch / f'claude-{repo.name}'
    fake.write_text(FAKE_CLAUDE)
    fake.chmod(0o700)
    client = runtime.Client(scratch / f'state-{repo.name}')
    records = {'alone': [], 'together': []}
    try:
        client.call('hello')
        project = client.call('project.add', {'path': str(clone)})['id']

        def start():
            identity = str(uuid.uuid4())
            client.call('session.start', dict(id=identity, project_id=project, title='measure the start', provider='Claude Code',
                                              program=str(fake), args=[], integration='claude_hooks'))
            return identity

        def stop(ids):
            for identity in ids:
                client.call('session.stop', {'id': identity})
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                states = {s['id']: s['state'] for s in client.call('snapshot')['sessions'] if s['id'] in ids}
                if all(states.get(i) in ('stopped', 'exited') for i in ids):
                    return
                time.sleep(.05)

        for _ in range(alone):
            identity = start()
            wait(client, {identity}, 120)
            records['alone'].append(identity)
            stop([identity])
        group = [start() for _ in range(together)]
        wait(client, set(group), 300)
        records['together'] = group
        stop(group)
        recent = {s['session_id']: s for s in client.call('starts.recent')['starts']}
    finally:
        client.close()
    result = {'repository': repo.name, 'files': files}
    for kind, ids in records.items():
        starts = [recent[i] for i in ids if i in recent]
        totals = [s['total_s'] for s in starts]
        phases = {p: statistics.median([next((x['s'] for x in s['phases'] if x['name'] == p), 0.0) for s in starts])
                  for p in PHASES} if starts else {}
        sums = [abs(sum(x['s'] for x in s['phases']) - s['total_s']) / max(s['total_s'], 1e-9) for s in starts]
        result[kind] = {'starts': len(starts), 'median_total_s': statistics.median(totals) if totals else None,
                        'max_total_s': max(totals) if totals else None, 'median_phase_s': phases,
                        'phases_sum_off_max': max(sums) if sums else None, 'records': starts}
    return result


def table(results):
    lines = ['| Repository (files) | Starts | Median total | Max | ' + ' | '.join(PHASES) + ' |',
             '| --- | --- | --- | --- | ' + ' | '.join('---' for _ in PHASES) + ' |']
    for result in results:
        for kind in ('alone', 'together'):
            r = result[kind]
            lines.append(f"| {result['repository']} ({result['files']:,}) | {r['starts']} {kind} | {r['median_total_s']:.2f} s | "
                         f"{r['max_total_s']:.2f} s | " + ' | '.join(f"{r['median_phase_s'][p]:.2f}" for p in PHASES) + ' |')
    return '\n'.join(lines) + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--out', default=str(ROOT / 'build/PL1'))
    parser.add_argument('--alone', type=int, default=10)
    parser.add_argument('--together', type=int, default=4)
    parser.add_argument('repos', nargs='*')
    args = parser.parse_args()
    repos = [Path(r).resolve() for r in args.repos] or [ROOT, CORPUS / 'excalidraw', CORPUS / 'calcom']
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    results = []
    with tempfile.TemporaryDirectory(prefix='atlas-measure-start-') as temp:
        scratch = Path(temp).resolve()
        for repo in repos:
            result = measure(repo, args.alone, args.together, scratch)
            results.append(result)
            print(f"{repo.name}: alone median {result['alone']['median_total_s']:.2f} s, "
                  f"{args.together} together median {result['together']['median_total_s']:.2f} s", flush=True)
    (out / 'starts.json').write_text(json.dumps(results, indent=1) + '\n')
    (out / 'table.md').write_text(table(results))
    print(table(results))
    off = max(r[k]['phases_sum_off_max'] for r in results for k in ('alone', 'together'))
    if off > .05:
        raise SystemExit(f'phases are {off:.1%} off their total (over 5 %)')


if __name__ == '__main__':
    main()
