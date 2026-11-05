#!/usr/bin/env python3
"""CO1: where tasks' changes meet. Three real tasks change files of one
project: two share a file, two meet where one deleted what the other changed.
`project.coordination.read` lists the pairs, their shared paths and the
delete/modify warnings for both tasks; `activity.read`'s `coordination`
counts those of live tasks (an ended task's pair stays in the read, not live); and the shared paths equal the overlaps the app computes from
the tasks' own changes (`WorkspaceAttribution.overlaps`: files by path that
more than one task changed). Real runtime, real PTY sessions, real files."""
import time
import unittest
from pathlib import Path

import test_codegraph_overlay as overlay


class CoordinationTests(overlay.CodegraphOverlayTests):
    # Only this file's test, not the overlay suite's.
    test_tasks_overlays_follow_their_worktrees = None
    test_changed_files_carry_their_edges_and_a_new_base_checks_them_again = None

    def coordination(self):
        return self.client.call('project.coordination.read', {'id': self.project})

    def counts(self):
        return self.client.call('activity.read', {'limit': 1}).get('coordination', {}).get(self.project)

    def test_shared_paths_and_delete_modify_between_tasks(self):
        self.assertIn('coordination_v1', self.client.call('hello')['capabilities'])
        a, b, c = self.start_shell(), self.start_shell(), self.start_shell()
        wa, wb, wc = (Path(s['workspace']) for s in (a, b, c))
        (wa/'src/app.js').write_text('export const app = 2;\n')
        (wa/'src/b.js').write_text('export const b = 2;\n')
        (wb/'src/b.js').write_text('export const b = 3;\n')
        (wb/'src/c.js').unlink()
        (wc/'src/c.js').write_text('export const c = 3;\n')
        ids = sorted(s['id'] for s in (a, b, c))
        def pairs():
            return {(p['a'], p['b']): p for p in self.coordination()['pairs']}
        self.until(lambda: len(pairs()) == 2, 'two pairs', 20)
        found = pairs()
        ab = found[tuple(sorted((a['id'], b['id'])))]
        bc = found[tuple(sorted((b['id'], c['id'])))]
        self.assertEqual(ab['paths'], {'count': 1, 'top': ['src/b.js'], 'delete_modify': 0})
        self.assertEqual(bc['paths'], {'count': 1, 'top': ['src/c.js'], 'delete_modify': 1})
        self.assertTrue(ab['live'] and bc['live'])
        reply = self.coordination()
        self.assertEqual(reply['project_id'], self.project)
        tasks = {t['session']: t for t in reply['tasks']}
        self.assertEqual(sorted(tasks), ids)
        self.assertEqual(tasks[a['id']]['warnings'], [])
        for task, other in ((b, c), (c, b)):
            warnings = tasks[task['id']]['warnings']
            self.assertEqual([(w['kind'], w['other'], w['count'], w['paths']) for w in warnings],
                             [('delete_modify', other['id'], 1, ['src/c.js'])])
            self.assertEqual(tasks[task['id']]['warnings_total'], 1)
        self.assertEqual(tasks[b['id']]['warnings'][0]['deleted'], 1)
        self.assertEqual(tasks[c['id']]['warnings'][0]['deleted'], 0)
        self.assertEqual(tasks[b['id']]['overlay']['deleted'], 1)
        # activity.read counts what the live tasks share.
        self.until(lambda: (self.counts() or {}).get('pairs') == 2, 'the counts', 12)
        self.assertEqual(self.counts()['warnings'], 2)
        # The app's own overlaps, from each task's changes: the same paths.
        by_path = {}
        for task in (a, b, c):
            for f in self.client.call('session.changes', {'id': task['id']})['files']:
                by_path.setdefault(f['path'], set()).add(task['id'])
        app_overlaps = {path for path, sessions in by_path.items() if len(sessions) > 1}
        runtime_overlaps = {path for p in pairs().values() for path in p['paths']['top']}
        self.assertEqual(runtime_overlaps, app_overlaps)
        # A reverts: its pair goes, and the counts follow.
        (wa/'src/b.js').write_text('export const b = 1;\n')
        self.until(lambda: len(pairs()) == 1, "A's pair gone", 20)
        self.until(lambda: (self.counts() or {}).get('pairs') == 1, 'the counts after the revert', 12)
        # C ends: its pair stays in the read, not live, and leaves the counts.
        self.client.call('session.stop', {'id': c['id']})
        self.wait_state(c['id'], {'exited', 'stopped'})
        self.until(lambda: (self.counts() or {}).get('pairs') == 0, 'the counts after C ended', 12)
        self.assertEqual((self.counts() or {}).get('warnings'), 0)
        ended = pairs()
        self.assertEqual(len(ended), 1)
        self.assertFalse(next(iter(ended.values()))['live'])


    def test_a_change_another_task_s_changed_file_imports_is_a_dependency(self):
        """CO2: B's changed `app.js` imports `b.js`, which A changed: a pair
        with that dependency and its chain, though they share no path."""
        a, b = self.start_shell(), self.start_shell()
        wa, wb = Path(a['workspace']), Path(b['workspace'])
        (wa/'src/b.js').write_text('export const b = 2;\n')
        (wb/'src/app.js').write_text("import { b } from './b.js';\nexport const app = b;\n")
        key = tuple(sorted((a['id'], b['id'])))
        def pair():
            return next((p for p in self.coordination()['pairs'] if (p['a'], p['b']) == key), None)
        self.until(lambda: (pair() or {}).get('dependencies', {}).get('count') == 1, 'the dependency', 20)
        found = pair()
        self.assertEqual(found['paths']['count'], 0)
        top = found['dependencies']['top'][0]
        self.assertEqual((top['dependent'], top['file'], top['changed_by'], top['depends_on'], top['via']),
                         (b['id'], 'src/app.js', a['id'], 'src/b.js', ['src/app.js', 'src/b.js']))
        reply = self.client.call('project.coordination.read', {'id': self.project, 'depth': 1})
        self.assertEqual(reply['depth'], 1)
        self.assertFalse(reply['dependencies_truncated'])

    def test_a_task_s_footprint_lists_each_changed_file_once_by_system(self):
        """ND4: `session.footprint` groups a task's changed files by the system
        owning them; every changed file is in exactly one."""
        self.assertIn('session_footprint_v1', self.client.call('hello')['capabilities'])
        a = self.start_shell()
        wa = Path(a['workspace'])
        (wa/'src/app.js').write_text('export const app = 2;\n')
        (wa/'src/c.js').unlink()
        (wa/'src/new.js').write_text('export const n = 1;\n')
        (wa/'top.js').write_text('export const t = 1;\n')
        expected = {('src/app.js', 'modified'), ('src/c.js', 'deleted'), ('src/new.js', 'added'), ('top.js', 'added')}
        def listed():
            reply = self.client.call('session.footprint', {'id': a['id']})
            if reply.get('status') != 'complete':
                return None
            return reply
        self.until(lambda: (r := listed()) and {tuple(f) for s in r['systems'] for f in s['files']} == expected,
                   "the footprint", 20)
        reply = listed()
        files = [tuple(f) for s in reply['systems'] for f in s['files']]
        self.assertEqual(len(files), len(set(files)), 'each file once')
        for system in reply['systems']:
            self.assertEqual(system['files_total'], len(system['files']))
            self.assertEqual(system['added'] + system['modified'] + system['deleted'], system['files_total'])
        self.assertIsNone(reply['next_cursor'])
        counts = [s['files_total'] for s in reply['systems']]
        self.assertEqual(counts, sorted(counts, reverse=True), 'the most changed first')

    def test_a_definition_two_tasks_changed_is_shared_symbol(self):
        """CO6: a pair that changed one file lists the definitions both
        changed in it (LM10b), not those only one did; two classes'
        `__init__`s stay apart, and a method's edit isn't its class's."""
        def lib(alpha, beta, gamma, a_init, b_init):
            return (f'def alpha():\n    return {alpha}\n\ndef beta():\n    return {beta}\n\n'
                    f'def gamma():\n    return {gamma}\n\n'
                    f'class A:\n    def __init__(self):\n        self.v = {a_init}\n\n'
                    f'class B:\n    def __init__(self):\n        self.v = {b_init}\n')
        (self.repo/'src/lib.py').write_text(lib(1, 1, 1, 1, 1))
        # CO6 review: Go methods of two types, one name.
        def types(a, b):
            return (f'package src\n\ntype A struct{{}}\ntype B struct{{}}\n\n'
                    f'func (x A) String() string {{ return "{a}" }}\n\nfunc (y *B) String() string {{ return "{b}" }}\n')
        (self.repo/'src/types.go').write_text(types(1, 1))
        self.git('add', '-A')
        self.git('commit', '-qm', 'lib')
        self.mapped()
        self.until(lambda: self.client.call('project.map.symbols', {'id': self.project, 'path': 'src/lib.py'})['status'] == 'complete',
                   "the base's symbols", 30)
        a, b = self.start_shell(), self.start_shell()
        (Path(a['workspace'])/'src/lib.py').write_text(lib(2, 2, 1, 2, 1))
        (Path(b['workspace'])/'src/lib.py').write_text(lib(3, 1, 3, 1, 3))
        (Path(a['workspace'])/'src/types.go').write_text(types(2, 1))
        (Path(b['workspace'])/'src/types.go').write_text(types(1, 2))
        def shared():
            pairs = self.coordination()['pairs']
            return pairs[0]['symbols'] if pairs else None
        def changed_go():
            reply = self.client.call('session.symbol_changes', {'id': b['id']})
            return [c[0] for f in reply['files'] if f['path'] == 'src/types.go' for c in f['changes']]
        self.until(lambda: changed_go() == ['String'] and (shared() or {}).get('count') == 1, 'the shared definition', 30)
        # A's `String` and B's aren't one definition.
        self.assertEqual(shared()['top'], [{'path': 'src/lib.py', 'name': 'alpha', 'kind': 'function'}])
        self.assertFalse(self.coordination().get('symbols_truncated'))
        # Both now change A's: `A.__init__` is shared, B's and the classes not.
        (Path(b['workspace'])/'src/lib.py').write_text(lib(3, 1, 3, 3, 3))
        self.until(lambda: (shared() or {}).get('count') == 2, 'the shared method', 30)
        self.assertEqual([s['name'] for s in shared()['top']], ['A.__init__', 'alpha'])

if __name__ == '__main__':
    unittest.main()
