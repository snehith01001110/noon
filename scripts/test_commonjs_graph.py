#!/usr/bin/env python3
"""G10-D1 literal CommonJS inputs: isolated Git fixtures, no repository code runs."""
import json
import base64
import os
from pathlib import Path
import re
import time
import unittest
import test_runtime
import test_web_graph
import test_scope_coverage


class CommonJSGraphTests(unittest.TestCase):
    setUp = test_runtime.RuntimeTests.setUp
    tearDown = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git
    ready = test_web_graph.WebGraphTests.ready
    restart = test_web_graph.WebGraphTests.restart
    file_id = test_web_graph.WebGraphTests.file_id
    write = test_web_graph.WebGraphTests.write
    records = test_web_graph.WebGraphTests.records
    codes = test_web_graph.WebGraphTests.codes
    edit = test_web_graph.WebGraphTests.edit
    create = test_web_graph.WebGraphTests.create
    configuration = test_web_graph.WebGraphTests.configuration
    launch = test_runtime.RuntimeTests.launch
    state = test_runtime.RuntimeTests.state
    wait_state = test_runtime.RuntimeTests.wait_state
    output = test_runtime.RuntimeTests.output
    report = test_scope_coverage.ScopeCoverageTests.report
    language = test_scope_coverage.ScopeCoverageTests.language

    def graph(self, **extra):
        return self.client.call('project.graph', dict(id=self.project, schema_version=2, coverage_version=1, **extra))

    def assert_inputs(self, graph, pairs):
        actual = {(r['source_file_id'], r['target_file_id']) for r in self.records(graph)}
        self.assertEqual(actual, {(self.file_id(a), self.file_id(b)) for a, b in pairs})
        self.assertTrue(all(r['edge_kind'] == 'commonjs_require' for r in self.records(graph)))

    def test_literal_locations_destructuring_comments_and_exact_inputs(self):
        self.write('model/store.js', 'module.exports = {};')
        self.write('model/source.ts', 'export interface Store {}')
        self.write('ui/main.cjs', '// require("../model/decoy.js");\nconst text="require(\'../model/decoy.js\')";\nconst {Store} = require /* loader */ (/* input */ "../model/store.js");\nrequire("../model/source.ts");\n')
        graph = self.ready()
        self.assert_inputs(graph, [('ui/main.cjs', 'model/store.js'), ('ui/main.cjs', 'model/source.ts')])
        records = self.records(graph)
        self.assertEqual([r['source_location']['line'] for r in records], [3, 4])
        self.assertEqual(records[0]['source_location']['column'], 51)
        self.assertEqual({r['resolver_kind'] for r in records}, {'commonjs_relative_exact'})
        self.assertTrue(all('specifier_suffix' not in r and 'configuration_file_ids' not in r for r in records))
        coverage = self.report(graph)
        self.assertEqual(self.language(coverage, '.', 'javascript')['verified_reference_count'], 2)
        scope = self.language(coverage, '.', 'javascript')['supported_scope']
        self.assertIn('CommonJS inputs to exact local files', scope)
        self.assertIn('Other CommonJS forms', scope)

    def test_exact_files_never_use_extension_or_typescript_substitution(self):
        for path in ['lib/value.js', 'lib/value.ts', 'lib/value.json', 'lib/value.node', 'lib/data.json', 'lib/native.node', 'lib/explicit.cjs']:
            self.write(path, '{}')
        self.write('tsconfig.json', '{"compilerOptions":{"moduleSuffixes":[".native"]}}')
        self.write('ui/main.cjs', "require('../lib/value.js'); require('../lib/value'); require('../lib/data.json'); require('../lib/native.node'); require('../lib/explicit.cjs');")
        first = self.ready()
        self.assert_inputs(first, [('ui/main.cjs', 'lib/value.js'), ('ui/main.cjs', 'lib/data.json'), ('ui/main.cjs', 'lib/native.node'), ('ui/main.cjs', 'lib/explicit.cjs')])
        (self.repo/'lib/value.js').unlink()
        second = self.ready(first['revision'])
        self.assertNotIn(self.file_id('lib/value.json'), {r['target_file_id'] for r in self.records(second)})
        self.assertNotIn(self.file_id('lib/value.ts'), {r['target_file_id'] for r in self.records(second)})
        self.write('lib/value', 'exact extensionless input')
        exact = self.ready(second['revision'])
        r = next(r for r in self.records(exact) if r['import_specifier'] == '../lib/value')
        self.assertEqual(r['target_file_id'], self.file_id('lib/value'))
        self.assertEqual(r['resolver_kind'], 'commonjs_relative_exact')

    def test_bindings_aliases_reassignment_and_escaped_identifiers_withhold_file(self):
        self.write('lib/value.js', 'module.exports=1')
        cases = [
            "const require = loader;", "function f(require) {}", "const {require} = loader;",
            "const {x: require} = loader;", "const [require] = loader;", "class require {}",
            "try {} catch (require) {}", "require = loader;", "const alias = require;",
            "require.extensions['.js'] = loader;", "const requ\\u0069re = loader;",
            "global.require = loader;", "({require});", "function require() {}",
            "const {requ\\u0069re} = loader;", "arguments[1] = loader;",
            "({arguments}).arguments[1] = loader;",
        ]
        for i, fragment in enumerate(cases):
            self.write(f'ui/case{i}.cjs', "require('../lib/value.js');\n" + fragment)
        graph = self.ready()
        self.assertEqual(self.records(graph), [])
        count = next(d['count'] for d in graph['diagnostics'] if d['code'] == 'commonjs_binding_unsupported')
        self.assertEqual(count, len(cases))

    def test_nested_conditional_optional_computed_and_loader_helpers_are_omitted(self):
        self.write('lib/value.js', 'module.exports=1')
        cases = [
            "if (true) require('../lib/value.js');", "function f() { require('../lib/value.js'); }",
            "const f = () => require('../lib/value.js');", "true && require('../lib/value.js');",
            "const x = true ? require('../lib/value.js') : 0;", "try { require('../lib/value.js'); } catch {}",
            "require?.('../lib/value.js');", "require(`../lib/value.js`);", "require('../lib/' + 'value.js');",
            "require('../lib/value.js', {});", "const x = require('../lib/value.js').value;",
            "require.resolve('../lib/value.js');", "module.require('../lib/value.js');",
            "const x = (require('../lib/value.js'));", "for (;;) { require('../lib/value.js'); break; }",
        ]
        for i, fragment in enumerate(cases): self.write(f'ui/case{i}.cjs', fragment)
        graph = self.ready()
        self.assertEqual(self.records(graph), [])
        self.assertIn('commonjs_unsupported', self.codes(graph))

    def test_eval_with_and_module_syntax_make_loader_uncertain(self):
        self.write('lib/value.js', 'module.exports=1')
        for i, fragment in enumerate(["eval('require=loader')", "with (loader) {}", "export const x=1", "import '../lib/value.js';", "await something()", "console.log(import.meta)"]):
            self.write(f'ui/case{i}.js', "require('../lib/value.js');\n" + fragment)
        graph = self.ready()
        self.assertFalse(any(r['edge_kind'] == 'commonjs_require' for r in self.records(graph)))
        self.assertIn('commonjs_binding_unsupported', self.codes(graph))

    def test_nearest_package_type_and_cjs_override_retain_proof(self):
        self.write('package.json', '{"type":"module"}')
        config = self.write('ui/package.json', '{"type":"commonjs"}')
        self.write('lib/value.js', 'export const value=1')
        self.write('ui/main.js', "require('../lib/value.js');")
        self.write('ui/explicit.cjs', "require('../lib/value.js');")
        self.write('other/main.js', "require('../lib/value.js');")
        first = self.ready()
        self.assert_inputs(first, [('ui/main.js', 'lib/value.js'), ('ui/explicit.cjs', 'lib/value.js')])
        js = next(r for r in self.records(first) if r['source_file_id'] == self.file_id('ui/main.js'))
        self.assertEqual(js['configuration_file_ids'], [self.file_id('ui/package.json')])
        old = self.records(first)
        stamp = config.stat(); config.write_text('{"type":"module"}'); os.utime(config, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        second = self.ready(first['revision'])
        self.assert_inputs(second, [('ui/explicit.cjs', 'lib/value.js')])
        self.assertEqual(self.records(first), old)
        (self.repo/'ui/package.json').unlink()
        third = self.ready(second['revision'])
        self.assert_inputs(third, [('ui/explicit.cjs', 'lib/value.js')])

    def test_invalid_missing_and_symlink_manifest_behaviors(self):
        self.write('lib/value.js', 'module.exports=1')
        self.write('ui/main.js', "require('../lib/value.js');")
        first = self.ready(); self.assert_inputs(first, [('ui/main.js', 'lib/value.js')])
        previous = first['revision']
        for text in ['{broken', '{"type":42}', '{"type":"module","type":"commonjs"}', '{"type":"unknown"}']:
            self.write('ui/package.json', text)
            graph = self.ready(previous); previous = graph['revision']
            self.assertEqual(self.records(graph), [])
            self.assertTrue(self.codes(graph) & {'web_configuration_unavailable', 'commonjs_format_unsupported'})
        (self.repo/'ui/package.json').unlink()
        outside = self.root/'outside.json'; outside.write_text('{"type":"commonjs"}')
        (self.repo/'ui/package.json').symlink_to(outside)
        graph = self.ready(previous)
        self.assertEqual(self.records(graph), [])
        self.assertIn('web_configuration_unavailable', self.codes(graph))

    def test_nonregular_priority_ignored_outside_and_directory_targets(self):
        self.write('.gitignore', 'lib/ignored.js\n')
        self.write('lib/ignored.js', 'module.exports=1')
        outside = self.root/'outside.js'; outside.write_text('module.exports=1')
        self.write('lib/link.json', '{}'); (self.repo/'lib/link.js').symlink_to(outside)
        self.write('lib/folder/index.js', 'module.exports=1')
        self.write('lib/package/package.json', '{"main":"entry.js"}'); self.write('lib/package/entry.js', 'module.exports=1')
        self.write('ui/main.cjs', "require('../lib/link'); require('../lib/ignored.js'); require('../lib/folder'); require('../lib/package'); require('../../outside.js');")
        graph = self.ready(); self.assertEqual(self.records(graph), [])
        self.assertTrue({'commonjs_file_search_unsupported', 'commonjs_directory_unsupported', 'relative_import_outside_root'} <= self.codes(graph))
        self.write('ui/main.cjs', "require('../lib/link.js');")
        linked = self.ready(graph['revision']); self.assertEqual(self.records(linked), [])
        self.assertIn('nonregular_import_targets', self.codes(linked))

    def test_suffixes_are_literal_filenames_and_packages_remain_unsupported(self):
        self.write('lib/value.js', 'module.exports=1'); self.write('lib/value.js?raw', 'literal input')
        self.write('lib/value.js#mark', 'literal input')
        self.write('ui/main.cjs', "require('../lib/value.js?raw'); require('../lib/value.js#mark'); require('../lib/value.js?missing'); require('node:fs'); require('value'); require('#value');")
        graph = self.ready()
        self.assert_inputs(graph, [('ui/main.cjs', 'lib/value.js?raw'), ('ui/main.cjs', 'lib/value.js#mark')])
        self.assertTrue(all('specifier_suffix' not in r for r in self.records(graph)))
        self.assertIn('commonjs_package_unsupported', self.codes(graph))
        self.assertNotIn('web_query_input_unverified', self.codes(graph))

    def test_extension_search_does_not_bypass_ignored_higher_priority_input(self):
        self.write('.gitignore', 'lib/value.js\n')
        self.write('lib/value.js', 'module.exports=1'); self.write('lib/value.json', '{}')
        self.write('ui/main.cjs', "require('../lib/value');")
        graph = self.ready()
        self.assertEqual(self.records(graph), [])
        self.assertIn('commonjs_file_search_unsupported', self.codes(graph))

    def test_other_dialects_import_assignment_and_invalid_syntax_stay_withheld(self):
        self.write('lib/value.js', 'module.exports=1')
        for ext in ['mjs', 'jsx', 'ts', 'tsx', 'mts', 'cts']:
            self.write(f'ui/source.{ext}', "require('../lib/value.js');")
        self.write('ui/assignment.ts', "import value = require('../lib/value.js');")
        self.write('ui/broken.cjs', "require('../lib/value.js'); const =;")
        self.write('ui/invalid.cjs', b"require('../lib/value.js');\xff")
        graph = self.ready(); self.assertEqual(self.records(graph), [])
        self.assertTrue({'commonjs_format_unsupported', 'commonjs_unsupported', 'javascript_parse_errors', 'javascript_invalid_utf8'} <= self.codes(graph))

    def test_source_edit_rename_regroup_restart_and_immutable_evidence(self):
        source = self.write('ui/main.cjs', "require('../lib/one.js');")
        self.write('lib/one.js', 'module.exports=1'); self.write('lib/two.js', 'module.exports=2')
        first = self.ready(); old = self.records(first)
        stamp = source.stat(); source.write_text("require('../lib/two.js');"); os.utime(source, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        second = self.ready(first['revision']); self.assert_inputs(second, [('ui/main.cjs', 'lib/two.js')])
        self.assertEqual(self.records(first), old)
        area = self.create('Loader'); self.edit('assign', area_id=area, file_ids=[self.file_id('ui/main.cjs')])
        grouped = self.ready(second['revision']); self.assertEqual(grouped['index_state']['last_scan']['read_files'], 0)
        self.assertEqual(grouped['edges'][0]['source_area_id'], area)
        retained = self.records(grouped)
        self.restart(); restored = self.ready(); self.assertEqual(restored['revision'], grouped['revision'])
        self.assertTrue(restored['index_state']['recovered_from_disk'])
        (self.repo/'lib/two.js').rename(self.repo/'lib/renamed.js')
        missing = self.ready(restored['revision']); self.assertEqual(self.records(missing), [])
        self.assertEqual(self.records(grouped), retained)

    def test_actual_previous_runtime_cache_retains_pages_and_reparses_affected_source(self):
        previous = os.environ.get('ATLAS_PREVIOUS_COMMONJS_RUNTIME')
        if not previous: self.skipTest('Set ATLAS_PREVIOUS_COMMONJS_RUNTIME for the real parser-cache upgrade')
        self.client.close(); current = test_runtime.BINARY
        try:
            test_runtime.BINARY = Path(previous); test_runtime.as_archived_schema(self.directory); self.client = test_runtime.Client(self.directory)
        finally: test_runtime.BINARY = current
        self.write('ui/main.cjs', "require('../lib/value.js');")
        self.write('lib/value.js', 'export const x=1;')
        self.write('ui/es.mjs', "import '../lib/value.js';")
        first = self.ready(); old = self.records(first)
        self.assertEqual(len(old), 1); self.assertIn('commonjs_unsupported', self.codes(first))
        self.client.close(); self.client = test_runtime.Client(self.directory)
        # Address the prior generation before asking for a refreshed overview.
        self.assertEqual(self.records(first), old)
        upgraded = self.ready(first['revision'])
        self.assertTrue(upgraded['index_state']['recovered_from_disk'])
        self.assertEqual(upgraded['index_state']['last_scan']['read_files'], 1)
        self.assertEqual(upgraded['index_state']['last_scan']['reused_files'], upgraded['file_count'] - 1)
        self.assertEqual(len(self.records(upgraded)), 2)
        self.assertEqual(self.records(first), old)
        self.restart(); self.assertEqual(self.ready()['revision'], upgraded['revision'])

    def test_bounded_commonjs_scan_preserves_live_shell_control_and_attributed_limits(self):
        self.write('lib/value.js', 'module.exports=1')
        for n in range(80): self.write(f'ui/main{n:03}.cjs', "require('../lib/value.js');")
        self.write('ui/large.cjs', b' '*(1024*1024+1) + b"require('../lib/value.js');")
        graph = self.ready()
        self.assertEqual(len(self.records(graph)), 80)
        self.assertIn('javascript_file_budget', self.codes(graph))
        language = self.language(self.report(graph), '.', 'javascript')
        self.assertEqual(language['verified_reference_count'], 80)
        self.assertIn('javascript_file_budget', {d['code'] for d in language['diagnostics']})
        session, _ = self.launch('marker=commonjs-continuity; printf "ready:%s:%s\\n" "$$" "$marker"; while read -r reply; do printf "reply:%s:%s:%s\\n" "$$" "$marker" "$reply"; done')
        before = self.wait_state(session['id'], {'running'})
        deadline = time.monotonic() + 3
        marker = None
        while time.monotonic() < deadline:
            marker = re.search(rb'ready:(\d+):commonjs-continuity', self.output(session['id']))
            if marker: break
            time.sleep(.03)
        self.assertIsNotNone(marker); pid = int(marker[1])
        methods = [('project.graph', dict(id=self.project, schema_version=2, coverage_version=1, refresh=True)),
                   ('session.input', dict(id=session['id'], data=base64.b64encode(b'during-commonjs\n').decode()))]
        ids = []
        for method, params in methods:
            self.client.counter += 1; identity = str(self.client.counter); ids.append(identity)
            self.client.process.stdin.write(json.dumps(dict(version=1, id=identity, method=method, params=params)).encode()+b'\n')
        self.client.process.stdin.flush(); replies = {}
        for _ in methods:
            response = self.client.messages.get(timeout=12)
            self.assertNotIn('error', response); replies[response['id']] = response['result']
        self.assertEqual(set(replies), set(ids))
        self.assertEqual(self.records(replies[ids[0]]), self.records(graph))
        expected = f'reply:{pid}:commonjs-continuity:during-commonjs'.encode()
        deadline = time.monotonic()+3
        while time.monotonic() < deadline and expected not in self.output(session['id']): time.sleep(.03)
        self.assertIn(expected, self.output(session['id'])); os.kill(pid, 0)
        after = self.state(session['id'])
        for key in ['id', 'workspace', 'branch', 'base_commit', 'state']: self.assertEqual(before[key], after[key])

    def test_review_identical_mjs_then_cjs_contents_do_not_share_format_omissions(self):
        self.write('lib/value.js', 'export const value=1;')
        body = "const value = require('../lib/value.js');"
        self.write('ui/first.mjs', body)
        first = self.ready(); self.assertEqual(self.records(first), [])
        self.assertIn('commonjs_format_unsupported', self.codes(first))
        self.write('ui/second.cjs', body)
        second = self.ready(first['revision'])
        self.assert_inputs(second, [('ui/second.cjs', 'lib/value.js')])
        self.assertIn('commonjs_format_unsupported', self.codes(second))
        self.restart(); restored = self.ready()
        self.assertEqual(restored['revision'], second['revision'])
        self.assert_inputs(restored, [('ui/second.cjs', 'lib/value.js')])

    def test_review_identical_contents_keep_source_formats_in_both_scan_orders(self):
        self.write('lib/value.js', 'export const value=1;')
        body = "require('../lib/value.js');"
        self.write('a/source.cjs', body)
        first = self.ready(); self.assert_inputs(first, [('a/source.cjs', 'lib/value.js')])
        for ext in ['mjs', 'jsx', 'ts', 'tsx', 'mts', 'cts']: self.write(f'z/source.{ext}', body)
        second = self.ready(first['revision'])
        self.assert_inputs(second, [('a/source.cjs', 'lib/value.js')])
        self.assertEqual(next(d['count'] for d in second['diagnostics'] if d['code']=='commonjs_format_unsupported'), 6)
        # New bytes miss every retained extraction and in-memory content cache;
        # put the unsupported format before the eligible file in this cold scan.
        self.write('a/source.mjs', body+'\n')
        (self.repo/'a/source.cjs').unlink()
        self.write('z/source.cjs', body+'\n')
        cold = self.ready(second['revision'])
        self.assert_inputs(cold, [('z/source.cjs', 'lib/value.js')])

    def test_review_actual_d1_cache_reparses_format_contaminated_extractions(self):
        previous = os.environ.get('ATLAS_PREVIOUS_COMMONJS_REVIEW_RUNTIME')
        if not previous: self.skipTest('Set ATLAS_PREVIOUS_COMMONJS_REVIEW_RUNTIME for the D1 review cache upgrade')
        self.client.close(); current = test_runtime.BINARY
        try:
            test_runtime.BINARY = Path(previous); test_runtime.as_archived_schema(self.directory); self.client = test_runtime.Client(self.directory)
        finally: test_runtime.BINARY = current
        self.write('lib/value.js', 'export const value=1;')
        body = "require('../lib/value.js');"
        self.write('ui/first.mjs', body)
        initial = self.ready()
        self.write('ui/second.cjs', body)
        broken = self.ready(initial['revision']); self.assertEqual(self.records(broken), [])
        area = next(a['id'] for a in broken['areas'] if a['name']=='ui')
        args = dict(id=self.project, schema_version=2, revision=broken['revision'], area_id=area)
        old_files = self.client.call('project.graph.files', args)
        self.client.close(); self.client = test_runtime.Client(self.directory)
        self.assertEqual(self.client.call('project.graph.files', args), old_files)
        repaired = self.ready(broken['revision'])
        self.assertTrue(repaired['index_state']['recovered_from_disk'])
        self.assertEqual(repaired['index_state']['last_scan']['read_files'], 2)
        self.assertEqual(repaired['index_state']['last_scan']['reused_files'], repaired['file_count']-2)
        self.assert_inputs(repaired, [('ui/second.cjs', 'lib/value.js')])
        self.assertIn('CommonJS inputs to exact local files',
                      self.language(self.report(repaired), '.', 'javascript')['supported_scope'])
        self.assertEqual(self.client.call('project.graph.files', args), old_files)


if __name__ == '__main__': unittest.main(verbosity=2)
