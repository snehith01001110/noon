#!/usr/bin/env python3
"""G06 static JavaScript fixtures: disposable repos/data, no project code execution."""
import json
import os
import unittest
import test_runtime


class JavaScriptGraphTests(unittest.TestCase):
    setUp = test_runtime.RuntimeTests.setUp
    tearDown = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git

    def write(self, path, content):
        file = self.repo/path; file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(content if isinstance(content, bytes) else content.encode())
        return file

    def graph(self): return self.client.call('project.graph', {'id':self.project})
    def evidence(self, graph, edge, **extra):
        return self.client.call('project.graph.evidence', dict(id=self.project, revision=graph['revision'], edge_id=edge['id'], **extra))
    def diagnostics(self, graph): return {d['code']:d['count'] for d in graph['diagnostics']}

    def test_directory_and_url_normalization_cannot_resolve_decoy_files(self):
        self.write('src/lib/real.js', 'export const x = 1;')
        self.write('src/lib/real.js ', 'export const decoy = 1;')
        self.write('src/lib/re\nal.js', 'export const decoy = 1;')
        self.write('src/client/app.js', "import '../lib/real.js/.';\nimport '../lib/real.js/child/..';\nimport '../lib/real.js ';\nimport '../lib/re\\nal.js';")
        graph = self.graph()
        self.assertEqual(graph['edges'], [])
        self.assertEqual(graph['coverage'], 'partial')
        self.assertIn('unresolved_relative_imports', self.diagnostics(graph))
        self.assertIn('url_imports_unsupported', self.diagnostics(graph))

    def test_nested_module_declarations_do_not_contribute_import_edges(self):
        self.write('src/lib/real.js', 'export const x = 1;')
        self.write('src/client/app.js', "import '../lib/real.js'; function invalid() { import '../lib/real.js'; }")
        graph = self.graph()
        self.assertEqual(graph['edges'], [])
        self.assertEqual(graph['coverage'], 'partial')
        self.assertIn('javascript_parse_errors', self.diagnostics(graph))
        self.write('src/client/app.js', "if (true) { export * from '../lib/real.js'; }")
        self.assertEqual(self.graph()['edges'], [])

    def test_source_locations_count_javascript_line_terminators(self):
        self.write('src/lib/real.js', 'export const x = 1;')
        self.write('src/client/app.js', "// first\rimport '../lib/real.js';\r\nimport '../lib/real.js';\u2028import '../lib/real.js';\u2029/* é */ import '../lib/real.js';")
        graph = self.graph(); edge = graph['edges'][0]
        locations = [item['source_location'] for item in self.evidence(graph, edge)['evidence']]
        self.assertEqual([p['line'] for p in locations], [2,3,4,5])
        self.assertEqual([p['column'] for p in locations], [8,8,8,17])

    def test_static_import_reexport_aggregation_cycles_direction_and_read_only_scan(self):
        self.write('src/client/app.mjs', "import {x} from '../lib/util.cjs';\nimport '../lib/util.cjs';\nexport {x} from '../lib/util.cjs';\n")
        self.write('src/lib/util.cjs', "import '../client/app.mjs';\nexport const x = 1;\n")
        sentinel = self.root/'executed'
        self.write('package.json', json.dumps({'scripts':{'prepare':f'touch "{sentinel}"'}}))
        index = (self.repo/'.git/index').read_bytes()
        before = {p.relative_to(self.repo):p.read_bytes() for p in self.repo.rglob('*') if p.is_file() and '.git' not in p.parts}
        status = self.git('status','--porcelain')
        graph = self.graph()
        self.assertEqual(graph['coverage'], 'complete_for_supported_scope')
        self.assertEqual(graph['diagnostics'], [])
        self.assertEqual(len(graph['edges']), 2)
        areas = {a['id']:a['name'] for a in graph['areas']}
        forward = next(e for e in graph['edges'] if areas[e['source_area_id']] == 'src/client')
        self.assertEqual(areas[forward['target_area_id']], 'src/lib')
        self.assertEqual(forward['kind'], 'import'); self.assertEqual(forward['evidence_count'], 3)
        evidence = self.evidence(graph, forward)['evidence']
        self.assertEqual([e['source_location']['line'] for e in evidence], [1,2,3])
        self.assertEqual(len({e['id'] for e in evidence}), 3)
        self.assertEqual(evidence[:3], forward['evidence_sample'])
        self.assertTrue(all(e['source_file_id'].startswith('file:'+self.project+':') and e['resolver_kind'] == 'relative_explicit' for e in evidence))
        self.assertEqual(index, (self.repo/'.git/index').read_bytes())
        self.assertEqual(status, self.git('status','--porcelain'))
        self.assertTrue(all((self.repo/p).read_bytes() == content for p,content in before.items()))
        self.assertFalse(sentinel.exists())
        self.assertEqual(graph['revision'], self.graph()['revision'])

    def test_comments_strings_templates_regex_and_local_exports_do_not_invent_edges(self):
        self.write('src/client/app.js', """// import '../lib/real.js';
/* export * from '../lib/real.js'; */
const s = "import '../lib/real.js'";
const t = `export * from '../lib/real.js'`;
const r = /import '..\\/lib\\/real.js'/;
export const x = 1;
""")
        self.write('src/lib/real.js', 'export const value = 1;')
        graph = self.graph()
        self.assertEqual(graph['coverage'], 'complete_for_supported_scope')
        self.assertEqual(graph['edges'], [])
        self.assertEqual(graph['diagnostics'], [])

    def test_parse_errors_invalid_utf8_withhold_recovery_and_jsx_keeps_imports(self):
        self.write('src/client/bad.js', "import '../lib/real.js'; const = ;")
        self.write('src/client/binary.js', b"import '../lib/real.js';\xff")
        self.write('src/client/jsx.js', "import '../lib/real.js'; const x = <View/>;")
        self.write('src/client/good.js', "import '../lib/real.js';")
        self.write('src/lib/real.js', 'export const x = 1;')
        graph = self.graph(); diagnostics = self.diagnostics(graph)
        self.assertEqual(graph['coverage'], 'partial')
        for code in ['javascript_parse_errors','javascript_invalid_utf8']: self.assertIn(code, diagnostics)
        self.assertEqual(len(graph['edges']), 1)
        self.assertEqual(graph['edges'][0]['evidence_count'], 2)

    def test_unresolved_computed_ignored_and_unsupported_references_remain_explicit(self):
        self.write('.gitignore', 'src/lib/ignored.js\n')
        self.write('src/client/app.js', """import '../lib/exact.js';
import '../lib/exact';
import '../lib/folder';
import '../lib/ignored.js';
import 'some-package';
import '../../../../outside.js';
import '../lib/exact.js?raw';
import '../lib/exact.js/';
import('../lib/exact.js');
const path = '../lib/exact.js'; import(path);
require('../lib/exact.js'); module.exports = {};
""")
        self.write('src/lib/exact.js', 'export const x = 1;')
        self.write('src/lib/folder/index.js', 'export const x = 1;')
        self.write('src/lib/ignored.js', 'export const x = 1;')
        self.write('src/client/alias.ts', "import '../lib/exact.js';")
        self.write('src/client/unsupported.go', 'package fixture')
        graph = self.graph(); diagnostics = self.diagnostics(graph)
        self.assertEqual(graph['coverage'], 'partial')
        for code in ['unresolved_relative_imports','unresolved_bare_imports','relative_import_outside_root','web_query_input_unverified','dynamic_imports_unsupported','commonjs_unsupported','go_module_unavailable']: self.assertIn(code, diagnostics)
        self.assertEqual(diagnostics['dynamic_imports_unsupported'], 2)
        self.assertEqual(sum(e['evidence_count'] for e in graph['edges']), 3)
        self.assertEqual(len(graph['edges']), 2)
        suffix=next(e for e in graph['edges'] if e['kind']=='resource_input')
        self.assertEqual(self.evidence(graph,suffix)['evidence'][0]['specifier_suffix'],'?raw')

    def test_symlink_sources_and_targets_are_not_parsed_or_followed(self):
        outside = self.root/'outside'; outside.mkdir()
        (outside/'secret.js').write_text("import '../../src/lib/real.js';")
        self.write('src/client/app.js', "import '../lib/link.js'; import '../escape/secret.js';")
        self.write('src/lib/real.js', 'export const x = 1;')
        (self.repo/'src/lib/link.js').symlink_to(outside/'secret.js')
        (self.repo/'src/client/linked.js').symlink_to(outside/'secret.js')
        (self.repo/'src/escape').symlink_to(outside)
        graph = self.graph(); diagnostics = self.diagnostics(graph)
        self.assertEqual(graph['edges'], [])
        self.assertEqual(graph['coverage'], 'partial')
        self.assertIn('javascript_nonregular_files', diagnostics)
        self.assertIn('nonregular_import_targets', diagnostics)
        self.assertIn('unresolved_relative_imports', diagnostics)
        (outside/'secret.js').write_text("import 'different';")
        self.assertEqual(graph['revision'], self.graph()['revision'])

    def test_cached_parse_rebuilds_after_membership_content_move_and_branch_changes(self):
        app = self.write('src/client/app.js', "import '../lib/a.js';\nimport '../lib/a.js';")
        absent = self.graph(); self.assertEqual(absent['edges'], [])
        target = self.write('src/lib/a.js', 'export const x = 1;')
        first = self.graph(); edge = first['edges'][0]
        self.assertEqual(edge['evidence_count'], 2)
        cursor = self.evidence(first, edge, limit=1)['next_cursor']
        target.write_text('export const x = 2;')
        changed = self.graph(); self.assertNotEqual(first['revision'], changed['revision'])
        self.assertEqual(edge['id'], changed['edges'][0]['id'])
        self.assertEqual(edge['evidence_sample'], changed['edges'][0]['evidence_sample'])
        self.assertIn('Stale graph revision', self.client.call('project.graph.evidence', dict(id=self.project,revision=first['revision'],edge_id=edge['id'],cursor=cursor), error=True))
        self.git('add','.'); self.git('commit','-qm','first dependency')
        on_main = self.graph()
        self.git('checkout','-qb','moved')
        target.rename(target.with_name('b.js'))
        app.write_text("export * from '../lib/b.js';")
        self.git('add','.'); self.git('commit','-qm','moved dependency')
        moved = self.graph(); self.assertNotEqual(on_main['revision'], moved['revision'])
        self.assertEqual(moved['edges'][0]['evidence_count'], 1)
        self.assertEqual(moved['edges'][0]['evidence_sample'][0]['import_specifier'], '../lib/b.js')
        self.git('checkout','-q','main')
        restored = self.graph(); self.assertEqual(on_main['revision'], restored['revision'])
        self.assertEqual(on_main['edges'], restored['edges'])
        target.unlink(); deleted = self.graph(); self.assertEqual(deleted['edges'], [])
        self.assertIn('unresolved_relative_imports', self.diagnostics(deleted))

    def test_file_and_total_source_budgets_keep_inventory_with_partial_diagnostics(self):
        self.write('src/client/large.js', b'//' + b'x'*(1024*1024))
        graph = self.graph()
        self.assertEqual(graph['coverage'], 'partial')
        self.assertIn('javascript_file_budget', self.diagnostics(graph))
        (self.repo/'src/client/large.js').unlink()
        content = b'//' + b'x'*(1024*1024-3) + b'\n'
        for n in range(33): self.write(f'src/client/{n:02}.js', content)
        graph = self.graph()
        self.assertEqual(graph['coverage'], 'partial')
        self.assertEqual(self.diagnostics(graph)['javascript_scan_budget'], 1)
        self.assertEqual(graph['file_count'], 34)
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)

    @test_runtime.left_to_the_mac("50,000 records must be read inside Noon's own 3 s limit")
    def test_record_budget_is_partial_and_retained_evidence_is_consistent(self):
        self.write('src/lib/target.js', 'export const x = 1;')
        for n in range(11): self.write(f'src/client/{n:02}.js', "import '../lib/target.js';\n"*5000)
        graph = self.graph()
        self.assertEqual(graph['coverage'], 'partial')
        self.assertEqual(self.diagnostics(graph)['dependency_record_budget'], 5000)
        self.assertEqual(len(graph['edges']), 1)
        self.assertEqual(graph['edges'][0]['evidence_count'], 50000)
        page = self.evidence(graph, graph['edges'][0])
        self.assertEqual(page['total_count'], 50000)
        self.assertEqual(page['evidence'][:3], graph['edges'][0]['evidence_sample'])

    def test_overview_dependency_budget_is_partial_with_no_inventory_loss(self):
        for n in range(70): self.write(f'src/target{n:02}/file.js', 'export const x = 1;')
        imports = ''.join(f"import '../target{n:02}/file.js';\n" for n in range(70))
        for n in range(70): self.write(f'src/source{n:02}/file.js', imports)
        graph = self.graph()
        self.assertEqual(graph['coverage'], 'partial')
        self.assertIn('dependency_overview_budget', self.diagnostics(graph))
        self.assertEqual(graph['file_count'], 141)
        self.assertEqual(len(graph['areas']), 141)
        self.assertLessEqual(len(json.dumps(graph,separators=(',',':')).encode()), 1024*1024)
        self.assertEqual(len(graph['edges'])+self.diagnostics(graph)['dependency_overview_budget'], 4900)
        page = self.evidence(graph, graph['edges'][0])
        self.assertEqual(page['total_count'], graph['edges'][0]['evidence_count'])

    def test_evidence_memory_budget_is_partial_and_retained_pages_are_consistent(self):
        relative = '/'.join(str(n)+'x'*150 for n in range(4))+'/target.js'
        self.write('src/lib/'+relative, 'export const x = 1;')
        imports = ('import '+json.dumps('../lib/'+relative)+';\n')*1300
        for n in range(16): self.write(f'src/client/a-{n:02}.js', imports)
        # 20,800 references on a debug runtime take 9-10 s of the default 12 s (it
        # timed out on a machine waking from sleep): its own wait.
        graph = self.client.call('project.graph', {'id': self.project}, timeout=40); diagnostics = self.diagnostics(graph)
        self.assertEqual(graph['coverage'], 'partial')
        self.assertGreater(diagnostics.get('dependency_evidence_budget', 0), 0)
        # Both bounds account for one omitted reference. Resolution can reach
        # its independent deadline after evidence storage already reaches32MiB.
        # Reject parse/unresolved/other omissions rather than hide lost inputs.
        self.assertLessEqual(set(diagnostics), {'dependency_evidence_budget', 'web_resolution_budget'})
        self.assertEqual(len(graph['edges']), 1)
        edge = graph['edges'][0]
        self.assertEqual(edge['evidence_count']+diagnostics['dependency_evidence_budget']
                         +diagnostics.get('web_resolution_budget', 0), 16*1300)
        page = self.evidence(graph, edge)
        self.assertEqual(page['total_count'], edge['evidence_count'])
        self.assertEqual(page['evidence'][:3], edge['evidence_sample'])
        self.assertLessEqual(len(json.dumps(page,separators=(',',':')).encode()), 256*1024)
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)

    def test_evidence_pages_respect_byte_limit_cursor_bindings_and_decoded_strings(self):
        relative = '/'.join(str(n)+'x'*150 for n in range(4))+'/file.js'
        self.write('src/lib/'+relative, 'export const x = 1;')
        specifier = '../lib/'+relative
        self.write('src/client/app.js', ('import '+json.dumps(specifier)+';\n')*205)
        graph = self.graph(); edge = graph['edges'][0]
        first = self.evidence(graph, edge)
        self.assertLess(len(first['evidence']), 200)
        evidence = first['evidence']; cursor = first['next_cursor']
        while cursor:
            page = self.evidence(graph, edge, cursor=cursor)
            self.assertLessEqual(len(json.dumps(page,separators=(',',':')).encode()), 256*1024)
            evidence += page['evidence']; cursor = page['next_cursor']
        self.assertEqual(len(evidence), 205)
        self.assertEqual(len({e['id'] for e in evidence}), 205)
        self.assertIn('cursor belongs', self.client.call('project.graph.files', dict(id=self.project,revision=graph['revision'],area_id=edge['source_area_id'],cursor=first['next_cursor']), error=True))
        self.write('src/client/app.js', r"import '../lib/\x78\u002e\u{6a}s';")
        self.write('src/lib/x.js', 'export const x = 1;')
        decoded = self.graph(); self.assertEqual(decoded['edges'][0]['evidence_sample'][0]['import_specifier'], '../lib/x.js')
        os.utime(self.repo/'src/lib/x.js', ns=(1234567890000000000,1234567890000000000))
        self.assertEqual(decoded['revision'], self.graph()['revision'])
        self.write('src/lib/x\u2028.js', 'export const decoy = 1;')
        self.write('src/client/app.js', "import '../lib/x\\\u2028.js';")
        continuation = self.graph()
        self.assertEqual(continuation['edges'][0]['evidence_sample'][0]['import_specifier'], '../lib/x.js')
        self.write('src/lib/😀.js', 'export const x = 1;')
        self.write('src/client/app.js', r"import '../lib/\uD83D\uDE00.js';")
        unicode = self.graph()
        self.assertEqual(unicode['edges'][0]['evidence_sample'][0]['import_specifier'], '../lib/😀.js')


if __name__ == '__main__': unittest.main(verbosity=2)
