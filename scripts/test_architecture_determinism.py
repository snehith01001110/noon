#!/usr/bin/env python3
"""SM13.2: determinism and upgrade safety for the systems map, through private
runtimes and disposable repositories (no app, no provider).

- Cold, warm, cache-wipe, restart, relocated and different-history runs of the
  same content publish identical publications (`publication_id` per tier).
- So do (SM17) modification-time-only changes, the same files created in the
  reverse order, and a user's global Git excludes, which hide nothing: only
  repository-local ignore rules count.
- A comment-only edit changes proof, not meaning: the semantic revision and the
  layout input of each overview (per context and lens) and of each overview
  card's focus stay byte-identical, so the diagram does not move.
- Data made by an older runtime keeps its projects, scopes, sessions, baselines
  and workspaces through the upgrade and a cache wipe; the restored map is the
  old one, a refresh reproduces its structure tier, and the cache wipe changes
  nothing."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
import uuid

import test_runtime as runtime

ROOT = Path(__file__).resolve().parent.parent
FILES = {
    'compose.yml': (
        'services:\n'
        '  backend:\n'
        '    build: ./backend\n'
        '    ports: ["8000:8000"]\n'
        '    environment:\n'
        '      DATABASE_URL: postgresql://db/app\n'
        '    depends_on: [db]\n'
        '  db:\n'
        '    image: postgres:16\n'
        '  frontend:\n'
        '    build: ./frontend\n'
        '    ports: ["3000:80"]\n'),
    'backend/Dockerfile': (
        'FROM python:3.12-slim\n'
        'WORKDIR /app\n'
        'COPY . /app\n'
        'CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0"]\n'),
    'backend/pyproject.toml': '[project]\nname = "backend"\nversion = "0.1.0"\ndependencies = ["fastapi"]\n',
    'backend/app/__init__.py': '',
    'backend/app/main.py': (
        'from fastapi import FastAPI\n'
        'from app.api import router\n'
        '\n'
        'app = FastAPI()\n'
        'app.include_router(router, prefix="/api")\n'),
    'backend/app/api.py': (
        'from fastapi import APIRouter\n'
        '\n'
        'router = APIRouter()\n'
        '\n'
        '\n'
        '@router.get("/items")\n'
        'def items():\n'
        '    return []\n'),
    'frontend/Dockerfile': (
        'FROM node:20 AS build\n'
        'WORKDIR /src\n'
        'COPY . .\n'
        'RUN npm ci && npm run build\n'
        'FROM nginx:1.27\n'
        'COPY --from=build /src/dist /usr/share/nginx/html\n'),
    'frontend/package.json': '{"name": "frontend", "version": "1.0.0", "scripts": {"build": "tsc"}}\n',
    'frontend/src/index.ts': 'export const ready = true;\n',
}


def git(repo, *args):
    return subprocess.check_output(['/usr/bin/git', '-C', str(repo), *args], stderr=subprocess.STDOUT).decode().strip()


def make_repo(path, steps):
    """A repository whose history applies each `{path: text}` step as a commit."""
    path.mkdir(parents=True)
    git(path, 'init', '-q', '-b', 'main')
    git(path, 'config', 'user.email', 'atlas-tests@example.invalid')
    git(path, 'config', 'user.name', 'Atlas Tests')
    for index, step in enumerate(steps):
        for name, text in step.items():
            target = path / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(text)
        git(path, 'add', '-A')
        git(path, 'commit', '-qm', f'step {index}')
    return path


def projection(publication, output):
    """Writes every projected scene (payload and layout input) of a publication
    with the SM07 projection harness."""
    folder = output / 'in'
    folder.mkdir(parents=True)
    (folder / 'publication.json').write_bytes(publication)
    subprocess.check_call([str(ProjectionHarness.binary()), str(folder), str(output / 'out')],
                          env={k: v for k, v in os.environ.items() if k != 'SWIFT_DETERMINISTIC_HASHING'})
    return {p.name: p.read_bytes() for p in sorted((output / 'out').iterdir())}


class ProjectionHarness:
    path = None
    directory = None

    @classmethod
    def binary(cls):
        if cls.path is None:
            cls.directory = tempfile.TemporaryDirectory(prefix='atlas-sm13-projection-')
            task = Path(cls.directory.name)
            sources = sorted(str(p) for p in (ROOT / 'Core/Sources/AtlasCore').glob('*.swift'))
            subprocess.check_call(['swiftc', '-swift-version', '6', '-parse-as-library', '-emit-library', '-emit-module',
                                   '-module-name', 'AtlasCore', *sources, '-emit-module-path', str(task / 'AtlasCore.swiftmodule'),
                                   '-o', str(task / 'libAtlasCore.dylib')], cwd=ROOT)
            subprocess.check_call(['swiftc', '-swift-version', '6', '-parse-as-library', '-I', str(task), '-L', str(task),
                                   '-lAtlasCore', '-Xlinker', '-rpath', '-Xlinker', str(task),
                                   str(ROOT / 'scripts/test_architecture_projection.swift'), '-o', str(task / 'projection')], cwd=ROOT)
            cls.path = task / 'projection'
        return cls.path


class ArchitectureDeterminismTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='atlas-sm13-determinism-')
        self.root = Path(self.temp.name).resolve()
        self.directory = self.root / 'state'
        self.client = runtime.Client(self.directory)
        self.client.call('hello')

    def tearDown(self):
        self.client.close()
        self.temp.cleanup()

    def add(self, repo):
        return self.client.call('project.add', {'path': str(repo)})['id']

    def publish(self, project):
        """Refreshes and returns `{tier: header}` of the run it started (or joined)."""
        target = self.client.call('project.architecture.refresh', {'id': project})['generation']
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            state = self.client.call('project.architecture.read', {'id': project})
            if state['job']['state'] == 'failed':
                self.fail(f'analysis failed: {state["job"]}')
            if state['job']['state'] == 'idle' and state.get('full', {}).get('generation', 0) >= target:
                headers = {tier: state[tier] for tier in ('structure', 'full')}
                # P0.5: a caught adapter panic is deterministic too; it fails here.
                # The full tier carries every coverage record, the structure
                # adapter's included; asked of the runtime (some cases run a
                # second one with its own data folder).
                coverage, cursor = [], None
                while True:
                    params = {'id': project, 'publication_id': headers['full']['publication_id'], 'collection': 'coverage'}
                    if cursor:
                        params['cursor'] = cursor
                    page = self.client.call('project.architecture.records', params)
                    coverage += page['records']
                    if not (cursor := page.get('next_cursor')):
                        break
                failed = [c['adapter'] for c in coverage for n in c['notes'] if n['code'] == 'adapter_failed']
                self.assertFalse(failed, f'adapters stopped unexpectedly: {failed}')
                return headers
            time.sleep(.05)
        self.fail(f'no publication for generation {target}: {state}')

    def ids(self, project):
        return {tier: header['publication_id'] for tier, header in self.publish(project).items()}

    def body(self, project, header):
        stored = self.directory / 'architecture-v1' / project / 'publications' / f"{header['generation']}.{header['tier']}.json"
        return stored.read_bytes().split(b'\n', 1)[1]

    def test_the_same_content_publishes_identical_maps(self):
        history = [{name: text for name, text in FILES.items() if not name.startswith('frontend/')},
                   {name: text for name, text in FILES.items() if name.startswith('frontend/')}]
        repo = make_repo(self.root / 'repo', history)
        project = self.add(repo)
        cold = self.ids(project)
        self.assertEqual(self.ids(project), cold, 'warm run')
        shutil.rmtree(self.directory / 'architecture-v1' / project / 'cache')
        self.assertEqual(self.ids(project), cold, 'after a cache wipe')
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        self.assertEqual(self.ids(project), cold, 'after a restart')
        # The project's name (its folder's name) names the repository entity, so
        # relocation keeps the folder name.
        relocated = self.root / 'elsewhere' / 'repo'
        relocated.parent.mkdir()
        subprocess.check_call(['/usr/bin/git', 'clone', '-q', str(repo), str(relocated)])
        self.assertEqual(self.ids(self.add(relocated)), cold, 'relocated, as another project')
        squashed = make_repo(self.root / 'history' / 'repo', [FILES])
        self.assertNotEqual(git(squashed, 'rev-parse', 'HEAD'), git(repo, 'rev-parse', 'HEAD'))
        self.assertEqual(self.ids(self.add(squashed)), cold, 'another history to the same content')

    def test_a_comment_only_edit_moves_proof_not_the_diagram(self):
        repo = make_repo(self.root / 'repo', [FILES])
        project = self.add(repo)
        before = self.publish(project)['full']
        first = self.body(project, before)
        for name in ('backend/app/main.py', 'backend/app/api.py', 'compose.yml'):
            path = repo / name
            path.write_text('# Explains the module; no behavior.\n' + path.read_text())
        git(repo, 'commit', '-qam', 'comments')
        after = self.publish(project)['full']
        self.assertNotEqual(after['publication_id'], before['publication_id'], 'the edit moved no proof')
        self.assertEqual(after['semantic_revision'], before['semantic_revision'])
        scenes = projection(first, self.root / 'before')
        moved = projection(self.body(project, after), self.root / 'after')
        inputs = [name for name in scenes if name.endswith('.input.json')]
        self.assertGreater(len(inputs), 3)
        self.assertEqual(sorted(scenes), sorted(moved))
        for name in inputs:
            self.assertEqual(scenes[name], moved[name], f'{name}: the layout input changed')

    def test_mtimes_creation_order_and_global_excludes_change_nothing(self):
        repo = make_repo(self.root / 'repo', [FILES])
        project = self.add(repo)
        tracked = self.ids(project)
        untracked = {'scratch/notes.log': 'untracked\n', 'frontend/src/extra.ts': 'export const extra = 1;\n'}
        for name, text in untracked.items():
            (repo / name).parent.mkdir(parents=True, exist_ok=True)
            (repo / name).write_text(text)
        first = self.ids(project)
        self.assertNotEqual(first, tracked, 'untracked files are part of the map')
        later = time.time() + 3600
        for path in repo.rglob('*'):
            if '.git' not in path.relative_to(repo).parts:
                os.utime(path, (later, later), follow_symlinks=False)
        self.assertEqual(self.ids(project), first, 'only modification times changed')
        # The same content written in the reverse order, in another repository.
        reverse = make_repo(self.root / 'reverse' / 'repo', [dict(reversed(list(FILES.items())))])
        for name, text in reversed(list(untracked.items())):
            (reverse / name).parent.mkdir(parents=True, exist_ok=True)
            (reverse / name).write_text(text)
        self.assertEqual(self.ids(self.add(reverse)), first, 'files created in the reverse order')
        # A user's global excludes hide nothing: only repository-local rules count.
        home = self.root / 'home'
        (home / '.config').mkdir(parents=True)
        (home / 'global-ignore').write_text('backend/\nfrontend/\n*.log\n')
        (home / '.gitconfig').write_text(f'[core]\n\texcludesFile = {home / "global-ignore"}\n')
        environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        environment.update(HOME=str(home), XDG_CONFIG_HOME=str(home / '.config'))
        ignored = subprocess.run(['/usr/bin/git', '-C', str(repo), 'check-ignore', *untracked], env=environment,
                                 capture_output=True, text=True).stdout.split()
        self.assertEqual(sorted(ignored), sorted(untracked), 'the global excludes apply to Git itself')
        saved = dict(os.environ)
        os.environ.update(HOME=str(home), XDG_CONFIG_HOME=str(home / '.config'))
        try:
            other = runtime.Client(self.root / 'state-global')
        finally:
            os.environ.clear()
            os.environ.update(saved)
        original, self.client = self.client, other
        try:
            self.client.call('hello')
            self.assertEqual(self.ids(self.add(repo)), first, 'with global excludes')
        finally:
            self.client = original
            other.close()

    def test_os_and_editor_clutter_changes_nothing(self):
        # P0.7: Finder's and editors' files, committed or not, leave the map as it
        # is: the same publications as the repository without them.
        clean = self.ids(self.add(make_repo(self.root / 'clean' / 'repo', [FILES])))
        clutter = {'.DS_Store': 'finder\n', 'backend/.DS_Store': 'finder\n'}
        repo = make_repo(self.root / 'cluttered' / 'repo', [dict(FILES, **clutter)])
        tracked = subprocess.check_output(['/usr/bin/git', '-C', str(repo), 'ls-files', '-z'], text=True).split('\0')
        self.assertIn('backend/.DS_Store', tracked, 'the clutter is committed')
        project = self.add(repo)
        self.assertEqual(self.ids(project), clean, 'committed .DS_Store files')
        for name in ('frontend/._index.ts', 'backend/.main.py.swp', 'backend/main.py~', '#notes#', '.#notes',
                     'Icon\r', 'App.xcodeproj/project.xcworkspace/xcuserdata/me.xcuserdatad/UserInterfaceState.xcuserstate'):
            (repo / name).parent.mkdir(parents=True, exist_ok=True)
            (repo / name).write_text('clutter\n')
        self.assertEqual(self.ids(project), clean, 'untracked swap, backup and AppleDouble files')

    def test_an_older_runtimes_data_survives_the_upgrade_and_a_cache_wipe(self):
        # P0.17: the pre-SM12 runtime, built from history unless named.
        archive = runtime.pre_context_runtime('ATLAS_PRE_SM13_RUNTIME')
        if archive is None:
            self.skipTest('not macOS, or this clone lacks the pre-SM12 commit; set ATLAS_PRE_SM13_RUNTIME to a runtime built before SM13')
        repo = make_repo(self.root / 'repo', [FILES])
        self.client.close()
        original = runtime.BINARY
        old = self.root / 'old-state'
        try:
            runtime.BINARY = Path(archive)
            self.client = runtime.Client(old)
            self.client.call('hello')
            project = self.add(repo)
            graph = self.client.call('project.graph', {'id': project, 'schema_version': 2})
            area = graph['areas'][0]
            scope = {'project_id': project, 'areas': [{'id': area['id'], 'name': area['name']}]}
            draft = {'id': str(uuid.uuid4()), 'project_id': project, 'title': 'Scoped draft', 'provider': 'Shell',
                     'requested_scope': scope}
            self.client.call('draft.save', draft)
            session = self.client.call('session.start', {
                'id': str(uuid.uuid4()), 'project_id': project, 'title': 'Old session', 'provider': 'Shell',
                'program': '/bin/sh', 'args': ['-c', 'printf old > made-by-old.txt'], 'requested_scope': scope})
            deadline = time.monotonic() + 15
            while self.client.call('snapshot')['sessions'][0]['state'] not in ('exited', 'stopped', 'failed'):
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.05)
            maps = self.ids(project)
            before = self.client.call('snapshot')
            self.client.close()
        finally:
            runtime.BINARY = original
        database = old / 'atlas.sqlite3'
        preserved = hashlib.sha256(database.read_bytes()).hexdigest()
        copy = self.root / 'upgraded-state'
        shutil.copytree(old, copy, symlinks=True)
        self.directory = copy
        self.client = runtime.Client(copy)
        self.client.call('hello')

        def check_kept(label):
            now = self.client.call('snapshot')
            # SH4 adds live folder availability to project snapshots. It is
            # computed, not persisted identity; every older field must remain.
            projects = []
            for current in now['projects']:
                current = dict(current)
                self.assertIs(current.pop('folder_present'), True, f'{label}: project folder')
                projects.append(current)
            self.assertEqual(sorted(projects, key=lambda r: r['id']),
                             sorted(before['projects'], key=lambda r: r['id']), f'{label}: projects')
            self.assertEqual(sorted(now['drafts'], key=lambda r: r['id']),
                             sorted(before['drafts'], key=lambda r: r['id']), f'{label}: drafts')
            old_session, new_session = before['sessions'][0], now['sessions'][0]
            for key in ('id', 'project_id', 'base_commit', 'branch', 'workspace', 'state', 'requested_scope', 'exit_code'):
                self.assertEqual(new_session.get(key), old_session.get(key), f'{label}: session {key}')
            workspace = Path(new_session['workspace'])
            self.assertTrue(workspace.is_dir() and (workspace / 'compose.yml').is_file(), f'{label}: workspace')
            self.assertEqual(git(workspace, 'rev-parse', 'HEAD'), old_session['base_commit'], f'{label}: baseline')

        check_kept('upgrade')
        restored = self.client.call('project.architecture.read', {'id': project})
        self.assertEqual({t: restored[t]['publication_id'] for t in ('structure', 'full')}, maps, 'restored map')
        # Both tiers have changed since then (the full tier's adapters grew at SM14,
        # and source groups gained file counts at SM19), so each is compared with
        # itself across the cache wipe.
        upgraded = self.ids(project)
        shutil.rmtree(copy / 'architecture-v1' / project / 'cache')
        self.assertEqual(self.ids(project), upgraded, 'after a cache wipe')
        check_kept('cache wipe')
        self.assertEqual(hashlib.sha256(database.read_bytes()).hexdigest(), preserved, 'the preserved copy changed')
        self.assertEqual(session['id'], before['sessions'][0]['id'])


if __name__ == '__main__':
    unittest.main()
