#!/usr/bin/env python3
"""SM17: measured limits of the systems map on real repositories, through the
release runtime and the real layout helper (no app, no provider).

For each repository (a local clone; sources are never written):
- worker runs, cold cache then warm: time to the structure and full tiers,
  peak memory (`/usr/bin/time -l`), inventory stats, publication and cache
  sizes, entity and relation counts;
- control latency: `project.architecture.read` round trips on a private
  runtime, idle and while that repository is analyzed;
- scene decode, projection and layout times (measure_architecture_layout.swift),
  through a copy of the helper signed as the app embeds it (hardened runtime and
  its entitlements, ad hoc): without `allow-jit` JavaScriptCore runs ELK
  without JIT, about 10 times slower on dense scenes.

    measure_architecture.py --out DIR [--warm N] [--focus N] NAME=PATH ...

Writes `report.json` and `report.md` to DIR."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parent.parent
RUNTIME = ROOT / 'Runtime/target/release/atlas-runtime'
HELPER = ROOT / 'Helpers/AtlasLayout/.build/release/atlas-layout'
ELK = ROOT / 'Atlas/Resources/elk/elk.bundled.js'
os.environ['ATLAS_RUNTIME'] = str(RUNTIME)
sys.path.insert(0, str(ROOT / 'scripts'))
import test_runtime as runtime  # noqa: E402


def git(repo, *args):
    return subprocess.check_output(['/usr/bin/git', '-C', str(repo), *args], text=True).strip()


def directory(path):
    stat = os.stat(path)
    return {'path': str(path), 'device': stat.st_dev, 'inode': stat.st_ino}


def size(path):
    return sum(p.stat().st_size for p in Path(path).rglob('*') if p.is_file())


def percentile(values, q):
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round(q / 100 * (len(ordered) - 1))))]


def body_of(data):
    """A publication file's JSON body (after its header line, if any)."""
    return data.split(b'\n', 1)[1] if not data.lstrip().startswith(b'{"version"') and b'\n' in data else data


def worker_run(repo, cache, output, profile=None, deadline_ms=120_000):
    """One `atlas-runtime analyze` run, as the runtime would start it (SM27: or
    with another profile, such as `measure` with explicit limits)."""
    root = Path(git(repo, 'rev-parse', '--show-toplevel')).resolve()
    common = Path(git(repo, 'rev-parse', '--git-common-dir'))
    common = (common if common.is_absolute() else root / common).resolve()
    request = {
        'project_id': str(uuid.uuid4()), 'generation': 1, 'run_id': str(uuid.uuid4()), 'name': root.name,
        'repository_identity': {'version': 1, 'root': directory(root), 'common': directory(common)},
        'profile': profile or {'id': 'default', 'version': 2}, 'output_dir': str(output), 'cache_dir': str(cache),
        'deadline_ms': deadline_ms,
    }
    environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    started = time.monotonic()
    process = subprocess.Popen(['/usr/bin/time', '-l', str(RUNTIME), 'analyze'], stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment, process_group=0)
    process.stdin.write(json.dumps(request).encode() + b'\n')
    process.stdin.flush()
    tiers = {}
    for line in process.stdout:
        status = json.loads(line)
        if 'progress' in status:  # P0.8: the worker's progress lines
            continue
        tiers[status['tier']] = dict(status, seconds=round(time.monotonic() - started, 3))
    total = time.monotonic() - started
    process.stdin.close()
    diagnostic = process.stderr.read().decode(errors='replace')
    process.wait()
    found = lambda label: int(m.group(1)) if (m := re.search(rf'^\s*(\d+)\s+{label}$', diagnostic, re.M)) else None
    result = {'exit': process.returncode, 'seconds': round(total, 3), 'tiers': {},
              'max_rss': found('maximum resident set size'), 'peak_footprint': found('peak memory footprint'),
              'cache_bytes': size(cache)}
    if process.returncode != 0:
        result['diagnostic'] = diagnostic[-2000:]
    for tier, status in tiers.items():
        entry = {'status': status['status'], 'seconds': status['seconds'], 'stats': status.get('stats')}
        if status.get('output'):
            data = (Path(output) / status['output']).read_bytes()
            body = json.loads(body_of(data))
            # SM21: the budget note may name two causes ("1 file over 1 MiB ... 3 files weren't read because ...").
            unread = {}
            for c in body.get('coverage', []):
                if c['adapter'] != 'structure':
                    continue
                for n in c['notes']:
                    if n['code'] in ('analysis_budget', 'unread_other'):
                        found = [int(x.replace(',', '')) for x in re.findall(r'([\d,]+) (?:other )?files? ', n['message'])]
                        unread[n['code']] = unread.get(n['code'], 0) + sum(found)
            entry.update(bytes=len(data), entities=len(body.get('entities', [])), relations=len(body.get('relations', [])),
                         unread_mapped=unread.get('analysis_budget', 0), unread_other=unread.get('unread_other', 0),
                         file=str(Path(output) / status['output']))
        result['tiers'][tier] = entry
    # P0.5: an adapter's caught panic still publishes a map; for a measurement it
    # is a failure, unless a debug hook asked for it.
    failed = sorted({c['adapter'] for t in result['tiers'].values() if t.get('file')
                     for c in json.loads(body_of(Path(t['file']).read_bytes())).get('coverage', [])
                     for n in c['notes'] if n['code'] == 'adapter_failed'})
    if failed and 'ATLAS_ARCHITECTURE_WORKER_HOOK' not in os.environ:
        result['exit'] = result['exit'] or 70
        result['diagnostic'] = f"adapters stopped unexpectedly: {', '.join(failed)}\n{diagnostic[-2000:]}"
    return result


def control_latency(repo, state, samples=300):
    """`project.architecture.read` round trips, idle and during one analysis."""
    client = runtime.Client(state)
    try:
        client.call('hello')
        project = client.call('project.add', {'path': str(repo)})['id']

        def read():
            started = time.perf_counter()
            reply = client.call('project.architecture.read', {'id': project})
            return (time.perf_counter() - started) * 1000, reply

        idle = [read()[0] for _ in range(samples)]
        client.call('project.architecture.refresh', {'id': project})
        during, state_seen = [], None
        deadline = time.monotonic() + 300
        while time.monotonic() < deadline:
            ms, reply = read()
            state_seen = reply['job']['state']
            if state_seen in ('idle', 'failed') and ('full' in reply or state_seen == 'failed'):
                break
            during.append(ms)
        return {'idle': summary(idle), 'during': summary(during), 'final_state': state_seen}
    finally:
        client.close()


def summary(values):
    return {'n': len(values), 'p50': percentile(values, 50), 'p95': percentile(values, 95),
            'max': max(values) if values else None}


def layout_harness(task):
    sources = sorted(str(p) for p in (ROOT / 'Core/Sources/AtlasCore').glob('*.swift'))
    subprocess.check_call(['swiftc', '-O', '-swift-version', '6', '-parse-as-library', '-emit-library', '-emit-module',
                           '-module-name', 'AtlasCore', *sources, '-emit-module-path', str(task / 'AtlasCore.swiftmodule'),
                           '-o', str(task / 'libAtlasCore.dylib')], cwd=ROOT)
    subprocess.check_call(['swiftc', '-O', '-swift-version', '6', '-parse-as-library', '-I', str(task), '-L', str(task),
                           '-lAtlasCore', '-Xlinker', '-rpath', '-Xlinker', str(task),
                           str(ROOT / 'scripts/measure_architecture_layout.swift'), '-o', str(task / 'layout')], cwd=ROOT)
    return task / 'layout'


def mib(n):
    return f'{n / 2**20:.1f}' if n is not None else '—'


def markdown(report):
    lines = ['# Systems map measurements (SM17)', '', f"Host: {report['host']}. Runtime: release build at `{report['source']}`. "
             'Layout: the helper signed as the app embeds it (JIT enabled).', '',
             '## Worker', '',
             '| Repository | Files | Kept files | Kept MiB | Not kept (map uses) | Structure s (cold / warm) | Full s (cold / warm) | Peak MiB (cold / warm) | Full publication KiB | Entities / relations | Cache MiB |',
             '| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |']
    for name, r in report['repositories'].items():
        cold, warm = r['worker'][0], r['worker'][-1]
        stats = (cold['tiers'].get('structure') or {}).get('stats') or {}
        full = cold['tiers'].get('full') or {}
        tier = lambda run, t: f"{run['tiers'][t]['seconds']:.2f}" if t in run['tiers'] else '—'
        lines.append(f"| {name} | {stats.get('files', '—')} | {stats.get('kept_files', '—')} | {mib(stats.get('kept_bytes'))} | "
                     f"{stats.get('not_kept', '—')} ({full.get('unread_mapped', '—')}) | {tier(cold, 'structure')} / {tier(warm, 'structure')} | "
                     f"{tier(cold, 'full')} / {tier(warm, 'full')} | {mib(cold['max_rss'])} / {mib(warm['max_rss'])} | "
                     f"{full.get('bytes', 0) // 1024} | {full.get('entities', '—')} / {full.get('relations', '—')} | {mib(warm['cache_bytes'])} |")
    lines += ['', '## Control latency (`project.architecture.read`, ms)', '',
              '| Repository | Idle p50 / p95 / max | During analysis p50 / p95 / max | Samples during |', '| --- | --- | --- | --- |']
    for name, r in report['repositories'].items():
        c = r.get('control')
        if c:
            f = lambda s: ' / '.join(f'{s[k]:.2f}' if s[k] is not None else '—' for k in ('p50', 'p95', 'max'))
            lines.append(f"| {name} | {f(c['idle'])} | {f(c['during'])} | {c['during']['n']} |")
    lines += ['', '## Scenes (ms)', '',
              '| Publication | Decode + index | Overviews | Largest overview (nodes / edges) | Overview layout p50 / max | Native p50 / max | Focus measured (skipped) | Focus layout p95 / max | Fallbacks |',
              '| --- | --- | --- | --- | --- | --- | --- | --- | --- |']
    for p in report.get('scenes', {}).get('publications', []):
        overviews = [s for s in p['scenes'] if s['kind'] == 'overview' and not s['helper_start']]
        focus = [s for s in p['scenes'] if s['kind'] == 'focus' and not s['helper_start']]
        largest = max(p['scenes'], key=lambda s: s['nodes'] + s['edges'], default=None)
        fallbacks = sum(1 for s in p['scenes'] if s['engine'] != 'elk')
        g = lambda xs, k, q: percentile([s[k] for s in xs], q)
        fmt = lambda v: f'{v:.1f}' if v is not None else '—'
        lines.append(f"| {p['file']} | {fmt(p['decode_ms'] + p['index_ms'])} | {len(overviews)} | "
                     f"{largest['nodes'] if largest else '—'} / {largest['edges'] if largest else '—'} | "
                     f"{fmt(g(overviews, 'layout_ms', 50))} / {fmt(g(overviews, 'layout_ms', 100))} | "
                     f"{fmt(g(overviews, 'native_ms', 50))} / {fmt(g(overviews, 'native_ms', 100))} | "
                     f"{p['focus_measured']} ({p['focus_skipped']}) | {fmt(g(focus, 'layout_ms', 95))} / {fmt(g(focus, 'layout_ms', 100))} | {fallbacks} |")
    start = [s['layout_ms'] for p in report.get('scenes', {}).get('publications', []) for s in p['scenes'] if s['helper_start']]
    if start:
        lines += ['', f'The first layout, which starts the helper, took {start[0]:.1f} ms.']
    return '\n'.join(lines) + '\n'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--warm', type=int, default=2)
    parser.add_argument('--focus', type=int, default=24)
    parser.add_argument('--no-control', action='store_true')
    parser.add_argument('repos', nargs='+')
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    chip = subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip()
    memory = int(subprocess.check_output(['sysctl', '-n', 'hw.memsize'], text=True)) // 2**30
    macos = subprocess.check_output(['sw_vers', '-productVersion'], text=True).strip()
    report = {'host': f'{chip}, {memory} GiB, macOS {macos}', 'source': git(ROOT, 'rev-parse', '--short', 'HEAD'),
              'repositories': {}}
    with tempfile.TemporaryDirectory(prefix='atlas-sm17-') as temp:
        temp = Path(temp)
        publications = temp / 'publications'
        publications.mkdir()
        for spec in args.repos:
            name, path = spec.split('=', 1)
            repo = Path(path).resolve()
            print(f'== {name}', flush=True)
            cache, output = temp / name / 'cache', temp / name / 'output'
            runs = []
            for attempt in range(1 + args.warm):
                if attempt == 0:
                    shutil.rmtree(temp / name, ignore_errors=True)
                cache.mkdir(parents=True, exist_ok=True)
                output.mkdir(parents=True, exist_ok=True)
                run = worker_run(repo, cache, output)
                runs.append(run)
                print(f"   run {attempt}: exit {run['exit']}, {run['seconds']} s, "
                      f"{ {t: e['seconds'] for t, e in run['tiers'].items()} }, peak {mib(run['max_rss'])} MiB", flush=True)
            entry = {'commit': git(repo, 'rev-parse', 'HEAD'), 'worker': runs}
            full = runs[0]['tiers'].get('full') or runs[0]['tiers'].get('structure')
            if full and full.get('file'):
                data = Path(full['file']).read_bytes()
                body = data.split(b'\n', 1)[1] if not data.lstrip().startswith(b'{"version"') and b'\n' in data else data
                (publications / f'{name}.json').write_bytes(body)
            for run in runs:
                for tier in run['tiers'].values():
                    tier.pop('file', None)
            if not args.no_control:
                entry['control'] = control_latency(repo, temp / name / 'state')
                print(f"   control: {entry['control']}", flush=True)
            report['repositories'][name] = entry
        harness = layout_harness(temp)
        helper = temp / 'atlas-layout'
        shutil.copy2(HELPER, helper)
        subprocess.check_call(['/usr/bin/codesign', '--force', '--options', 'runtime', '--entitlements',
                               str(ROOT / 'Helpers/AtlasLayout/atlas-layout.entitlements'), '--sign', '-', str(helper)],
                              stderr=subprocess.DEVNULL)
        subprocess.check_call([str(harness), str(publications), str(helper), str(ELK), str(temp / 'scenes.json'), str(args.focus)])
        report['scenes'] = json.loads((temp / 'scenes.json').read_text())
    (args.out / 'report.json').write_text(json.dumps(report, indent=1, sort_keys=True))
    (args.out / 'report.md').write_text(markdown(report))
    print((args.out / 'report.md').read_text())


if __name__ == '__main__':
    main()
