#!/usr/bin/env python3
"""SM27: the map's size limits, measured. Runs the release worker directly
(`atlas-runtime analyze`, the `measure` profile with explicit limits) on local
clones, cold (an empty cache each run), and records time to each tier, peak
memory (`/usr/bin/time -l`), what was read and what wasn't.

    measure_limits.py --out DIR [--files 1,4,8] [--totals 25,64,128,256]
                      [--max-files 300000] NAME=PATH ...

A repository's own files are never written. Writes `report.json` and
`report.md` to DIR."""
import argparse
import json
import pathlib
import shutil
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import measure_architecture as measure  # noqa: E402

MIB = 1024 * 1024


def run(repo, file_mib, total_mib, max_files, scratch):
    cache, output = scratch / 'cache', scratch / 'output'
    for path in (cache, output):
        shutil.rmtree(path, ignore_errors=True)
        path.mkdir(parents=True)
    profile = {'id': 'measure', 'version': 1, 'limits': {
        'max_files': max_files, 'max_kept_file_bytes': file_mib * MIB, 'max_kept_bytes': total_mib * MIB}}
    result = measure.worker_run(repo, cache, output, profile=profile, deadline_ms=600_000)
    tiers = result['tiers']
    stats = (tiers.get('structure') or {}).get('stats') or {}
    row = {
        'file_mib': file_mib, 'total_mib': total_mib, 'max_files': max_files, 'exit': result['exit'],
        'files': stats.get('files'), 'kept_files': stats.get('kept_files'),
        'kept_mib': round((stats.get('kept_bytes') or 0) / MIB, 1),
        'structure_s': (tiers.get('structure') or {}).get('seconds'),
        'full_s': (tiers.get('full') or {}).get('seconds'),
        'peak_mib': round((result['max_rss'] or 0) / MIB),
        'footprint_mib': round((result['peak_footprint'] or 0) / MIB),
        'unread_mapped': (tiers.get('full') or tiers.get('structure') or {}).get('unread_mapped'),
        'unread_other': (tiers.get('full') or tiers.get('structure') or {}).get('unread_other'),
        'publication_mib': round(((tiers.get('full') or {}).get('bytes') or 0) / MIB, 1),
    }
    if result['exit'] != 0:
        row['diagnostic'] = result.get('diagnostic', '')[-300:]
    shutil.rmtree(output, ignore_errors=True)
    return row


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', required=True)
    parser.add_argument('--files', default='1,4,8')
    parser.add_argument('--totals', default='25,64,128,256')
    parser.add_argument('--max-files', type=int, default=300_000)
    parser.add_argument('repos', nargs='+')
    args = parser.parse_args()
    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    files = [int(x) for x in args.files.split(',')]
    totals = [int(x) for x in args.totals.split(',')]
    report = {}
    with tempfile.TemporaryDirectory(prefix='atlas-limits-') as scratch:
        scratch = pathlib.Path(scratch)
        for spec in args.repos:
            name, path = spec.split('=', 1)
            rows = []
            for file_mib in files:
                for total_mib in totals:
                    row = run(pathlib.Path(path), file_mib, total_mib, args.max_files, scratch)
                    rows.append(row)
                    print(name, json.dumps(row), flush=True)
            report[name] = rows
    (out / 'report.json').write_text(json.dumps(report, indent=1) + '\n')
    lines = []
    for name, rows in report.items():
        lines += [f'### {name}', '', '| Per file | In all | Files | Read | Unread (mapped / other) | Structure | Full map | Peak memory | Publication |',
                  '| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |']
        for r in rows:
            lines.append(f"| {r['file_mib']} MiB | {r['total_mib']} MiB | {r['files'] or '—'} | {r['kept_mib']} MiB | "
                         f"{r['unread_mapped']} / {r['unread_other']} | {r['structure_s']} s | {r['full_s']} s | "
                         f"{r['peak_mib']} MiB | {r['publication_mib']} MiB |" + ('' if r['exit'] == 0 else f" exit {r['exit']}"))
        lines.append('')
    (out / 'report.md').write_text('\n'.join(lines))


if __name__ == '__main__':
    main()
