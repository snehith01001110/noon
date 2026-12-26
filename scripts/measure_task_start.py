#!/usr/bin/env python3
"""PL1: how long a task's start takes, phase by phase, with stand-in agents.

    measure_task_start.py [--out DIR] [--alone N] [--together M]
                          [--siblings N] [--build-files N] [REPO ...]

For each repository (default: this repository, then excalidraw and cal.com from
build/SM17/repos), a disposable local clone gets a private runtime (its own data
folder, removed after), and a stand-in Claude Code (a script that answers the hooks'
SessionStart and waits) starts N tasks one at a time and then M at once. Each start's
phases come from the runtime's own record (`starts.recent`); the medians go to
DIR/starts.json and DIR/table.md (default build/PL1). Nothing touches the original
repositories (only their clones) or the user's Noon data.

`--siblings` gives the clone that many more worktrees, each with an ignored build folder
of `--build-files` files, as other tasks leave them (#187). The column `disk_walk` is the
part of each checkout in which ISO measured the worktrees while the project's lock was held,
read from Git's own trace: the time between the two Git commands ISO runs before and after it.
A creator measures them before it takes the lock, which counts as `waiting`.

Run it with the test environment AGENTS.md's memory names (GIT_TRACE2_* unset)."""
import argparse
import datetime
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


def add_siblings(clone, count, files, scratch):
    with (clone / '.git/info/exclude').open('a') as exclude:
        exclude.write('/measured-build/\n')
    for n in range(count):
        sibling = scratch / f'sibling-{clone.name}-{n}'
        subprocess.run(['git', '-C', str(clone), 'worktree', 'add', '-q', '-b', f'sibling-{n}', str(sibling)],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for f in range(files):
            if f % 100 == 0:
                folder = sibling / 'measured-build' / str(f // 10_000) / str(f // 100)
                folder.mkdir(parents=True)
            (folder / f'{f}.o').write_bytes(b'x')


def disk_walks(trace):
    """Each task's seconds between ISO's submodule check and its branch lookup. The project's
    lock is held for both, so no other task's commands come between them."""
    began, ended = {}, []
    for file in trace.iterdir():
        for line in file.read_text().splitlines():
            event = json.loads(line)
            if event['event'] not in ('start', 'atexit'):
                continue
            at = datetime.datetime.fromisoformat(event['time'].replace('Z', '+00:00')).timestamp()
            if event['event'] == 'start':
                began[event['sid']] = (at, event['argv'])
            elif '--show-superproject-working-tree' in began.get(event['sid'], (0, []))[1]:
                ended.append(at)
    walks = {}
    for at, argv in began.values():
        for argument in argv:
            if argument.startswith('refs/heads/atlas/'):
                before = [e for e in ended if e <= at]
                identity = argument.removeprefix('refs/heads/atlas/')
                if before:
                    walks[identity] = min(walks.get(identity, float('inf')), at - max(before))
    return walks


def measure(repo, alone, together, scratch, siblings=0, build_files=0):
    clone = scratch / repo.name
    subprocess.run(['git', 'clone', '-q', '--local', str(repo), str(clone)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    files = int(subprocess.check_output(['git', '-C', str(clone), 'ls-files', '-z']).count(b'\0'))
    fake = scratch / f'claude-{repo.name}'
    fake.write_text(FAKE_CLAUDE)
    fake.chmod(0o700)
    add_siblings(clone, siblings, build_files, scratch)
    trace = scratch / f'trace-{repo.name}'
    trace.mkdir()
    os.environ['GIT_TRACE2_EVENT'] = str(trace)  # the runtime's Git, and its workers'
    try:
        client = runtime.Client(scratch / f'state-{repo.name}')
    finally:
        del os.environ['GIT_TRACE2_EVENT']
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
    walks = disk_walks(trace)
    result = {'repository': repo.name, 'files': files, 'siblings': siblings, 'build_files': build_files}
    for kind, ids in records.items():
        starts = [recent[i] for i in ids if i in recent]
        totals = [s['total_s'] for s in starts]
        phases = {p: statistics.median([next((x['s'] for x in s['phases'] if x['name'] == p), 0.0) for s in starts])
                  for p in PHASES} if starts else {}
        sums = [abs(sum(x['s'] for x in s['phases']) - s['total_s']) / max(s['total_s'], 1e-9) for s in starts]
        result[kind] = {'starts': len(starts), 'median_total_s': statistics.median(totals) if totals else None,
                        'max_total_s': max(totals) if totals else None, 'median_phase_s': phases,
                        'median_disk_walk_s': statistics.median([walks.get(i, 0.0) for i in ids]) if ids else None,
                        'phases_sum_off_max': max(sums) if sums else None, 'records': starts}
    return result


def table(results):
    lines = ['| Repository (files) | Starts | Median total | Max | ' + ' | '.join(PHASES) + ' | disk_walk |',
             '| --- | --- | --- | --- | --- | ' + ' | '.join('---' for _ in PHASES) + ' |']
    for result in results:
        for kind in ('alone', 'together'):
            r = result[kind]
            lines.append(f"| {result['repository']} ({result['files']:,}) | {r['starts']} {kind} | {r['median_total_s']:.2f} s | "
                         f"{r['max_total_s']:.2f} s | " + ' | '.join(f"{r['median_phase_s'][p]:.2f}" for p in PHASES)
                         + f" | {r['median_disk_walk_s']:.2f} |")
    return '\n'.join(lines) + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--out', default=str(ROOT / 'build/PL1'))
    parser.add_argument('--alone', type=int, default=10)
    parser.add_argument('--together', type=int, default=4)
    parser.add_argument('--siblings', type=int, default=0)
    parser.add_argument('--build-files', type=int, default=20_000)
    parser.add_argument('repos', nargs='*')
    args = parser.parse_args()
    repos = [Path(r).resolve() for r in args.repos] or [ROOT, CORPUS / 'excalidraw', CORPUS / 'calcom']
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    results = []
    with tempfile.TemporaryDirectory(prefix='atlas-measure-start-') as temp:
        scratch = Path(temp).resolve()
        for repo in repos:
            result = measure(repo, args.alone, args.together, scratch, args.siblings, args.build_files)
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
