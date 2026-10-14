#!/usr/bin/env python3
"""Single-package fixtures for the map tests (SM19).

Builds two synthetic repositories shaped like small real projects: `solo-web`
(ES modules, a tooling-only root package.json, a Worker folder, tests) and
`solo-python` (a src-layout package with module families, tests, Supabase
folders, assets and docs). Each is mapped by a private runtime and its full
publication is written to Core/Tests/AtlasCoreTests/Fixtures/Architecture.

    architecture_single_package_fixtures.py

Uses Runtime/target/debug/atlas-runtime (or ATLAS_RUNTIME). Regenerate after an
adapter change that alters what these repositories publish.
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from test_runtime import Client  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT = ROOT / "Core/Tests/AtlasCoreTests/Fixtures/Architecture"


def build_repositories(root):
    root.mkdir(parents=True, exist_ok=True)

    def repo(name, files):
        d = root / name
        if d.exists():
            shutil.rmtree(d)
        d.mkdir()
        for path, text in files.items():
            p = d / path
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(text)
        env = dict(GIT_AUTHOR_NAME='t', GIT_AUTHOR_EMAIL='t@example.invalid', GIT_COMMITTER_NAME='t', GIT_COMMITTER_EMAIL='t@example.invalid',
                   GIT_AUTHOR_DATE='2026-10-14T00:00:00Z', GIT_COMMITTER_DATE='2026-10-14T00:00:00Z', HOME=str(root), GIT_CONFIG_NOSYSTEM='1')
        for args in (['init', '-q', '-b', 'main'], ['add', '-A'], ['commit', '-q', '-m', 'fixture']):
            subprocess.run(['git', *args], cwd=d, check=True, env=env)

    web = {
        'package.json': '{\n  "name": "solo-web",\n  "private": true,\n  "type": "module",\n  "scripts": {\n    "dev": "node scripts/serve.mjs",\n    "check:api": "node scripts/check-api.mjs",\n    "test": "node --test",\n    "deploy": "wrangler deploy"\n  }\n}\n',
        'README.md': '# solo-web\n',
        'index.html': '<!doctype html>\n<script type="module" src="./game.js"></script>\n',
        'game.js': 'import { start } from "./src/client/app.js";\nstart();\n',
        'wrangler.jsonc': '{ "name": "solo-web", "main": "worker/index.js" }\n',
        '.github/workflows/ci.yml': 'on: push\njobs: {}\n',
        'scripts/serve.mjs': 'console.log("serve");\n',
        'scripts/check-api.mjs': 'console.log("check");\n',
        'worker/index.js': 'import { rules } from "../src/shared/rules.js";\nexport default { fetch() { return new Response(String(rules.length)); } };\n',
        'worker/room.js': 'import { score } from "../src/shared/score.js";\nexport class Room { total() { return score([]); } }\n',
    }
    for i, n in enumerate(['app', 'board', 'menu', 'net', 'sound', 'input', 'render', 'state']):
        web[f'src/client/{n}.js'] = f'import {{ rules }} from "../shared/rules.js";\nexport function {"start" if n == "app" else n}() {{ return rules[{i}]; }}\n'
    for n in ['rules', 'score', 'cards']:
        web[f'src/shared/{n}.js'] = f'export const {n} = [];\n' if n != 'score' else 'export function score(x) { return x.length; }\n'
    for n in ['rules', 'score', 'board']:
        target = '../src/client/board.js' if n == 'board' else f'../src/shared/{n}.js'
        web[f'test/{n}.test.js'] = f'import "{target}";\n'
    repo('solo-web', web)

    py = {
        'pyproject.toml': '[project]\nname = "solo-python"\nversion = "0.1.0"\n\n[project.scripts]\nsolo = "solo_python.cli:app"\n\n[build-system]\nrequires = ["hatchling"]\nbuild-backend = "hatchling.build"\n\n[tool.hatch.build.targets.wheel]\npackages = ["src/solo_python"]\n',
        'README.md': '# solo-python\n',
        'Dockerfile': 'FROM python:3.12-slim\nCOPY src ./src\nENTRYPOINT ["solo"]\n',
        '.github/workflows/ci.yml': 'on: push\njobs: {}\n',
        'deploy/run.sh': 'echo deploy\n',
        'docs/guide.md': '# Guide\n', 'docs/design.md': '# Design\n',
        'assets/logo.svg': '<svg/>\n', 'assets/banner.svg': '<svg/>\n', 'assets/icon.svg': '<svg/>\n',
        'src/solo_python/__init__.py': '',
        'src/solo_python/cli.py': 'from solo_python.pipeline import run\napp = run\n',
    }
    for n in ['pipeline', 'catalog', 'catalog_store', 'catalog_rules', 'media_fetch', 'media_store', 'media_rules', 'hours', 'geocode', 'models', 'jobs', 'publish', 'matching']:
        py[f'src/solo_python/{n}.py'] = 'from solo_python.models import Record\n' if n != 'models' else 'class Record: pass\n'
    for n in ['__init__', 'google', 'yelp', 'osm', 'base']:
        py[f'src/solo_python/adapters/{n}.py'] = '' if n == '__init__' else 'from solo_python.models import Record\n'
    for i in range(9):
        py[f'tests/test_part{i}.py'] = 'import solo_python\n'
    for n in ['export', 'upload']:
        py[f'supabase/functions/{n}/index.ts'] = 'Deno.serve(() => new Response("ok"));\n'
    for i in range(5):
        py[f'supabase/migrations/2026010{i}_init.sql'] = f'create table t{i} (id int);\n'
    repo('solo-python', py)


def publish(repository, state):
    client = Client(state)
    try:
        client.call('hello')
        project = client.call('project.add', {'path': str(repository)})['id']
        client.call('project.architecture.refresh', {'id': project})
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            read = client.call('project.architecture.read', {'id': project})
            if read['job']['state'] == 'failed':
                raise SystemExit(f'{repository.name}: analysis failed: {read["job"]}')
            if read['job']['state'] == 'idle' and 'full' in read:
                break
            time.sleep(0.1)
        else:
            raise SystemExit(f'{repository.name}: no full publication in time')
    finally:
        client.close()
    # The stored file is a digest line, then the canonical publication.
    stored = next((state / 'architecture-v1').glob('*/publications/*.full.json'))
    return stored.read_bytes().split(b'\n', 1)[1]


def main():
    with tempfile.TemporaryDirectory(prefix='atlas-sm19-') as temporary:
        root = pathlib.Path(temporary)
        build_repositories(root / 'repositories')
        for name in ('solo-web', 'solo-python'):
            state = root / 'state' / name
            state.mkdir(parents=True)
            (OUT / f'{name}.full.json').write_bytes(publish(root / 'repositories' / name, state))
            print(f'wrote {name}.full.json')
    return 0


if __name__ == '__main__':
    sys.exit(main())
