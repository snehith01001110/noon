#!/usr/bin/env python3
"""LM5a: each task's overlay in the code graph, from its worktree's changes
(LM4's deltas): `project.map.live` lists, per task, the files it changed
against the base (`added`, `modified`, `deleted`), a moment after it writes.
Three stand-in tasks write, add, delete and revert; an ignored file never
counts; a commit keeps what differs from the base; a stopped task's overlay
is kept and no longer live, also after a restart; the agent's index isn't
touched. Real runtime, real PTY sessions, real files."""
import base64
import sqlite3
import subprocess
import time
import unittest
from pathlib import Path

import test_architecture_worker as worker
import test_runtime as runtime
import test_git_activity as git_activity
import test_workspace_watch as workspace_watch
from test_architecture_worker import DEBUG, client_with


class CodegraphOverlayTests(unittest.TestCase):
    setUp_runtime = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    launch = runtime.RuntimeTests.launch
    wait_output = runtime.RuntimeTests.wait_output
    events = git_activity.GitActivityTests.events
    command = git_activity.GitActivityTests.command
    wait_event = git_activity.GitActivityTests.wait_event
    start_shell = workspace_watch.WorkspaceWatchTests.start_shell

    def setUp(self):
        self.setUp_runtime()
        (self.repo/'.gitignore').write_text('build/\n')
        (self.repo/'src').mkdir()
        for name in ('app', 'b', 'c'):
            (self.repo/f'src/{name}.js').write_text(f'export const {name} = 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.mapped()

    def mapped(self):
        target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
        self.until(lambda: (j := self.client.call('project.architecture.read', {'id': self.project})['job'])['state'] == 'idle'
                   and j['generation'] >= target, 'the map', 120)
        self.until(lambda: (self.status() or {}).get('state') == 'complete', 'the base', 120)

    def status(self):
        return self.client.call('activity.read', {'limit': 1}).get('codegraph', {}).get(self.project)

    def live(self):
        return {s['session']: s for s in self.client.call('project.map.live', {'id': self.project})['sessions']}

    def files(self, session):
        return sorted(tuple(f) for f in self.live().get(session['id'], {}).get('files', []))

    def until(self, predicate, message, timeout=12):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(.1)
        self.fail(f'timed out waiting for {message}')

    def index_of(self, workspace):
        path = subprocess.run(['git', '-C', str(workspace), 'rev-parse', '--path-format=absolute', '--git-path', 'index'],
                              check=True, capture_output=True, text=True).stdout.strip()
        return Path(path).read_bytes()

    def test_tasks_overlays_follow_their_worktrees(self):
        self.assertIn('whole_map_live_v1', self.client.call('hello')['capabilities'])
        a, b, c = self.start_shell(), self.start_shell(), self.start_shell()
        wa, wb, wc = (Path(s['workspace']) for s in (a, b, c))
        index = self.index_of(wa)
        (wa/'src/app.js').write_text('export const app = 2;\n')
        (wa/'src/new.js').write_text('export const n = 1;\n')
        (wa/'build').mkdir()
        (wa/'build/out.js').write_text('ignored\n')
        (wb/'src/b.js').unlink()
        (wc/'src/c.js').write_text('changed\n')
        self.until(lambda: self.files(a) == [('src/app.js', 'modified'), ('src/new.js', 'added')], "A's overlay")
        self.until(lambda: self.files(b) == [('src/b.js', 'deleted')], "B's overlay")
        self.until(lambda: self.files(c) == [('src/c.js', 'modified')], "C's overlay")
        overlays = (self.status() or {}).get('overlays', 0)
        self.assertGreaterEqual(overlays, 3)
        # C reverts: its row goes.
        (wc/'src/c.js').write_text('export const c = 1;\n')
        self.until(lambda: self.files(c) == [], "C's revert")
        # The overlay only read A's worktree: its index is as it was.
        self.assertEqual(self.index_of(wa), index, "the agent's index wasn't touched")
        # A commits: what differs from the base stays.
        self.command(a, 'git add -A && git commit -qm wip')
        time.sleep(5)
        self.assertEqual(self.files(a), [('src/app.js', 'modified'), ('src/new.js', 'added')])
        self.assertTrue(self.live()[a['id']]['live'])
        # B ends: its overlay is kept, no longer live.
        self.client.call('session.input', {'id': b['id'], 'data': base64.b64encode(b'exit 0\n').decode()})
        self.wait_state(b['id'], {'exited', 'stopped'})
        self.until(lambda: self.live().get(b['id'], {}).get('live') is False, "B's overlay no longer live")
        self.assertEqual(self.files(b), [('src/b.js', 'deleted')])
        # Noon reopens: every overlay is kept and none is live.
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        self.mapped()
        self.until(lambda: all(not s['live'] for s in self.live().values()) and len(self.live()) >= 2, 'overlays after a restart', 20)
        self.assertEqual(self.files(a), [('src/app.js', 'modified'), ('src/new.js', 'added')])
        self.assertEqual(self.files(b), [('src/b.js', 'deleted')])

    @unittest.skipUnless(DEBUG, 'holding the Git status sampler off needs a debug runtime')
    def test_a_file_created_and_deleted_between_samples_leaves_the_overlay(self):
        # SK2c: the sampler (held off) never sees the file; the watcher's
        # write puts it in the overlay and its removal takes it out again.
        self.client.close()
        self.client = client_with(self.directory, {'ATLAS_DEBUG_GIT_STATUS_INTERVAL_MS': '600000'})
        self.client.call('hello')
        self.mapped()
        task = self.start_shell()
        workspace = Path(task['workspace'])
        time.sleep(3)  # the sampler's first sample and the task's first listing
        (workspace/'src/ghost.js').write_text('export const g = 1;\n')
        self.until(lambda: self.files(task) == [('src/ghost.js', 'added')], 'the ghost in the overlay', 20)
        (workspace/'src/ghost.js').unlink()
        self.until(lambda: self.files(task) == [], 'the ghost gone from the overlay', 15)
        # The removal never reached the journal (the map's touches are writes).
        records = self.client.call('activity.read', {'limit': 128}).get('records', [])
        self.assertFalse([r for r in records if r.get('value') == 'remove'], records)

    def oedges(self, session):
        """A task's overlay edges in the canonical dump: (source, target)."""
        dump = subprocess.check_output([str(runtime.BINARY), 'codegraph', 'export', '--canonical',
                                        str(self.directory/'architecture-v1'/self.project/'codegraph.sqlite3')]).decode()
        prefix = f"oedge {session['id']} "
        return sorted((line.split()[2], line.split()[4]) for line in dump.splitlines() if line.startswith(prefix))

    def test_a_changed_file_under_a_workspace_configuration_keeps_its_edges(self):
        # MS4 review: a task's changed file under a `tsconfig` that extends a
        # workspace package by name resolves as a base built from the
        # worktree would (the extended file is part of the delta's context).
        import json
        files = {
            'package.json': {'private': True, 'workspaces': ['apps/*', 'packages/*']},
            'packages/tsconfig/package.json': {'name': '@acme/tsconfig'},
            'packages/tsconfig/base.json': {'compilerOptions': {'moduleResolution': 'bundler'}},
            'packages/lib/package.json': {'name': '@acme/lib'},
            'apps/web/package.json': {'name': 'web'},
            'apps/web/tsconfig.json': {'extends': '@acme/tsconfig/base.json'},
        }
        for path, value in files.items():
            (self.repo/path).parent.mkdir(parents=True, exist_ok=True)
            (self.repo/path).write_text(json.dumps(value) + '\n')
        (self.repo/'packages/lib/util.ts').write_text('export const x = 1;\n')
        (self.repo/'apps/web/a.ts').write_text("import { x } from '@acme/lib/util';\n")
        self.git('add', '-A')
        self.git('commit', '-qm', 'workspace')
        self.mapped()
        task = self.start_shell()
        workspace = Path(task['workspace'])
        (workspace/'apps/web/a.ts').write_text("import { x } from '@acme/lib/util';\nexport const y = x;\n")
        self.until(lambda: ('/apps/web/a.ts', '/packages/lib/util.ts') in self.oedges(task),
                   "the changed file's workspace edge", 20)

    def test_a_task_s_changed_java_file_resolves_against_the_base_s_types(self):
        # N7: a task's changed Java file gets its edges from the base's other
        # files in their context form (their packages and types), and a type
        # the task adds resolves in its own view.
        root = self.repo/'src/org/x'
        (root/'model').mkdir(parents=True)
        (root/'model/Person.java').write_text('package org.x.model;\npublic class Person {}\n')
        (root/'Owner.java').write_text('package org.x;\npublic class Owner {}\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'java')
        self.mapped()
        task = self.start_shell()
        workspace = Path(task['workspace'])
        (workspace/'src/org/x/Owner.java').write_text(
            'package org.x;\nimport org.x.model.Person;\npublic class Owner extends Person { Pet pet; }\n')
        (workspace/'src/org/x/Pet.java').write_text('package org.x;\npublic class Pet {}\n')
        self.until(lambda: {('/src/org/x/Owner.java', '/src/org/x/model/Person.java'),
                            ('/src/org/x/Owner.java', '/src/org/x/Pet.java')} <= set(self.oedges(task)),
                   "the changed Java file's edges", 30)

    def test_a_task_s_changed_kotlin_file_resolves_against_java(self):
        # N8: a task's changed Kotlin file gets edges to the base's Java file.
        (self.repo/'src/org/x').mkdir(parents=True)
        (self.repo/'src/org/x/Person.java').write_text('package org.x;\npublic class Person {}\n')
        (self.repo/'src/org/x/Owner.kt').write_text('package org.x\nclass Owner\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'kotlin')
        self.mapped()
        task = self.start_shell()
        workspace = Path(task['workspace'])
        (workspace/'src/org/x/Owner.kt').write_text('package org.x\nclass Owner : Person()\n')
        self.until(lambda: ('/src/org/x/Owner.kt', '/src/org/x/Person.java') in self.oedges(task),
                   "the changed Kotlin file's edge", 30)

    def stale(self, session):
        return self.live().get(session['id'], {}).get('stale')

    def test_changed_files_carry_their_edges_and_a_new_base_checks_them_again(self):
        """LM5b: a task's changed files get the import edges of its view (the
        base without what it deleted, plus what it added); a new base leaves
        its rows stale until the relist that follows checks them again."""
        a, b = self.start_shell(), self.start_shell()
        wa, wb = Path(a['workspace']), Path(b['workspace'])
        (wa/'src/app.js').write_text("import { b } from './b.js';\nimport { n } from './new.js';\n"
                                     "import x from './later.js';\n")
        (wa/'src/new.js').write_text("import { c } from './c.js';\nexport const n = c;\n")
        (wb/'src/b.js').unlink()
        expected = [('/src/app.js', '/src/b.js'), ('/src/app.js', '/src/new.js'), ('/src/app.js', '?./later.js'),
                    ('/src/new.js', '/src/c.js')]
        self.until(lambda: self.oedges(a) == sorted(expected), "A's edges")
        # LM5d: the same resolved edges served by `project.map.live_edges`.
        self.assertIn('whole_map_live_edges_v1', self.client.call('hello')['capabilities'])
        page = self.client.call('project.map.live_edges', {'id': self.project, 'session': a['id']})
        served = sorted(('/' + page['paths'][s], '/' + page['paths'][t]) for s, t, _, _ in page['edges'])
        self.assertEqual(served, sorted(e for e in expected if not e[1].startswith('?')))
        self.assertIsNone(page['next_cursor'])
        self.assertEqual(page['stale'], 0)
        self.assertEqual(self.client.call('project.map.live_edges', {'id': self.project, 'session': 'nobody'})['status'], 'none')
        # A deleted file has none.
        self.until(lambda: self.files(b) == [('src/b.js', 'deleted')], "B's overlay")
        self.assertEqual(self.oedges(b), [])
        self.assertEqual(self.stale(a), 0)
        # The project's own checkout gains `later.js`: a new base, A's rows stale,
        # then checked again, its import now resolving in A's view.
        (self.repo/'src/later.js').write_text('export default 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'later')
        seen_stale = []
        target = self.client.call('project.architecture.refresh', {'id': self.project})['generation']
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            if (self.stale(a) or 0) > 0:
                seen_stale.append(True)
            job = self.client.call('project.architecture.read', {'id': self.project})['job']
            if job['state'] == 'idle' and job['generation'] >= target and seen_stale \
                    and self.stale(a) == 0 and ('/src/app.js', '/src/later.js') in self.oedges(a):
                break
            time.sleep(.05)
        self.assertTrue(seen_stale, 'a new base left the rows stale')
        self.assertEqual(self.stale(a), 0)
        self.assertIn(('/src/app.js', '/src/later.js'), self.oedges(a))
        self.assertNotIn(('/src/app.js', '?./later.js'), self.oedges(a))


    def database(self):
        return self.directory/'architecture-v1'/self.project/'codegraph.sqlite3'

    def test_overlays_of_tasks_the_runtime_no_longer_has_go_after_a_base(self):
        """RB1: an overlay left by a drop lost at a shutdown (here written
        with the runtime stopped) goes once the next base is built; the
        project's coordination counts come with that base."""
        counts = self.client.call('activity.read', {'limit': 1}).get('coordination', {})
        self.assertEqual(counts.get(self.project, {}).get('pairs'), 0, 'counted with the first base')
        a = self.start_shell()
        (Path(a['workspace'])/'src/app.js').write_text('export const app = 2;\n')
        self.until(lambda: self.files(a) == [('src/app.js', 'modified')], "A's overlay")
        self.client.close()
        orphan = '00000000-0000-4000-8000-000000000001'
        with sqlite3.connect(self.database()) as db:
            db.execute("INSERT INTO overlay_sessions(session, worktree, head, merge_base, live, listed_at, "
                       "tracking_limited, overlay_digest, revision) VALUES (?, ?, NULL, NULL, 1, NULL, 0, 'x', 1)",
                       (orphan, b'/gone'))
            db.execute("INSERT INTO overlays(session, path, base_digest, digest, status, size, language, "
                       "observed_at, extracted_at, stale) VALUES (?, ?, 'sha256:b', 'sha256:o', 'modified', 1, "
                       "NULL, 1, 1, 0)", (orphan, b'src/app.js'))
        db.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        (self.repo/'src/later.js').write_text('export default 1;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'later')
        self.mapped()
        def sessions():
            with sqlite3.connect(self.database()) as db:
                return {r[0] for r in db.execute('SELECT session FROM overlay_sessions')}
        self.until(lambda: orphan not in sessions(), 'the orphan gone', 30)
        self.assertIn(a['id'], sessions(), "a task the runtime has keeps its overlay")

    def test_tasks_whose_folders_were_deleted_by_hand_are_forgotten(self):
        """OG6: ended tasks whose workspace folders were deleted outside Noon
        lose their overlays and are no longer listed at each base (the log
        stops repeating "weren't indexed"); a task whose folder remains is
        still followed, and a folder put back is followed after a restart."""
        tasks = [self.start_shell() for _ in range(3)]
        for task in tasks:
            (Path(task['workspace'])/'src/app.js').write_text(f"export const app = '{task['id']}';\n")
        for task in tasks:
            self.until(lambda: self.files(task) == [('src/app.js', 'modified')], 'an overlay')
        for task in tasks:
            self.client.call('session.input', {'id': task['id'], 'data': base64.b64encode(b'exit 0\n').decode()})
            self.wait_state(task['id'], {'exited', 'stopped'})
        gone, kept = tasks[:2], tasks[2]
        moved = {}
        for task in gone:
            folder = Path(task['workspace'])
            moved[task['id']] = folder.with_name(folder.name + '.aside')
            folder.rename(moved[task['id']])
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        for n in range(3):
            (self.repo/f'src/later{n}.js').write_text(f'export default {n};\n')
            self.git('add', '-A')
            self.git('commit', '-qm', f'later {n}')
            self.mapped()
            time.sleep(2)
        self.until(lambda: not any(t['id'] in self.live() for t in gone), 'the gone overlays dropped', 30)
        self.assertIn(kept['id'], self.live(), 'a task whose folder remains keeps its overlay')
        self.assertEqual(self.files(kept), [('src/app.js', 'modified')])
        log = ''.join(line.decode(errors='replace') for line in self.client.diagnostics)
        self.assertNotIn("weren't indexed", log)
        # A folder put back is followed again at the next start.
        back = gone[0]
        moved[back['id']].rename(back['workspace'])
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.client.call('hello')
        (self.repo/'src/after.js').write_text('export default 9;\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'after')
        self.mapped()
        self.until(lambda: self.files(back) == [('src/app.js', 'modified')], 'the folder put back is followed', 30)

    def test_a_child_past_its_memory_limit_after_deltas_recycles_and_the_overlays_land(self):
        """RB1: memory is checked after deltas too; the child recycles once
        their answers are out, and the next one goes on."""
        self.client.close()
        self.client = worker.client_with(self.directory, {'ATLAS_CODEGRAPH_RSS_LIMIT_MB': '1'})
        self.client.call('hello')
        self.mapped()
        a = self.start_shell()
        (Path(a['workspace'])/'src/app.js').write_text('export const app = 3;\n')
        self.until(lambda: self.files(a) == [('src/app.js', 'modified')], "A's overlay through recycles", 30)
        (Path(a['workspace'])/'src/b.js').write_text('export const b = 3;\n')
        self.until(lambda: self.files(a) == [('src/app.js', 'modified'), ('src/b.js', 'modified')],
                   "A's next change after a recycle", 30)

    def test_a_file_s_definitions_are_the_base_s_and_a_task_s_own(self):
        """LM10: `project.map.symbols` gives a file's definitions from the base
        build, and a task's own once it changed the file."""
        self.assertIn('map_symbols_v1', self.client.call('hello')['capabilities'])
        (self.repo/'src/tools.py').write_text('class Tool:\n    def run(self):\n        pass\n\ndef helper():\n    pass\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'tools')
        self.mapped()
        def base_names():
            reply = self.client.call('project.map.symbols', {'id': self.project, 'path': 'src/tools.py'})
            return [tuple(s[:2]) for s in reply['symbols']]
        # LM10a review: `pending`, with none, until the pass made them.
        def base_reply():
            return self.client.call('project.map.symbols', {'id': self.project, 'path': 'src/tools.py'})
        self.until(lambda: base_reply()['status'] == 'complete', 'the base symbols', 30)
        self.assertEqual(base_names(), [('Tool', 'class'), ('run', 'function'), ('helper', 'function')])
        self.assertNotIn('limited', base_reply())
        a = self.start_shell()
        (Path(a['workspace'])/'src/tools.py').write_text('def helper():\n    pass\n\ndef added():\n    pass\n')
        def task_names():
            reply = self.client.call('project.map.symbols', {'id': self.project, 'path': 'src/tools.py', 'session': a['id']})
            return [s[0] for s in reply.get('session_symbols', [])]
        self.until(lambda: task_names() == ['helper', 'added'], "the task's symbols", 20)
        mine = self.client.call('project.map.symbols', {'id': self.project, 'path': 'src/tools.py', 'session': a['id']})
        self.assertEqual(mine['session_status'], 'complete')
        # The base's stay as they were; a file the task didn't change has none of its own.
        self.assertEqual(base_names(), [('Tool', 'class'), ('run', 'function'), ('helper', 'function')])
        other = self.client.call('project.map.symbols', {'id': self.project, 'path': 'src/app.js', 'session': a['id']})
        self.assertNotIn('session_symbols', other)
        # LM10b: what the task changed in them: Tool and run gone, added new,
        # helper as it was.
        self.assertIn('session_symbols_v1', self.client.call('hello')['capabilities'])
        def changes():
            return self.client.call('session.symbol_changes', {'id': a['id']})
        def by_path():
            return {f['path']: [(c[0], c[4]) for c in f['changes']] for f in changes()['files']}
        self.until(lambda: by_path().get('src/tools.py'), 'the changed definitions', 20)
        self.assertEqual(sorted(by_path()['src/tools.py']), [('Tool', 'removed'), ('added', 'added'), ('run', 'removed')])
        reply = changes()
        self.assertEqual((reply['status'], reply['pending'], reply['limited'], reply['truncated']), ('complete', [], [], False))
        # KB4: by name, in the project and in the task's own files.
        self.assertIn('symbols_find_v1', self.client.call('hello')['capabilities'])
        def find(query, **more):
            reply = self.client.call('project.symbols.find', {'id': self.project, 'query': query, **more})
            self.assertEqual((reply['status'], reply['truncated']), ('complete', False))
            return [(m['path'], m['line'], m['name'], m['kind']) for m in reply['matches']]
        self.assertEqual(find('Tool', exact=True), [('src/tools.py', 1, 'Tool', 'class')])
        self.assertEqual(find('helper', exact=True), [('src/tools.py', 5, 'helper', 'function')])
        self.assertEqual(find('helper', exact=True, session=a['id'], near='src/app.py'), [('src/tools.py', 1, 'helper', 'function')])
        self.assertEqual(find('Tool', exact=True, session=a['id']), [])
        self.assertEqual(find('hlp', session=a['id']), [('src/tools.py', 1, 'helper', 'function')])
        self.assertEqual(find('add', session=a['id']), [('src/tools.py', 4, 'added', 'function')])
        match = self.client.call('project.symbols.find', {'id': self.project, 'query': 'Tool', 'exact': True})['matches'][0]
        self.assertEqual(base64.b64decode(match['id']), b'src/tools.py')
        for bad in ({'query': ''}, {'query': 'x', 'limit': 0}, {'query': 'x', 'limit': 1000}, {'query': 'x', 'more': 1}):
            self.assertTrue(self.client.call('project.symbols.find', {'id': self.project, **bad}, error=True))
        # And those of text the app holds, whatever the file on disk says.
        text = self.client.call('files.symbols', {'path': 'src/tools.py', 'content': 'x = 1\nclass Tool:\n    def run(self):\n        pass\n'})
        self.assertEqual(text, {'status': 'complete', 'symbols': [['x', 'constant', 1, 1, None], ['Tool', 'class', 2, 4, None], ['run', 'function', 3, 4, 'Tool']]})
        self.assertEqual(self.client.call('files.symbols', {'path': 'a.txt', 'content': 'x'}), {'status': 'unsupported', 'symbols': []})

if __name__ == '__main__':
    unittest.main()
