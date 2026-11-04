#!/usr/bin/env python3
"""Map-status fixtures for the app's tests (P0.4).

Two synthetic repositories, each mapped by a private runtime, whose full
publications are written to Core/Tests/AtlasCoreTests/Fixtures/Architecture:

- `unmapped-go`: a JavaScript package beside a Go service, so the structure
  coverage names Go in a `connections_unmapped` note;
- `adapter-budget`: two Compose files each declaring more profiles than the
  Compose adapter reads, so an adapter other than `structure` writes two
  `analysis_budget` notes and the map is partial;
- `adapter-failed` (P0.5): a web package mapped by a debug runtime whose web
  imports adapter panics on purpose (`ATLAS_ARCHITECTURE_WORKER_HOOK`), so its
  coverage has an `adapter_failed` note and the map is partial.

    architecture_status_fixtures.py

Uses Runtime/target/debug/atlas-runtime (or ATLAS_RUNTIME).
"""
import os
import pathlib
import subprocess
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from architecture_single_package_fixtures import OUT, publish  # noqa: E402


def repository(root, name, files):
    d = root / name
    for path, text in files.items():
        p = d / path
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
    env = dict(GIT_AUTHOR_NAME='t', GIT_AUTHOR_EMAIL='t@example.invalid', GIT_COMMITTER_NAME='t',
               GIT_COMMITTER_EMAIL='t@example.invalid', GIT_AUTHOR_DATE='2026-11-03T00:00:00Z',
               GIT_COMMITTER_DATE='2026-11-03T00:00:00Z', HOME=str(root), GIT_CONFIG_NOSYSTEM='1')
    for args in (['init', '-q', '-b', 'main'], ['add', '-A'], ['commit', '-q', '-m', 'fixture']):
        subprocess.run(['git', *args], cwd=d, check=True, env=env)
    return d


def main():
    go = {f'svc/handler{i:02}.go': f'package svc\n\nfunc Handler{i}() int {{ return {i} }}\n' for i in range(12)}
    profiles = ''.join(f'  s{i}:\n    image: nginx:1.27\n    profiles: ["p{i}"]\n' for i in range(18))
    cases = {
        'unmapped-go': {
            # A root file the repository's card holds, as real repositories have
            # (the drawn-homes checks sample owned paths, the repository's "" too).
            'README.md': '# unmapped-go\n',
            'package.json': '{\n  "name": "web",\n  "private": true\n}\n',
            'src/app.js': 'import "./util.js";\n',
            'src/util.js': 'export const util = 1;\n',
            'svc/go.mod': 'module example.com/svc\n\ngo 1.22\n',
            **go,
        },
        'adapter-budget': {
            'README.md': '# adapter-budget\n',
            'package.json': '{\n  "name": "stack",\n  "private": true\n}\n',
            'src/app.js': 'export const app = 1;\n',
            'compose.yaml': 'services:\n' + profiles,
            # A second over-limit Compose project: the status counts the other limit.
            'ops/compose.yaml': 'services:\n' + profiles,
        },
        'adapter-failed': {
            'README.md': '# adapter-failed\n',
            'package.json': '{\n  "name": "web",\n  "private": true\n}\n',
            'src/app.js': 'import "./util.js";\n',
            'src/util.js': 'export const util = 1;\n',
        },
    }
    # A case's runtime environment: the debug-only failure hook.
    hooks = {'adapter-failed': 'panic:web_imports'}
    with tempfile.TemporaryDirectory(prefix='atlas-p04-') as temporary:
        root = pathlib.Path(temporary)
        for name, files in cases.items():
            state = root / 'state' / name
            state.mkdir(parents=True)
            saved = os.environ.get('ATLAS_ARCHITECTURE_WORKER_HOOK')
            if name in hooks:
                os.environ['ATLAS_ARCHITECTURE_WORKER_HOOK'] = hooks[name]
            try:
                (OUT / f'{name}.full.json').write_bytes(publish(repository(root / 'repositories', name, files), state))
            finally:
                if saved is None:
                    os.environ.pop('ATLAS_ARCHITECTURE_WORKER_HOOK', None)
                else:
                    os.environ['ATLAS_ARCHITECTURE_WORKER_HOOK'] = saved
            print(f'wrote {name}.full.json')
    return 0


if __name__ == '__main__':
    sys.exit(main())
