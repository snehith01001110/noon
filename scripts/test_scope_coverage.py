#!/usr/bin/env python3
"""G10-H2 generation-bound coverage; synthetic inputs/private runtime data."""
import json
import os
from pathlib import Path
import unittest
import repository_corpus as corpus
import test_graph_index
import test_repository_coverage as baseline
import test_runtime


class ScopeCoverageTests(unittest.TestCase):
    setUp = test_runtime.RuntimeTests.setUp
    tearDown = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git
    write = baseline.RepositoryCoverageTests.write
    ready = test_graph_index.GraphIndexTests.ready
    restart = test_graph_index.GraphIndexTests.restart
    records = baseline.RepositoryCoverageTests.records
    records_for_edge = baseline.RepositoryCoverageTests.records_for_edge
    membership = baseline.RepositoryCoverageTests.membership
    assert_relations = baseline.RepositoryCoverageTests.assert_relations

    def graph(self, **extra):
        return self.client.call('project.graph', dict(id=self.project, schema_version=2, coverage_version=1, **extra))

    def install(self, profile):
        for path, (_, content) in profile.files.items(): self.write(path, content)
        self.git('add', '.'); self.git('commit', '--allow-empty', '-qm', 'coverage fixture')

    def report(self, graph):
        report = graph['scope_coverage']
        self.assertEqual(report['version'], 1)
        self.assertEqual(report['revision'], graph['revision'])
        self.assertEqual(report['file_count'], graph['file_count'])
        self.assertEqual(report['omitted_file_count'] + sum(l['file_count'] for s in report['scopes'] for l in s['languages']), graph['file_count'])
        self.assertLessEqual(len(report['scopes']), 256)
        self.assertLessEqual(len(json.dumps(report, separators=(',', ':'), ensure_ascii=False).encode()), 64 * 1024)
        for scope in report['scopes']:
            self.assertTrue(scope['id'].startswith('coverage-scope:'+self.project+':'))
            for language in scope['languages']:
                self.assertIn(language['status'], {'inventory_only','partial'})
                self.assertNotIn('percent', language)
        return report

    def language(self, report, root, name):
        return next(l for s in report['scopes'] if s['path']==root for l in s['languages'] if l['id']==name)

    def test_all_corpus_profiles_have_independent_file_types_and_existing_evidence(self):
        expected = {
            'frontend-web': {'documentation':1,'configuration':2,'typescript':3,'javascript':2,'css':2},
            'node-backend-library': {'documentation':1,'configuration':1,'javascript':5},
            'python-backend-cli-library': {'documentation':1,'configuration':1,'python':5},
            'data-analytics': {'documentation':1,'configuration':1,'python':3,'sql':2,'notebook':1,'other':1},
            'apple-app-library': {'documentation':1,'configuration':1,'swift':4,'objective_c':1,'other':1},
            'jvm-android': {'documentation':1,'configuration':3,'java':1,'kotlin':1},
            'dotnet': {'documentation':1,'configuration':3,'csharp':2,'fsharp':1},
            'go': {'documentation':1,'configuration':3,'go':2},
            'rust': {'documentation':1,'configuration':3,'rust':2},
            'native-c-cpp': {'documentation':2,'other':1,'c_cpp':3},
            'ruby-php': {'documentation':1,'other':2,'ruby':2,'php':2},
            'infrastructure-config': {'documentation':1,'infrastructure':5},
            'docs-static-assets': {'documentation':2,'html':1,'css':1,'other':3},
            'mixed-monorepo': {'documentation':1,'configuration':6,'typescript':2,'javascript':1,'python':4,'rust':1},
        }
        # Separate projects inside one disposable runtime, avoiding reload/shared names.
        original = self.repo
        for index, profile in enumerate(corpus.profiles()):
            with self.subTest(profile=profile.name):
                self.repo = self.root / f'profile-{index}'
                self.repo.mkdir()
                for args in [('init','-q','-b','main'),('config','user.email','fixture@example.invalid'),('config','user.name','Fixture')]: self.git(*args)
                self.install(profile)
                self.project = self.client.call('project.add', {'path':str(self.repo)})['id']
                graph = self.ready(); report = self.report(graph)
                self.assertFalse(report['truncated'])
                observed = {}
                for scope in report['scopes']:
                    for language in scope['languages']: observed[language['id']] = observed.get(language['id'],0)+language['file_count']
                self.assertEqual(observed, expected[profile.name])
                self.assertEqual(self.membership(graph), {p:a for p,(a,_) in profile.files.items()})
                self.assert_relations(profile.relations, baseline.normalized_records(self.records(graph)), profile.forbidden)
                self.assertEqual(sum(l['verified_reference_count'] for s in report['scopes'] for l in s['languages']), len(profile.relations))
        self.repo = original

    def test_warnings_remain_at_their_observed_source_scope(self):
        self.install(corpus.malformed_profile())
        graph=self.ready(); report=self.report(graph)
        healthy=self.language(report,'healthy','javascript')
        self.assertEqual(healthy['diagnostics'],[])
        self.assertEqual(healthy['verified_reference_count'],1)
        root=self.language(report,'.','javascript')
        self.assertTrue({'javascript_parse_errors','web_configuration_unavailable'} <= {d['code'] for d in root['diagnostics']})
        self.assertEqual(root['verified_reference_count'],0)
        self.assertEqual(self.language(report,'.','typescript')['diagnostics'][0]['code'],'web_configuration_unavailable')

    def test_mixed_projects_do_not_share_python_omissions(self):
        self.install(next(p for p in corpus.profiles() if p.name=='mixed-monorepo'))
        report=self.report(self.ready())
        self.assertEqual(self.language(report,'apps/two','python')['diagnostics'],[])
        self.assertIn('python_unresolved_imports',{d['code'] for d in self.language(report,'apps/one','python')['diagnostics']})
        self.assertEqual(self.language(report,'crates/tool','rust')['status'],'partial')
        self.assertEqual(self.language(report,'packages/ui','typescript')['verified_reference_count'],1)

    def test_parse_limit_and_report_limits_preserve_inventory(self):
        self.install(corpus.large_profile()); report=self.report(self.ready())
        js=self.language(report,'.','javascript')
        self.assertEqual(js['file_count'],82)
        self.assertEqual(js['verified_reference_count'],80)
        self.assertIn('javascript_file_budget',{d['code'] for d in js['diagnostics']})
        for n in range(270):
            self.write(f'packages/p{n:03}/package.json','{}')
            self.write(f'packages/p{n:03}/main.go','package main\n')
        graph=self.ready(report['revision']); report=self.report(graph)
        self.assertTrue(report['truncated'])
        self.assertGreater(report['omitted_file_count'],0)
        self.assertEqual(len(self.membership(graph)),graph['file_count'])

    def test_config_edits_stale_recovery_restart_and_legacy_negotiation(self):
        self.install(corpus.malformed_profile())
        first=self.ready(); saved=json.loads(json.dumps(self.report(first)))
        self.write('tsconfig.json','{}')
        second=self.ready(first['revision']); report=self.report(second)
        self.assertNotIn('web_configuration_unavailable',{d['code'] for d in self.language(report,'.','javascript')['diagnostics']})
        self.assertEqual(first['scope_coverage'],saved)
        old=self.client.call('project.graph',dict(id=self.project))
        self.assertNotIn('scope_coverage',old)
        self.assertNotIn('scope_coverage',self.client.call('project.graph',dict(id=self.project,schema_version=2)))
        for fields in ({'schema_version':2,'coverage_version':2},{'schema_version':1,'coverage_version':1}):
            self.assertIn('Unsupported graph coverage',self.client.call('project.graph',dict(id=self.project,**fields),error=True))
        target=self.repo/'lib/model.js'; content=target.read_bytes(); target.unlink(); os.mkfifo(target)
        stale=self.graph(refresh=True)
        self.assertEqual(stale['index_state']['state'],'stale')
        self.assertEqual(stale['scope_coverage'],report)
        target.unlink(); target.write_bytes(content)
        recovered=self.ready(); self.report(recovered)
        self.restart(); restored=self.ready()
        self.assertTrue(restored['index_state']['recovered_from_disk'])
        self.assertEqual(restored['scope_coverage'],recovered['scope_coverage'])

    def test_asset_only_and_extensionless_remain_inspectable(self):
        self.write('NOTICE','file with no extension')
        self.write('assets/archive.bin',b'\x00\xff')
        graph=self.ready(); report=self.report(graph)
        self.assertEqual(self.language(report,'.','other')['file_count'],2)
        self.assertEqual(graph['edges'],[])
        self.assertEqual(len(self.membership(graph)),3)

    def test_review_extensionless_language_names_are_inventory(self):
        for path in ['py', 'js', 'swift', 'go', 'rs', 'ts', 'css', 'html', 'src.py/NOTICE']:
            self.write(path, 'extensionless fixture\n')
        graph = self.ready(); report = self.report(graph)
        self.assertEqual(self.language(report, '.', 'other')['file_count'], 9)
        self.assertEqual({l['id'] for s in report['scopes'] for l in s['languages']}, {'other', 'documentation'})
        self.assertEqual(graph['edges'], [])

    def test_review_setup_python_remains_analyzed_source_and_configuration(self):
        self.write('app/setup.py', 'import local\n')
        self.write('app/local.py', 'value=1\n')
        graph = self.ready(); report = self.report(graph)
        python = self.language(report, 'app', 'python')
        self.assertEqual(python['file_count'], 2)
        # setup.py is parsed as Python, but legacy package configuration
        # deliberately withholds resolution in this adapter.
        self.assertEqual(python['verified_reference_count'], 0)
        self.assertEqual(next(d['count'] for d in python['diagnostics'] if d['code'] == 'python_configuration_unavailable'), 2)
        scope = next(s for s in report['scopes'] if s['path'] == 'app')
        self.assertEqual(len(scope['configuration_file_ids']), 1)
        self.assertEqual(len(self.records(graph)), 0)

    def test_review_versioned_swift_manifest_defines_observed_scope(self):
        self.write('apple/Package@swift-5.9.swift', '// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: "Demo", targets: [.target(name: "Demo")])\n')
        self.write('apple/Sources/Demo/Store.swift', 'struct Store {}\n')
        graph = self.ready(); report = self.report(graph)
        swift = self.language(report, 'apple', 'swift')
        self.assertEqual(swift['file_count'], 1)
        self.assertEqual(self.language(report, 'apple', 'configuration')['file_count'], 1)

    def test_review_reference_counts_follow_published_overview_budget(self):
        count = 70
        for index in range(count):
            self.write(f'area{index:03}/main.js', ''.join(
                f"import '../area{target:03}/main.js';\n" for target in range(count) if target != index))
        graph = self.ready(); report = self.report(graph)
        self.assertIn('dependency_overview_budget', {d['code'] for d in graph['diagnostics']})
        self.assertLess(len(json.dumps(graph, separators=(',', ':'), ensure_ascii=False).encode()), 1024*1024)
        self.assertEqual(graph['file_count'], count + 1)
        self.assertEqual(self.language(report, '.', 'javascript')['verified_reference_count'], sum(e['evidence_count'] for e in graph['edges']))
        self.assertLess(self.language(report, '.', 'javascript')['verified_reference_count'], count*(count-1))

    def test_actual_previous_runtime_cache_upgrades_without_source_rereads(self):
        previous=os.environ.get('ATLAS_PREVIOUS_RUNTIME')
        if not previous: self.skipTest('Set ATLAS_PREVIOUS_RUNTIME for an actual prior-cache upgrade')
        self.client.close(); current=test_runtime.BINARY
        try:
            test_runtime.BINARY=Path(previous)
            test_runtime.as_archived_schema(self.directory)
            self.client=test_runtime.Client(self.directory)
        finally: test_runtime.BINARY=current
        self.write('app/main.js',"import '../lib/target.js';\n")
        self.write('lib/target.js','export const x=1;\n')
        old=self.client.call('project.graph',dict(id=self.project,schema_version=2))
        self.assertNotIn('scope_coverage',old)
        self.client.close(); self.client=test_runtime.Client(self.directory)
        graph=self.ready(); report=self.report(graph)
        self.assertEqual(graph['index_state']['last_scan']['read_files'],0)
        self.assertEqual(graph['index_state']['last_scan']['reused_files'],graph['file_count'])
        self.assertEqual(report['file_count'],3)

    def test_review_actual_previous_coverage_cache_reaggregates_corrected_classification(self):
        previous = os.environ.get('ATLAS_PREVIOUS_COVERAGE_RUNTIME')
        if not previous: self.skipTest('Set ATLAS_PREVIOUS_COVERAGE_RUNTIME for the coverage-settings upgrade')
        self.client.close(); current = test_runtime.BINARY
        try:
            test_runtime.BINARY = Path(previous)
            test_runtime.as_archived_schema(self.directory)
            self.client = test_runtime.Client(self.directory)
        finally: test_runtime.BINARY = current
        self.write('py', 'extensionless\n')
        self.write('app/setup.py', 'import local\n')
        self.write('app/local.py', 'value=1\n')
        old = self.ready(); self.assertIn('scope_coverage', old)
        self.client.close(); self.client = test_runtime.Client(self.directory)
        graph = self.ready(old['revision']); report = self.report(graph)
        self.assertEqual(self.language(report, '.', 'other')['file_count'], 1)
        self.assertEqual(self.language(report, 'app', 'python')['file_count'], 2)
        self.assertEqual(self.language(report, 'app', 'python')['verified_reference_count'], 0)
        self.assertEqual(graph['index_state']['last_scan']['read_files'], 0)
        self.assertEqual(graph['index_state']['last_scan']['reused_files'], graph['file_count'])
        self.assertEqual(self.membership(graph), self.membership(old))


if __name__=='__main__': unittest.main(verbosity=2)
