#!/usr/bin/env python3
"""Partial-map fixtures for the map tests (SM21).

Three synthetic repositories, each with a vendored bundle, a minified file and
a `linguist-generated` file over 1 MiB (none of them the project's code):

- `partial-none`: nothing else, so the map is complete;
- `partial-large-file`: plus one 1.5 MiB source, over the per-file limit;
- `partial-over-total`: plus 27 sources of 1 MiB, past the 25 MiB in all.

Each is mapped by a private runtime, and its full publication is written to
Core/Tests/AtlasCoreTests/Fixtures/Architecture.

    architecture_partial_map_fixtures.py

Uses Runtime/target/debug/atlas-runtime (or ATLAS_RUNTIME).
"""
import pathlib
import subprocess
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from architecture_single_package_fixtures import OUT, publish  # noqa: E402

MIB = 1024 * 1024
LINE = 'export const value = 1; // a line of ordinary source code\n'


def lines(size):
    return LINE * (size // len(LINE))


def repository(root, name, extra):
    d = root / name
    files = {
        'package.json': '{\n  "name": "%s",\n  "private": true\n}\n' % name,
        'src/app.js': 'import "./util.js";\n',
        'src/util.js': 'export const util = 1;\n',
        'vendor/chart/chart.js': lines(MIB * 3 // 2),
        'public/app.bundle.js': lines(MIB * 3 // 2),
        'assets/scripts/inline.js': 'x' * (MIB * 3 // 2),
        'generated/schema.ts': lines(MIB * 3 // 2),
        '.gitattributes': 'generated/** linguist-generated\n',
        **extra,
    }
    for path, text in files.items():
        p = d / path
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
    env = dict(GIT_AUTHOR_NAME='t', GIT_AUTHOR_EMAIL='t@example.invalid', GIT_COMMITTER_NAME='t',
               GIT_COMMITTER_EMAIL='t@example.invalid', GIT_AUTHOR_DATE='2026-10-14T00:00:00Z',
               GIT_COMMITTER_DATE='2026-10-14T00:00:00Z', HOME=str(root), GIT_CONFIG_NOSYSTEM='1')
    for args in (['init', '-q', '-b', 'main'], ['add', '-A'], ['commit', '-q', '-m', 'fixture']):
        subprocess.run(['git', *args], cwd=d, check=True, env=env)
    return d


def main():
    cases = {
        'partial-none': {},
        'partial-large-file': {'src/big.js': lines(MIB * 3 // 2)},
        'partial-over-total': {f'src/parts/part{i:02}.js': lines(MIB - 4096) for i in range(27)},
    }
    with tempfile.TemporaryDirectory(prefix='atlas-sm21-') as temporary:
        root = pathlib.Path(temporary)
        for name, extra in cases.items():
            state = root / 'state' / name
            state.mkdir(parents=True)
            (OUT / f'{name}.full.json').write_bytes(publish(repository(root / 'repositories', name, extra), state))
            print(f'wrote {name}.full.json')
    return 0


if __name__ == '__main__':
    sys.exit(main())
