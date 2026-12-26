#!/usr/bin/env python3
"""G10-E2 observed local Go packages: private runtime/data and synthetic Git only."""
import unittest

from resolver_harness import ResolverCase


class GoResolverTests(ResolverCase):
    def module(self, root='', name='example.com/app'):
        return self.write((root+'/' if root else '')+'go.mod', 'module '+name+'\ngo 1.23\n')

    def fixture(self):
        self.module()
        self.write('lib/model.go','package model\ntype Store struct {}\n')
        self.write('app/main.go','package main\nimport "example.com/app/lib"\n')

    def pairs(self, graph):
        return {(r['source_file_id'],r['target_file_id']) for r in self.records(graph)}

    def assert_pairs(self, graph, pairs):
        self.assertEqual(self.pairs(graph), {(self.file_id(s), self.file_id(t)) for s,t in pairs})
        self.assertTrue(all(r['edge_kind']=='go_import' and r['resolver_kind']=='go_local_package_member' for r in self.records(graph)))

    def workspace(self):
        self.module('apps/server','fixture/server'); self.module('libs/model','fixture/model')
        self.write('go.work','go 1.23\nuse (\n./apps/server\n./libs/model\n)\n')
        self.write('apps/server/main.go','package main\nimport "fixture/model"\n')
        self.write('libs/model/model.go','package model\ntype Store struct {}\n')

    def test_single_module_all_members_aliases_locations_and_proof(self):
        self.fixture(); self.write('lib/other.go','package model\n')
        self.write('app/main.go','package main\n// import "example.com/app/decoy"\nimport alias "example.com/app/lib"\nimport (\n _ `example.com/app/lib`\n . "example.com/app/lib"\n)\nvar s="import fake"\n')
        graph=self.resolve(); rs=self.records(graph)
        self.assert_pairs(graph,[('app/main.go','lib/model.go'),('app/main.go','lib/other.go')])
        self.assertEqual(len(rs),6)
        self.assertEqual(sorted(r['source_location']['line'] for r in rs),[3,3,5,5,6,6])
        self.assertEqual(sorted(r['source_location']['column'] for r in rs),[4,4,4,4,14,14])
        self.assertTrue(all(r['configuration_file_ids']==[self.file_id('go.mod')] for r in rs))
        self.assertTrue(all(r['target_location']==dict(line=1,column=9) and r['target_module']=='model' for r in rs))
        self.assertEqual(graph['coverage'],'partial')

    def test_workspace_requires_explicit_use_and_proves_all_configuration(self):
        self.workspace(); graph=self.resolve()
        self.assert_pairs(graph,[('apps/server/main.go','libs/model/model.go')])
        r=self.records(graph)[0]
        self.assertEqual(set(r['configuration_file_ids']),{self.file_id('go.work'),self.file_id('apps/server/go.mod'),self.file_id('libs/model/go.mod')})
        self.write('go.work','go 1.23\nuse ./apps/server\n')
        missing=self.resolve(); self.assertEqual(missing['edges'],[])
        self.assertIn('go_external_imports_unresolved',self.codes(missing))
        self.write('go.work','go 1.23\nuse ./libs/model\n')
        unlisted=self.resolve(); self.assertEqual(unlisted['edges'],[])
        self.assertIn('go_workspace_membership_unsupported',self.codes(unlisted))

    def test_unconnected_modules_do_not_resolve_by_matching_name(self):
        self.workspace(); (self.repo/'go.work').unlink()
        graph=self.resolve(); self.assertEqual(graph['edges'],[])
        self.assertIn('go_external_imports_unresolved',self.codes(graph))

    def test_duplicate_and_overlapping_module_paths_withhold_workspace(self):
        self.workspace()
        for path in ['fixture/server','fixture/server/sub','fixture']:
            self.module('libs/model',path); graph=self.resolve()
            self.assertEqual(graph['edges'],[]); self.assertIn('go_ambiguous_modules',self.codes(graph))

    def test_nested_module_nearest_ownership_and_internal_boundaries(self):
        self.fixture(); self.module('lib','example.com/independent')
        graph=self.resolve(); self.assertEqual(graph['edges'],[]); self.assertIn('go_package_unavailable',self.codes(graph))
        (self.repo/'lib/go.mod').unlink()
        self.write('lib/internal/secret/model.go','package secret\n')
        self.write('lib/client/main.go','package main\nimport "example.com/app/lib/internal/secret"\n')
        self.write('app/main.go','package main\nimport "example.com/app/lib/internal/secret"\n')
        second=self.resolve(); self.assert_pairs(second,[('lib/client/main.go','lib/internal/secret/model.go')])
        self.assertIn('go_internal_imports_unsupported',self.codes(second))

    def test_package_conflicts_main_self_and_prefix_decoys(self):
        self.fixture(); self.write('lib/other.go','package other\n')
        first=self.resolve(); self.assertEqual(first['edges'],[]); self.assertIn('go_ambiguous_packages',self.codes(first))
        self.write('lib/other.go','package model\n'); self.write('lib/model.go','package main\n')
        second=self.resolve(); self.assertEqual(second['edges'],[])
        self.write('lib/model.go','package model\nimport "example.com/app/lib"\n')
        self.write('app/main.go','package main\nimport "example.com/application/lib"\n')
        third=self.resolve(); self.assertEqual(third['edges'],[])
        self.assertTrue({'go_self_imports_unsupported','go_external_imports_unresolved'} <= self.codes(third))

    def test_conditional_cgo_invalid_and_nonregular_targets_withhold_package(self):
        self.fixture()
        cases=[('lib/extra_linux.go','package model\n','go_build_constraints_unsupported'),('lib/extra.go','//go:build feature\npackage model\n','go_build_constraints_unsupported'),('lib/extra.go','// +build feature\n\npackage model\n','go_build_constraints_unsupported'),('lib/extra.go','package model\nimport "C"\n','go_cgo_unsupported'),('lib/extra.go','package model\nfunc invalid(\n','go_parse_errors'),('lib/extra.go',b'package model\n\xff','go_invalid_utf8')]
        for path,content,code in cases:
            self.write(path,content); g=self.resolve()
            self.assertEqual(g['edges'],[]); self.assertIn(code,self.codes(g)); self.assertIn('go_package_unavailable',self.codes(g))
            (self.repo/path).unlink()
        (self.repo/'lib/link.go').symlink_to(self.root/'outside.go'); (self.root/'outside.go').write_text('package model\n')
        g=self.resolve(); self.assertEqual(g['edges'],[]); self.assertIn('go_nonregular_files',self.codes(g))

    def test_test_and_dot_underscore_files_do_not_establish_package_members(self):
        self.fixture()
        for path in ['lib/extra_test.go','lib/_extra.go','lib/.extra.go']:
            self.write(path,'package wrong\nimport "example.com/app/lib"\n')
        self.write('_hidden/main.go','package main\nimport "example.com/app/lib"\n')
        graph=self.resolve(); self.assert_pairs(graph,[('app/main.go','lib/model.go')]); self.assertIn('go_inactive_files',self.codes(graph))

    def test_standard_external_unsafe_and_string_comment_decoys(self):
        self.fixture(); self.write('app/main.go','package main\n// import "example.com/app/lib"\nimport "fmt"\nimport "third.party/api"\nvar decoy = `import "example.com/app/lib"`\n')
        self.write('app/unsafe.go','package main\nimport "../lib"\nimport "example.com/app/../lib"\nimport "example.com/app/lib?raw"\n')
        graph=self.resolve(); self.assertEqual(graph['edges'],[])
        self.assertTrue({'go_import_path_unsupported','go_external_imports_unresolved'} <= self.codes(graph))
        self.module(name='fmt'); self.write('lib/model.go','package model\n'); self.write('app/main.go','package main\nimport "fmt/lib"\n')
        second=self.resolve(); self.assertEqual(second['edges'],[]); self.assertIn('go_module_path_unsupported',self.codes(second))

    def test_replacements_unknown_and_malformed_configurations_are_not_executed(self):
        self.fixture()
        for suffix in ['replace example.com/other => ./lib\n','exclude example.com/other v1.0.0\n','retract v1.0.0\n','unknown do-not-run\n','module example.com/duplicate\n','require (\nother v1.2.3\n','use ../outside\n']:
            self.write('go.mod','module example.com/app\ngo 1.23\n'+suffix)
            graph=self.resolve();self.assertEqual(graph['edges'],[]);self.assertIn('go_configuration_unsupported',self.codes(graph))
        self.workspace(); (self.repo/'go.mod').unlink()
        for value in ['../outside','/tmp/outside','./missing','./apps/server\nuse ./apps/server']:
            self.write('go.work','go 1.23\nuse '+value+'\n'); graph=self.resolve();self.assertEqual(graph['edges'],[])
            self.assertTrue({'go_configuration_unsupported','go_workspace_unavailable','go_workspace_membership_unsupported'} & self.codes(graph))

    def test_quoted_require_toolchain_and_workspace_use(self):
        self.fixture(); self.write('go.mod','module "example.com/app" // boundary\ngo 1.23.0\ntoolchain go1.23.1\nrequire (\n"example.com/external" v1.2.3 // indirect\n)\n')
        graph=self.resolve();self.assert_pairs(graph,[('app/main.go','lib/model.go')])
        self.workspace(); (self.repo/'go.mod').unlink(); (self.repo/'app/main.go').unlink()
        self.write('go.work','go 1.23\nuse (\n"./apps/server" // main\n"./libs/model"\n)\n')
        second=self.resolve();self.assert_pairs(second,[('apps/server/main.go','libs/model/model.go')])

    def test_new_target_rename_ignore_and_removal_reresolve_import(self):
        self.fixture();(self.repo/'lib/model.go').unlink();first=self.resolve();self.assertEqual(first['edges'],[])
        self.write('lib/new.go','package model\n');second=self.resolve();self.assert_pairs(second,[('app/main.go','lib/new.go')])
        (self.repo/'lib/new.go').rename(self.repo/'lib/moved.go');third=self.resolve();self.assert_pairs(third,[('app/main.go','lib/moved.go')])
        self.write('.gitignore','lib/moved.go\n');ignored=self.resolve();self.assertEqual(ignored['edges'],[])
        (self.repo/'.gitignore').unlink();back=self.resolve();self.assert_pairs(back,[('app/main.go','lib/moved.go')])
        (self.repo/'lib/moved.go').unlink();gone=self.resolve();self.assertEqual(gone['edges'],[])

    def test_vendor_sources_and_paths_do_not_publish_imports(self):
        self.fixture();self.write('vendor/local/model.go','package model\n');self.write('vendor/tool/main.go','package main\nimport "example.com/app/lib"\n')
        self.write('app/main.go','package main\nimport "example.com/app/vendor/local"\n')
        graph=self.resolve();self.assertEqual(graph['edges'],[]);self.assertIn('go_vendor_unsupported',self.codes(graph))

    def test_oversize_source_and_configuration_keep_inventory_and_coverage(self):
        self.fixture();self.write('lib/extra.go','//'+'x'*(1024*1024)+'\npackage model\n')
        first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('go_file_budget',self.codes(first))
        (self.repo/'lib/extra.go').unlink();self.write('go.mod','module example.com/app\ngo 1.23\n//'+'x'*(64*1024))
        second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('go_configuration_budget',self.codes(second))

    def test_nested_internal_boundaries_are_all_enforced(self):
        self.module();self.write('lib/internal/sub/internal/secret/model.go','package secret\n')
        self.write('lib/client/main.go','package main\nimport "example.com/app/lib/internal/sub/internal/secret"\n')
        self.write('lib/internal/sub/client/main.go','package main\nimport "example.com/app/lib/internal/sub/internal/secret"\n')
        graph=self.resolve();self.assert_pairs(graph,[('lib/internal/sub/client/main.go','lib/internal/sub/internal/secret/model.go')])
        self.assertIn('go_internal_imports_unsupported',self.codes(graph))

    def test_review_internal_access_uses_module_import_paths(self):
        self.module(name='example.com/owner')
        self.module('nested', 'example.com/unrelated')
        self.write('go.work', 'go 1.23\nuse (\n.\n./nested\n)\n')
        self.write('internal/secret/model.go', 'package secret\n')
        self.write('nested/main.go', 'package main\nimport "example.com/owner/internal/secret"\n')
        first=self.resolve()
        self.assertEqual(first['edges'], [])
        self.assertIn('go_internal_imports_unsupported', self.codes(first))

    def test_review_internal_module_path_allows_unrelated_disk_layout(self):
        self.workspace()
        self.module('apps/server', 'example.com/shared/client')
        self.module('libs/model', 'example.com/shared/internal/model')
        self.write('apps/server/main.go', 'package main\nimport "example.com/shared/internal/model"\n')
        graph=self.resolve()
        self.assert_pairs(graph, [('apps/server/main.go','libs/model/model.go')])

    def test_review_legacy_build_tag_whitespace_is_conditional(self):
        self.fixture()
        for tag in ['//\t+build feature', '//  +build feature', '//+build feature']:
            with self.subTest(tag=tag):
                self.write('lib/extra.go', tag+'\n\npackage model\n')
                graph=self.resolve()
                self.assertEqual(graph['edges'], [])
                self.assertIn('go_build_constraints_unsupported', self.codes(graph))

    def test_review_workspace_target_under_vendor_is_omitted(self):
        self.module('app','example.com/app'); self.module('vendor/model','example.com/model')
        self.write('go.work','go 1.23\nuse (\n./app\n./vendor/model\n)\n')
        self.write('app/main.go','package main\nimport "example.com/model"\n')
        self.write('vendor/model/model.go','package model\n')
        graph=self.resolve(); self.assertEqual(graph['edges'],[])
        self.assertIn('go_vendor_unsupported',self.codes(graph))

    def test_review_invalid_requirement_versions_withhold_configuration(self):
        self.fixture()
        for directive in ['require example.com/lib v2.0.0', 'require example.com/lib/v2 v1.2.3', 'require example.com/lib v01.2.3', 'require example.com/lib v1.02.3', 'require example.com/lib/v01 v1.2.3']:
            with self.subTest(directive=directive):
                self.write('go.mod','module example.com/app\ngo 1.23\n'+directive+'\n')
                graph=self.resolve()
                self.assertEqual(graph['edges'],[])
                self.assertIn('go_configuration_unsupported',self.codes(graph))

    def test_review_valid_requirement_major_versions(self):
        self.fixture()
        self.write('go.mod','module example.com/app\ngo 1.23\nrequire (\nexample.com/lib v0.2.3\nexample.com/lib/v2 v2.0.0\ngopkg.in/yaml.v3 v3.0.1\n)\n')
        self.assert_pairs(self.resolve(), [('app/main.go','lib/model.go')])

    def test_review_invalid_go_escape_does_not_use_json_decoding(self):
        self.fixture()
        self.write('app/main.go', 'package main\nimport "example.com\\/app/lib"\n')
        graph=self.resolve(); self.assertEqual(graph['edges'],[])

if __name__=='__main__': unittest.main(verbosity=2)
