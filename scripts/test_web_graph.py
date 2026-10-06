#!/usr/bin/env python3
"""G10-D web evidence in isolated repositories/application data; no repo programs run."""
import json
import os
import unittest
import test_runtime
import test_graph_index
import test_graph_groups

class WebGraphTests(unittest.TestCase):
    setUp=test_runtime.RuntimeTests.setUp
    tearDown=test_runtime.RuntimeTests.tearDown
    git=test_runtime.RuntimeTests.git
    graph=test_graph_index.GraphIndexTests.graph
    ready=test_graph_index.GraphIndexTests.ready
    restart=test_graph_index.GraphIndexTests.restart
    file_id=test_graph_groups.GraphGroupTests.file_id
    configuration=test_graph_groups.GraphGroupTests.configuration
    edit=test_graph_groups.GraphGroupTests.edit
    create=test_graph_groups.GraphGroupTests.create
    def write(self,path,content):
        p=self.repo/path;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(content if isinstance(content,bytes) else content.encode());return p
    def config(self,path='tsconfig.json',**options): return self.write(path,json.dumps({'compilerOptions':options}))
    def records(self,g):
        out=[]
        for edge in g['edges']:
            cursor=None
            while True:
                args=dict(id=self.project,schema_version=2,revision=g['revision'],edge_id=edge['id'],limit=2)
                if cursor:args['cursor']=cursor
                page=self.client.call('project.graph.evidence',args);out.extend(dict(r,edge_kind=edge['kind']) for r in page['evidence']);cursor=page['next_cursor']
                if not cursor:break
        return out
    def codes(self,g):return {d['code'] for d in g['diagnostics']}
    def assert_target(self,g,path):self.assertEqual({r['target_file_id'] for r in self.records(g)},{self.file_id(path)})

    def test_ts_tsx_jsx_mts_cts_and_type_only_imports_are_located(self):
        self.write('lib/Model.ts','export interface Model {}');self.write('lib/a.mts','export const x=1');self.write('lib/b.cts','export const x=1')
        self.write('ui/View.tsx',"import /* comment */ type {Model} from '../lib/Model.js';\nexport type {Model} from '../lib/Model.js';\nimport {type Model} from '../lib/Model.ts';\nconst view=<div/>;\n")
        self.write('ui/View.jsx',"import '../lib/Model.ts';const view=<div/>;")
        self.write('ui/worker.mts',"import '../lib/a.mjs';");self.write('ui/worker.cts',"import '../lib/b.cjs';")
        g=self.ready();rs=self.records(g);self.assertEqual(len(rs),6);self.assertEqual(sum(r['edge_kind']=='type_import' for r in rs),3)
        rs=[r for r in rs if r['source_file_id']==self.file_id('ui/View.tsx')];self.assertEqual([r['source_location']['line'] for r in rs],[1,2,3]);self.assertEqual(rs[0]['source_location']['column'],40)
        self.assertTrue(all(r['resolver_kind']=='typescript_source_resolution' for r in rs[:2]));self.assertNotIn('jsx_unsupported',self.codes(g))

    def test_jsonc_alias_inheritance_precedence_fallback_and_configuration_proof(self):
        self.write('configs/base.json','// config only\n{"compilerOptions":{"baseUrl":"..","moduleResolution":"bundler","paths":{"@/*":["missing/*","lib/*"],"@/model/*":["model/*"],"@exact":["model/Store.ts"]}},}')
        self.write('tsconfig.json','{"extends":"./configs/base.json"}')
        self.write('lib/Util.ts','export const x=1');self.write('model/Store.ts','export const x=1');self.write('lib/model/Store.ts','export const decoy=1')
        self.write('ui/View.tsx',"import '@/Util';import '@/model/Store';import '@exact';const x=<div/>;")
        g=self.ready();rs=self.records(g);self.assertEqual(len(rs),3)
        self.assertEqual({r['target_file_id'] for r in rs},{self.file_id('lib/Util.ts'),self.file_id('model/Store.ts')})
        for r in rs:self.assertEqual(r['resolver_kind'],'typescript_paths');self.assertEqual(r['configuration_file_ids'],[self.file_id('configs/base.json'),self.file_id('tsconfig.json')])
        self.assertEqual(g['coverage'],'complete_for_supported_scope')

    def test_base_url_and_explicit_bundler_extension_and_index_resolution(self):
        self.config(baseUrl='.',moduleResolution='bundler');self.write('lib/Store.ts','export const x=1');self.write('lib/folder/index.tsx','export const View=<div/>;')
        self.write('ui/View.ts',"import 'lib/Store';import '../lib/folder';")
        g=self.ready();rs=self.records(g);self.assertEqual(len(rs),2);self.assertEqual({r['resolver_kind'] for r in rs},{'typescript_base_url','typescript_source_resolution'})
        self.config(moduleResolution='node16');strict=self.ready(g['revision']);self.assertEqual(strict['edges'],[])

    def test_config_file_scope_exclusion_and_nested_config_shadowing(self):
        self.config(baseUrl='.',paths={'@x':['lib/Store.ts']});self.write('lib/Store.ts','export const x=1');self.write('ui/View.ts',"import '@x';")
        first=self.ready();self.assert_target(first,'lib/Store.ts')
        self.write('ui/tsconfig.json',json.dumps({'compilerOptions':{'paths':{'@x':['Other.ts']}},'include':['Other.ts']}));self.write('ui/Other.ts','export const x=1')
        excluded=self.ready(first['revision']);self.assertEqual(excluded['edges'],[])
        self.write('ui/tsconfig.json',json.dumps({'compilerOptions':{'paths':{'@x':['Other.ts']}},'include':['**/*'],'exclude':['View.ts']}))
        excluded_again=self.ready(excluded['revision']);self.assertEqual(excluded_again['edges'],[])
        self.write('ui/tsconfig.json',json.dumps({'compilerOptions':{'paths':{'@x':['Other.ts']}},'files':['View.ts'],'exclude':['**/*']}))
        included=self.ready(excluded_again['revision']);self.assert_target(included,'ui/Other.ts')

    def test_unsupported_config_cycles_duplicates_and_malicious_paths_are_explicit(self):
        source=self.write('ui/View.ts',"import '@x';import '../lib/Store.ts';");self.write('lib/Store.ts','export const x=1')
        previous=None
        for config in ['{"extends":"./tsconfig.json"}', '{"extends":"installed-config"}', '{"compilerOptions":{"paths":{"@x":["lib/Store.ts"]},"rootDirs":["ui","lib"]}}', '{"compilerOptions":{"paths":{"@x":["../escape.ts"]}}}', '{"compilerOptions":{"paths":{"@x":["lib/Store.ts"]},"paths":{"@x":["lib/Other.ts"]}}}']:
            self.write('tsconfig.json',config);g=self.ready(previous);previous=g['revision'];self.assertEqual(len(self.records(g)),0);self.assertEqual(g['coverage'],'partial');self.assertTrue(self.codes(g)&{'web_configuration_unsupported','web_configuration_unavailable','relative_import_outside_root'})
        source.write_text("import '@x';");self.write('tsconfig.json','{"compilerOptions":{"paths":{"@x":["lib/link.ts","lib/Store.ts"]}}}')
        (self.repo/'lib/link.ts').symlink_to(self.root/'outside.ts');g=self.ready(previous);self.assertEqual(g['edges'],[]);self.assertIn('nonregular_import_targets',self.codes(g))

    def workspace(self,exports='./src/Store.ts',dependency='workspace:*'):
        self.write('package.json',json.dumps({'workspaces':['packages/*']}))
        self.write('packages/ui/package.json',json.dumps({'name':'ui','dependencies':{'@fixture/model':dependency}}))
        self.write('packages/model/package.json',json.dumps({'name':'@fixture/model','version':'1.0.0','exports':exports}))
        self.write('packages/model/src/Store.ts','export const Store=1');self.write('packages/ui/src/View.ts',"import '@fixture/model';")
    def test_workspace_membership_dependency_and_export_are_proven(self):
        self.workspace();g=self.ready();self.assert_target(g,'packages/model/src/Store.ts');r=self.records(g)[0]
        self.assertEqual(r['resolver_kind'],'workspace_package_literal');self.assertEqual(set(r['configuration_file_ids']),{self.file_id('package.json'),self.file_id('packages/ui/package.json'),self.file_id('packages/model/package.json')})
        self.write('packages/model/package.json','{"name":"@fixture/model","exports":{".":"./src/Store.ts","import":"./src/Store.ts"}}');mixed=self.ready(g['revision']);self.assertEqual(mixed['edges'],[]);self.assertIn('web_package_exports_unsupported',self.codes(mixed))
        self.write('packages/model/package.json','{"name":"@fixture/model","exports":"./src/Store.ts","browser":"./src/Store.ts"}');browser=self.ready(mixed['revision']);self.assertEqual(browser['edges'],[])
        self.write('packages/model/package.json','{"name":"@fixture/model","exports":"./src/Store.ts"}')
        self.write('packages/ui/package.json','{"name":"ui"}');missing=self.ready(g['revision']);self.assertEqual(missing['edges'],[]);self.assertIn('web_workspace_dependency_unsupported',self.codes(missing))
    def test_workspace_conditional_exports_duplicate_names_and_unlisted_packages_are_withheld(self):
        self.workspace(exports={'import':'./src/Store.ts','default':'./src/Store.ts'});g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('web_package_exports_unsupported',self.codes(g))
        self.write('packages/model/package.json','{"name":"@fixture/model","exports":"./src/Store.ts"}')
        self.write('packages/decoy/package.json','{"name":"@fixture/model","exports":"./Store.ts"}');self.write('packages/decoy/Store.ts','export const Store=1')
        duplicate=self.ready(g['revision']);self.assertEqual(duplicate['edges'],[]);self.assertIn('web_workspace_ambiguous',self.codes(duplicate))
        self.write('package.json','{"workspaces":["packages/ui"]}');outside=self.ready(duplicate['revision']);self.assertEqual(outside['edges'],[])
    def test_workspace_ranges_self_subpaths_and_private_imports_stay_explicit(self):
        self.workspace(exports={'.':'./src/Store.ts','./store':'./src/Store.ts'},dependency='^1.0.0');g=self.ready();self.assertEqual(g['edges'],[])
        self.write('packages/ui/package.json','{"name":"ui","dependencies":{"@fixture/model":"1.0.0"}}')
        source=self.write('packages/ui/src/View.ts',"import '@fixture/model/store';");exact=self.ready(g['revision']);self.assert_target(exact,'packages/model/src/Store.ts')
        self.write('packages/model/src/Self.ts',"import '@fixture/model/store';import '#store';")
        self.write('packages/model/package.json','{"name":"@fixture/model","version":"1.0.0","exports":{"./store":"./src/Store.ts"},"imports":{"#store":"./src/Store.ts"}}')
        private=self.ready(exact['revision']);self.assertEqual(len(self.records(private)),3);self.assertIn('package_imports_literal',{r['resolver_kind'] for r in self.records(private)})
        source.write_text("import '@fixture/model/hidden';");hidden=self.ready(private['revision']);self.assertEqual(len(self.records(hidden)),2);self.assertIn('web_package_exports_unsupported',self.codes(hidden))

    def test_html_css_literal_resources_entities_escapes_and_suffixes(self):
        self.write('pages/index.html','<!-- <script src="../scripts/fake.js"></script> -->\n<script type="module" src="../scripts/app.ts?mode=dev&amp;x=1"></script>\n<link rel="stylesheet" href="../styles/site.css">\n<img src="../assets/logo.svg#mark">')
        self.write('scripts/app.ts','export const x=1');self.write('assets/logo.svg','<svg/>');self.write('styles/base.css','body { color: red; }')
        self.write('styles/site.css','/* url("fake.svg") */\n@import "base.css";\n@import url("base.css?theme=dark");\na { background: url(../assets/logo.svg#mark); content: "url(fake.svg)"; }\nb { background: url("../assets/lo\\67 o.svg"); }')
        g=self.ready();rs=self.records(g);self.assertEqual(len(rs),7,str(g['diagnostics'])+str(rs));self.assertEqual({r['edge_kind'] for r in rs},{'html_script','html_stylesheet','html_asset','css_import','css_asset'})
        scripts=[r for r in rs if r['edge_kind']=='html_script'];self.assertEqual(scripts[0]['import_specifier'],'../scripts/app.ts?mode=dev&x=1');self.assertEqual(scripts[0]['specifier_suffix'],'?mode=dev&x=1');self.assertEqual(scripts[0]['source_location'],{'line':2,'column':27})
        self.assertNotIn('web_literal_unsupported',self.codes(g))
    def test_html_base_duplicate_attributes_inline_code_and_computed_css_are_withheld(self):
        self.write('app.js','export const x=1');self.write('site.html','<base href="sub/"><script src="app.js"></script>');self.write('bad.html','<script src="app.js" src="decoy.js"></script><script>import "app.js";</script>')
        self.write('site.css','body { background: url(var(--asset)); content: "url(app.js)"; }')
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertTrue({'html_base_unsupported','html_duplicate_attributes','html_inline_unsupported','css_computed_url_unsupported'}.issubset(self.codes(g)))
    def test_resource_input_suffixes_keep_original_spelling_and_unsupported_queries_unresolved(self):
        self.write('assets/text.txt','fixture');self.write('ui/View.ts',"import '../assets/text.txt?raw';import '../assets/text.txt?url';import '../assets/text.txt?plugin';")
        g=self.ready();rs=self.records(g);self.assertEqual(len(rs),2);self.assertTrue(all(r['edge_kind']=='resource_input' for r in rs));self.assertEqual({r['specifier_suffix'] for r in rs},{'?url','?raw'});self.assertEqual(g['coverage'],'partial');self.assertIn('web_query_input_unverified',self.codes(g));self.assertIn('url_imports_unsupported',self.codes(g))

    def test_versioned_module_urls_retain_suffix_without_extension_guessing(self):
        self.write('lib/Store.js','export const x=1');self.write('lib/Other.ts','export const x=1')
        self.write('ui/View.js',"import '../lib/Store.js?v=stable#module';import '../lib/Other.js?v=stable';")
        g=self.ready();rs=self.records(g);self.assertEqual(len(rs),1);self.assertEqual(rs[0]['edge_kind'],'module_url_reference');self.assertEqual(rs[0]['resolver_kind'],'literal_module_url_input');self.assertEqual(rs[0]['specifier_suffix'],'?v=stable#module');self.assertEqual(rs[0]['import_specifier'],'../lib/Store.js?v=stable#module');self.assertIn('unresolved_relative_imports',self.codes(g));self.assertEqual(g['coverage'],'partial')
    def test_configuration_edit_restored_mtime_regroup_restart_and_old_evidence(self):
        config=self.config(baseUrl='.',paths={'@x':['lib/Store.ts']});self.write('lib/Store.ts','export const x=1');self.write('model/Other.ts','export const x=2');self.write('ui/View.ts',"import '@x';")
        first=self.ready();old=self.records(first);stamp=config.stat();self.config(baseUrl='.',paths={'@x':['model/Other.ts']});os.utime(config,ns=(stamp.st_atime_ns,stamp.st_mtime_ns))
        second=self.ready(first['revision']);self.assert_target(second,'model/Other.ts');self.assertEqual(old,self.records(first))
        area=self.create('Presentation');self.edit('assign',area_id=area,file_ids=[self.file_id('ui/View.ts')]);grouped=self.ready(second['revision']);self.assertEqual(grouped['index_state']['last_scan']['read_files'],0);self.assertEqual(grouped['edges'][0]['source_area_id'],area)
        self.restart();restored=self.ready();self.assertEqual(restored['revision'],grouped['revision']);self.assertTrue(restored['index_state']['recovered_from_disk'])
        config.unlink();removed=self.ready(restored['revision']);self.assertEqual(removed['edges'],[])
    def test_ignored_targets_symlink_configs_invalid_sources_and_external_urls(self):
        self.write('.gitignore','lib/Ignored.ts\n');self.write('lib/Ignored.ts','export const x=1');self.write('ui/View.ts',"import '../lib/Ignored.ts';import 'https://example.invalid/app.js';")
        self.write('ui/invalid.tsx',b"import '../lib/Ignored.ts';\xff");self.write('pages/index.html','<script src="/app.js"></script><img src="data:image/png;base64,AAAA">')
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertTrue({'unresolved_relative_imports','javascript_invalid_utf8','web_external_resources'}.issubset(self.codes(g)))
        self.write('ui/Alias.ts',"import '@x';");outside=self.root/'outside.json';outside.write_text('{"compilerOptions":{"paths":{"@x":["lib/Ignored.ts"]}}}');(self.repo/'tsconfig.json').symlink_to(outside)
        linked=self.ready(g['revision']);self.assertEqual(linked['edges'],[]);self.assertIn('web_configuration_unavailable',self.codes(linked))
    def test_syntax_errors_do_not_recover_ts_html_or_css_edges(self):
        self.write('lib/Store.ts','export const x=1');self.write('ui/bad.tsx',"import '../lib/Store.ts'; const x: = <div;")
        self.write('site.css','@import "lib/Store.ts"; body { color: ; broken???')
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('javascript_parse_errors',self.codes(g))
    def test_config_budgets_fail_without_execution_or_control_loss(self):
        sentinel=self.root/'executed';self.write('package.json',json.dumps({'scripts':{'prepare':f'touch "{sentinel}"'}}));self.write('ui/View.ts',"import '@x';")
        self.write('tsconfig.json','/*'+('x'*(64*1024))+'*/');g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('web_configuration_unavailable',self.codes(g));self.assertFalse(sentinel.exists());self.assertEqual(self.client.call('hello')['protocol_version'],1)
        self.config(paths={'@x':['lib/Store.ts']},moduleSuffixes=['.native','']);second=self.ready(g['revision']);self.assertEqual(second['edges'],[]);self.assertIn('web_configuration_unsupported',self.codes(second))

    def test_css_url_lexical_validation_preserves_real_locations_and_omits_decoys(self):
        self.write('assets/logo.svg','<svg/>')
        self.write('styles/site.css','/* url(../assets/decoy.svg) */\nbody { background: url(../assets/logo.svg); content: "url(../assets/decoy.svg)"; }')
        g=self.ready();self.assert_target(g,'assets/logo.svg');r=self.records(g)[0];self.assertEqual(r['source_location'],{'line':2,'column':24});self.assertEqual(r['import_specifier'],'../assets/logo.svg')
        self.write('styles/site.css','@media screen { @import "../assets/logo.svg"; }\nbody { background: url(var(--asset)); }')
        nested=self.ready(g['revision']);self.assertEqual(nested['edges'],[]);self.assertIn('css_import_unsupported',self.codes(nested));self.assertIn('css_computed_url_unsupported',self.codes(nested))

    def test_package_literal_targets_reject_url_decoys_and_root_escape(self):
        self.workspace();first=self.ready();self.assert_target(first,'packages/model/src/Store.ts')
        for target in ['./src/Store.ts?raw','../ui/src/View.ts','/absolute.ts','./src/Store.ts#name','./src/../src/Store.ts']:
            self.write('packages/model/package.json',json.dumps({'name':'@fixture/model','exports':target}));g=self.ready(first['revision']);self.assertEqual(g['edges'],[]);first=g
        self.write('packages/model/src/Self.ts',"import '#store';")
        self.write('packages/model/package.json','{"name":"@fixture/model","imports":{"#store":"./src/Store.ts?raw"}}')
        private=self.ready(first['revision']);self.assertEqual(private['edges'],[]);self.assertIn('web_package_exports_unsupported',self.codes(private))

    def test_default_configuration_collision_and_data_scripts_are_explicit(self):
        self.config(paths={'@x':['model/Store.ts']});self.config(path='jsconfig.json',paths={'@x':['model/Other.ts']});self.write('model/Store.ts','export const x=1');self.write('ui/View.ts',"import '@x';")
        self.write('pages/data.html','<script type="text/plain" src="../ui/View.ts"></script>')
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('web_configuration_ambiguous',self.codes(g));self.assertIn('html_script_type_unsupported',self.codes(g))

    def test_review_unsupported_configuration_never_selects_an_exact_decoy(self):
        self.config(moduleSuffixes=['.native',''])
        self.write('lib/Store.js','export const decoy=1');self.write('lib/Store.native.ts','export const actual=1')
        self.write('ui/View.ts',"import '../lib/Store.js';")
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('web_configuration_unsupported',self.codes(g))

    def test_review_literal_workspace_paths_do_not_include_descendant_packages(self):
        self.write('package.json',json.dumps({'workspaces':['packages/model']}))
        self.write('ui/package.json',json.dumps({'dependencies':{'hidden':'workspace:*'}}))
        self.write('ui/View.ts',"import 'hidden';")
        self.write('packages/model/package.json','{"name":"model"}')
        self.write('packages/model/nested/package.json','{"name":"hidden","exports":"./Store.ts"}')
        self.write('packages/model/nested/Store.ts','export const decoy=1')
        g=self.ready();self.assertEqual(g['edges'],[])
        self.write('package.json',json.dumps({'workspaces':['./packages/model/nested']}))
        literal=self.ready(g['revision']);self.assert_target(literal,'packages/model/nested/Store.ts')

    def test_review_package_types_versions_and_invalid_private_names_are_withheld(self):
        self.workspace(exports='./src/Store.ts')
        self.write('packages/model/src/Other.ts','export interface Model {}')
        self.write('packages/model/package.json',json.dumps({'name':'@fixture/model','types':'./src/Store.ts','typesVersions':{'*':{'*':['./src/Other.ts']}}}))
        self.write('packages/ui/src/View.ts',"import type {Model} from '@fixture/model';")
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('web_package_exports_unsupported',self.codes(g))
        self.write('packages/ui/src/View.ts',"import '#';import '#/store';")
        self.write('packages/ui/package.json','{"imports":{"#":"./src/Store.ts","#/store":"./src/Store.ts"}}')
        self.write('packages/ui/src/Store.ts','export const x=1')
        invalid=self.ready(g['revision']);self.assertEqual(invalid['edges'],[])

    def test_review_css_namespace_queries_and_late_imports_do_not_create_assets(self):
        self.write('assets/logo.svg','<svg/>');self.write('styles/base.css','body { color:red; }')
        self.write('styles/site.css','@namespace svg url(../assets/logo.svg);\n@supports (background: url(../assets/logo.svg)) { a {color:red;} }\na {color:red;}\n@import "base.css";')
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertEqual(g['coverage'],'partial')

    def test_review_undecodable_script_type_is_not_javascript(self):
        self.write('scripts/app.js','export const x=1')
        self.write('pages/index.html','<script type="&unknown;" src="../scripts/app.js"></script>')
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('html_script_type_unsupported',self.codes(g))
        self.write('pages/index.html','<script language="python" src="../scripts/app.js"></script>')
        legacy=self.ready(g['revision']);self.assertEqual(legacy['edges'],[]);self.assertIn('html_script_type_unsupported',self.codes(legacy))

    def test_review_package_js_entries_use_typescript_extension_priority(self):
        self.workspace(exports='./src/Store.js')
        self.write('packages/model/src/Store.js','export const decoy=1')
        g=self.ready();self.assert_target(g,'packages/model/src/Store.ts')
        self.write('packages/ui/package.json','{"imports":{"#store":"./src/Store.js"}}')
        self.write('packages/ui/src/Store.js','export const decoy=1');self.write('packages/ui/src/Store.ts','export const actual=1')
        self.write('packages/ui/src/View.ts',"import '#store';")
        private=self.ready(g['revision']);self.assert_target(private,'packages/ui/src/Store.ts')

    def test_review_jsx_priority_and_package_output_remapping_are_explicit(self):
        self.write('lib/View.jsx','export const x=<div/>;');self.write('lib/View.tsx','export const x=<div/>;')
        self.write('ui/App.ts',"import '../lib/View.jsx';")
        g=self.ready();self.assert_target(g,'lib/View.tsx')
        previous=g['revision']
        for option,value in [('moduleSuffixes',[]),('resolvePackageJsonImports',False),('noResolve','invalid')]:
            self.config(**{option:value});g=self.ready(previous);previous=g['revision'];self.assertEqual(g['edges'],[]);self.assertIn('web_configuration_unsupported',self.codes(g))
        self.config(rootDir='ui',outDir='lib')
        direct=self.ready(previous);self.assert_target(direct,'lib/View.tsx')
        self.write('package.json','{"name":"fixture","imports":{"#view":"./lib/View.jsx"}}')
        self.write('ui/App.ts',"import '#view';")
        remapped=self.ready(direct['revision']);self.assertEqual(remapped['edges'],[]);self.assertIn('web_configuration_unsupported',self.codes(remapped))

    def test_review_package_configuration_proof_and_legacy_mode_boundary(self):
        self.workspace(exports='./src/Store.js');self.write('packages/model/src/Store.js','export const decoy=1')
        (self.repo/'packages/ui/src/View.ts').unlink();self.write('packages/ui/src/View.js',"import '@fixture/model';")
        self.config(path='jsconfig.json',moduleResolution='bundler')
        g=self.ready();self.assert_target(g,'packages/model/src/Store.ts');self.assertIn(self.file_id('jsconfig.json'),self.records(g)[0]['configuration_file_ids'])
        self.config(path='jsconfig.json',moduleResolution='node10')
        legacy=self.ready(g['revision']);self.assertEqual(legacy['edges'],[]);self.assertIn('web_package_exports_unsupported',self.codes(legacy))

    def test_review_resource_url_segments_do_not_collapse_onto_files(self):
        self.write('assets/logo.svg','<svg/>');self.write('pages/ decoy.svg','<svg/>')
        self.write('pages/index.html','<img src="../assets/logo.svg/"><img src="../assets//logo.svg"><img src=" decoy.svg"><img src="../assets/logo.svg/.">')
        g=self.ready();self.assertEqual(g['edges'],[]);self.assertIn('url_imports_unsupported',self.codes(g))

if __name__=='__main__':unittest.main(verbosity=2)
