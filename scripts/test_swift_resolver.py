#!/usr/bin/env python3
"""G10-C Swift evidence in disposable repositories/data. Source manifests are never executed."""
import os
import unittest

from resolver_harness import ResolverCase


class SwiftResolverTests(ResolverCase):
    def package(self, targets='.target(name: "App")'):
        return self.write('Package.swift', f'// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: "Fixture", targets: [{targets}])\n')
    def diagnostics(self, graph): return {d['code'] for d in graph['diagnostics']}
    def pair(self):
        self.package(); self.write('Sources/App/Model/Store.swift','struct Store {}\n')
        self.write('Sources/App/UI/View.swift','let store: Store = Store()\n')
        return self.resolve()

    def test_explicit_types_produce_located_syntax_proof_without_executing_manifest(self):
        graph=self.pair(); edge=graph['edges'][0]; records=graph['edges'][0]['evidence']
        self.assertEqual(edge['kind'],'swift_type_reference'); self.assertEqual(len(records),1)
        proof=records[0]; self.assertEqual(proof['source_location'],dict(line=1,column=12)); self.assertEqual(proof['target_location'],dict(line=1,column=8))
        self.assertEqual(proof['target_file_id'],self.file_id('Sources/App/Model/Store.swift'))
        self.assertEqual(proof['module_evidence_file_id'],self.file_id('Package.swift')); self.assertEqual(proof['target_module'],'App')
        self.assertEqual(proof['resolver_kind'],'swift_unique_explicit_type'); self.assertEqual(graph['coverage'],'partial')
        self.assertIn('swift_semantic_unavailable',self.diagnostics(graph)); self.assertNotIn('dependency_analysis_unavailable',self.diagnostics(graph))
        self.assertEqual(graph, self.resolve())
        self.write('Sources/App/UI/View.swift','// Store\nlet string = "Store"\nlet inferred = Store()\n')
        self.assertEqual(self.resolve()['edges'],[])

    def test_same_names_unknown_targets_and_duplicate_declarations_do_not_create_edges(self):
        self.write('src/lib/Store.swift','struct Store {}'); self.write('src/ui/View.swift','let x: Store')
        missing=self.resolve(); self.assertEqual(missing['edges'],[]); self.assertIn('swift_unknown_target_membership',self.diagnostics(missing))
        self.package('.target(name: "App", path: "src")'); first=self.resolve(); self.assertEqual(len(first['edges']),1)
        self.write('src/other/Store.swift','struct Store {}'); ambiguous=self.resolve(); self.assertEqual(ambiguous['edges'],[]); self.assertIn('swift_ambiguous_types',self.diagnostics(ambiguous))

    def test_dependencies_require_declared_import_and_exported_unique_type(self):
        self.package('.target(name: "App", dependencies: ["Model"]), .target(name: "Model"), .target(name: "Decoy")')
        self.write('Sources/Model/Store.swift','public struct Store {}'); self.write('Sources/Decoy/Store.swift','public struct Store {}')
        source=self.write('Sources/App/UI.swift','let x: Store'); missing=self.resolve(); self.assertEqual(missing['edges'],[])
        source.write_text('import Model\nlet x: Model.Store'); present=self.resolve(); self.assertEqual(len(present['edges']),1); self.assertEqual(present['edges'][0]['evidence'][0]['target_module'],'Model')
        self.write('Sources/Model/Store.swift','struct Store {}'); internal=self.resolve(); self.assertEqual(internal['edges'],[])

    def test_private_generic_and_nested_shadowing_withhold_names(self):
        self.package(); self.write('Sources/App/Store.swift','fileprivate struct Store {}')
        self.write('Sources/App/View.swift','let x: Store'); private=self.resolve(); self.assertEqual(private['edges'],[])
        self.write('Sources/App/Store.swift','struct Store {}'); self.write('Sources/App/View.swift','struct View<Store> { let x: Store }')
        generic=self.resolve(); self.assertEqual(generic['edges'],[]); self.assertIn('swift_shadowed_types',self.diagnostics(generic))
        self.write('Sources/App/View.swift','struct Outer { struct Store {}\nlet x: Store }')
        nested=self.resolve(); self.assertEqual(nested['edges'],[])

    def test_parse_errors_conditional_scope_and_oversize_sources_are_explicit(self):
        first=self.pair(); bad=self.write('Sources/App/Bad.swift','struct Store {')
        errors=self.resolve(); self.assertEqual(errors['edges'],[]); self.assertIn('swift_parse_errors',self.diagnostics(errors))
        bad.write_text('#if DEBUG\nstruct Store {}\n#endif\n')
        conditional=self.resolve(); self.assertEqual(conditional['edges'],[]); self.assertIn('swift_conditional_or_macro_scope',self.diagnostics(conditional))
        bad.write_bytes(b'//'+b'x'*(1024*1024))
        large=self.resolve(); self.assertEqual(large['edges'],[]); self.assertIn('swift_file_budget',self.diagnostics(large))

    def test_unrelated_unparsed_names_preserve_safe_references_but_matching_names_are_withheld(self):
        first=self.pair(); bad=self.write('Sources/App/Bad.swift','struct Unrelated {')
        unrelated=self.resolve(); self.assertEqual(len(unrelated['edges']),1); self.assertIn('swift_parse_errors',self.diagnostics(unrelated))
        bad.write_text('struct Store {')
        conflicting=self.resolve(); self.assertEqual(conflicting['edges'],[]); self.assertIn('swift_incomplete_module_scope',self.diagnostics(conflicting))
        bad.write_text('#makeDeclarations()\n')
        generated=self.resolve(); self.assertEqual(generated['edges'],[])

    def test_module_qualifier_shadowing_does_not_resolve_to_same_named_module(self):
        self.package(); self.write('Sources/App/Store.swift','struct Store {}')
        self.write('Sources/App/Shadow.swift','struct App { struct Store {} }')
        self.write('Sources/App/View.swift','let x: App.Store')
        graph=self.resolve(); self.assertEqual(graph['edges'],[]); self.assertIn('swift_shadowed_types',self.diagnostics(graph))

    def test_dynamic_or_mutated_package_manifests_never_establish_membership(self):
        self.write('Sources/App/Store.swift','struct Store {}'); self.write('Sources/App/UI.swift','let x: Store')
        self.write('Package.swift','import PackageDescription\nlet name = "App"\nlet package = Package(name: "Fixture", targets: [.target(name: name)])')
        dynamic=self.resolve(); self.assertEqual(dynamic['edges'],[]); self.assertIn('swift_package_membership_unsupported',self.diagnostics(dynamic))
        package=self.package(); package.write_text(package.read_text()+'package.targets.removeAll()\n')
        mutated=self.resolve(); self.assertEqual(mutated['edges'],[])
        self.package('.target(name: "App", path: "../outside")'); escaping=self.resolve(); self.assertEqual(escaping['edges'],[])

    def test_xcode_synchronized_root_membership_and_exceptions(self):
        pbx='''{ objects = { P = { isa = PBXProject; mainGroup = G; targets = (T,); }; G = { isa = PBXGroup; children = (S,); sourceTree = "<group>"; }; S = { isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; }; T = { isa = PBXNativeTarget; name = App; fileSystemSynchronizedGroups = (S,); buildPhases = (); }; }; rootObject = P; }'''
        project=self.write('App.xcodeproj/project.pbxproj',pbx); self.write('App/Model.swift','struct Store {}'); self.write('App/UI.swift','let x: Store')
        initial=self.resolve(); self.assertEqual(len(initial['edges']),1); self.assertEqual(initial['edges'][0]['evidence'][0]['module_evidence_file_id'],self.file_id('App.xcodeproj/project.pbxproj'))
        project.write_text(pbx.replace('path = App;', 'path = App; exceptions = (E,);'))
        skipped=self.resolve(); self.assertEqual(skipped['edges'],[]); self.assertIn('swift_xcode_membership_unsupported',self.diagnostics(skipped))

    def test_symlinks_invalid_encoding_and_raw_filenames_stay_safe(self):
        graph=self.pair(); target=self.repo/'Sources/App/Model/Store.swift'; target.unlink(); outside=self.root/'outside.swift'; outside.write_text('struct Store {}'); target.symlink_to(outside)
        linked=self.resolve(); self.assertEqual(linked['edges'],[]); self.assertIn('swift_nonregular_files',self.diagnostics(linked))
        target.unlink(); target.write_bytes(b'struct Store {}\xff'); invalid=self.resolve(); self.assertEqual(invalid['edges'],[]); self.assertIn('swift_invalid_utf8',self.diagnostics(invalid))
        target.unlink(); filename='é\n.swift'; raw=os.fsencode(self.repo)+b'/Sources/App/Model/'+filename.encode(); fd=os.open(raw,os.O_CREAT|os.O_WRONLY,0o600); os.write(fd,b'struct Store {}'); os.close(fd)
        final=self.resolve(); self.assertEqual(len(final['edges']),1); self.assertEqual(final['edges'][0]['evidence'][0]['target_file_id'],self.file_id(('Sources/App/Model/'+filename).encode()))

    def test_cross_file_nested_associated_and_generic_names_do_not_bind_global_types(self):
        self.package(); self.write('Sources/App/Store.swift','struct Store {}')
        owner=self.write('Sources/App/Owner.swift','struct Owner { typealias Store = Int }')
        view=self.write('Sources/App/View.swift','extension Owner { var value: Store { 1 } }')
        def reject_global(graph):
            for edge in graph['edges']:
                self.assertFalse(any(r['source_file_id']==self.file_id('Sources/App/View.swift') and r['target_file_id']==self.file_id('Sources/App/Store.swift') for r in edge['evidence']))
        first=self.resolve(); reject_global(first)
        owner.write_text('protocol Owner { associatedtype Store }')
        second=self.resolve(); reject_global(second)
        owner.write_text('struct Owner<Store> {}'); view.write_text('extension Owner { func accept(_ value: Store) {} }')
        third=self.resolve(); reject_global(third)

    def test_source_named_my_package_is_not_a_manifest_and_versioned_manifests_are_explicit(self):
        first=self.pair(); self.write('Sources/App/MyPackage.swift','struct Store {}')
        duplicate=self.resolve(); self.assertEqual(duplicate['edges'],[])
        (self.repo/'Sources/App/MyPackage.swift').unlink()
        self.write('Package@swift-6.0.swift','import PackageDescription\nlet package = Package(name: "Other", targets: [])')
        versioned=self.resolve(); self.assertEqual(versioned['edges'],[]); self.assertIn('swift_package_membership_unsupported',self.diagnostics(versioned))

    def test_unknown_attached_macro_cannot_introduce_unobserved_peer_names(self):
        first=self.pair(); self.write('Sources/App/Generated.swift','import Generator\n@GeneratePeers struct Marker {}')
        generated=self.resolve(); self.assertEqual(generated['edges'],[]); self.assertIn('swift_attached_attribute_unknown',self.diagnostics(generated))
        self.write('Sources/App/Generated.swift','import Generator\n@GeneratePeers struct Marker {')
        malformed=self.resolve(); self.assertEqual(malformed['edges'],[]); self.assertIn('swift_parse_errors',self.diagnostics(malformed))
        self.write('Sources/App/Generated.swift','struct Marker { @GeneratePeers var value: Int\nfunc broken( }')
        member=self.resolve(); self.assertEqual(len(member['edges']),1); self.assertIn('swift_parse_errors',self.diagnostics(member))

    def test_xcode_configuration_exclusions_and_external_configs_withhold_target_scope(self):
        pbx='''{ objects = { P = { isa = PBXProject; mainGroup = G; targets = (T,); }; G = { isa = PBXGroup; children = (S,); sourceTree = "<group>"; }; S = { isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; }; T = { isa = PBXNativeTarget; name = App; buildConfigurationList = L; fileSystemSynchronizedGroups = (S,); buildPhases = (); }; L = { isa = XCConfigurationList; buildConfigurations = (C,); }; C = { isa = XCBuildConfiguration; buildSettings = { EXCLUDED_SOURCE_FILE_NAMES = "Store.swift"; }; }; }; rootObject = P; }'''
        project=self.write('App.xcodeproj/project.pbxproj',pbx); self.write('App/Store.swift','struct Store {}'); self.write('App/View.swift','let x: Store')
        excluded=self.resolve(); self.assertEqual(excluded['edges'],[]); self.assertIn('swift_xcode_membership_unsupported',self.diagnostics(excluded))
        project.write_text(pbx.replace('EXCLUDED_SOURCE_FILE_NAMES = "Store.swift";', '').replace('isa = XCBuildConfiguration;', 'isa = XCBuildConfiguration; baseConfigurationReference = X;'))
        external=self.resolve(); self.assertEqual(external['edges'],[])
        project.write_text(pbx.replace('Store.swift','*.md'))
        docs=self.resolve(); self.assertEqual(len(docs['edges']),1)
        project.write_text(pbx.replace('EXCLUDED_SOURCE_FILE_NAMES = "Store.swift";', '').replace('isa = PBXProject;', 'isa = PBXProject; buildConfigurationList = L;').replace('buildSettings = {', 'baseConfigurationReference = X; buildSettings = {'))
        inherited=self.resolve(); self.assertEqual(inherited['edges'],[])

    def test_xcode_generated_sources_malformed_lists_and_group_cycles_withhold_scope(self):
        pbx='''{ objects = { P = { isa = PBXProject; mainGroup = G; targets = (T,); }; G = { isa = PBXGroup; children = (S,); sourceTree = "<group>"; }; S = { isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; }; T = { isa = PBXNativeTarget; name = App; fileSystemSynchronizedGroups = (S,); buildPhases = (); }; B = { isa = PBXShellScriptBuildPhase; }; }; rootObject = P; }'''
        project=self.write('App.xcodeproj/project.pbxproj',pbx); self.write('App/Store.swift','struct Store {}'); self.write('App/View.swift','let x: Store')
        graph=self.resolve(); self.assertEqual(len(graph['edges']),1)
        for changed in [pbx.replace('buildPhases = ();','buildPhases = (B,);'), pbx.replace('name = App;', 'name = App; buildRules = (R,);'), pbx.replace('children = (S,);','children = (S,G,);'), pbx.replace('path = App;', 'path = (App,);'), pbx.replace('fileSystemSynchronizedGroups = (S,);','fileSystemSynchronizedGroups = (S, {},);')]:
            project.write_text(changed); graph=self.resolve(); self.assertEqual(graph['edges'],[]); self.assertIn('swift_xcode_membership_unsupported',self.diagnostics(graph))

    def test_inherited_member_and_macro_member_lookup_is_not_global_resolution(self):
        self.package(); self.write('Sources/App/Store.swift','struct Store {}')
        self.write('Sources/App/Base.swift','class Base { typealias Store = Int }')
        view=self.write('Sources/App/View.swift','class View: Base { let value: Store = 1 }')
        graph=self.resolve()
        for edge in graph['edges']:
            self.assertFalse(any(r['target_file_id']==self.file_id('Sources/App/Store.swift') for r in edge['evidence']))
        view.write_text('struct View { @Generated var value: Store }')
        macro=self.resolve(); self.assertEqual(macro['edges'],[]); self.assertIn('swift_attached_attribute_unknown',self.diagnostics(macro))

if __name__=='__main__': unittest.main(verbosity=2)
