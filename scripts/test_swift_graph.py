#!/usr/bin/env python3
"""G10-C Swift evidence in disposable repositories/data. Source manifests are never executed."""
import base64
import copy
import hashlib
import os
import struct
import unittest
import test_graph_groups
import test_graph_index
import test_runtime


class SwiftGraphTests(unittest.TestCase):
    setUp = test_runtime.RuntimeTests.setUp
    tearDown = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git
    graph = test_graph_index.GraphIndexTests.graph
    ready = test_graph_index.GraphIndexTests.ready
    restart = test_graph_index.GraphIndexTests.restart
    file_id = test_graph_groups.GraphGroupTests.file_id
    configuration = test_graph_groups.GraphGroupTests.configuration
    edit = test_graph_groups.GraphGroupTests.edit
    create = test_graph_groups.GraphGroupTests.create

    def write(self, path, content):
        file = self.repo/path; file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(content if isinstance(content, bytes) else content.encode()); return file
    def package(self, targets='.target(name: "App")'):
        return self.write('Package.swift', f'// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: "Fixture", targets: [{targets}])\n')
    def evidence(self, graph, edge=None):
        return self.client.call('project.graph.evidence', dict(id=self.project, schema_version=2, revision=graph['revision'], edge_id=(edge or graph['edges'][0])['id']))['evidence']
    def diagnostics(self, graph): return {d['code'] for d in graph['diagnostics']}
    def pair(self):
        self.package(); self.write('Sources/App/Model/Store.swift','struct Store {}\n')
        self.write('Sources/App/UI/View.swift','let store: Store = Store()\n')
        return self.ready()

    def test_explicit_types_produce_located_syntax_proof_without_executing_manifest(self):
        graph=self.pair(); edge=graph['edges'][0]; records=self.evidence(graph)
        self.assertEqual(edge['kind'],'swift_type_reference'); self.assertEqual(len(records),1)
        proof=records[0]; self.assertEqual(proof['source_location'],dict(line=1,column=12)); self.assertEqual(proof['target_location'],dict(line=1,column=8))
        self.assertEqual(proof['target_file_id'],self.file_id('Sources/App/Model/Store.swift'))
        self.assertEqual(proof['module_evidence_file_id'],self.file_id('Package.swift')); self.assertEqual(proof['target_module'],'App')
        self.assertEqual(proof['resolver_kind'],'swift_unique_explicit_type'); self.assertEqual(graph['coverage'],'partial')
        self.assertIn('swift_semantic_unavailable',self.diagnostics(graph)); self.assertNotIn('dependency_analysis_unavailable',self.diagnostics(graph))
        self.assertEqual(graph['revision'],self.graph()['revision'])
        self.write('Sources/App/UI/View.swift','// Store\nlet string = "Store"\nlet inferred = Store()\n')
        self.assertEqual(self.ready(graph['revision'])['edges'],[])

    def test_same_names_unknown_targets_and_duplicate_declarations_do_not_create_edges(self):
        self.write('src/lib/Store.swift','struct Store {}'); self.write('src/ui/View.swift','let x: Store')
        missing=self.ready(); self.assertEqual(missing['edges'],[]); self.assertIn('swift_unknown_target_membership',self.diagnostics(missing))
        self.package('.target(name: "App", path: "src")'); first=self.ready(missing['revision']); self.assertEqual(len(first['edges']),1)
        self.write('src/other/Store.swift','struct Store {}'); ambiguous=self.ready(first['revision']); self.assertEqual(ambiguous['edges'],[]); self.assertIn('swift_ambiguous_types',self.diagnostics(ambiguous))

    def test_dependencies_require_declared_import_and_exported_unique_type(self):
        self.package('.target(name: "App", dependencies: ["Model"]), .target(name: "Model"), .target(name: "Decoy")')
        self.write('Sources/Model/Store.swift','public struct Store {}'); self.write('Sources/Decoy/Store.swift','public struct Store {}')
        source=self.write('Sources/App/UI.swift','let x: Store'); missing=self.ready(); self.assertEqual(missing['edges'],[])
        source.write_text('import Model\nlet x: Model.Store'); present=self.ready(missing['revision']); self.assertEqual(len(present['edges']),1); self.assertEqual(self.evidence(present)[0]['target_module'],'Model')
        self.write('Sources/Model/Store.swift','struct Store {}'); internal=self.ready(present['revision']); self.assertEqual(internal['edges'],[])

    def test_private_generic_and_nested_shadowing_withhold_names(self):
        self.package(); self.write('Sources/App/Store.swift','fileprivate struct Store {}')
        self.write('Sources/App/View.swift','let x: Store'); private=self.ready(); self.assertEqual(private['edges'],[])
        self.write('Sources/App/Store.swift','struct Store {}'); self.write('Sources/App/View.swift','struct View<Store> { let x: Store }')
        generic=self.ready(private['revision']); self.assertEqual(generic['edges'],[]); self.assertIn('swift_shadowed_types',self.diagnostics(generic))
        self.write('Sources/App/View.swift','struct Outer { struct Store {}\nlet x: Store }')
        nested=self.ready(generic['revision']); self.assertEqual(nested['edges'],[])

    def test_parse_errors_conditional_scope_and_oversize_sources_are_explicit(self):
        first=self.pair(); bad=self.write('Sources/App/Bad.swift','struct Store {')
        errors=self.ready(first['revision']); self.assertEqual(errors['edges'],[]); self.assertIn('swift_parse_errors',self.diagnostics(errors))
        bad.write_text('#if DEBUG\nstruct Store {}\n#endif\n')
        conditional=self.ready(errors['revision']); self.assertEqual(conditional['edges'],[]); self.assertIn('swift_conditional_or_macro_scope',self.diagnostics(conditional))
        bad.write_bytes(b'//'+b'x'*(1024*1024))
        large=self.ready(conditional['revision']); self.assertEqual(large['edges'],[]); self.assertIn('swift_file_budget',self.diagnostics(large))

    def test_unrelated_unparsed_names_preserve_safe_references_but_matching_names_are_withheld(self):
        first=self.pair(); bad=self.write('Sources/App/Bad.swift','struct Unrelated {')
        unrelated=self.ready(first['revision']); self.assertEqual(len(unrelated['edges']),1); self.assertIn('swift_parse_errors',self.diagnostics(unrelated))
        bad.write_text('struct Store {')
        conflicting=self.ready(unrelated['revision']); self.assertEqual(conflicting['edges'],[]); self.assertIn('swift_incomplete_module_scope',self.diagnostics(conflicting))
        bad.write_text('#makeDeclarations()\n')
        generated=self.ready(conflicting['revision']); self.assertEqual(generated['edges'],[])

    def test_module_qualifier_shadowing_does_not_resolve_to_same_named_module(self):
        self.package(); self.write('Sources/App/Store.swift','struct Store {}')
        self.write('Sources/App/Shadow.swift','struct App { struct Store {} }')
        self.write('Sources/App/View.swift','let x: App.Store')
        graph=self.ready(); self.assertEqual(graph['edges'],[]); self.assertIn('swift_shadowed_types',self.diagnostics(graph))

    def test_dynamic_or_mutated_package_manifests_never_establish_membership(self):
        self.write('Sources/App/Store.swift','struct Store {}'); self.write('Sources/App/UI.swift','let x: Store')
        self.write('Package.swift','import PackageDescription\nlet name = "App"\nlet package = Package(name: "Fixture", targets: [.target(name: name)])')
        dynamic=self.ready(); self.assertEqual(dynamic['edges'],[]); self.assertIn('swift_package_membership_unsupported',self.diagnostics(dynamic))
        package=self.package(); package.write_text(package.read_text()+'package.targets.removeAll()\n')
        mutated=self.ready(dynamic['revision']); self.assertEqual(mutated['edges'],[])
        self.package('.target(name: "App", path: "../outside")'); escaping=self.ready(mutated['revision']); self.assertEqual(escaping['edges'],[])

    def test_xcode_synchronized_root_membership_and_exceptions(self):
        pbx='''{ objects = { P = { isa = PBXProject; mainGroup = G; targets = (T,); }; G = { isa = PBXGroup; children = (S,); sourceTree = "<group>"; }; S = { isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; }; T = { isa = PBXNativeTarget; name = App; fileSystemSynchronizedGroups = (S,); buildPhases = (); }; }; rootObject = P; }'''
        project=self.write('App.xcodeproj/project.pbxproj',pbx); self.write('App/Model.swift','struct Store {}'); self.write('App/UI.swift','let x: Store')
        initial=self.ready(); self.assertEqual(len(initial['edges']),1); self.assertEqual(self.evidence(initial)[0]['module_evidence_file_id'],self.file_id('App.xcodeproj/project.pbxproj'))
        project.write_text(pbx.replace('path = App;', 'path = App; exceptions = (E,);'))
        skipped=self.ready(initial['revision']); self.assertEqual(skipped['edges'],[]); self.assertIn('swift_xcode_membership_unsupported',self.diagnostics(skipped))

    def test_regrouping_reaggregates_retained_evidence_and_restart_reuses_swift_parse(self):
        initial=self.pair(); before=self.evidence(initial); area=self.create('Interface')
        self.edit('assign',area_id=area,file_ids=[self.file_id('Sources/App/UI/View.swift')]); grouped=self.ready(initial['revision'])
        self.assertEqual(grouped['index_state']['last_scan']['read_files'],0); self.assertEqual(grouped['edges'][0]['source_area_id'],area); self.assertEqual(before,self.evidence(grouped)); self.assertEqual(before,self.evidence(initial))
        self.restart(); restored=self.ready(); self.assertEqual(restored['revision'],grouped['revision']); self.assertTrue(restored['index_state']['recovered_from_disk'])
        source=self.repo/'Sources/App/UI/View.swift'; stamp=source.stat(); source.write_text('let store: Other = Other()\n'); os.utime(source,ns=(stamp.st_atime_ns,stamp.st_mtime_ns))
        changed=self.ready(restored['revision']); self.assertEqual(changed['edges'],[])

    def test_symlinks_invalid_encoding_and_raw_filenames_stay_safe(self):
        graph=self.pair(); target=self.repo/'Sources/App/Model/Store.swift'; target.unlink(); outside=self.root/'outside.swift'; outside.write_text('struct Store {}'); target.symlink_to(outside)
        linked=self.ready(graph['revision']); self.assertEqual(linked['edges'],[]); self.assertIn('swift_nonregular_files',self.diagnostics(linked))
        target.unlink(); target.write_bytes(b'struct Store {}\xff'); invalid=self.ready(linked['revision']); self.assertEqual(invalid['edges'],[]); self.assertIn('swift_invalid_utf8',self.diagnostics(invalid))
        target.unlink(); filename='é\n.swift'; raw=os.fsencode(self.repo)+b'/Sources/App/Model/'+filename.encode(); fd=os.open(raw,os.O_CREAT|os.O_WRONLY,0o600); os.write(fd,b'struct Store {}'); os.close(fd)
        final=self.ready(invalid['revision']); self.assertEqual(len(final['edges']),1); self.assertEqual(self.evidence(final)[0]['target_file_id'],self.file_id(('Sources/App/Model/'+filename).encode()))

    def test_cross_file_nested_associated_and_generic_names_do_not_bind_global_types(self):
        self.package(); self.write('Sources/App/Store.swift','struct Store {}')
        owner=self.write('Sources/App/Owner.swift','struct Owner { typealias Store = Int }')
        view=self.write('Sources/App/View.swift','extension Owner { var value: Store { 1 } }')
        def reject_global(graph):
            for edge in graph['edges']:
                self.assertFalse(any(r['source_file_id']==self.file_id('Sources/App/View.swift') and r['target_file_id']==self.file_id('Sources/App/Store.swift') for r in self.evidence(graph,edge)))
        first=self.ready(); reject_global(first)
        owner.write_text('protocol Owner { associatedtype Store }')
        second=self.ready(first['revision']); reject_global(second)
        owner.write_text('struct Owner<Store> {}'); view.write_text('extension Owner { func accept(_ value: Store) {} }')
        third=self.ready(second['revision']); reject_global(third)

    def test_source_named_my_package_is_not_a_manifest_and_versioned_manifests_are_explicit(self):
        first=self.pair(); self.write('Sources/App/MyPackage.swift','struct Store {}')
        duplicate=self.ready(first['revision']); self.assertEqual(duplicate['edges'],[])
        (self.repo/'Sources/App/MyPackage.swift').unlink()
        self.write('Package@swift-6.0.swift','import PackageDescription\nlet package = Package(name: "Other", targets: [])')
        versioned=self.ready(duplicate['revision']); self.assertEqual(versioned['edges'],[]); self.assertIn('swift_package_membership_unsupported',self.diagnostics(versioned))

    def test_unknown_attached_macro_cannot_introduce_unobserved_peer_names(self):
        first=self.pair(); self.write('Sources/App/Generated.swift','import Generator\n@GeneratePeers struct Marker {}')
        generated=self.ready(first['revision']); self.assertEqual(generated['edges'],[]); self.assertIn('swift_attached_attribute_unknown',self.diagnostics(generated))
        self.write('Sources/App/Generated.swift','import Generator\n@GeneratePeers struct Marker {')
        malformed=self.ready(generated['revision']); self.assertEqual(malformed['edges'],[]); self.assertIn('swift_parse_errors',self.diagnostics(malformed))
        self.write('Sources/App/Generated.swift','struct Marker { @GeneratePeers var value: Int\nfunc broken( }')
        member=self.ready(malformed['revision']); self.assertEqual(len(member['edges']),1); self.assertIn('swift_parse_errors',self.diagnostics(member))

    def test_xcode_configuration_exclusions_and_external_configs_withhold_target_scope(self):
        pbx='''{ objects = { P = { isa = PBXProject; mainGroup = G; targets = (T,); }; G = { isa = PBXGroup; children = (S,); sourceTree = "<group>"; }; S = { isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; }; T = { isa = PBXNativeTarget; name = App; buildConfigurationList = L; fileSystemSynchronizedGroups = (S,); buildPhases = (); }; L = { isa = XCConfigurationList; buildConfigurations = (C,); }; C = { isa = XCBuildConfiguration; buildSettings = { EXCLUDED_SOURCE_FILE_NAMES = "Store.swift"; }; }; }; rootObject = P; }'''
        project=self.write('App.xcodeproj/project.pbxproj',pbx); self.write('App/Store.swift','struct Store {}'); self.write('App/View.swift','let x: Store')
        excluded=self.ready(); self.assertEqual(excluded['edges'],[]); self.assertIn('swift_xcode_membership_unsupported',self.diagnostics(excluded))
        project.write_text(pbx.replace('EXCLUDED_SOURCE_FILE_NAMES = "Store.swift";', '').replace('isa = XCBuildConfiguration;', 'isa = XCBuildConfiguration; baseConfigurationReference = X;'))
        external=self.ready(excluded['revision']); self.assertEqual(external['edges'],[])
        project.write_text(pbx.replace('Store.swift','*.md'))
        docs=self.ready(external['revision']); self.assertEqual(len(docs['edges']),1)
        project.write_text(pbx.replace('EXCLUDED_SOURCE_FILE_NAMES = "Store.swift";', '').replace('isa = PBXProject;', 'isa = PBXProject; buildConfigurationList = L;').replace('buildSettings = {', 'baseConfigurationReference = X; buildSettings = {'))
        inherited=self.ready(docs['revision']); self.assertEqual(inherited['edges'],[])

    def test_xcode_generated_sources_malformed_lists_and_group_cycles_withhold_scope(self):
        pbx='''{ objects = { P = { isa = PBXProject; mainGroup = G; targets = (T,); }; G = { isa = PBXGroup; children = (S,); sourceTree = "<group>"; }; S = { isa = PBXFileSystemSynchronizedRootGroup; path = App; sourceTree = "<group>"; }; T = { isa = PBXNativeTarget; name = App; fileSystemSynchronizedGroups = (S,); buildPhases = (); }; B = { isa = PBXShellScriptBuildPhase; }; }; rootObject = P; }'''
        project=self.write('App.xcodeproj/project.pbxproj',pbx); self.write('App/Store.swift','struct Store {}'); self.write('App/View.swift','let x: Store')
        graph=self.ready(); self.assertEqual(len(graph['edges']),1)
        for changed in [pbx.replace('buildPhases = ();','buildPhases = (B,);'), pbx.replace('name = App;', 'name = App; buildRules = (R,);'), pbx.replace('children = (S,);','children = (S,G,);'), pbx.replace('path = App;', 'path = (App,);'), pbx.replace('fileSystemSynchronizedGroups = (S,);','fileSystemSynchronizedGroups = (S, {},);')]:
            project.write_text(changed); graph=self.ready(graph['revision']); self.assertEqual(graph['edges'],[]); self.assertIn('swift_xcode_membership_unsupported',self.diagnostics(graph))

    def test_inherited_member_and_macro_member_lookup_is_not_global_resolution(self):
        self.package(); self.write('Sources/App/Store.swift','struct Store {}')
        self.write('Sources/App/Base.swift','class Base { typealias Store = Int }')
        view=self.write('Sources/App/View.swift','class View: Base { let value: Store = 1 }')
        graph=self.ready()
        for edge in graph['edges']:
            self.assertFalse(any(r['target_file_id']==self.file_id('Sources/App/Store.swift') for r in self.evidence(graph,edge)))
        view.write_text('struct View { @Generated var value: Store }')
        macro=self.ready(graph['revision']); self.assertEqual(macro['edges'],[]); self.assertIn('swift_attached_attribute_unknown',self.diagnostics(macro))

    def compiler_snapshot(self):
        content=hashlib.sha256()
        def field(value): content.update(struct.pack('>Q',len(value))); content.update(value)
        paths=set(self.git('ls-files','--cached','--others','--exclude-standard','-z').split('\x00'))-{''}
        for raw in sorted(paths):
            path=self.repo/raw; digest=hashlib.sha256(struct.pack('>I',path.stat().st_mode&0o111)+path.read_bytes()).digest()
            field(raw.encode()); field(b'regular'); field(digest)
        return dict(schema_version=1,producer='atlas-indexstoredb-v1',repository_root=str(self.repo.resolve()),head_commit=self.git('rev-parse','HEAD').strip(),inventory_hash=content.hexdigest(),omitted_references=2,references=[dict(source_path=self.file_id('Sources/App/UI/View.swift').split(':')[-1],target_path=self.file_id('Sources/App/Model/Store.swift').split(':')[-1],source_location=dict(line=1,column=12),target_location=dict(line=1,column=8),symbol_usr='s:Fixture.Store',symbol_name='Store',target_module='App')])

    def test_opt_in_projection_current_stale_rebaseline_remove_and_retained_generation(self):
        initial=self.pair(); snapshot=self.compiler_snapshot(); self.edit('swift_semantic',snapshot=snapshot)
        attached=self.ready(initial['revision']); compiler=next(e for e in attached['edges'] if e['kind']=='swift_compiler_reference')
        proof=self.evidence(attached,compiler); self.assertEqual(proof[0]['symbol_usr'],'s:Fixture.Store'); self.assertIn('swift_semantic_imported',self.diagnostics(attached)); self.assertIn('swift_semantic_export_limit',self.diagnostics(attached)); self.assertNotIn('swift_semantic_unavailable',self.diagnostics(attached))
        self.write('README.md','new configuration'); stale=self.ready(attached['revision']); self.assertFalse(any(e['kind']=='swift_compiler_reference' for e in stale['edges'])); self.assertIn('swift_semantic_stale',self.diagnostics(stale)); self.assertEqual(proof,self.evidence(attached,compiler))
        self.edit('swift_semantic',snapshot=self.compiler_snapshot()); refreshed=self.ready(stale['revision']); self.assertIn('swift_semantic_imported',self.diagnostics(refreshed))
        self.restart(); self.assertEqual(self.ready()['revision'],refreshed['revision'])
        self.edit('swift_semantic',snapshot=None); removed=self.ready(refreshed['revision']); self.assertIn('swift_semantic_unavailable',self.diagnostics(removed))

    def test_projection_validation_rejects_path_escape_bad_positions_and_oversize(self):
        self.pair(); snapshot=self.compiler_snapshot(); snapshot['references'][0]['source_path']=base64.urlsafe_b64encode(b'../escape.swift').decode().rstrip('=')
        self.assertIn('invalid',self.edit('swift_semantic',snapshot=snapshot,error=True).lower())
        snapshot=self.compiler_snapshot(); snapshot['references'][0]['source_location']['line']=0
        self.assertIn('Invalid Swift compiler reference',self.edit('swift_semantic',snapshot=snapshot,error=True))
        snapshot=self.compiler_snapshot(); snapshot['references']*=129
        self.assertIn('oversized',self.edit('swift_semantic',snapshot=snapshot,error=True))

    def test_projection_conflicting_occurrences_and_missing_endpoints_are_explicit(self):
        graph=self.pair(); snapshot=self.compiler_snapshot(); duplicate=copy.deepcopy(snapshot['references'][0]); duplicate['target_location']['line']=2; snapshot['references'].append(duplicate)
        self.assertIn('Conflicting Swift compiler occurrence',self.edit('swift_semantic',snapshot=snapshot,error=True))
        snapshot=self.compiler_snapshot(); snapshot['references'][0]['target_path']=self.file_id('Missing.swift').split(':')[-1]
        self.edit('swift_semantic',snapshot=snapshot); invalid=self.ready(graph['revision']); self.assertFalse(any(e['kind']=='swift_compiler_reference' for e in invalid['edges'])); self.assertIn('swift_semantic_invalid_endpoints',self.diagnostics(invalid))

if __name__=='__main__': unittest.main(verbosity=2)
