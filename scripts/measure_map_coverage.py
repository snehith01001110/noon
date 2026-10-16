#!/usr/bin/env python3
"""AM1: how many files of real repositories have a drawn home on the systems map.

For each repository of the corpus manifest found in a corpus folder, at its pinned
commit, through the release runtime with the profile the app uses (`everything`
v1): the publication's files (`git ls-files`, gitlinks excluded), overview cards,
loose folders (source groups directly under the repository), the percentage of
files whose owner, or one of its scene ancestors, is drawn (a) on the
whole-repository overview and (b) on the scene the app opens on, files the
repository itself owns, and analysis and projection times. The rule is the app's
(`ArchitectureDrawnHomes`, through scripts/measure_map_coverage.swift).

    measure_map_coverage.py --out DIR [--corpus DIR]... [--manifest FILE] [--only NAME]...
                            [--fetch] [--gate N]
    measure_map_coverage.py --out DIR --publications DIR [--gate N]

A checkout is looked up as <corpus>/<name> in each --corpus folder, in order, then in
build/Corpus/repos. One whose HEAD isn't the pinned commit, or whose working tree has
changes, is cloned locally at that commit into a temporary folder (sources are never
written). --fetch first fetches missing repositories at their pinned commit into
build/Corpus/repos (shallow, about 3 GB for the whole manifest).

--publications measures publication bodies already on disk (`<name>.json`, with an
optional `<name>.files` list) instead, for example the checked-in fixtures.

--gate N exits 1 when any selected repository's whole-overview percentage is below N,
when one couldn't be measured, or when nothing was. --exclude NAME leaves a manifest
entry or publication out (verify.sh: the fixture built from oracle facts, which has no
folder groups).

Writes report.json and report.md to DIR, and keeps each publication body and file list
under DIR/publications."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
FETCHED = ROOT / 'build/Corpus/repos'
sys.path.insert(0, str(ROOT / 'scripts'))
import measure_architecture as measure  # noqa: E402

PROFILE = {'id': 'everything', 'version': 1}


def git(repo, *args):
    """Git without optional locks: `status` in a corpus checkout must never refresh
    its index (another process may be committing there)."""
    environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    environment['GIT_OPTIONAL_LOCKS'] = '0'
    return subprocess.run(['/usr/bin/git', '--no-optional-locks', '-C', str(repo), *args], check=True, capture_output=True,
                          env=environment).stdout


def fetch(entry):
    target = FETCHED / entry['name']
    if (target / '.git').exists():
        return
    print(f"== fetching {entry['name']} at {entry['commit'][:12]}", flush=True)
    partial = FETCHED / (entry['name'] + '.partial')
    shutil.rmtree(partial, ignore_errors=True)
    partial.mkdir(parents=True)
    git(partial, 'init', '-q')
    git(partial, 'remote', 'add', 'origin', entry['origin'])
    git(partial, 'fetch', '-q', '--depth', '1', 'origin', entry['commit'])
    git(partial, '-c', 'advice.detachedHead=false', 'checkout', '-q', 'FETCH_HEAD')
    partial.rename(target)


def checkout(entry, corpus, temp):
    """The repository at its pinned commit: the corpus checkout itself when it is
    there and clean, otherwise a local clone at that commit."""
    source = next((d / entry['name'] for d in corpus if (d / entry['name'] / '.git').exists()), None)
    if source is None:
        return None, 'checkout missing'
    head = git(source, 'rev-parse', 'HEAD').decode().strip()
    # Untracked files count: the runtime reads those the repository's own rules don't
    # ignore (it disables global excludes too).
    clean = not git(source, '-c', 'core.excludesFile=/dev/null', 'status', '--porcelain', '--untracked-files=normal').strip()
    if head == entry['commit'] and clean:
        return source, None
    clone = temp / 'clones' / entry['name']
    if not clone.exists():
        clone.parent.mkdir(parents=True, exist_ok=True)
        try:
            git(clone.parent, 'clone', '--quiet', '--no-checkout', str(source), entry['name'])
            git(clone, '-c', 'advice.detachedHead=false', 'checkout', '--quiet', entry['commit'])
        except subprocess.CalledProcessError as error:
            return None, f"commit {entry['commit'][:12]} not in {source}: {error.stderr.decode(errors='replace').strip()[:200]}"
    return clone, None


def files(repo):
    """Raw paths `git ls-files` lists, without gitlinks (submodules)."""
    out = git(repo, 'ls-files', '-z', '--stage')
    paths = []
    for record in out.split(b'\0'):
        if not record:
            continue
        meta, path = record.split(b'\t', 1)
        if not meta.startswith(b'160000'):
            paths.append(path)
    return paths


def harness(task):
    sources = sorted(str(p) for p in (ROOT / 'Core/Sources/AtlasCore').glob('*.swift'))
    subprocess.check_call(['swiftc', '-O', '-swift-version', '6', '-parse-as-library', '-emit-library', '-emit-module',
                           '-module-name', 'AtlasCore', *sources, '-emit-module-path', str(task / 'AtlasCore.swiftmodule'),
                           '-o', str(task / 'libAtlasCore.dylib')], cwd=ROOT)
    subprocess.check_call(['swiftc', '-O', '-swift-version', '6', '-parse-as-library', '-I', str(task), '-L', str(task),
                           '-lAtlasCore', '-Xlinker', '-rpath', '-Xlinker', str(task),
                           str(ROOT / 'scripts/measure_map_coverage.swift'), '-o', str(task / 'coverage')], cwd=ROOT)
    return task / 'coverage'


def body(data):
    """A publication document without its digest line."""
    return data.split(b'\n', 1)[1] if not data.lstrip().startswith(b'{') and b'\n' in data else data


def markdown(report):
    lines = ['# Drawn homes on the systems map (AM1)', '',
             f"Source `{report['source']}`, runtime profile `everything` v1. A file has a drawn home when its owner, "
             'or one of its scene ancestors, is drawn: the rule the app places agent tokens with. Percentages are of '
             '`git ls-files` (gitlinks excluded) at the pinned commit; "owners" rows count every owned path instead.', '',
             '| Repository | Stacks | Files | Overview cards | Loose folders | Drawn on overview | Opening scene | Drawn on opening | '
             'Repository-owned | Homeless on overview (top folders) | Analysis s (structure / full) | Projection ms |',
             '| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |']
    for r in report['repositories']:
        if r.get('skipped'):
            lines.append(f"| {r['name']} | {', '.join(r.get('stacks', []))} | — | — | — | skipped: {r['skipped']} | | | | | | |")
            continue
        o, p = r['overview'], r['opening']
        homeless = ', '.join(f"{h['folder']} {h['files']}" for h in o['homeless_folders'][:5]) or '—'
        tiers = r.get('tiers', {})
        seconds = lambda t: f"{tiers[t]:.1f}" if t in tiers else '—'
        truncated = ' (truncated owned paths)' if r.get('owned_paths_truncated') else ''
        files_label = f"{o['files']}" + (' owners' if r.get('mode') == 'owners' else '')
        lines.append(f"| {r['name']} | {', '.join(r.get('stacks', []))} | {files_label} | {o['cards']} | {r['loose_folders']} | "
                     f"{o['percent']:.1f}% | {p['focus'] or 'overview'} ({p['cards']} cards) | {p['percent']:.1f}% | "
                     f"{r['repository_owned']}{truncated} | {homeless} | {seconds('structure')} / {seconds('full')} | "
                     f"{r['projection_ms']:.0f} |")
    measured = [r for r in report['repositories'] if not r.get('skipped')]
    if measured:
        kinds = sorted({k for r in measured for k in r['overview'].get('drawn_by_kind', {})})
        lines += ['', '## Overview files by the kind of card they stand on', '',
                  '| Repository | ' + ' | '.join(kinds) + ' |', '| --- |' + ' ---: |' * len(kinds)]
        for r in measured:
            by = r['overview'].get('drawn_by_kind', {})
            lines.append(f"| {r['name']} | " + ' | '.join(str(by.get(k, 0)) for k in kinds) + ' |')
        lowest = min(measured, key=lambda r: r['overview']['percent'])
        lines += ['', f"{len(measured)} measured, {len(report['repositories']) - len(measured)} skipped. "
                  f"Lowest whole-overview share: {lowest['name']} {lowest['overview']['percent']:.1f}%."]
    return '\n'.join(lines) + '\n'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--corpus', action='append', type=Path, default=[])
    parser.add_argument('--manifest', type=Path, default=ROOT / 'scripts/map_corpus.json')
    parser.add_argument('--only', action='append', default=[])
    parser.add_argument('--fetch', action='store_true')
    parser.add_argument('--publications', type=Path)
    parser.add_argument('--gate', type=float)
    parser.add_argument('--exclude', action='append', default=[])
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    kept = args.out / 'publications'
    if args.publications and args.publications.resolve() == kept.resolve():
        parser.error('--publications must not be the output folder\'s publications (it is rewritten)')
    shutil.rmtree(kept, ignore_errors=True)
    kept.mkdir()
    report = {'source': git(ROOT, 'rev-parse', '--short', 'HEAD').decode().strip(), 'repositories': []}
    entries = {}
    with tempfile.TemporaryDirectory(prefix='atlas-am1-') as temp:
        temp = Path(temp)
        if args.publications:
            for path in sorted(p for p in args.publications.glob('*.json') if p.stem not in args.exclude):
                (kept / path.name).write_bytes(body(path.read_bytes()))
                listed = path.with_suffix('.files')
                if listed.exists():
                    shutil.copy2(listed, kept / listed.name)
                entries[path.stem] = {'name': path.stem}
        else:
            manifest = json.loads(args.manifest.read_text())
            selected = [e for e in manifest['repositories']
                        if (not args.only or e['name'] in args.only) and e['name'] not in args.exclude]
            unknown = set(args.only) - {e['name'] for e in selected}
            if unknown:
                parser.error(f"not in the manifest: {', '.join(sorted(unknown))}")
            if args.fetch:
                FETCHED.mkdir(parents=True, exist_ok=True)
                for entry in selected:
                    if entry['origin'].startswith('https://') and not any((d / entry['name'] / '.git').exists() for d in args.corpus):
                        fetch(entry)
            corpus = args.corpus + [FETCHED]
            for entry in selected:
                entries[entry['name']] = entry
                repo, reason = checkout(entry, corpus, temp)
                if repo is None:
                    print(f"== {entry['name']}: skipped ({reason})", flush=True)
                    entry['skipped'] = reason
                    continue
                print(f"== {entry['name']}", flush=True)
                cache, output = temp / entry['name'] / 'cache', temp / entry['name'] / 'output'
                cache.mkdir(parents=True)
                output.mkdir(parents=True)
                run = measure.worker_run(repo, cache, output, profile=PROFILE, deadline_ms=600_000)
                # The tier the app shows: the full map, else the structure map.
                tier = next((run['tiers'][t] for t in ('full', 'structure') if (run['tiers'].get(t) or {}).get('file')), None)
                if run['exit'] != 0 or not tier:
                    entry['skipped'] = f"analysis failed (exit {run['exit']})"
                    print(f"   {entry['skipped']}: {run.get('diagnostic', '')[-400:]}", flush=True)
                    continue
                entry['tiers'] = {t: e['seconds'] for t, e in run['tiers'].items()}
                entry['tier'] = 'full' if tier is run['tiers'].get('full') else 'structure'
                (kept / f"{entry['name']}.json").write_bytes(body(Path(tier['file']).read_bytes()))
                (kept / f"{entry['name']}.files").write_bytes(b''.join(p + b'\0' for p in files(repo)))
                print(f"   {entry['tiers']}", flush=True)
        if any(kept.glob('*.json')):
            subprocess.check_call([str(harness(temp)), str(kept), str(temp / 'coverage.json')])
            measured = {p['name']: p for p in json.loads((temp / 'coverage.json').read_text())['publications']}
        else:
            measured = {}
    for name, entry in entries.items():
        row = {k: entry[k] for k in ('name', 'origin', 'commit', 'stacks', 'skipped', 'tiers', 'tier') if k in entry}
        row.update(measured.get(name, {}))
        if 'overview' not in row and 'skipped' not in row:
            row['skipped'] = 'not measured'
        report['repositories'].append(row)
    (args.out / 'report.json').write_text(json.dumps(report, indent=1, sort_keys=True))
    (args.out / 'report.md').write_text(markdown(report))
    print((args.out / 'report.md').read_text())
    if args.gate is not None:
        # A repository that wasn't measured fails the gate: it can't be shown to pass.
        skipped = [r['name'] for r in report['repositories'] if 'overview' not in r]
        below = [r['name'] for r in report['repositories'] if 'overview' in r and r['overview']['percent'] < args.gate]
        if skipped:
            print(f"Not measured, so the gate fails: {', '.join(skipped)}", file=sys.stderr)
        if below:
            print(f"Below the {args.gate:g}% gate: {', '.join(below)}", file=sys.stderr)
        if not report['repositories']:
            print('Nothing was measured, so the gate fails.', file=sys.stderr)
        if skipped or below or not report['repositories']:
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
