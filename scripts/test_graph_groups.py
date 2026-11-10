#!/usr/bin/env python3
"""G10-B: disposable sources/data; grouping never executes or moves source files."""
import base64
import json
import os
from pathlib import Path
import sqlite3
import unittest
import uuid
import test_runtime
import test_graph_index



def stored(snapshot):
    """A snapshot without what depends on the runtime's own start: SP6's
    `login_environment_ready` (whether its login shell was read yet)."""
    return {key: value for key, value in snapshot.items() if key != 'login_environment_ready'}

class GraphGroupTests(unittest.TestCase):
    setUp = test_runtime.RuntimeTests.setUp
    tearDown = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git
    graph = test_graph_index.GraphIndexTests.graph
    ready = test_graph_index.GraphIndexTests.ready
    page = test_graph_index.GraphIndexTests.page
    restart = test_graph_index.GraphIndexTests.restart
    fixture = test_graph_index.GraphIndexTests.fixture

    def write(self, path, content='struct Fixture {}\n'):
        file = self.repo / path; file.parent.mkdir(parents=True, exist_ok=True); file.write_text(content)

    def file_id(self, path, project=None):
        raw = path.encode() if isinstance(path, str) else path
        return f'file:{project or self.project}:' + base64.urlsafe_b64encode(raw).decode().rstrip('=')

    def configuration(self): return self.client.call('project.graph.configuration', {'id': self.project})
    def edit(self, op, revision=None, error=False, **fields):
        return self.client.call('project.graph.configure', {'id': self.project, 'expected_revision': revision or self.configuration()['revision'], 'edit': dict(op=op, **fields)}, error=error)
    def create(self, name):
        before = self.configuration(); saved = self.edit('create', name=name)
        id = next(iter(self.configuration()['areas'].keys() - before['areas'].keys()))
        self.assertEqual(saved['created_area_id'], id)
        return id
    def all_files(self, graph):
        result = {}
        for area in graph['areas']:
            page = self.page(graph, area['id'])
            for file in page['files']:
                self.assertNotIn(file['id'], result); result[file['id']] = area['id']
            self.assertIsNone(page['next_cursor'])
        self.assertEqual(len(result), graph['file_count'])
        return result

    def test_nested_swift_wrapper_discovers_subsystems_and_hierarchy(self):
        self.write('PixelPane/PixelPane.xcodeproj/project.pbxproj', '// fixture')
        for area in ['Panel', 'AgentRuntime', 'API', 'Actions']:
            for n in range(9): self.write(f'PixelPane/PixelPane/{area}/{n}.swift')
            self.write(f'PixelPane/PixelPane/{area}/README.md', 'area docs')
        graph = self.ready()
        areas = {a['name']: a for a in graph['areas']}
        self.assertTrue({'Panel', 'AgentRuntime', 'API', 'Actions'}.issubset(areas))
        for name in ['Panel', 'AgentRuntime', 'API', 'Actions']:
            self.assertEqual(areas[name]['file_count'], 10)
            self.assertEqual(areas[name]['parent_path'], 'PixelPane/PixelPane')
            self.assertEqual(areas[name]['origin'], 'source_layout')
        self.assertEqual(graph['edges'], [])  # Swift imports are a separate adapter.
        self.all_files(graph)

    def test_package_roots_and_conventional_source_modules_without_execution(self):
        self.write('vendor/tiny/package.json', '{"scripts":{"prepare":"exit 99"}}')
        self.write('vendor/tiny/index.js', 'export default 1;')
        self.write('Modules/Utility/Package.swift', 'fatalError("never execute")')
        self.write('Modules/Utility/Sources/HTTP/a.swift')
        self.write('Modules/Utility/Sources/Store/a.swift')
        graph = self.ready(); names = {a['name'] for a in graph['areas']}
        self.assertTrue({'vendor/tiny', 'Modules/Utility', 'HTTP', 'Store'}.issubset(names))
        self.all_files(graph)

    def python_package(self, parent='src/app', modules=12):
        self.write('pyproject.toml', '[build-system]\nbuild-backend="hatchling.build"\n[tool.hatch.build.targets.wheel]\npackages=["src/app"]\n')
        self.write(f'{parent}/__init__.py', '')
        self.write(f'{parent}/catalog.py', 'value = 1\n')
        self.write(f'{parent}/catalog_pipeline.py', 'from .media_discovery import value\n')
        self.write(f'{parent}/media_discovery.py', 'from .catalog import value\n')
        self.write(f'{parent}/media_storage.py', 'value = 1\n')
        for n in range(modules - 4):
            self.write(f'{parent}/utility{n}.py', 'value = 1\n')

    def test_flat_python_families_and_small_subpackages_expose_verified_relationships(self):
        self.python_package()
        self.write('src/app/adapters/__init__.py', '')
        self.write('src/app/adapters/provider.py', 'from ..media_storage import value\n')
        self.write('src/app/media/__init__.py', '')  # Real folder and filename family differ.
        self.write('src/app/media/notes.md', 'docs')
        self.write('src/app/media_notes.md', 'not a Python module')
        graph = self.ready(); areas = {a['name']: a for a in graph['areas']}
        for name in ['catalog modules', 'media modules']:
            self.assertEqual(areas[name]['file_count'], 2)
            self.assertEqual(areas[name]['parent_path'], 'src/app')
            self.assertEqual(areas[name]['origin'], 'python_module_family')
            self.assertEqual(areas[name]['kind'], 'logical')
        self.assertEqual(areas['adapters']['file_count'], 2)
        self.assertEqual(areas['adapters']['origin'], 'python_package')
        self.assertNotEqual(areas['media']['id'], areas['media modules']['id'])
        membership = self.all_files(graph)
        self.assertEqual(membership[self.file_id('src/app/media_notes.md')], areas['src/app']['id'])
        edges = {(e['source_area_id'], e['target_area_id']): e for e in graph['edges']}
        for source, target in [('catalog modules', 'media modules'), ('media modules', 'catalog modules'), ('adapters', 'media modules')]:
            edge = edges[(areas[source]['id'], areas[target]['id'])]
            self.assertEqual(edge['evidence_count'], 1)
            evidence = self.client.call('project.graph.evidence', dict(id=self.project, schema_version=2, revision=graph['revision'], edge_id=edge['id']))
            self.assertEqual(evidence['evidence'][0]['resolver_kind'], 'python_static_import')

    def test_small_unmarked_and_test_packages_keep_compact_folder_membership(self):
        self.python_package(modules=11)
        for parent in ['scripts', 'tests']:
            if parent == 'tests': self.write('tests/__init__.py', '')
            for n in range(12): self.write(f'{parent}/test_case{n}.py', '')
            if parent == 'scripts':
                for name in ['media_load', 'media_store', 'catalog', 'catalog_pipeline']:
                    self.write(f'{parent}/{name}.py', '')
        graph = self.ready()
        self.assertFalse(any(a['origin'] == 'python_module_family' for a in graph['areas']))
        self.all_files(graph)

    def test_family_threshold_inventory_changes_keep_old_membership_pageable(self):
        self.python_package(modules=11)
        first = self.ready()
        self.assertFalse(any(a['origin'] == 'python_module_family' for a in first['areas']))
        old = self.all_files(first)
        self.write('src/app/utility11.py', '')
        split = self.ready(first['revision'])
        self.assertEqual(len([a for a in split['areas'] if a['origin'] == 'python_module_family']), 2)
        self.assertEqual(self.all_files(first), old)
        self.assertGreaterEqual(split['index_state']['last_scan']['reused_files'], first['file_count'])
        (self.repo/'src/app/media_storage.py').unlink()
        merged = self.ready(split['revision'])
        self.assertFalse(any(a['origin'] == 'python_module_family' for a in merged['areas']))
        self.all_files(merged)

    def test_supabase_small_functions_shared_tests_and_migrations_in_nested_projects(self):
        for prefix in ['', 'apps/service/']:
            for path, content in {
                'supabase/functions/lookup/index.ts': "import '../_shared/client.ts';\n",
                'supabase/functions/_shared/client.ts': 'export const client = 1;\n',
                'supabase/functions/tests/lookup-test.ts': "import '../lookup/index.ts';\n",
                'supabase/functions/lookup/README.md': 'function docs',
                'supabase/functions/import_map.json': '{}',
                'supabase/migrations/20261003120000_init.sql': 'select 1;',
                'supabase/migrations/README.md': 'migration docs',
                'supabase/seed.sql': 'select 1;',
                'functions/unrelated/index.ts': 'export default 1;',
            }.items(): self.write(prefix + path, content)
        graph = self.ready(); membership = self.all_files(graph)
        area_by_id = {a['id']: a for a in graph['areas']}
        for prefix in ['', 'apps/service/']:
            def area(path): return area_by_id[membership[self.file_id(prefix + path)]]
            lookup = area('supabase/functions/lookup/index.ts')
            self.assertEqual(lookup['name'], 'lookup')
            self.assertEqual(lookup['parent_path'], prefix + 'supabase/functions')
            self.assertEqual(lookup['origin'], 'supabase_layout')
            self.assertEqual(lookup, area('supabase/functions/lookup/README.md'))
            self.assertNotEqual(lookup, area('supabase/functions/_shared/client.ts'))
            self.assertNotEqual(lookup, area('supabase/functions/tests/lookup-test.ts'))
            migrations = area('supabase/migrations/20261003120000_init.sql')
            self.assertEqual(migrations['origin'], 'supabase_layout')
            self.assertEqual(migrations, area('supabase/migrations/README.md'))
            self.assertNotEqual(migrations, area('supabase/seed.sql'))
            self.assertNotEqual(lookup, area('supabase/functions/import_map.json'))
            self.assertNotEqual(area('functions/unrelated/index.ts')['origin'], 'supabase_layout')
        self.assertEqual(sum(e['evidence_count'] for e in graph['edges']), 4)

    def test_sql_branching_improves_inventory_without_claiming_sql_dependencies(self):
        for branch in ['queries', 'schema']:
            for n in range(12): self.write(f'database/{branch}/{n}.sql', 'select 1;')
        graph = self.ready(); areas = {a['name']: a for a in graph['areas']}
        for name in ['database/queries', 'database/schema']:
            self.assertEqual(areas[name]['file_count'], 12)
            self.assertEqual(areas[name]['origin'], 'source_layout')
        self.assertEqual(graph['coverage'], 'inventory_only')
        self.assertEqual(graph['edges'], [])
        self.all_files(graph)

    def test_family_overrides_restart_rename_reset_and_ignored_members_preserve_sources(self):
        self.python_package(modules=14)
        self.write('src/app/media_processing.py', '')
        first = self.ready(); original = self.all_files(first)
        media = next(a['id'] for a in first['areas'] if a['name'] == 'media modules')
        assigned = self.create('Curated media')
        self.edit('assign', area_id=assigned, file_ids=[self.file_id('src/app/media_storage.py')])
        second = self.ready(first['revision'])
        self.assertEqual(second['index_state']['last_scan']['read_files'], 0)
        self.assertEqual(self.all_files(second)[self.file_id('src/app/media_storage.py')], assigned)
        self.restart(); restored = self.ready()
        self.assertEqual(restored['revision'], second['revision'])
        os.rename(self.repo/'src/app/media_processing.py', self.repo/'src/app/media_archive.py')
        renamed = self.ready(second['revision'])
        self.assertEqual(self.all_files(renamed)[self.file_id('src/app/media_archive.py')], media)
        self.assertEqual(self.all_files(second), self.all_files(restored))
        self.edit('reset'); reset = self.ready(renamed['revision'])
        self.assertEqual(self.all_files(reset)[self.file_id('src/app/media_storage.py')], media)
        self.assertEqual(original[self.file_id('src/app/catalog.py')], self.all_files(reset)[self.file_id('src/app/catalog.py')])
        self.write('.gitignore', 'src/app/media_archive.py\nsrc/app/media_storage.py\n')
        ignored = self.ready(reset['revision'])
        self.assertNotIn(self.file_id('src/app/media_storage.py'), self.all_files(ignored))
        self.assertFalse(any(a['name'] == 'media modules' for a in ignored['areas']))
        self.assertTrue((self.repo/'src/app/media_storage.py').exists())

    def test_assign_rename_reaggregate_reuses_analysis_and_preserves_old_generation(self):
        initial = self.fixture(); old = self.all_files(initial)
        source = self.file_id('app/main.js'); target = self.file_id('lib/target.js')
        area = self.create('Interface')
        self.edit('assign', area_id=area, file_ids=[source, target])
        updated = self.ready(initial['revision'])
        self.assertEqual(updated['index_state']['last_scan']['read_files'], 0)
        self.assertEqual(updated['index_state']['last_scan']['reused_files'], updated['file_count'])
        edge = updated['edges'][0]
        self.assertEqual((edge['source_area_id'], edge['target_area_id']), (area, area))
        self.assertEqual(self.all_files(updated)[source], area)
        self.assertEqual(self.all_files(initial), old)
        self.edit('rename', area_id=area, name='Presentation')
        renamed = self.ready(updated['revision'])
        self.assertEqual(next(a for a in renamed['areas'] if a['id'] == area)['name'], 'Presentation')
        self.assertEqual(renamed['edges'][0]['id'], edge['id'])
        self.assertEqual(renamed['index_state']['last_scan']['read_files'], 0)

    def test_single_primary_move_reset_delete_never_changes_source(self):
        initial = self.fixture(); original = self.all_files(initial); baseline = self.git('status', '--porcelain')
        before = {path: (self.repo/path).read_bytes() for path in ['app/main.js', 'lib/target.js']}
        file = self.file_id('app/main.js'); a = self.create('A'); b = self.create('B')
        self.edit('assign', area_id=a, file_ids=[file]); first = self.ready(initial['revision'])
        self.edit('assign', area_id=b, file_ids=[file]); second = self.ready(first['revision'])
        self.assertEqual(self.all_files(second)[file], b)
        self.assertEqual(next(area for area in second['areas'] if area['id'] == a)['file_count'], 0)
        self.edit('delete', area_id=b); third = self.ready(second['revision'])
        self.assertEqual(self.all_files(third)[file], original[file])
        self.edit('assign', area_id=a, file_ids=[file]); fourth = self.ready(third['revision'])
        self.edit('reset'); fifth = self.ready(fourth['revision'])
        self.assertEqual(self.configuration()['areas'], {})
        self.assertEqual(self.configuration()['memberships'], {})
        self.assertEqual(self.all_files(fifth), original)
        self.assertEqual(self.git('status', '--porcelain'), baseline)
        self.assertTrue(all((self.repo/path).read_bytes() == data for path, data in before.items()))

    def test_unresolved_rename_deletion_kept_and_repaired_after_restart(self):
        self.fixture(); area = self.create('Keep'); old = self.file_id('app/main.js')
        self.edit('assign', area_id=area, file_ids=[old])
        first = self.ready()
        os.rename(self.repo/'app/main.js', self.repo/'app/new.js')
        second = self.ready(first['revision']); self.assertNotIn(old, self.all_files(second))
        self.assertEqual(self.configuration()['memberships'][old], area)
        self.restart(); self.assertEqual(self.configuration()['memberships'][old], area)
        new = self.file_id('app/new.js')
        self.edit('assign', area_id=None, file_ids=[old]); self.edit('assign', area_id=area, file_ids=[new])
        third = self.ready(second['revision']); self.assertEqual(self.all_files(third)[new], area)
        (self.repo/'app/new.js').unlink(); fourth = self.ready(third['revision'])
        self.assertNotIn(new, self.all_files(fourth)); self.assertEqual(self.configuration()['memberships'][new], area)

    def test_conflicting_edits_and_reset_aba_rejected_transactionally(self):
        initial = self.configuration(); area = self.create('A')
        self.assertIn('changed', self.edit('rename', revision=initial['revision'], area_id=area, name='Lost', error=True))
        prior = self.configuration(); self.edit('reset')
        self.assertIn('changed', self.edit('create', revision=prior['revision'], name='Lost', error=True))
        self.assertEqual(self.configuration()['areas'], {})
        self.assertGreater(int(self.configuration()['revision']), int(prior['revision']))

    def test_namespaces_raw_bytes_invalid_ids_and_failed_batch_rollback(self):
        area = self.create('A'); before = self.configuration()
        invalid = [self.file_id('x', project='other'), self.file_id('/absolute'), self.file_id('../escape'), self.file_id('a/../b'), self.file_id(b'a\x00b'), self.file_id('a//b')]
        for id in invalid:
            self.edit('assign', area_id=area, file_ids=[self.file_id('good'), id], error=True)
            self.assertEqual(self.configuration(), before)
        one = self.file_id(b'bad-\xff.swift'); two = self.file_id(b'bad-\xfe.swift')
        self.edit('assign', area_id=area, file_ids=[one, two])
        self.assertEqual(set(self.configuration()['memberships']), {one, two})
        self.edit('rename', area_id=area, name='\n', error=True)
        self.edit('assign', area_id='logical:other:no', file_ids=[one], error=True)
        self.edit('assign', area_id=area, file_ids=[], error=True)
        self.edit('assign', area_id=area, file_ids=[one]*201, error=True)

    def test_authoritative_configuration_survives_cache_corruption_and_restart(self):
        first = self.fixture(); area = self.create('Saved'); file = self.file_id('app/main.js')
        self.edit('assign', area_id=area, file_ids=[file]); second = self.ready(first['revision'])
        saved = self.configuration(); self.client.close()
        for path in (self.directory/'graph-cache-v1').glob('*.json'): path.write_bytes(b'broken')
        self.client = test_runtime.Client(self.directory); self.client.call('hello')
        self.assertEqual(self.configuration(), saved)
        current = self.ready(); self.assertEqual(self.all_files(current)[file], area)
        self.assertEqual(current['configuration_revision'], saved['revision'])
        self.assertEqual(current['revision'], second['revision'])

    def test_corrupt_authoritative_configuration_preserves_history_and_review(self):
        self.fixture()
        self.create('Retained area')
        self.client.call('draft.save', {'id': str(uuid.uuid4()), 'project_id': self.project,
                                      'title': 'Retained draft', 'provider': 'Shell'})
        session, _ = test_runtime.RuntimeTests.launch(self, 'printf retained-output')
        test_runtime.RuntimeTests.wait_state(self, session['id'], {'exited'})
        workspace = Path(session['workspace'])
        source = workspace / 'app/main.js'
        source.write_text(source.read_text() + '\n// retained committed edit\n')
        test_runtime.RuntimeTests.workgit(self, workspace, 'add', 'app/main.js')
        test_runtime.RuntimeTests.workgit(self, workspace, 'commit', '-qm', 'Retained fixture edit')
        before = self.client.call('snapshot')
        changes = self.client.call('session.changes', {'id': session['id']})
        self.assertEqual([f['path'] for f in changes['files']], ['app/main.js'])
        self.assertNotEqual(changes['head_commit'], changes['base_commit'])
        diff = self.client.call('session.diff', {'id': session['id'], 'file_id': changes['files'][0]['id']})
        self.assertIn('+// retained committed edit', diff['patch'])
        self.client.close()
        database = self.directory / 'atlas.sqlite3'
        with sqlite3.connect(database) as db:
            revision, original = db.execute(
                'SELECT revision,data FROM graph_configuration WHERE project_id=?',
                (self.project,)).fetchone()
            output = db.execute('SELECT seq,session_id,bytes FROM output').fetchall()
            events = db.execute('SELECT * FROM events').fetchall()
        self.assertTrue(output)
        self.assertIn(b'retained-output', b''.join(bytes(row[2]) for row in output))
        self.assertTrue(events)

        corruptions = ['{broken', json.dumps({'areas': [], 'memberships': {}}),
                       json.dumps(dict(json.loads(original), unknown_contract=True))]
        for corrupt in corruptions:
            with self.subTest(configuration=corrupt):
                with sqlite3.connect(database) as db:
                    db.execute('UPDATE graph_configuration SET data=? WHERE project_id=?',
                               (corrupt, self.project))
                self.client = test_runtime.Client(self.directory)
                try:
                    self.client.call('hello')
                    error = self.client.call('project.graph.configuration', {'id': self.project}, error=True)
                    self.assertIn('preserved', error)
                    self.client.call('project.graph.configure', {'id': self.project,
                        'expected_revision': str(revision), 'edit': {'op': 'reset'}}, error=True)
                    after = self.client.call('snapshot')
                    for key in ['projects', 'drafts', 'sessions']:
                        self.assertEqual(after[key], before[key], key)
                    review = self.client.call('session.changes', {'id': session['id']})
                    for key in ['session_id', 'base_commit', 'files']:
                        self.assertEqual(review[key], changes[key], key)
                    retained_diff = self.client.call('session.diff', {'id': session['id'],
                        'file_id': changes['files'][0]['id']})
                    for key in ['session_id', 'file_id', 'path', 'patch', 'binary', 'truncated']:
                        self.assertEqual(retained_diff[key], diff[key], key)
                finally:
                    self.client.close()
                with sqlite3.connect(database) as db:
                    self.assertEqual(db.execute(
                        'SELECT revision,data FROM graph_configuration WHERE project_id=?',
                        (self.project,)).fetchone(), (revision, corrupt))
                    self.assertEqual(db.execute('SELECT seq,session_id,bytes FROM output').fetchall(), output)
                    self.assertEqual(db.execute('SELECT * FROM events').fetchall(), events)

        # Restore only the deliberately damaged fixture metadata and prove it is usable.
        with sqlite3.connect(database) as db:
            db.execute('UPDATE graph_configuration SET data=? WHERE project_id=?',
                       (original, self.project))
        self.client = test_runtime.Client(self.directory)
        self.client.call('hello')
        self.assertEqual(self.configuration()['revision'], str(revision))
        self.assertEqual(self.configuration()['areas'], json.loads(original)['areas'])

    def test_declared_roles_change_only_metadata_and_preserve_generations_and_session(self):
        self.fixture()
        area = self.create('Application files')
        self.edit('assign', area_id=area, file_ids=[self.file_id('app/main.js')])
        first = self.ready()
        membership = self.all_files(first)
        evidence = test_graph_index.GraphIndexTests.evidence(self, first)
        original = self.configuration()
        head = self.git('rev-parse', 'HEAD')
        status = self.git('--no-optional-locks', 'status', '--porcelain')
        self.assertIn('project_graph_declared_roles_v1', self.client.call('hello')['capabilities'])
        previous = first
        for role in ['application', 'service', 'module', 'storage', 'external_dependency', None]:
            self.edit('role', area_id=area, role=role)
            current = self.ready(previous['revision'])
            node = next(a for a in current['areas'] if a['id'] == area)
            if role is None:
                self.assertNotIn('declared_role', node)
                self.assertNotIn('roles', self.configuration())
            else:
                self.assertEqual(node['declared_role'], {'role': role, 'provenance': 'user'})
            self.assertEqual(self.configuration()['areas'], original['areas'])
            self.assertEqual(self.configuration()['memberships'], original['memberships'])
            self.assertEqual(self.all_files(current), membership)
            self.assertEqual(current['edges'], first['edges'])
            self.assertEqual(test_graph_index.GraphIndexTests.evidence(self, current)['evidence'], evidence['evidence'])
            self.assertEqual(self.all_files(previous), membership)
            self.assertTrue(all('declared_role' not in a for a in first['areas']))
            self.assertEqual(current['index_state']['last_scan']['read_files'], 0)
            previous = current
        self.assertEqual(self.git('rev-parse', 'HEAD'), head)
        self.assertEqual(self.git('--no-optional-locks', 'status', '--porcelain'), status)
        # Launch is a separate operation and may legitimately trigger watcher reconciliation.
        # Keep extraction-reuse assertions above isolated from its Git/worktree notifications.
        session, _ = test_runtime.RuntimeTests.launch(self, 'printf "ROLE_PID=%s\\n" "$$"; sleep 90')
        live = test_runtime.RuntimeTests.wait_state(self, session['id'], {'running'})
        deadline = test_runtime.time.monotonic() + 3
        output = b''
        while b'ROLE_PID=' not in output or b'\n' not in output:
            self.assertLess(test_runtime.time.monotonic(), deadline)
            output = test_runtime.RuntimeTests.output(self, session['id'])
            test_runtime.time.sleep(.02)
        pid = int(output.split(b'ROLE_PID=', 1)[1].splitlines()[0])
        os.kill(pid, 0)
        self.edit('role', area_id=area, role='storage')
        self.ready(previous['revision'])
        retained = next(s for s in self.client.call('snapshot')['sessions'] if s['id'] == session['id'])
        for key in ['id', 'workspace', 'base_commit', 'state']:
            self.assertEqual(retained[key], live[key], key)
        self.assertEqual(test_runtime.RuntimeTests.output(self, session['id']), output)
        os.kill(pid, 0)
        self.client.call('session.stop', {'id': session['id']})

    def test_roles_persist_on_empty_area_rename_and_clear_with_delete_reset(self):
        self.fixture()
        area = self.create('Empty service')
        self.edit('role', area_id=area, role='service')
        first = self.ready()
        node = next(a for a in first['areas'] if a['id'] == area)
        self.assertEqual(node['file_count'], 0)
        saved = self.configuration()
        self.restart()
        for path in (self.directory/'graph-cache-v1').glob('*.json'): path.write_bytes(b'broken')
        self.restart()
        self.assertEqual(self.configuration(), saved)
        self.assertEqual(self.ready()['revision'], first['revision'])
        self.edit('rename', area_id=area, name='Renamed service')
        self.assertEqual(self.configuration()['roles'], {area: 'service'})
        self.edit('delete', area_id=area)
        self.assertNotIn('roles', self.configuration())
        self.edit('role', area_id=area, role='storage', error=True)
        another = self.create('Another')
        self.edit('role', area_id=another, role='module')
        stale = self.configuration()['revision']
        self.edit('reset')
        self.edit('role', revision=stale, area_id=another, role='module', error=True)
        self.assertNotIn('roles', self.configuration())

    def test_role_edits_refuse_automatic_foreign_stale_and_invalid_metadata(self):
        self.python_package()
        first = self.ready()
        family = next(a['id'] for a in first['areas'] if a['origin'] == 'python_module_family')
        directory = next(a['id'] for a in first['areas'] if a['kind'] == 'directory')
        area = self.create('Same name')
        original = self.configuration()
        for identity in [family, directory, 'logical:other:'+str(uuid.uuid4()), 'Same name']:
            self.edit('role', area_id=identity, role='storage', error=True)
            self.assertEqual(self.configuration(), original)
        for role in ['database', '', {}, 7]:
            self.edit('role', area_id=area, role=role, error=True)
            self.assertEqual(self.configuration(), original)
        self.edit('role', area_id=area, error=True)  # Missing role is not a clear.
        self.edit('role', revision='0', area_id=area, role='storage', error=True)
        self.assertEqual(self.configuration(), original)
        self.client.close()
        database = self.directory/'atlas.sqlite3'
        with sqlite3.connect(database) as db:
            revision, data = db.execute('SELECT revision,data FROM graph_configuration WHERE project_id=?', (self.project,)).fetchone()
        bad_roles = [{area: 'database'}, {family: 'module'}, {directory: 'storage'},
                     {'logical:other:'+str(uuid.uuid4()): 'service'},
                     {'logical:'+self.project+':'+str(uuid.uuid4()): 'module'},
                     {area: None}, [],
                     {f'logical:{self.project}:{uuid.uuid4()}': 'module' for _ in range(501)}]
        for roles in bad_roles:
            value = dict(json.loads(data), roles=roles)
            if isinstance(roles, dict) and len(roles) > 500:
                value['areas'].update({id: 'Stored area' for id in roles})
            if isinstance(roles, dict):
                value['areas'].update({id: 'Foreign stored area' for id in roles if id.startswith('logical:other:')})
            corrupt = json.dumps(value)
            with sqlite3.connect(database) as db:
                db.execute('UPDATE graph_configuration SET data=? WHERE project_id=?', (corrupt,self.project))
            self.client = test_runtime.Client(self.directory)
            try:
                self.client.call('hello')
                self.assertIn('preserved', self.client.call('project.graph.configuration', {'id': self.project}, error=True))
                self.edit('reset', revision=str(revision), error=True)
            finally:
                self.client.close()
            with sqlite3.connect(database) as db:
                self.assertEqual(db.execute('SELECT revision,data FROM graph_configuration WHERE project_id=?', (self.project,)).fetchone(), (revision,corrupt))
        with sqlite3.connect(database) as db:
            db.execute('UPDATE graph_configuration SET data=? WHERE project_id=?', (data,self.project))
        self.client = test_runtime.Client(self.directory)
        self.client.call('hello')
        self.assertEqual(self.configuration(), original)

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_MERGE_FIX_RUNTIME'), 'actual archived runtime required for role downgrade')
    def test_roles_new_old_new_preserve_strict_decoder_data_and_legacy_omission(self):
        self.fixture()
        area = self.create('Preserved')
        original_binary = test_runtime.BINARY
        archive = Path(os.environ['ATLAS_PREVIOUS_MERGE_FIX_RUNTIME'])
        def old_client():
            self.client.close()
            test_runtime.BINARY = archive
            try:
                self.client = test_runtime.Client(self.directory)
            finally:
                test_runtime.BINARY = original_binary
            hello = self.client.call('hello')
            self.assertNotIn('project_graph_declared_roles_v1', hello['capabilities'])
        legacy = self.configuration()
        old_client()
        self.assertEqual(self.configuration(), legacy)
        self.restart()
        self.edit('role', area_id=area, role='storage')
        declared = self.configuration()
        snapshot = self.client.call('snapshot')
        old_client()
        self.assertIn('preserved', self.client.call('project.graph.configuration', {'id': self.project}, error=True))
        self.edit('reset', revision=declared['revision'], error=True)
        self.assertEqual(stored(self.client.call('snapshot')), stored(snapshot))
        self.restart()
        self.assertEqual(self.configuration(), declared)
        self.edit('role', area_id=area, role=None)
        cleared = self.configuration()
        old_client()
        self.assertEqual(self.configuration(), cleared)

    def test_v2_old_pages_bound_to_old_configuration_v1_rejects_stale(self):
        first = self.fixture(); source_area = self.all_files(first)[self.file_id('app/main.js')]
        old = self.page(first, source_area)
        area = self.create('A'); self.edit('assign', area_id=area, file_ids=[self.file_id('app/main.js')])
        self.assertEqual(self.page(first, source_area), old)
        self.client.call('project.graph.files', {'id':self.project, 'revision': first['revision'], 'area_id':source_area}, error=True)
        current = self.ready(first['revision'])
        self.assertEqual(self.page(first, source_area), old)
        self.assertEqual(current['configuration_revision'], self.configuration()['revision'])

    def test_schema2_migration_preserves_session_baseline_drafts_and_events(self):
        # Stop only this disposable fixture, then reconstruct a genuine pre-G10-B DB.
        draft = self.client.call('draft.save', {'id':str(uuid.uuid4()),'project_id':self.project,'title':'retained','provider':'Shell'})
        session, _ = test_runtime.RuntimeTests.launch(self, 'printf fixture')
        test_runtime.RuntimeTests.wait_state(self, session['id'], {'exited'})
        before = self.client.call('snapshot'); self.client.close()
        db = sqlite3.connect(self.directory/'atlas.sqlite3')
        events = db.execute('SELECT * FROM events').fetchall()
        db.execute('DROP TABLE integrations')
        db.execute('DROP TABLE graph_configuration'); db.execute('DROP TABLE activity')
        db.execute("DELETE FROM metadata WHERE key LIKE 'activity_%'")
        db.execute('PRAGMA user_version=2'); db.commit(); db.close()
        self.client = test_runtime.Client(self.directory); self.client.call('hello')
        self.assertEqual(stored(self.client.call('snapshot')), stored(before))
        db = sqlite3.connect(self.directory/'atlas.sqlite3')
        self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 5)
        self.assertEqual(db.execute('SELECT * FROM events').fetchall(), events); db.close()
        self.assertEqual(self.configuration()['revision'], '0')

    def test_group_edits_leave_running_session_identity_baseline_and_terminal_alive(self):
        first = self.fixture()
        session, _ = test_runtime.RuntimeTests.launch(self, 'printf active; exec /bin/sleep 90')
        running = test_runtime.RuntimeTests.wait_state(self, session['id'], {'running'})
        area = self.create('Session context')
        self.edit('assign', area_id=area, file_ids=[self.file_id('app/main.js')])
        self.ready(first['revision']); self.edit('rename', area_id=area, name='Renamed')
        self.ready(); self.edit('reset'); self.ready()
        current = self.state(session['id'])
        for key in ['id', 'workspace', 'branch', 'base_commit', 'state']:
            self.assertEqual(current[key], running[key])
        self.assertEqual(current['state'], 'running')
        db = sqlite3.connect(self.directory/'atlas.sqlite3')
        states = [row[0] for row in db.execute('SELECT state FROM events WHERE session_id=?', [session['id']])]
        db.close(); self.assertEqual(set(states), {'preparing', 'running'})

    state = test_runtime.RuntimeTests.state


if __name__ == '__main__': unittest.main(verbosity=2)
