#!/usr/bin/env python3
"""SK1: the runtime under sustained load, as the app drives it.

A large synthetic project (TypeScript, Python and Go files importing their
neighbours; its size from the profile, below) is mapped, then stand-in agents (shell
tasks, started one after another) write in their workspaces for a while:
their own files, a shared few (so tasks meet), an ignored one; they commit,
switch branches and check their folder out again. Meanwhile the app's polling
runs: a snapshot, the activity feed and the whole map's live rows every
second, the coordination and every task's Changes every 3 s.

It measures and checks:
- **overlay latency, per task:** a new file written into a task's workspace
  (a marker every 5 s, whatever happened to the last) appears in its overlay
  (`project.map.live`) within 5 s at p95 for every task, and none is still
  missing after 60 s (timeouts are counted on their own);
- the requests' latencies (p95);
- memory staying flat (the runtime's and the code graph indexer's, half to
  half) and the indexer never restarting;
- forecasts following the changes;
- after the writers stop, every task's overlay converging to its worktree's
  changes against the base (each file's status) within 60 s;
- no runtime stop, no request errors (busy refusals counted, at most 5 %).

A report, samples and the runtime's own log go to `build/Soak/<run>/`
(`--out`), a partial one when the run stops early. No installed agent runs;
a private repository and data folder are used. A busy Mac makes latencies
worse: the load average is recorded, with a warning when it is above the
cores at the start.

Two profiles: `realistic` (the gate: 20,000 files, 3 agents, 15 minutes,
what the first users run) and `stress` (100,000 files, 8 agents, 30 minutes,
reported, not required). Explicit `--files`, `--agents` and `--minutes`
override the profile's.

    python3 scripts/soak.py [--profile realistic|stress] [--minutes N] [--files N] [--agents N] [--out DIR]
"""
import argparse
from collections import defaultdict
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid

import measure_load as load

ROOT = Path(__file__).resolve().parents[1]
GIT = '/usr/bin/git'
# The files every agent touches.
SHARED = 12
# A workspace written every 0.2 s is never quiet for LM4's 1 s, so its delta
# goes at the 3 s cap; the marker is looked for every second, and the delta
# is applied: 3 s + 2 s, for the slowest task.
TARGETS = {'snapshot_p95': .5, 'activity_p95': .5, 'live_p95': 1.0, 'coordination_p95': 5.0, 'changes_p95': 3.0}
OVERLAY_TASK_P95, MARKER_TIMEOUT, MARKER_EVERY = 5.0, 60.0, 5.0
# Memory in the run's second half may exceed its first half's peak by at most
# this (MiB, or share, whichever is more): the runtime, then the indexer,
# whose caches warm in the first half.
RSS = {'runtime': (16, .15), 'indexer': (64, .15)}
# The runtime refuses a third concurrent repository inspection ("refresh
# shortly"), as the app expects; counted, not an error, up to this share.
BUSY_SHARE = .05


def git(repo, *args):
    return subprocess.run([GIT, '-C', str(repo), *args], check=True, capture_output=True, text=True).stdout


def fixture(repo, files):
    """A project of `files` source files in folders of 100: half TypeScript,
    a quarter Python and a quarter Go, each importing a neighbour."""
    repo.mkdir(parents=True)
    git(repo, 'init', '-q', '-b', 'main')
    git(repo, 'config', 'user.email', 'soak@example.com')
    git(repo, 'config', 'user.name', 'soak')
    (repo / 'go.mod').write_text('module example.com/soak\n\ngo 1.22\n')
    (repo / '.gitignore').write_text('build/\n')
    for n in range(files):
        folder, index = divmod(n, 100)
        kind = n % 4
        if kind in (0, 1):
            path = repo / f'web/p{folder:04}/f{index:02}.ts'
            body = (f"import {{ v{index - 1} }} from './f{index - 1:02}';\n" if index else '') + f'export const v{index} = {n};\n'
        elif kind == 2:
            path = repo / f'py/p{folder:04}/m{index:02}.py'
            body = (f'from . import m{index - 2:02}\n' if index >= 2 else '') + f'V = {n}\n'
        else:
            path = repo / f'go/p{folder:04}/f{index:02}.go'
            body = f'package p{folder:04}\n\nfunc F{index}() int {{ return {n} }}\n'
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body)
        if kind == 2 and index < 4:
            (path.parent / '__init__.py').write_text('')
    for n in range(SHARED):
        path = repo / f'shared/s{n:02}.ts'
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(f'export const s{n} = {n};\n')
    git(repo, 'add', '-A')
    git(repo, 'commit', '-qm', 'soak fixture')
    return git(repo, 'rev-parse', 'HEAD').strip()


def writer(agent, stop_file):
    """The shell loop of agent `agent`, in its workspace: one of its own files
    every 0.2 s; every 10th change a shared file (agent 0 deletes one now and
    then); an ignored file every 25th; a commit every 30 s; a branch of its
    own and back every 2 min; its folder checked out again (its uncommitted
    changes undone) every 5 min. It idles while `stop_file` exists."""
    own = f'web/p{agent:04}'
    return f"""
i=0
while :; do
  if [ -e '{stop_file}' ]; then sleep 0.5; continue; fi
  i=$((i+1))
  f={own}/f$(printf %02d $((i % 100))).ts
  printf 'export const v%d = %d; // agent {agent}\\n' $((i % 100)) $i > "$f"
  if [ $((i % 10)) -eq 0 ]; then printf 'export const s = %d; // agent {agent}\\n' $i > shared/s$(printf %02d $((i % {SHARED}))).ts; fi
  if [ {agent} -eq 0 ] && [ $((i % 400)) -eq 0 ]; then rm -f shared/s00.ts; fi
  if [ $((i % 25)) -eq 0 ]; then mkdir -p build && echo $i > build/out-{agent}.txt; fi
  if [ $((i % 150)) -eq 0 ]; then git add -A >/dev/null 2>&1 && git commit -qm "wip {agent} $i" >/dev/null 2>&1; fi
  if [ $((i % 600)) -eq 0 ]; then git checkout -q -b "b{agent}-$i" 2>/dev/null && git checkout -q - 2>/dev/null; fi
  if [ $((i % 1500)) -eq 0 ]; then git checkout -q -- {own} 2>/dev/null; fi
  echo "agent {agent}: change $i"
  sleep 0.2
done
"""


def expected_overlay(workspace, base, scratch):
    """A worktree's changes against the base, as its overlay should hold them,
    each with its status: its files as they are now (ignored ones never)
    compared with the base exactly, through a private index (`scratch`), so a
    base file deleted in a commit and written again reads modified, not added.
    The task's own index isn't touched."""
    # From a copy of the task's own index, so Git reuses its stat cache rather
    # than hashing every file (seconds a pass on a 100,000-file workspace).
    own = Path(git(workspace, 'rev-parse', '--path-format=absolute', '--git-path', 'index').strip())
    shutil.copyfile(own, scratch)
    env = dict(os.environ, GIT_INDEX_FILE=str(scratch))
    run = lambda *args: subprocess.run([GIT, '-C', str(workspace), *args], check=True, capture_output=True,
                                       text=True, env=env).stdout
    run('add', '-A')
    want = {}
    for line in run('diff', '--cached', '--name-status', '--no-renames', base).splitlines():
        status, path = line.split('\t', 1)
        want[path] = {'A': 'added', 'D': 'deleted'}.get(status[0], 'modified')
    scratch.unlink(missing_ok=True)
    return want


class Soak:
    """One run's client, measurements and pollers."""

    def __init__(self, client, options):
        self.client, self.options = client, options
        self.errors = []
        self.latency = {name: [] for name in ('snapshot', 'activity', 'live', 'coordination', 'changes')}
        self.overlay = defaultdict(list)   # session → seconds to its overlay
        self.timeouts = defaultdict(int)   # session → markers never seen
        self.outstanding = defaultdict(list)  # session → [(path, written at)]
        self.guard = threading.Lock()
        self.busy = {'refused': 0, 'asked': 0}
        self.samples, self.states, self.forecast_changes = [], [], []
        self.forecasts = {}
        self.halt = threading.Event()
        self.sessions, self.workspaces, self.starts = [], {}, []
        self.threads = []
        self.cursor = None

    def call(self, method, params=None, timeout=60):
        start = time.monotonic()
        result = self.client.call(method, params, timeout=timeout)
        return result, time.monotonic() - start

    def inspect(self, method, params):
        """An inspection, as the app asks: a busy refusal is counted, not an error."""
        self.busy['asked'] += 1
        try:
            return self.call(method, params)
        except RuntimeError as error:
            if 'inspections are already in progress' in str(error):
                self.busy['refused'] += 1
                return None, None
            raise

    def live_files(self, project):
        """Each session's overlay as `project.map.live` gives it, retried while busy."""
        for _ in range(20):
            result, _ = self.inspect('project.map.live', {'id': project})
            if result is not None:
                return {s['session']: {f[0]: f[1] for f in s.get('files', [])} for s in result['sessions']}
            time.sleep(.5)
        raise RuntimeError('project.map.live stayed busy')

    def map(self, project):
        target = self.call('project.architecture.refresh', {'id': project})[0]['generation']
        began = time.monotonic()
        while time.monotonic() - began < 900:
            job = self.call('project.architecture.read', {'id': project})[0]['job']
            status = (self.call('activity.read', {'limit': 1})[0].get('codegraph') or {}).get(project) or {}
            if job['state'] == 'idle' and job['generation'] >= target and status.get('state') == 'complete':
                return round(time.monotonic() - began, 1)
            time.sleep(1)
        raise RuntimeError('the map and its code graph base never finished')

    def start_writers(self, project, stop_file):
        """One after another, as a person starts tasks (each workspace is a
        checkout of the whole project)."""
        for agent in range(self.options.agents):
            identity = str(uuid.uuid4())
            began = time.monotonic()
            self.call('session.start', dict(id=identity, project_id=project, title=f'soak writer {agent}',
                                            provider='Shell', program='/bin/sh', args=['-c', writer(agent, stop_file)]),
                      timeout=300)
            self.sessions.append(identity)
            state = {}
            while time.monotonic() - began < 300:
                state = {s['id']: s for s in self.call('snapshot')[0]['sessions']}.get(identity, {})
                if state.get('state') in ('running', 'failed'):
                    break
                time.sleep(.5)
            if state.get('state') != 'running':
                raise RuntimeError(f"writer {agent} didn't run: {state.get('state')}: {state.get('error')}")
            self.starts.append(round(time.monotonic() - began, 1))
            self.workspaces[identity] = Path(state['workspace'])

    def loop(self, until, period, action):
        def body():
            while not self.halt.is_set() and time.monotonic() < until:
                started = time.monotonic()
                try:
                    action()
                except Exception as error:  # noqa: BLE001 - reported, not hidden
                    self.errors.append(f'{action.__name__}: {error}')
                self.halt.wait(max(0, period - (time.monotonic() - started)))
        thread = threading.Thread(target=body, daemon=True)
        thread.start()
        return thread

    def load(self, project):
        """The writers write and the app polls, for `--minutes`."""
        until = time.monotonic() + self.options.minutes * 60
        began = time.monotonic()

        def snapshot():
            self.latency['snapshot'].append(self.call('snapshot')[1])

        def activity():
            params = {} if self.cursor is None else {'cursor': self.cursor}
            result, took = self.call('activity.read', params)
            self.latency['activity'].append(took)
            self.cursor = result.get('next_cursor', self.cursor)
            status = (result.get('codegraph') or {}).get(project) or {}
            if not self.states or self.states[-1] != status.get('state'):
                self.states.append(status.get('state'))
            counts = (result.get('coordination') or {}).get(project) or {}
            if 'forecasts' in counts and (not self.forecast_changes or self.forecast_changes[-1] != counts['forecasts']):
                self.forecast_changes.append(counts['forecasts'])

        def live():
            result, took = self.inspect('project.map.live', {'id': project})
            if result is None:
                return
            self.latency['live'].append(took)
            files = {s['session']: {f[0] for f in s.get('files', [])} for s in result['sessions']}
            now = time.monotonic()
            with self.guard:
                for session, waiting in self.outstanding.items():
                    still = []
                    for path, written in waiting:
                        if path in files.get(session, set()):
                            self.overlay[session].append(now - written)
                            # Seen: it goes (its deletion is a revert of an added file).
                            (self.workspaces[session] / path).unlink(missing_ok=True)
                        else:
                            still.append((path, written))
                    waiting[:] = still

        def mark():
            # Open-loop: every task a new marker every 5 s, whatever happened
            # to its last, so a slow task is sampled as often as a fast one.
            now = time.monotonic()
            with self.guard:
                for session in self.sessions:
                    waiting = self.outstanding[session]
                    for path, written in [w for w in waiting if now - w[1] > MARKER_TIMEOUT]:
                        self.timeouts[session] += 1
                        waiting.remove((path, written))
                    folder = self.workspaces[session] / 'markers'
                    folder.mkdir(exist_ok=True)
                    name = f'm{uuid.uuid4().hex[:10]}.txt'
                    (folder / name).write_text('marker\n')
                    waiting.append((f'markers/{name}', time.monotonic()))

        def coordination():
            result, took = self.inspect('project.coordination.read', {'id': project})
            if result is None:
                return
            self.latency['coordination'].append(took)
            # The forecasts' outcomes, as of the latest reply.
            outcomes = defaultdict(int)
            for pair in result.get('pairs', []) + result.get('unlisted_live', []):
                if pair.get('forecast'):
                    outcomes[pair['forecast'].get('result')] += 1
            self.forecasts = dict(outcomes)

        def changes():
            for session in self.sessions:
                took = self.inspect('session.changes', {'id': session})[1]
                if took is not None:
                    self.latency['changes'].append(took)

        def sample():
            usage = load.tree_usage(self.client.process.pid)
            rows = subprocess.run(['ps', '-axo', 'pid=,ppid=,rss=,command='], capture_output=True, text=True).stdout
            indexer = [line.split(None, 3) for line in rows.splitlines()]
            indexer = [p for p in indexer if len(p) == 4 and int(p[1]) == self.client.process.pid and ' index ' in f' {p[3]} ']
            usage['indexer_pid'] = int(indexer[0][0]) if indexer else None
            usage['indexer_rss_mib'] = round(sum(int(p[2]) for p in indexer) / 1024, 1) if indexer else None
            usage['at_s'] = round(time.monotonic() - began, 1)
            usage['load'] = round(os.getloadavg()[0], 2)
            usage['alive'] = self.client.process.poll() is None
            self.samples.append(usage)

        self.threads = [self.loop(until, 1, snapshot), self.loop(until, 1, activity), self.loop(until, 1, live),
                        self.loop(until, MARKER_EVERY, mark), self.loop(until, 3, coordination),
                        self.loop(until, 3, changes), self.loop(until, 10, sample)]
        for thread in self.threads:
            thread.join()

    def converge(self, project, base, stop_file):
        """The writers stop; every overlay converges to its worktree's changes."""
        stop_file.write_text('stop\n')
        time.sleep(2)
        began = time.monotonic()
        differing = {}
        while time.monotonic() - began < 60:
            files = self.live_files(project)
            differing = {}
            for session in self.sessions:
                scratch = stop_file.parent / f'expected-{session[:8]}.index'
                want, have = expected_overlay(self.workspaces[session], base, scratch), files.get(session, {})
                wrong = sorted(p for p in set(want) | set(have) if want.get(p) != have.get(p))
                if wrong:
                    differing[session[:8]] = [(p, want.get(p), have.get(p)) for p in wrong[:5]]
            if not differing:
                return True, round(time.monotonic() - began, 1), {}
            time.sleep(2)
        return False, round(time.monotonic() - began, 1), differing

    def report(self, options, extra):
        half = len(self.samples) // 2

        def halves(key):
            first = [s[key] or 0 for s in self.samples[:half]]
            second = [s[key] or 0 for s in self.samples[half:]]
            return {'first_half_max': max(first, default=None), 'second_half_max': max(second, default=None)}

        per_task = {session[:8]: load.percentiles(values) for session, values in self.overlay.items()}
        seen = [v for values in self.overlay.values() for v in values]
        pids = [s['indexer_pid'] for s in self.samples if s.get('indexer_pid')]
        return {
            'runtime': str(load.BINARY), 'cores': os.cpu_count(), 'profile': options.profile,
            'files': options.files, 'agents': options.agents, 'minutes': options.minutes,
            'task_start_s': self.starts,
            'load_max': max((s['load'] for s in self.samples), default=None),
            # A Mac busier than its cores makes the latencies the Mac's, not the runtime's.
            'inconclusive_load': max((s['load'] for s in self.samples), default=0) > (os.cpu_count() or 1),
            'overlay': {
                'all': load.percentiles(seen),
                'worst_task_p95': max((p.get('p95', 0) for p in per_task.values()), default=None),
                'per_task': per_task,
                'timeouts': sum(self.timeouts.values()),
                'timeouts_by_task': {s[:8]: n for s, n in self.timeouts.items() if n},
            },
            'latency_s': {name: load.percentiles(values) for name, values in self.latency.items()},
            'rss_mib': {'runtime': halves('runtime_rss_mib'), 'indexer': halves('indexer_rss_mib')},
            'indexer_restarts': len({p for p in pids}) - 1 if pids else None,
            'codegraph_states': self.states,
            'forecast_changes': len(self.forecast_changes),
            'forecast_outcomes': self.forecasts,
            'alive': all(s['alive'] for s in self.samples) and self.client.process.poll() is None,
            'inspections_busy': self.busy,
            'errors': self.errors[:40], 'error_count': len(self.errors),
            **extra,
        }


def run(options):
    out = Path(options.out or ROOT / 'build' / 'Soak' / time.strftime('%Y%m%d-%H%M%S'))
    out.mkdir(parents=True, exist_ok=True)
    parent = os.environ.get('ATLAS_TEST_TMPDIR')
    if parent:
        Path(parent).mkdir(parents=True, exist_ok=True)
    temp = tempfile.TemporaryDirectory(prefix='atlas-soak-', dir=parent)
    root = Path(temp.name).resolve()
    load_start = os.getloadavg()[0]
    if load_start > os.cpu_count():
        print(f'warning: load average {load_start:.1f} above {os.cpu_count()} cores: latencies will be worse', file=sys.stderr)
    began = time.monotonic()
    base = fixture(root / 'project', options.files)
    extra = {'fixture_s': round(time.monotonic() - began, 1), 'load_start': round(load_start, 2), 'partial': True}
    log = open(out / 'runtime.log', 'wb')
    soak = Soak(load.Client(root / 'state', stderr=log), options)
    try:
        soak.call('hello')
        project = soak.call('project.add', {'path': str(root / 'project')})[0]['id']
        extra['map_s'] = soak.map(project)
        stop_file = root / 'writers-stop'
        soak.start_writers(project, stop_file)
        soak.load(project)
        extra['converged'], extra['converge_s'], extra['differing'] = soak.converge(project, base, stop_file)
        extra['partial'] = False
    except BaseException as error:  # noqa: BLE001 - recorded in the partial report, then raised
        extra['stopped_by'] = f'{type(error).__name__}: {error}'[:400]
        raise
    finally:
        # Pollers, then tasks, before anything is deleted; the report whatever
        # happened; the runtime closed and the folder removed whatever fails.
        soak.halt.set()
        for thread in soak.threads:
            thread.join(timeout=30)
        for session in soak.sessions:
            try:
                soak.call('session.stop', {'id': session}, timeout=30)
            except Exception:  # noqa: BLE001 - the report says whether the runtime ran
                pass
        try:
            report = soak.report(options, extra)
            report['failures'] = failures(report)
            (out / 'samples.jsonl').write_text(''.join(json.dumps(s) + '\n' for s in soak.samples))
            (out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        finally:
            try:
                soak.client.close()
            except Exception:  # noqa: BLE001 - already gone
                soak.client.process.kill()
            log.close()
            temp.cleanup()
    return report, out


def failures(report):
    found = []
    if report.get('partial'):
        found.append(f"the run stopped early: {report.get('stopped_by')}")
    overlay = report['overlay']
    if overlay['worst_task_p95'] is None or overlay['worst_task_p95'] > OVERLAY_TASK_P95:
        found.append(f"overlay p95 of the slowest task {overlay['worst_task_p95']} > {OVERLAY_TASK_P95} s")
    if overlay['timeouts']:
        found.append(f"{overlay['timeouts']} markers not in their overlay after {MARKER_TIMEOUT:.0f} s")
    for key, limit in TARGETS.items():
        name, stat = key.rsplit('_', 1)
        value = report['latency_s'][name].get(stat)
        if value is None or value > limit:
            found.append(f'{key} {value} > {limit}')
    for name, (mib, share) in RSS.items():
        halves = report['rss_mib'][name]
        first, second = halves['first_half_max'], halves['second_half_max']
        if first and second and second > max(first + mib, first * (1 + share)):
            found.append(f'{name} memory grew: {first} → {second} MiB')
    if report['indexer_restarts']:
        found.append(f"the indexer restarted {report['indexer_restarts']} times")
    if 'failed' in report['codegraph_states']:
        found.append(f"the code graph failed: {report['codegraph_states']}")
    if report['forecast_changes'] < 2 and not report.get('partial'):
        found.append(f"forecasts didn't follow the changes ({report['forecast_changes']} changes seen)")
    if report.get('converged') is False:
        found.append(f"overlays didn't converge in 60 s: {json.dumps(report['differing'])[:400]}")
    if not report['alive']:
        found.append('the runtime stopped')
    if report['error_count']:
        found.append(f"{report['error_count']} request errors")
    busy = report['inspections_busy']
    if busy['refused'] > BUSY_SHARE * max(1, busy['asked']):
        found.append(f"{busy['refused']} of {busy['asked']} inspections refused as busy")
    return found


PROFILES = {'realistic': (20_000, 3, 15.0), 'stress': (100_000, 8, 30.0)}


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--profile', choices=sorted(PROFILES), default='realistic')
    parser.add_argument('--minutes', type=float)
    parser.add_argument('--files', type=int)
    parser.add_argument('--agents', type=int)
    parser.add_argument('--out')
    options = parser.parse_args()
    files, agents, minutes = PROFILES[options.profile]
    options.files = options.files or files
    options.agents = options.agents or agents
    options.minutes = options.minutes or minutes
    # Each agent writes in a folder of its own: the project needs one each.
    if options.agents < 1 or options.agents > options.files // 100:
        parser.error(f'--agents must be 1 to {options.files // 100} for {options.files} files')
    report, out = run(options)
    print(json.dumps(report, indent=2))
    print(f'report: {out / "report.json"}')
    sys.exit(1 if report['failures'] else 0)


if __name__ == '__main__':
    main()
