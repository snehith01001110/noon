#!/usr/bin/env python3
"""MZ0: dumps a repository's whole map from a private runtime, for scripts/render_map.sh.

    dump_map.py REPO OUT

A private runtime (its own data folder under OUT, removed after) maps REPO, waits for
its code graph, and writes to OUT: publication.json (the full publication, canonical
bytes), files.json (every `project.map.files` page), summary.json
(`project.map.edge_summary`) and file_edges.json (`project.map.file_edges` of the
project's most imported file). Point it only at a disposable clone: the runtime
reads the repository and never writes it, but the rule stands (AGENTS.md).

The runtime is $ATLAS_RUNTIME, else Runtime/target/release/atlas-runtime, else debug.
Run it with the test environment AGENTS.md's memory names (GIT_TRACE2_* unset)."""
import json
import os
import shutil
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
if 'ATLAS_RUNTIME' not in os.environ:
    release = ROOT / 'Runtime/target/release/atlas-runtime'
    os.environ['ATLAS_RUNTIME'] = str(release if release.exists() else ROOT / 'Runtime/target/debug/atlas-runtime')
sys.path.insert(0, str(ROOT / 'scripts'))
import test_runtime as runtime  # noqa: E402


def wait(predicate, timeout, what):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(.5)
    raise SystemExit(f'timed out waiting for {what}')


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    repo, out = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    state = out / 'state'
    shutil.rmtree(state, ignore_errors=True)
    client = runtime.Client(state)
    try:
        capabilities = client.call('hello')['capabilities']
        if 'whole_map_v1' not in capabilities:
            raise SystemExit('this runtime has no whole map')
        project = client.call('project.add', {'path': str(repo)})['id']
        target = client.call('project.architecture.refresh', {'id': project})['generation']
        wait(lambda: (j := client.call('project.architecture.read', {'id': project})['job'])['state'] == 'idle'
             and j['generation'] >= target, 600, 'the map')
        full = client.call('project.architecture.read', {'id': project})['full']
        wait(lambda: (s := client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(project))
             and s['state'] == 'complete' and s['generation'] == full['generation'], 1800, 'the code graph')
        stored = sorted((state / 'architecture-v1').glob('*/publications/*.full.json'))[-1]
        # The stored file is a digest line, then the canonical publication.
        (out / 'publication.json').write_bytes(stored.read_bytes().split(b'\n', 1)[1])
        pages, cursor = [], None
        while True:
            params = {'id': project}
            if cursor:
                params['cursor'] = cursor
            page = client.call('project.map.files', params, timeout=60)
            pages.append(page)
            cursor = page.get('next_cursor')
            if not cursor:
                break
        (out / 'files.json').write_text(json.dumps(pages))
        revision = pages[0]['revision']
        summary = client.call('project.map.edge_summary', {'id': project, 'revision': revision}, timeout=120)
        (out / 'summary.json').write_text(json.dumps(summary))
        hubs = summary.get('hubs') or []
        if hubs and 'map_file_edges_v1' in capabilities:
            edges = client.call('project.map.file_edges', {'id': project, 'revision': revision, 'path': hubs[0][0]}, timeout=60)
            (out / 'file_edges.json').write_text(json.dumps(edges))
        print(f"{repo.name}: {pages[0]['files_total']} files, revision {revision}")
    finally:
        client.close()
        shutil.rmtree(state, ignore_errors=True)


if __name__ == '__main__':
    main()
