#!/usr/bin/env python3
"""G10-D1 literal CommonJS inputs: isolated Git fixtures, no repository code runs."""
import os
import unittest

from resolver_harness import ResolverCase


class CommonJSResolverTests(ResolverCase):
    def assert_inputs(self, graph, pairs):
        actual = {(r['source_file_id'], r['target_file_id']) for r in self.records(graph)}
        self.assertEqual(actual, {(self.file_id(a), self.file_id(b)) for a, b in pairs})
        self.assertTrue(all(r['edge_kind'] == 'commonjs_require' for r in self.records(graph)))

    def test_literal_locations_destructuring_comments_and_exact_inputs(self):
        self.write('model/store.js', 'module.exports = {};')
        self.write('model/source.ts', 'export interface Store {}')
        self.write('ui/main.cjs', '// require("../model/decoy.js");\nconst text="require(\'../model/decoy.js\')";\nconst {Store} = require /* loader */ (/* input */ "../model/store.js");\nrequire("../model/source.ts");\n')
        graph = self.resolve()
        self.assert_inputs(graph, [('ui/main.cjs', 'model/store.js'), ('ui/main.cjs', 'model/source.ts')])
        records = self.records(graph)
        self.assertEqual([r['source_location']['line'] for r in records], [3, 4])
        self.assertEqual(records[0]['source_location']['column'], 51)
        self.assertEqual({r['resolver_kind'] for r in records}, {'commonjs_relative_exact'})
        self.assertTrue(all('specifier_suffix' not in r and 'configuration_file_ids' not in r for r in records))

    def test_exact_files_never_use_extension_or_typescript_substitution(self):
        for path in ['lib/value.js', 'lib/value.ts', 'lib/value.json', 'lib/value.node', 'lib/data.json', 'lib/native.node', 'lib/explicit.cjs']:
            self.write(path, '{}')
        self.write('tsconfig.json', '{"compilerOptions":{"moduleSuffixes":[".native"]}}')
        self.write('ui/main.cjs', "require('../lib/value.js'); require('../lib/value'); require('../lib/data.json'); require('../lib/native.node'); require('../lib/explicit.cjs');")
        first = self.resolve()
        self.assert_inputs(first, [('ui/main.cjs', 'lib/value.js'), ('ui/main.cjs', 'lib/data.json'), ('ui/main.cjs', 'lib/native.node'), ('ui/main.cjs', 'lib/explicit.cjs')])
        (self.repo/'lib/value.js').unlink()
        second = self.resolve()
        self.assertNotIn(self.file_id('lib/value.json'), {r['target_file_id'] for r in self.records(second)})
        self.assertNotIn(self.file_id('lib/value.ts'), {r['target_file_id'] for r in self.records(second)})
        self.write('lib/value', 'exact extensionless input')
        exact = self.resolve()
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
        graph = self.resolve()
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
        graph = self.resolve()
        self.assertEqual(self.records(graph), [])
        self.assertIn('commonjs_unsupported', self.codes(graph))

    def test_eval_with_and_module_syntax_make_loader_uncertain(self):
        self.write('lib/value.js', 'module.exports=1')
        for i, fragment in enumerate(["eval('require=loader')", "with (loader) {}", "export const x=1", "import '../lib/value.js';", "await something()", "console.log(import.meta)"]):
            self.write(f'ui/case{i}.js', "require('../lib/value.js');\n" + fragment)
        graph = self.resolve()
        self.assertFalse(any(r['edge_kind'] == 'commonjs_require' for r in self.records(graph)))
        self.assertIn('commonjs_binding_unsupported', self.codes(graph))

    def test_nearest_package_type_and_cjs_override_retain_proof(self):
        self.write('package.json', '{"type":"module"}')
        config = self.write('ui/package.json', '{"type":"commonjs"}')
        self.write('lib/value.js', 'export const value=1')
        self.write('ui/main.js', "require('../lib/value.js');")
        self.write('ui/explicit.cjs', "require('../lib/value.js');")
        self.write('other/main.js', "require('../lib/value.js');")
        first = self.resolve()
        self.assert_inputs(first, [('ui/main.js', 'lib/value.js'), ('ui/explicit.cjs', 'lib/value.js')])
        js = next(r for r in self.records(first) if r['source_file_id'] == self.file_id('ui/main.js'))
        self.assertEqual(js['configuration_file_ids'], [self.file_id('ui/package.json')])
        old = self.records(first)
        stamp = config.stat(); config.write_text('{"type":"module"}'); os.utime(config, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        second = self.resolve()
        self.assert_inputs(second, [('ui/explicit.cjs', 'lib/value.js')])
        self.assertEqual(self.records(first), old)
        (self.repo/'ui/package.json').unlink()
        third = self.resolve()
        self.assert_inputs(third, [('ui/explicit.cjs', 'lib/value.js')])

    def test_invalid_missing_and_symlink_manifest_behaviors(self):
        self.write('lib/value.js', 'module.exports=1')
        self.write('ui/main.js', "require('../lib/value.js');")
        first = self.resolve(); self.assert_inputs(first, [('ui/main.js', 'lib/value.js')])

        for text in ['{broken', '{"type":42}', '{"type":"module","type":"commonjs"}', '{"type":"unknown"}']:
            self.write('ui/package.json', text)
            graph = self.resolve()
            self.assertEqual(self.records(graph), [])
            self.assertTrue(self.codes(graph) & {'web_configuration_unavailable', 'commonjs_format_unsupported'})
        (self.repo/'ui/package.json').unlink()
        outside = self.root/'outside.json'; outside.write_text('{"type":"commonjs"}')
        (self.repo/'ui/package.json').symlink_to(outside)
        graph = self.resolve()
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
        graph = self.resolve(); self.assertEqual(self.records(graph), [])
        self.assertTrue({'commonjs_file_search_unsupported', 'commonjs_directory_unsupported', 'relative_import_outside_root'} <= self.codes(graph))
        self.write('ui/main.cjs', "require('../lib/link.js');")
        linked = self.resolve(); self.assertEqual(self.records(linked), [])
        self.assertIn('nonregular_import_targets', self.codes(linked))

    def test_suffixes_are_literal_filenames_and_packages_remain_unsupported(self):
        self.write('lib/value.js', 'module.exports=1'); self.write('lib/value.js?raw', 'literal input')
        self.write('lib/value.js#mark', 'literal input')
        self.write('ui/main.cjs', "require('../lib/value.js?raw'); require('../lib/value.js#mark'); require('../lib/value.js?missing'); require('node:fs'); require('value'); require('#value');")
        graph = self.resolve()
        self.assert_inputs(graph, [('ui/main.cjs', 'lib/value.js?raw'), ('ui/main.cjs', 'lib/value.js#mark')])
        self.assertTrue(all('specifier_suffix' not in r for r in self.records(graph)))
        self.assertIn('commonjs_package_unsupported', self.codes(graph))
        self.assertNotIn('web_query_input_unverified', self.codes(graph))

    def test_extension_search_does_not_bypass_ignored_higher_priority_input(self):
        self.write('.gitignore', 'lib/value.js\n')
        self.write('lib/value.js', 'module.exports=1'); self.write('lib/value.json', '{}')
        self.write('ui/main.cjs', "require('../lib/value');")
        graph = self.resolve()
        self.assertEqual(self.records(graph), [])
        self.assertIn('commonjs_file_search_unsupported', self.codes(graph))

    def test_other_dialects_import_assignment_and_invalid_syntax_stay_withheld(self):
        self.write('lib/value.js', 'module.exports=1')
        for ext in ['mjs', 'jsx', 'ts', 'tsx', 'mts', 'cts']:
            self.write(f'ui/source.{ext}', "require('../lib/value.js');")
        self.write('ui/assignment.ts', "import value = require('../lib/value.js');")
        self.write('ui/broken.cjs', "require('../lib/value.js'); const =;")
        self.write('ui/invalid.cjs', b"require('../lib/value.js');\xff")
        graph = self.resolve(); self.assertEqual(self.records(graph), [])
        self.assertTrue({'commonjs_format_unsupported', 'commonjs_unsupported', 'javascript_parse_errors', 'javascript_invalid_utf8'} <= self.codes(graph))

    def test_a_file_past_the_size_limit_is_left_out_and_said(self):
        self.write('lib/value.js', 'module.exports=1')
        for n in range(80): self.write(f'ui/main{n:03}.cjs', "require('../lib/value.js');")
        self.write('ui/large.cjs', b' '*(1024*1024+1) + b"require('../lib/value.js');")
        graph = self.resolve()
        self.assertEqual(len(self.records(graph)), 80)
        self.assertIn('javascript_file_budget', self.codes(graph))

    def test_review_identical_mjs_then_cjs_contents_do_not_share_format_omissions(self):
        self.write('lib/value.js', 'export const value=1;')
        body = "const value = require('../lib/value.js');"
        self.write('ui/first.mjs', body)
        first = self.resolve(); self.assertEqual(self.records(first), [])
        self.assertIn('commonjs_format_unsupported', self.codes(first))
        self.write('ui/second.cjs', body)
        second = self.resolve()
        self.assert_inputs(second, [('ui/second.cjs', 'lib/value.js')])
        self.assertIn('commonjs_format_unsupported', self.codes(second))

    def test_review_identical_contents_keep_source_formats_in_both_scan_orders(self):
        self.write('lib/value.js', 'export const value=1;')
        body = "require('../lib/value.js');"
        self.write('a/source.cjs', body)
        first = self.resolve(); self.assert_inputs(first, [('a/source.cjs', 'lib/value.js')])
        for ext in ['mjs', 'jsx', 'ts', 'tsx', 'mts', 'cts']: self.write(f'z/source.{ext}', body)
        second = self.resolve()
        self.assert_inputs(second, [('a/source.cjs', 'lib/value.js')])
        self.assertEqual(next(d['count'] for d in second['diagnostics'] if d['code']=='commonjs_format_unsupported'), 6)
        # New bytes miss every retained extraction and in-memory content cache;
        # put the unsupported format before the eligible file in this cold scan.
        self.write('a/source.mjs', body+'\n')
        (self.repo/'a/source.cjs').unlink()
        self.write('z/source.cjs', body+'\n')
        cold = self.resolve()
        self.assert_inputs(cold, [('z/source.cjs', 'lib/value.js')])

if __name__ == '__main__': unittest.main(verbosity=2)
