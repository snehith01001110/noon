#!/usr/bin/env python3
"""G10-E3: synthetic Git and private runtime data, no Cargo/repository execution."""
import unittest

from resolver_harness import ResolverCase

class RustResolverTests(ResolverCase):
    def package(self,root='',name='app',extra=''):
        return self.write((root+'/' if root else '')+'Cargo.toml','[package]\nname="'+name+'"\nversion="0.1.0"\nedition="2021"\n'+extra)

    def fixture(self):
        self.package();self.write('src/lib.rs','mod model;\nuse crate::model::Store;\n');self.write('src/model.rs','pub struct Store;\n')

    def workspace(self):
        self.write('Cargo.toml','[workspace]\nmembers=["crates/app","crates/model"]\nresolver="2"\n')
        self.package('crates/app','app','[dependencies]\nmodel={path="../model"}\n');self.package('crates/model','model')
        self.write('crates/app/src/main.rs','use model::Store;\nfn main() {}\n');self.write('crates/model/src/lib.rs','pub struct Store;\n')

    def pairs(self,g):return {(r['source_file_id'],r['target_file_id'],r['edge_kind']) for r in self.records(g)}
    def assert_pairs(self,g,pairs):self.assertEqual(self.pairs(g),{(self.file_id(s),self.file_id(t),k) for s,t,k in pairs})

    def test_file_module_qualified_use_locations_and_proof(self):
        self.fixture();g=self.resolve();self.assert_pairs(g,[('src/lib.rs','src/model.rs','rust_module'),('src/lib.rs','src/model.rs','rust_use')])
        rs=self.records(g);self.assertEqual(sorted((r['source_location']['line'],r['source_location']['column']) for r in rs),[(1,5),(2,5)])
        self.assertEqual({r['resolver_kind'] for r in rs},{'rust_file_module','rust_qualified_module_input'})
        self.assertTrue(all(r['target_module']=='crate::model' and 'target_location' not in r and r['module_evidence_file_id']==self.file_id('src/lib.rs') for r in rs))
        self.assertTrue(all(set(r['configuration_file_ids'])=={self.file_id('Cargo.toml'),self.file_id('src/lib.rs')} for r in rs))
        self.assertEqual(g['coverage'],'partial')

    def test_nested_modules_mod_rs_self_super_and_alias(self):
        self.package();self.write('src/lib.rs','pub mod model;\n');self.write('src/model/mod.rs','pub mod store;\nuse self::store::Store as Local;\n')
        self.write('src/model/store.rs','use super::Other;\npub struct Store;\n')
        g=self.resolve();self.assert_pairs(g,[('src/lib.rs','src/model/mod.rs','rust_module'),('src/model/mod.rs','src/model/store.rs','rust_module'),('src/model/mod.rs','src/model/store.rs','rust_use'),('src/model/store.rs','src/model/mod.rs','rust_use')])
        r=next(r for r in self.records(g) if r['import_specifier']=='super::Other');self.assertEqual(r['target_module'],'crate::model');self.assertEqual(r['module_evidence_file_id'],self.file_id('src/lib.rs'))

    def test_non_mod_rs_child_directory_rules(self):
        self.fixture();self.write('src/model.rs','mod child;\n');self.write('src/model/child.rs','pub struct Child;\n');self.write('src/child.rs','pub struct Decoy;\n')
        g=self.resolve();self.assert_pairs(g,[('src/lib.rs','src/model.rs','rust_module'),('src/lib.rs','src/model.rs','rust_use'),('src/model.rs','src/model/child.rs','rust_module')])

    def test_declared_path_dependency_with_workspace_proof(self):
        self.workspace();g=self.resolve();self.assert_pairs(g,[('crates/app/src/main.rs','crates/model/src/lib.rs','rust_use')]);r=self.records(g)[0]
        self.assertEqual(r['resolver_kind'],'rust_local_crate_input');self.assertEqual(r['source_location'],dict(line=1,column=5));self.assertEqual(r['target_module'],'model')
        self.assertEqual(set(r['configuration_file_ids']),{self.file_id('Cargo.toml'),self.file_id('crates/app/Cargo.toml'),self.file_id('crates/model/Cargo.toml')})

    def test_dependency_rename_absolute_and_package_name_matching(self):
        self.workspace();self.package('crates/app','app','[dependencies]\ndata={path="../model",package="model"}\n');self.write('crates/app/src/main.rs','use ::data::Store as Renamed;\n')
        first=self.resolve();self.assertEqual(len(self.records(first)),1);self.assertEqual(self.records(first)[0]['import_specifier'],'::data::Store')
        self.package('crates/model','decoy');second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('rust_dependency_package_mismatch',self.codes(second))

    def test_bare_dependency_binding_collisions_do_not_create_crate_edges(self):
        self.workspace();self.write('crates/app/src/main.rs','mod model;\nuse model::Store;\n');self.write('crates/app/src/model.rs','pub struct Store;\n')
        g=self.resolve();self.assert_pairs(g,[('crates/app/src/main.rs','crates/app/src/model.rs','rust_module')]);self.assertIn('rust_binding_ambiguity',self.codes(g))
        self.write('crates/app/src/main.rs','mod model;\nuse ::model::Store;\n');second=self.resolve();self.assertEqual(len(self.records(second)),2)

    def test_ambiguous_module_candidates_and_duplicate_bindings(self):
        self.fixture();self.write('src/model/mod.rs','pub struct Store;\n');first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('rust_ambiguous_modules',self.codes(first))
        (self.repo/'src/model/mod.rs').unlink();self.write('src/lib.rs','mod model;\nstruct model;\nuse crate::model::Store;\n');second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('rust_binding_ambiguity',self.codes(second))

    def test_shared_binary_library_module_ownership_is_withheld(self):
        self.fixture();self.write('src/main.rs','mod model;\nuse crate::model::Store;\n');g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('rust_ambiguous_ownership',self.codes(g))

    def test_attributes_macros_inline_and_extern_crate_are_omissions(self):
        self.fixture()
        for content in ['#[cfg(feature="yes")]\nmod model;\n','#[path="model.rs"]\nmod model;\n','mod inline {mod model;}\n','include!("model.rs");\nmod model;\n','macro_rules! create {() => {mod model;}}\nmod model;\n','extern crate model;\nmod model;\n']:
            with self.subTest(content=content):
                self.write('src/lib.rs',content);g=self.resolve();self.assertEqual(g['edges'],[])
                self.assertTrue({'rust_attributes_macros_unsupported','rust_inline_nested_modules_unsupported'} & self.codes(g))
                self.assertTrue(all('Unsupported dependency syntax or resolution' not in d['message'] for d in g['diagnostics'] if d['code'].startswith('rust_')))

    def test_grouped_glob_nested_and_comment_string_decoys_are_not_inputs(self):
        self.workspace();self.write('crates/app/src/main.rs','// use model::Store;\nconst TEXT: &str="use model::Store;";\nuse model::{Store};\nuse model::*;\nfn main(){use model::Store;}\n')
        g=self.resolve();self.assertEqual(g['edges'],[]);self.assertTrue({'rust_use_forms_unsupported','rust_nested_uses_unsupported'}<=self.codes(g))

    def test_review_unsafe_modules_with_visibility_are_excluded(self):
        self.fixture()
        for source in ['pub unsafe mod model;','pub(crate) unsafe mod model;','pub /* unsafe decoy */ mod model;']:
            self.write('src/lib.rs',source);g=self.resolve()
            self.assertEqual(len(self.records(g)),1 if 'decoy' in source else 0)

    def test_review_unsupported_alias_cannot_publish_absolute_dependency(self):
        self.workspace();self.write('crates/app/src/main.rs','use ::model::Store as r#Alias;')
        g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('rust_identifiers_unsupported',self.codes(g))

    def test_review_invalid_cargo_versions_withhold_inputs(self):
        self.fixture()
        for version in ['no-version','1.2','01.2.3','1.2.3-alpha.01']:
            self.write('Cargo.toml','[package]\nname="app"\nversion="'+version+'"\nedition="2021"\n')
            g=self.resolve();self.assertEqual(g['edges'],[])
            self.assertIn('rust_configuration_unsupported',self.codes(g))
        self.package(extra='[dependencies]\nexternal="not a version"\n');g=self.resolve();self.assertEqual(g['edges'],[])
        self.write('Cargo.toml','[package]\nname="app"\nversion="1.2.3-alpha.1+build.01"\nedition="2021"\n[dependencies]\nexternal=">=1.0, <2"\n')
        restored=self.resolve();self.assertEqual(len(self.records(restored)),2)

    def test_unreachable_files_and_nested_cargo_do_not_gain_ownership(self):
        self.fixture();self.write('unreachable.rs','use crate::model::Store;\n');self.package('src/model','nested');(self.repo/'src/model.rs').unlink();self.write('src/model/mod.rs','pub struct Store;\n')
        g=self.resolve();self.assertEqual(g['edges'],[]);self.assertTrue({'rust_crate_membership_unavailable','rust_module_unavailable'}<=self.codes(g))

    def test_invalid_utf8_syntax_raw_identifier_and_symlink_targets(self):
        self.fixture()
        for source in [b'pub struct Store;\n\xff','pub struct Store {','#[derive(Macro)]\npub struct Store;\n']:
            self.write('src/model.rs',source);g=self.resolve();self.assertEqual(g['edges'],[])
        self.write('src/model.rs','pub struct Store;\n');self.write('src/lib.rs','mod r#model;\n');g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('rust_identifiers_unsupported',self.codes(g))
        self.write('src/lib.rs','mod model;\n');(self.repo/'src/model.rs').unlink();(self.root/'outside.rs').write_text('pub struct Store;');(self.repo/'src/model.rs').symlink_to(self.root/'outside.rs');g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('rust_nonregular_files',self.codes(g))

    def test_unsupported_cargo_features_targets_inheritance_and_build_configuration(self):
        self.fixture()
        for extra in ['[features]\nyes=[]\n','[lib]\npath="src/lib.rs"\n','[target."cfg(unix)".dependencies]\nmodel={path="other"}\n','[patch.crates-io]\nmodel={path="other"}\n','[dependencies]\nmodel={workspace=true}\n']:
            self.package(extra=extra);g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('rust_configuration_unsupported',self.codes(g))
        self.package();self.write('build.rs','fn main(){panic!("NEVER_RUN");}\n');g=self.resolve();self.assertEqual(g['edges'],[]);self.assertIn('rust_build_configuration_unsupported',self.codes(g))
        self.package(extra='build=false\n');g=self.resolve();self.assertEqual(len(self.records(g)),2)

    def test_missing_explicit_edition_and_custom_ancestor_config_are_withheld(self):
        self.fixture();self.write('Cargo.toml','[package]\nname="app"\nversion="0.1.0"\n');first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('rust_configuration_unsupported',self.codes(first))
        self.package();self.write('.cargo/config.toml','[build]\nrustflags=["--cfg","special"]\n');second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('rust_custom_configuration_unsupported',self.codes(second))

    def test_workspace_literal_members_missing_and_overrides(self):
        self.workspace();first=self.resolve()
        for content in ['[workspace]\nmembers=["crates/*"]\n','[workspace]\nmembers=["crates/app","missing"]\n','[workspace]\nmembers=["crates/model"]\n','[workspace]\nmembers=["crates/app","crates/model"]\nexclude=["crates/model"]\n']:
            self.write('Cargo.toml',content);g=self.resolve();self.assertEqual(g['edges'],[])

    def test_external_and_outside_dependencies_are_not_fetched(self):
        self.package(extra='[dependencies]\nexternal="1.0"\n');self.write('src/main.rs','use external::Store;\nuse std::fmt;\n');first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('rust_external_uses_unresolved',self.codes(first))
        self.package(extra='[dependencies]\nexternal={path="../outside"}\n');second=self.resolve();self.assertEqual(second['edges'],[])

    def test_target_rename_ignore_delete_and_new_module_reresolve(self):
        self.fixture();first=self.resolve();(self.repo/'src/model.rs').rename(self.repo/'src/moved.rs');missing=self.resolve();self.assertEqual(missing['edges'],[])
        self.write('src/model/mod.rs','pub struct Store;\n');back=self.resolve();self.assertEqual(len(self.records(back)),2)
        self.write('.gitignore','src/model/mod.rs\n');ignored=self.resolve();self.assertEqual(ignored['edges'],[])
        (self.repo/'.gitignore').unlink();restored=self.resolve();self.assertEqual(len(self.records(restored)),2)
        (self.repo/'src/model/mod.rs').unlink();gone=self.resolve();self.assertEqual(gone['edges'],[])

    def test_oversize_source_manifest_and_partial_inventory(self):
        self.fixture();self.write('src/model.rs','//'+'x'*(1024*1024));first=self.resolve();self.assertEqual(first['edges'],[]);self.assertIn('rust_file_budget',self.codes(first))
        self.write('src/model.rs','pub struct Store;\n');self.package(extra='#'+'x'*65536);second=self.resolve();self.assertEqual(second['edges'],[]);self.assertIn('rust_configuration_budget',self.codes(second))

if __name__=='__main__':unittest.main(verbosity=2)
