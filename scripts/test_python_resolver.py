#!/usr/bin/env python3
"""G10-E1: Python evidence with disposable repositories and separate runtime data."""
import unittest

from resolver_harness import ResolverCase


class PythonResolverTests(ResolverCase):
    def package(self, root='src', name='fixture'):
        self.write('pyproject.toml', '[project]\nname="fixture"\nversion="1"\n[tool.hatch.build.targets.wheel]\npackages=["'+root+'/'+name+'"]\n')
        self.write(root+'/'+name+'/__init__.py', '')
        self.write(root+'/'+name+'/model.py', 'class Model: pass\n')

    def targets(self, g):
        return {r['target_file_id'] for r in self.records(g)}

    def test_flat_absolute_alias_and_multiline_from_locations(self):
        self.write('lib/__init__.py', '')
        self.write('lib/model.py', 'class Model: pass\n')
        self.write('main.py', '# import fake\ntext="import fake"\nimport lib.model as m, lib\nfrom lib.model import (\n    Model as M,\n)\n')
        g = self.resolve(); rs = self.records(g)
        self.assertEqual(len(rs), 3)
        self.assertEqual(self.targets(g), {self.file_id('lib/model.py'), self.file_id('lib/__init__.py')})
        self.assertEqual([r['source_location'] for r in rs], [{'line':3,'column':8},{'line':3,'column':24},{'line':4,'column':6}])
        self.assertTrue(all(r['resolver_kind']=='python_static_import' for r in rs))
        self.assertNotIn('unsupported_language_files', self.codes(g))

    def test_hatch_src_layout_tests_and_initializer_proof(self):
        self.package()
        self.write('tests/test_model.py', 'from fixture.model import Model\n')
        g=self.resolve(); r=self.records(g)[0]
        self.assertEqual(r['target_file_id'], self.file_id('src/fixture/model.py'))
        self.assertEqual(set(r['configuration_file_ids']), {self.file_id('pyproject.toml'),self.file_id('src/fixture/__init__.py')})
        self.assertEqual(g['coverage'], 'partial')


    def test_setuptools_custom_package_root_and_conventional_src(self):
        self.package(root='code')
        self.write('pyproject.toml','[tool.setuptools.package-dir]\n""="code"\n')
        self.write('tests/test_model.py','import fixture.model\n')
        first=self.resolve(); self.assertEqual(self.targets(first),{self.file_id('code/fixture/model.py')})
        self.write('pyproject.toml','[project]\nname="fixture"\n'); self.write('src/other/__init__.py','');self.write('src/other/model.py','')
        self.write('tests/test_model.py','import other.model\n')
        second=self.resolve();self.assertEqual(self.targets(second),{self.file_id('src/other/model.py')})

    def test_relative_parent_and_package_initializer_context(self):
        self.package();self.write('src/fixture/child/__init__.py','from ..model import Model\n')
        self.write('src/fixture/child/main.py','from ..model import Model\nfrom . import possible_symbol\nfrom ...model import Model\n')
        g=self.resolve();rs=self.records(g)
        self.assertEqual(len(rs),3)
        self.assertEqual(self.targets(g),{self.file_id('src/fixture/model.py'),self.file_id('src/fixture/child/__init__.py')})
        self.assertIn('python_relative_scope_unresolved',self.codes(g))
        self.assertIn('python_from_bindings_unresolved',self.codes(g))

    def test_from_names_and_star_never_guess_submodule_targets(self):
        self.package();self.write('main.py','from fixture import model\nfrom fixture import *\n')
        g=self.resolve();self.assertEqual(self.targets(g),{self.file_id('src/fixture/__init__.py')})
        self.assertEqual(len(self.records(g)),2);self.assertIn('python_star_bindings_unresolved',self.codes(g))

    def test_root_collisions_include_missing_descendant_and_module_package_collision(self):
        self.package();self.write('fixture/__init__.py','');self.write('main.py','import fixture.model\n')
        first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('python_ambiguous_imports',self.codes(first))
        (self.repo/'fixture/__init__.py').unlink();self.write('src/fixture/model/__init__.py','')
        second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('python_ambiguous_imports',self.codes(second))

    def test_namespace_missing_ignored_symlink_and_external_are_withheld(self):
        self.write('namespace/model.py','');self.write('lib/__init__.py','');self.write('lib/ignored.py','')
        self.write('.gitignore','lib/ignored.py\n');self.write('main.py','import namespace.model\nimport lib.ignored\nimport lib.link\nimport requests\n')
        (self.repo/'lib/link.py').symlink_to(self.root/'outside.py');(self.root/'outside.py').write_text('raise RuntimeError("do not execute")')
        g=self.resolve();self.assertEqual(g['edges'],[])
        self.assertTrue({'python_unresolved_imports','python_nonregular_targets','python_nonregular_files'} <= self.codes(g))

    def test_symlink_initializer_does_not_establish_regular_package(self):
        self.write('lib/model.py',''); (self.repo/'lib/__init__.py').symlink_to(self.root/'outside.py')
        (self.root/'outside.py').write_text('');self.write('main.py','import lib.model\n')
        g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('python_nonregular_targets',self.codes(g))

    def test_nested_pyproject_does_not_connect_independent_projects(self):
        self.package();self.write('apps/other/pyproject.toml','[project]\nname="other"\n')
        self.write('apps/other/main.py','import fixture.model\n');self.write('main.py','import fixture.model\n')
        g=self.resolve();rs=self.records(g);self.assertEqual(len(rs),1);self.assertEqual(rs[0]['source_file_id'],self.file_id('main.py'))
        self.assertIn('python_unresolved_imports',self.codes(g))

    def test_nested_project_resolves_own_flat_modules_and_relative_packages(self):
        self.write('apps/own/pyproject.toml','[project]\nname="own"\n')
        self.write('apps/own/local.py','');self.write('apps/own/pkg/__init__.py','');self.write('apps/own/pkg/model.py','')
        self.write('apps/own/main.py','import local\nimport pkg.model\n');self.write('apps/own/pkg/child.py','from .model import Model\n')
        g=self.resolve();self.assertEqual(len(self.records(g)),3)
        self.assertEqual(self.targets(g),{self.file_id('apps/own/local.py'),self.file_id('apps/own/pkg/model.py')})

    def test_invalid_dynamic_conditional_sources_never_create_edges(self):
        self.package()
        self.write('main.py','"""import fixture.model"""\n# import fixture.model\nif True:\n    import fixture.model\ndef f():\n    from fixture.model import Model\nimportlib.import_module("fixture.model")\n__import__("fixture.model")\n')
        self.write('broken.py','import fixture.model\nthis is = broken\n')
        self.write('invalid.py',b'import fixture.model\n\xff')
        g=self.resolve();self.assertEqual(g['edges'],[])
        self.assertTrue({'python_nested_imports_unsupported','python_dynamic_imports_unsupported','python_parse_errors','python_invalid_utf8'} <= self.codes(g))

    def test_custom_path_hooks_and_initializer_errors_withhold_affected_imports(self):
        self.package();self.write('main.py','import fixture.model\n');self.write('src/fixture/__init__.py','__path__ = ["elsewhere"]\n')
        first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('python_package_scope_unavailable',self.codes(first))
        self.write('src/fixture/__init__.py','');self.write('main.py','import fixture.model\nsys.path.append("elsewhere")\n')
        second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('python_custom_paths_unsupported',self.codes(second))

    def test_unsupported_or_malicious_manifest_disables_resolution_without_execution(self):
        self.package();self.write('main.py','import fixture.model\n');sentinel=self.root/'executed'
        self.write('setup.py','open('+repr(str(sentinel))+',"w").write("bad")\n')
        configs=['[tool.hatch.build.targets.wheel]\npackages=["../outside"]\n','[tool.hatch.build.sources]\n"src"=""\n','[tool.setuptools.package-dir]\nfixture="elsewhere"\n','[project]\nname="one"\nname="duplicate"\n','[tool]\nsetuptools="invalid"\n']
        for config in configs:
            self.write('pyproject.toml',config);g=self.resolve();self.assertEqual(g['edges'],[])
            self.assertIn('python_configuration_unsupported',self.codes(g));self.assertFalse(sentinel.exists())

    def test_universal_newlines_and_encoding_declarations(self):
        self.package();self.write('main.py',b'# coding: utf-8\r# comment\rfrom fixture.model import Model\r\nimport fixture.model\n')
        first=self.resolve();self.assertEqual([r['source_location']['line'] for r in self.records(first)],[3,4])
        self.write('main.py','# coding: latin-1\nimport fixture.model\n')
        second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('python_encoding_unsupported',self.codes(second))
        self.write('main.py','# coding: ascii\nlabel="café"\nimport fixture.model\n')
        third=self.resolve();self.assertEqual(third['edges'],[]);self.assertIn('python_encoding_unsupported',self.codes(third))

    def test_new_target_manifest_changes_and_rename_reresolve_retained_import(self):
        self.package();self.write('main.py','import fixture.new\n')
        first=self.resolve();self.assertEqual(first['edges'],[]);self.write('src/fixture/new.py','')
        second=self.resolve();self.assertEqual(len(self.records(second)),1)
        (self.repo/'src/fixture/new.py').rename(self.repo/'src/fixture/moved.py');renamed=self.resolve();self.assertEqual(renamed['edges'],[])
        self.write('pyproject.toml','[tool.hatch.build.targets.wheel]\npackages=["unknown/fixture"]\n')
        self.write('main.py','import fixture.model\n');changed=self.resolve();self.assertEqual(changed['edges'],[])

    def test_oversize_source_and_manifest_keep_partial_inventory(self):
        self.package();self.write('main.py',b'#'+b'x'*(1024*1024)+b'\nimport fixture.model\n')
        first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('python_file_budget',self.codes(first))
        self.write('pyproject.toml','#'+'x'*(64*1024));second=self.resolve();self.assertIn('python_configuration_unsupported',self.codes(second));self.assertEqual(second['file_count'],first['file_count'])

    def test_interpreter_modules_do_not_resolve_to_same_name_decoys(self):
        self.write('sys.py','');self.write('builtins.py','');self.write('main.py','import sys\nimport builtins\n')
        g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('python_builtin_imports',self.codes(g))

    def test_review_hatch_declared_packages_do_not_expose_siblings(self):
        self.package();self.write('src/decoy/__init__.py','');self.write('src/decoy/model.py','')
        self.write('main.py','import fixture.model\nimport decoy.model\n')
        g=self.resolve();self.assertEqual(self.targets(g),{self.file_id('src/fixture/model.py')})
        self.assertIn('python_package_membership_unsupported',self.codes(g))
        self.write('pyproject.toml','[tool.hatch.build.targets.wheel]\npackages=["one/fixture","two/other"]\n')
        self.write('two/fixture/__init__.py','');self.write('two/fixture/model.py','');self.write('main.py','import fixture.model\n')
        second=self.resolve();self.assertEqual(second['edges'],[])

    def test_review_unsupported_build_mapping_and_package_filters_withhold_edges(self):
        self.package();self.write('main.py','import fixture.model\n')
        configs=[
            '[tool.hatch.build]\nforce-include={"elsewhere"="fixture"}\n[tool.hatch.build.targets.wheel]\npackages=["src/fixture"]\n',
            '[tool.hatch.build]\ndev-mode-dirs=["elsewhere"]\n[tool.hatch.build.targets.wheel]\npackages=["src/fixture"]\n',
            '[build-system]\nbuild-backend="custom.backend"\nbackend-path=["."]\n',
            '[tool.setuptools.packages.find]\nwhere=["src"]\nexclude=["fixture*"]\n',
            '[tool.setuptools]\npackages=["elsewhere"]\n',
        ]
        for config in configs:
            self.write('pyproject.toml',config);g=self.resolve()
            self.assertEqual(g['edges'],[],config);self.assertIn('python_configuration_unsupported',self.codes(g))

    def test_review_setup_configuration_is_a_boundary_without_execution(self):
        self.write('setup.cfg','[options]\npackage_dir=\n    = elsewhere\n');self.write('target.py','');self.write('main.py','import target\n')
        g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('python_configuration_unavailable',self.codes(g))

    def test_review_custom_import_state_whitespace_aliases_and_initializer(self):
        self.package();self.write('main.py','import fixture.model\n')
        for program in ['import sys\nsys . path.insert(0,"elsewhere")\n',
                        'import sys as runtime\nruntime.path.insert(0,"elsewhere")\n',
                        'from sys import path as lookup\nlookup.insert(0,"elsewhere")\n',
                        'import sys\nsys.modules["fixture.model"]=replacement\n',
                        'import sys as runtime\nruntime.meta_path.insert(0,finder)\n']:
            self.write('src/fixture/__init__.py',program);g=self.resolve()
            self.assertEqual(g['edges'],[],program);self.assertIn('python_package_scope_unavailable',self.codes(g))

    def test_review_builtin_and_frozen_names_cannot_select_repository_decoys(self):
        for name in ('time','gc','itertools','marshal','_io','os','io','abc'):
            self.write(name+'.py','')
        self.write('main.py','import time, gc, itertools, marshal, _io, os, io, abc\n')
        g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('python_builtin_imports',self.codes(g))

    def test_review_python2_grammar_and_bom_encoding_conflicts_are_withheld(self):
        self.write('target.py','')
        for program in [b'print "legacy"\nimport target\n',b'exec "legacy"\nimport target\n',b'\xef\xbb\xbf# coding: latin-1\nimport target\n']:
            self.write('main.py',program);g=self.resolve();self.assertEqual(g['edges'],[],repr(program))


if __name__ == '__main__':
    unittest.main()
