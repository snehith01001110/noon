#!/usr/bin/env python3
"""The import resolvers across synthetic repositories; no repository code runs. What each
must find is declared in repository_corpus.py, never updated from output."""
import base64
from collections import Counter
import unittest

import repository_corpus as corpus
from resolver_harness import ResolverCase


def path_of(identity):
    token = identity.split(':', 2)[2]
    return base64.urlsafe_b64decode(token + '=' * (-len(token) % 4)).decode()


class ResolverCorpusTests(ResolverCase):
    def install(self, profile):
        for path, content in {**profile.files, **profile.ignored}.items():
            self.write(path, content)
        self.git('add', '.')
        self.git('commit', '--allow-empty', '-qm', 'corpus')

    def relations(self, found):
        relations = []
        for record in self.records(found):
            proof = record.get('configuration_file_ids', []) + [record.get('module_evidence_file_id')]
            relations.append(dict(
                source=path_of(record['source_file_id']), target=path_of(record['target_file_id']),
                kind=record['edge_kind'], resolver=record['resolver_kind'],
                source_location=record['source_location'], target_location=record.get('target_location'),
                proof={path_of(file) for file in proof if file}))
        return relations

    def assert_relations(self, expected, actual, forbidden=()):
        # A multiset catches duplicated and unexpected references, even in one folder.
        project = lambda r: (r['source'], r['target'], r['kind'], r['resolver'], r['source_location']['line'])
        self.assertEqual(Counter(project(r) for r in actual),
                         Counter((r.source, r.target, r.kind, r.resolver, r.line) for r in expected))
        for relation in expected:
            key = (relation.source, relation.target, relation.kind, relation.resolver, relation.line)
            for record in (r for r in actual if project(r) == key):
                if relation.column is not None:
                    self.assertEqual(record['source_location']['column'], relation.column)
                self.assertEqual(record['proof'], set(relation.proof))
                location = relation.target_location
                self.assertEqual(record['target_location'], location and dict(line=location[0], column=location[1]))
        self.assertFalse({(r['source'], r['target']) for r in actual} & set(forbidden), 'forbidden connection was fabricated')

    def exercise(self, profile):
        self.install(profile)
        found = self.resolve()
        self.assert_relations(profile.relations, self.relations(found), profile.forbidden)
        self.assertLessEqual(set(profile.required_diagnostics), self.codes(found))
        if profile.tier == 'inventory_only':
            self.assertEqual((found['edges'], found['coverage']), ([], 'inventory_only'))
        self.assertEqual(found, self.resolve(), 'the same files gave another answer')
        self.assertEqual(self.git('status', '--porcelain'), '')
        self.assertFalse((self.repo / 'executed').exists())

    def test_malformed_and_unusual_paths(self):
        self.exercise(corpus.malformed_profile())

    def test_a_large_repository(self):
        self.exercise(corpus.large_profile())

    def test_assets_and_extensionless_files_only(self):
        self.exercise(corpus.profile('asset-only', 'inventory_only', {
            'assets/data.bin': b'\x00\xffbinary', 'NOTICE': 'extensionless\n', 'docs/guide.md': '# Documents\n'}))

    def test_cycles_and_files_in_one_folder(self):
        self.exercise(corpus.profile('flat-cycle', 'verified_static_subset', {
            'main.py': 'import model\n', 'model.py': 'class Model: pass\n',
            'main.js': "import './lib/a.js';\n", 'lib/a.js': "import '../main.js';\n", 'quiet/notes.md': 'No connections.\n',
        }, relations=(
            corpus.Relation('main.py', 'model.py', 'import', 'python_static_import', column=8),
            corpus.Relation('main.js', 'lib/a.js', 'import', 'relative_explicit', column=8),
            corpus.Relation('lib/a.js', 'main.js', 'import', 'relative_explicit', column=8),
        ), forbidden=(('quiet/notes.md', 'main.js'),)))

    def test_an_unconfigured_python_src_folder_is_not_assumed(self):
        self.exercise(corpus.profile('unconfigured-python-src', 'analysis_partial', {
            'src/pkg/__init__.py': '', 'src/pkg/model.py': 'class Model: pass\n', 'main.py': 'import pkg.model\n',
        }, forbidden=(('main.py', 'src/pkg/model.py'),), required_diagnostics=('python_unresolved_imports',)))

    def test_ignored_files_links_and_submodules_are_not_followed(self):
        self.install(corpus.profile('excluded', 'verified_static_subset', {
            '.gitignore': 'generated/\n',
            'app/main.js': "import '../generated/hidden.js';\nimport '../lib/link.js';\nimport '../vendor/private.js';\n",
        }, ignored={'generated/hidden.js': 'export default 1;\n'}))
        outside = self.root / 'outside.js'
        outside.write_text("export default 'outside';\n")
        (self.repo / 'lib').mkdir()
        (self.repo / 'lib/link.js').symlink_to(outside)
        self.git('update-index', '--add', '--cacheinfo', '160000,' + self.git('rev-parse', 'HEAD') + ',vendor')
        self.write('vendor/private.js', 'export default 1;\n')
        found = self.resolve()
        self.assertEqual(set(self.paths()), {b'.gitignore', b'README.md', b'app/main.js', b'lib/link.js', b'vendor'})
        self.assertEqual(found['edges'], [])
        outside.write_text('changed\n')
        self.write('vendor/private.js', 'changed\n')
        self.assertEqual(found, self.resolve())

    def test_a_mixed_repository_follows_its_edits(self):
        mixed = next(p for p in corpus.profiles() if p.name == 'mixed-monorepo')
        self.exercise(mixed)
        self.write('apps/one/main.py', 'import shared\n')
        remaining = tuple(r for r in mixed.relations if r.source != 'apps/one/main.py')
        local = tuple(r for r in remaining if r.kind == 'commonjs_require')
        self.assert_relations(remaining, self.relations(self.resolve()))
        self.write('packages/model/package.json', '{"name":"@fixture/model","exports":{"import":"./src/Store.ts"}}')
        conditional = self.resolve()
        self.assert_relations(local, self.relations(conditional))
        self.assertIn('web_package_exports_unsupported', self.codes(conditional))
        self.write('packages/model/package.json', mixed.files['packages/model/package.json'])
        self.assert_relations(remaining, self.relations(self.resolve()))
        self.git('mv', 'packages/model/src/Store.ts', 'packages/model/src/Moved.ts')
        self.assert_relations(local, self.relations(self.resolve()))
        self.write('packages/model/package.json', '{"name":"@fixture/model","exports":"./src/Moved.ts"}')
        moved = next(r for r in self.relations(self.resolve()) if r['kind'] == 'import')
        self.assertEqual(moved['target'], 'packages/model/src/Moved.ts')
        self.write('.gitignore', 'packages/model/src/Moved.ts\n')
        # A tracked file is read whatever .gitignore says; untracked, it's gone.
        self.git('rm', '-q', '--cached', 'packages/model/src/Moved.ts')
        self.assert_relations(local, self.relations(self.resolve()))

    def test_expectations_reject_missing_extra_and_misdirected_evidence(self):
        expected = (corpus.Relation('app/main.js', 'lib/model.js', 'import', 'relative_explicit', column=8),)
        valid = dict(source='app/main.js', target='lib/model.js', kind='import', resolver='relative_explicit',
                     source_location=dict(line=1, column=8), target_location=None, proof=set())
        self.assert_relations(expected, [valid])
        for corrupted in ([], [valid, valid], [dict(valid, target='other/model.js')],
                          [dict(valid, source_location=dict(line=1, column=9))], [dict(valid, proof={'unrelated.json'})]):
            with self.assertRaises(AssertionError):
                self.assert_relations(expected, corrupted)


def exercising(name):
    def run(self):
        self.exercise(next(p for p in corpus.profiles() if p.name == name))
    return run


for one in corpus.profiles():
    setattr(ResolverCorpusTests, 'test_profile_' + one.name.replace('-', '_'), exercising(one.name))


if __name__ == '__main__': unittest.main(verbosity=2)
