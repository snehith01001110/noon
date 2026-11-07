"""How much of a repository the code graph connects (EM0, November 6, 2026).

For each repository given, a private runtime (its own data folder, removed
afterwards) maps it and builds its code graph; then the graph's database is
read directly: files by language, the resolved file-to-file edges by resolver
and confidence, the unresolved imports by reason, how many files of each
language have at least one resolved edge, and how many owner (system) pairs
are connected. That is what the whole map can draw, and what the overview
would draw from the code graph (CG5).

    python3 scripts/measure_codegraph_density.py [--out build/Density] REPO...

Prints one table and writes `<out>/<repo name>.json`. Measurement only: no
gate runs it. Needs the runtime built (`ATLAS_RUNTIME`, or the Debug build).
"""
import argparse
import json
import shutil
import sqlite3
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import measure_load as load  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent


def measure(repo: Path, keep_log: Path | None = None) -> dict:
    data = Path(tempfile.mkdtemp(prefix='atlas-density-'))
    log = open(data / 'runtime.log', 'wb')
    client = load.Client(data / 'state', stderr=log)
    try:
        call = client.call
        call('hello')
        project = call('project.add', {'path': str(repo)})['id']
        began = time.monotonic()
        target = call('project.architecture.refresh', {'id': project})['generation']
        while True:
            read = call('project.architecture.read', {'id': project})
            if read['job']['state'] == 'idle' and read['job']['generation'] >= target:
                break
            time.sleep(0.25)
        map_seconds = round(time.monotonic() - began, 1)
        began = time.monotonic()
        status: dict = {}
        while time.monotonic() - began < 900:
            status = (call('activity.read', {'limit': 1}).get('codegraph') or {}).get(project) or {}
            if status.get('state') in ('complete', 'failed'):
                break
            time.sleep(0.25)
        graph_seconds = round(time.monotonic() - began, 1)
    finally:
        client.close()
        log.close()
    databases = list((data / 'state').rglob('codegraph.sqlite3'))
    result = {
        'repository': str(repo), 'map_seconds': map_seconds, 'codegraph_seconds': graph_seconds,
        'codegraph_status': status, 'last_run': read.get('last_run'),
    }
    if databases:
        c = sqlite3.connect(f'file:{databases[0]}?mode=ro', uri=True)
        q = lambda sql: c.execute(sql).fetchall()  # noqa: E731
        languages = Counter()
        for language, count in q('SELECT language, count(*) FROM files WHERE language IS NOT NULL GROUP BY 1'):
            languages[language] = count
        connected = dict(q('SELECT f.language, count(DISTINCT f.id) FROM files f JOIN file_edges e ON e.source = f.id '
                           'WHERE e.target IS NOT NULL AND f.language IS NOT NULL GROUP BY 1'))
        # N7: a file an edge leaves or reaches (a leaf class is only reached).
        touched = dict(q('SELECT f.language, count(DISTINCT f.id) FROM files f JOIN file_edges e '
                         'ON e.source = f.id OR e.target = f.path '
                         'WHERE e.target IS NOT NULL AND f.language IS NOT NULL GROUP BY 1'))
        # N8: which files make no edge, a sample per language (to read why).
        quiet = {}
        for language, path in q('SELECT f.language, f.path FROM files f WHERE f.language IS NOT NULL AND NOT EXISTS '
                                '(SELECT 1 FROM file_edges e WHERE e.source = f.id AND e.target IS NOT NULL) ORDER BY f.path'):
            sample = quiet.setdefault(language, [])
            if len(sample) < 60:
                sample.append(bytes(path).decode('utf-8', 'replace'))
        result.update({
            'files_without_an_edge_sample': quiet,
            'files_touched_by_a_resolved_edge_by_language': touched,
            'files': q('SELECT count(*) FROM files')[0][0],
            'files_by_language': dict(languages),
            'files_with_a_resolved_edge_by_language': connected,
            'resolved_edges_by_resolver': [
                {'resolver': r, 'confidence': conf, 'edges': n, 'imports': total}
                for r, conf, n, total in q('SELECT resolver, confidence, count(*), sum(count) FROM file_edges '
                                           'WHERE target IS NOT NULL GROUP BY 1, 2 ORDER BY 3 DESC')],
            'unresolved_by_reason': [
                {'reason': reason, 'edges': n}
                for reason, n in q('SELECT reason, count(*) FROM file_edges WHERE target IS NULL '
                                   'GROUP BY 1 ORDER BY 2 DESC')],
            'owners_with_files': q('SELECT count(DISTINCT owner) FROM files')[0][0],
            'connected_owner_pairs': q('SELECT count(*) FROM (SELECT DISTINCT a.owner, b.owner FROM file_edges e '
                                       'JOIN files a ON a.id = e.source JOIN files b ON b.path = e.target '
                                       'WHERE a.owner != b.owner)')[0][0],
        })
        try:
            result['symbols'] = q('SELECT count(*) FROM symbols')[0][0]
        except sqlite3.Error:
            result['symbols'] = None
        c.close()
    if keep_log:
        shutil.copy(data / 'runtime.log', keep_log)
    shutil.rmtree(data, ignore_errors=True)
    return result


def row(result: dict) -> str:
    name = Path(result['repository']).name
    languages = result.get('files_by_language', {})
    connected = result.get('files_with_a_resolved_edge_by_language', {})
    parts = []
    for language, count in sorted(languages.items(), key=lambda kv: -kv[1])[:4]:
        parts.append(f"{language} {connected.get(language, 0)}/{count}")
    edges = sum(e['edges'] for e in result.get('resolved_edges_by_resolver', []))
    unresolved = sum(e['edges'] for e in result.get('unresolved_by_reason', []))
    return (f"{name:34} {result.get('files', 0):>7} {edges:>7} {unresolved:>9} "
            f"{result.get('connected_owner_pairs', 0):>6}  {'; '.join(parts)}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('repositories', nargs='+')
    parser.add_argument('--out', default=str(ROOT / 'build' / 'Density'))
    args = parser.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    print(f"{'repository':34} {'files':>7} {'edges':>7} {'unresolv.':>9} {'pairs':>6}  files with an edge, by language")
    for repository in args.repositories:
        repo = Path(repository).resolve()
        result = measure(repo, keep_log=out / f'{repo.name}.runtime.log')
        (out / f'{repo.name}.json').write_text(json.dumps(result, indent=1, sort_keys=True) + '\n')
        print(row(result), flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
