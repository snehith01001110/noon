#!/usr/bin/env python3
"""AC1: the agents' facts (`atlas-runtime facts`) equal what the runtime
itself serves for the same tasks. Three stand-in tasks of a mapped project
change files; for each task, `others` matches `project.coordination.read`'s
overlay counts and `session.footprint`'s systems, `shared` matches the
coordination read's pairs and its forecasts, `file` matches
`project.map.file_edges` plus the other tasks' overlays, `find` names the
files and systems, `forecast.json` matches the read's forecasts and
`owners.json` names the map's owners. The timings are Rust's
(`agents::tests::bench_facts_on_ten_tasks_of_five_thousand_files`).
Real runtime, real PTY sessions, real files."""
import json
import sqlite3
import subprocess
import time
import unittest
from pathlib import Path

import test_codegraph_overlay as overlay
import test_runtime as runtime


class AgentFactsTests(overlay.CodegraphOverlayTests):
    # Only this file's tests, not the overlay suite's.
    for _name in [n for n in dir(overlay.CodegraphOverlayTests) if n.startswith('test_')]:
        locals()[_name] = None
    del _name

    def setUp(self):
        self.setUp_runtime()
        (self.repo/'.gitignore').write_text('build/\n')
        (self.repo/'src').mkdir()
        (self.repo/'src/app.js').write_text("import { b } from './b.js';\nexport const app = b;\n")
        (self.repo/'src/b.js').write_text("import { c } from './c.js';\nexport const b = c;\n")
        (self.repo/'src/c.js').write_text('export const c = 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.mapped()

    def facts(self, session, *question):
        out = subprocess.run([str(runtime.BINARY), 'facts', '--data-dir', str(self.directory), '--project',
                              self.project, '--session', session['id'], *question],
                             capture_output=True, text=True, timeout=30)
        self.assertEqual(out.returncode, 0, out.stderr)
        return json.loads(out.stdout)

    def coordination(self):
        return self.client.call('project.coordination.read', {'id': self.project})

    def pairs(self):
        return {(p['a'], p['b']): p for p in self.coordination()['pairs']}

    def owners(self):
        path = self.directory/'architecture-v1'/self.project/'owners.json'
        return json.loads(path.read_text())['names']

    def three_tasks(self):
        """A changes app.js and b.js; B changes b.js and deletes c.js; C
        changes c.js. Returns them once the coordination read has both pairs."""
        a, b, c = self.start_shell(), self.start_shell(), self.start_shell()
        wa, wb, wc = (Path(s['workspace']) for s in (a, b, c))
        (wa/'src/app.js').write_text("import { b } from './b.js';\nexport const app = b + 1;\n")
        (wa/'src/b.js').write_text("import { c } from './c.js';\nexport const b = c + 1;\n")
        (wb/'src/b.js').write_text("import { c } from './c.js';\nexport const b = c + 2;\n")
        (wb/'src/c.js').unlink()
        (wc/'src/c.js').write_text('export const c = 3;\n')
        self.until(lambda: len(self.pairs()) == 3, 'three pairs', 30)
        return a, b, c

    def test_others_and_shared_equal_the_runtime_s_reads(self):
        a, b, c = self.three_tasks()
        reply = self.coordination()
        tasks = {t['session']: t for t in reply['tasks']}
        names = self.owners()
        for me in (a, b, c):
            others = self.facts(me, 'others')
            listed = {t['session']: t for t in others['tasks']}
            self.assertEqual(set(listed), {s['id'] for s in (a, b, c)} - {me['id']})
            self.assertEqual(others['total'], 2)
            for session, task in listed.items():
                self.assertEqual((task['state'], task['live'], task['provider']), ('working', True, 'Shell'))
                self.assertTrue(task['name'].startswith('the Shell task started at '), task['name'])
                counts = tasks[session]['overlay']
                self.assertEqual(task['files'], {k: counts[k] for k in ('added', 'modified', 'deleted')}, session)
                footprint = self.client.call('session.footprint', {'id': session})['systems'][:3]
                self.assertEqual(task['systems'], [
                    {'name': names.get(s['owner'], 'a system') if s['owner'] else 'files outside any system',
                     'files': s['added'] + s['modified'] + s['deleted']} for s in footprint])
            self.assertIsNone(others['behind'])
            # `shared`: the read's pairs from this task's side.
            shared = self.facts(me, 'shared')
            expected = {}
            for (x, y), pair in self.pairs().items():
                if me['id'] in (x, y):
                    other = y if x == me['id'] else x
                    expected[other] = (pair['paths']['count'], pair['paths']['top'], pair['paths']['delete_modify'])
            found = {w['task']['session']: (w['paths']['count'], w['paths']['top'], w['delete_modify'])
                     for w in shared['with']}
            # The read lists pairs that share a dependency and no path; the facts' pairs share paths.
            self.assertEqual(found, {k: v for k, v in expected.items() if v[0] > 0}, me['id'])
        # B deleted c.js, which C changed: one delete/modify each way.
        self.assertEqual({w['task']['session']: w['delete_modify'] for w in self.facts(c, 'shared')['with']}, {b['id']: 1})

    def test_forecasts_are_written_for_the_facts_and_equal_the_read(self):
        a, b, c = self.three_tasks()

        def settled():
            reply = self.coordination()
            meta = reply.get('forecast') or {}
            forecasts = [p.get('forecast') or {} for p in reply['pairs']]
            return meta.get('stale') is False and all(f.get('result') not in (None, 'pending') for f in forecasts)
        self.until(settled, 'the forecasts', 90)
        reply = self.coordination()
        path = self.directory/'architecture-v1'/self.project/'forecast.json'
        self.until(lambda: path.exists() and json.loads(path.read_text())['computed_at'] == reply['forecast']['computed_at'],
                   'forecast.json', 10)
        written = json.loads(path.read_text())
        self.assertLessEqual(len(path.read_bytes()), 64 * 1024)
        self.assertFalse(written['truncated'])
        self.assertEqual(written['target']['commit'], reply['forecast']['target_commit'])
        by_pair = {(p['a'], p['b']): p for p in written['pairs']}
        for (x, y), pair in self.pairs().items():
            self.assertEqual(by_pair[(x, y)]['result'], pair['forecast']['result'], (x, y))
        targets = {t['session']: t['result'] for t in written['targets']}
        for task in reply['tasks']:
            self.assertEqual(targets[task['session']], task['target_forecast']['result'])
        # The facts tell each pair's forecast and the task's own.
        shared = self.facts(a, 'shared')
        for w in shared['with']:
            key = tuple(sorted((a['id'], w['task']['session'])))
            self.assertEqual(w['forecast']['result'], self.pairs()[key]['forecast']['result'])
        self.assertEqual(shared['target']['result'], targets[a['id']])
        if shared['merge_order'] is not None:
            order = reply['merge_order']
            self.assertEqual(shared['merge_order']['first'], a['id'] in order['first'])

    def test_a_file_s_facts_are_its_edges_and_the_other_tasks_overlays(self):
        a, b, c = self.three_tasks()
        # app.js, which only A changed: its import b.js (base edge) was
        # changed by B too; seen from C, both changers are near.
        edges = self.client.call('project.map.file_edges', {'id': self.project, 'path': 'src/app.js',
                                                            'revision': self.coordination()['base_revision']})
        facts = self.facts(c, 'file', 'src/app.js')
        self.assertEqual([x['task']['session'] for x in facts['changed_by']], [a['id']])
        self.assertEqual(facts['changed_by'][0]['status'], 'modified')
        near = {(n['path'], n['by']['session'], n['direction']) for n in facts['near']}
        self.assertIn(('src/b.js', b['id'], 'imports'), near)
        self.assertIn(('src/b.js', a['id'], 'imports'), near)
        # Exactly the base's imports of app.js that another task changed.
        changed = {}
        for task in (a, b):
            for f in self.client.call('project.map.live', {'id': self.project})['sessions']:
                if f['session'] == task['id']:
                    for path, *_ in f['files']:
                        changed.setdefault(path, set()).add(task['id'])
        expected = {(path, by, 'imports') for path, *_ in edges['imports'] for by in changed.get(path, ())}
        self.assertEqual({n for n in near if n[2] == 'imports'}, expected)
        # b.js seen from C: A and B changed it; A's and B's changed b.js
        # import c.js, which C changed, so from c.js's side they are near too.
        facts = self.facts(c, 'file', 'src/b.js')
        self.assertEqual(sorted(x['task']['session'] for x in facts['changed_by']), sorted([a['id'], b['id']]))
        facts = self.facts(c, 'file', 'src/c.js')
        self.assertEqual([(x['task']['session'], x['status']) for x in facts['changed_by']], [(b['id'], 'deleted')])
        importers = {(n['path'], n['by']['session'], n['direction']) for n in facts['near']}
        self.assertIn(('src/b.js', a['id'], 'imported_by'), importers)
        # A path no one changed: nothing, and fresh.
        quiet = self.facts(a, 'file', 'README.md')
        self.assertEqual((quiet['changed_by'], quiet['conflicts']), ([], []))

    def test_find_names_files_and_systems_with_their_changers(self):
        a, b, c = self.three_tasks()
        found = self.facts(a, 'find', 'B.JS')
        self.assertEqual([f['path'] for f in found['files']], ['src/b.js'])
        self.assertEqual([t['session'] for t in found['files'][0]['changed_by']], [b['id']])
        names = self.owners()
        owners = sqlite3.connect(f"file:{self.directory/'architecture-v1'/self.project/'codegraph.sqlite3'}?mode=ro",
                                 uri=True).execute('SELECT DISTINCT owner FROM files WHERE owner IS NOT NULL').fetchall()
        for (owner,) in owners:
            self.assertIn(owner, names)
            system = self.facts(a, 'find', names[owner][:4])['systems']
            self.assertIn(names[owner], [s['name'] for s in system])
        self.assertEqual(self.facts(a, 'find', 'no-such-file-anywhere')['files'], [])

    def test_since_names_what_changed(self):
        a, b, c = self.three_tasks()
        delta = subprocess.run([str(runtime.BINARY), 'facts', '--data-dir', str(self.directory), '--project',
                                self.project, '--session', a['id'], 'since'],
                               input='{}', capture_output=True, text=True, timeout=30)
        self.assertEqual(delta.returncode, 0, delta.stderr)
        delta = json.loads(delta.stdout)
        self.assertEqual(sorted(t['session'] for t in delta['started']), sorted([b['id'], c['id']]))
        self.assertEqual([(s['path'], s['with']['session']) for s in delta['shared']], [('src/b.js', b['id'])])
        again = subprocess.run([str(runtime.BINARY), 'facts', '--data-dir', str(self.directory), '--project',
                                self.project, '--session', a['id'], 'since'],
                               input=json.dumps(delta['known']), capture_output=True, text=True, timeout=30)
        nothing = json.loads(again.stdout)
        self.assertEqual((nothing['started'], nothing['ended'], nothing['shared']), ([], [], []))
        self.client.call('session.stop', {'id': c['id']})
        self.wait_state(c['id'], {'exited', 'stopped'})
        ended = subprocess.run([str(runtime.BINARY), 'facts', '--data-dir', str(self.directory), '--project',
                                self.project, '--session', a['id'], 'since'],
                               input=json.dumps(delta['known']), capture_output=True, text=True, timeout=30)
        self.assertEqual([t['session'] for t in json.loads(ended.stdout)['ended']], [c['id']])

    def test_a_task_of_another_project_is_refused(self):
        a = self.start_shell()
        out = subprocess.run([str(runtime.BINARY), 'facts', '--data-dir', str(self.directory), '--project',
                              'not-this-project', '--session', a['id'], 'others'],
                             capture_output=True, text=True, timeout=30)
        self.assertNotEqual(out.returncode, 0)
        self.assertIn('no task', out.stderr)


if __name__ == '__main__':
    unittest.main()
